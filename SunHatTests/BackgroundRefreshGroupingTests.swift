//
//  BackgroundRefreshGroupingTests.swift
//  SunHatTests
//

import CoreLocation
import Foundation
import SwiftData
import Testing
@testable import SunHat

@MainActor
struct BackgroundRefreshGroupingTests {
    private let provider: PlaceRecordingWeatherAPI
    private let cache = WeatherResponseCache()
    private let store: ModelContainer
    private let service: WeatherServiceActor

    init() throws {
        provider = PlaceRecordingWeatherAPI()
        let schema = SunHatModelSchema.schema
        store = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        service = WeatherServiceActor(
            modelContext: store.mainContext,
            providers: [CachingWeatherAPI(base: provider, cache: cache, maxAge: 0)]
        )
    }

    private func addReminders(at coordinates: [(latitude: Double, longitude: Double)]) throws {
        for (index, coordinate) in coordinates.enumerated() {
            let reminder = WeatherReminder(title: "Reminder \(index)")
            let trigger = TriggerCondition()
            trigger.triggerType = .exactTemperature
            trigger.targetTemperature = 72
            trigger.comparisonType = .equals
            reminder.triggerCondition = trigger
            reminder.location = LocationData(latitude: coordinate.latitude, longitude: coordinate.longitude)
            store.mainContext.insert(reminder)
        }
        try store.mainContext.save()
    }

    /// GPS fixes a few meters apart that all round to 40.71, -74.01.
    private func sameTownFixes(_ count: Int) -> [(latitude: Double, longitude: Double)] {
        (0..<count).map { (40.71 + Double($0) * 0.00002, -74.01 - Double($0) * 0.00002) }
    }

    private func evaluateAll() async -> [TriggerEvaluationResult] {
        let engine = await TriggerEngine.shared(
            modelContainer: store,
            weatherAPI: CachingWeatherAPI(base: provider, cache: cache, maxAge: 600)
        )
        return await engine.evaluateAllActiveReminders()
    }

    private func sampleCoordinates() throws -> [[Double]] {
        try store.mainContext.fetch(FetchDescriptor<WeatherData>())
            .map { [$0.locationLatitude, $0.locationLongitude] }
            .sorted { $0.lexicographicallyPrecedes($1) }
    }

    @Test("Reminders made from nearby GPS fixes share one request, and evaluation makes none", arguments: [1, 20, 100])
    func sameTownSharesOneRequest(count: Int) async throws {
        let fixes = sameTownFixes(count)
        try addReminders(at: fixes)

        await service.handleBackgroundRefresh()

        let requested = await provider.requested
        #expect(requested.count == 1)
        #expect(fixes.contains { $0.latitude == requested.first?.latitude && $0.longitude == requested.first?.longitude })

        let results = await evaluateAll()
        #expect(results.count == count)
        #expect(results.allSatisfy { $0.triggered })
        #expect(await provider.requested.count == 1)
    }

    @Test("A home on a rounding corner needs one request per rounded place")
    func roundingCornerFetchesEachPlaceOnce() async throws {
        let corner = [(40.7149, -74.0051), (40.7149, -74.0049), (40.7151, -74.0051), (40.7151, -74.0049)]
        try addReminders(at: (0..<5).flatMap { step in corner.map { ($0.0 + Double(step) * 0.000002, $0.1) } })

        await service.handleBackgroundRefresh()
        #expect(await provider.requested.count == 4)

        #expect(await evaluateAll().count == 20)
        #expect(await provider.requested.count == 4)
    }

    @Test("Places on both sides of zero keep the weather that evaluation reads")
    func signedZeroPlacesStayReadable() async throws {
        try addReminders(at: [
            (51.481, -0.001), (51.4811, -0.0011), (51.481, 0.001), (51.4811, 0.0011),
            (-33.868, 151.209), (-33.8681, 151.2091)
        ])

        await service.handleBackgroundRefresh()
        #expect(await provider.requested.count == 3)

        #expect(await evaluateAll().count == 6)
        #expect(await provider.requested.count == 3)
        // -0.00 and 0.00 are two requests for one stored place, and their saves can land out of order
        #expect(Set(try sampleCoordinates()) == [[-33.87, 151.21], [51.48, 0]])
    }

    @Test("Distinct places are all fetched, and each keeps one rounded history sample")
    func distinctPlacesAreAllFetched() async throws {
        let places = (0..<20).map { (latitude: 30 + Double($0) * 0.5, longitude: -80 - Double($0) * 0.5) }
        try addReminders(at: places.flatMap { [$0, ($0.latitude + 0.001, $0.longitude + 0.001)] })

        await service.handleBackgroundRefresh()
        #expect(await provider.requested.count == 20)
        #expect(try sampleCoordinates() == places.map { [$0.latitude, $0.longitude] })

        await service.handleBackgroundRefresh()
        #expect(await provider.requested.count == 40)
        #expect(try sampleCoordinates().count == 20)
    }

    @Test("A place whose request fails does not stop the other places")
    func failedPlaceLeavesOthersRefreshed() async throws {
        await provider.setFailingLatitudes(30..<35)
        try addReminders(at: [(30, -80), (30.001, -80.001), (40, -90), (40.001, -90.001)])

        await service.handleBackgroundRefresh()

        #expect(await provider.requested.count == 2)
        #expect(try sampleCoordinates() == [[40, -90]])
        #expect(await cache.dto(for: CLLocation(latitude: 40.001, longitude: -90.001), maxAge: 600) != nil)
        #expect(await cache.dto(for: CLLocation(latitude: 30, longitude: -80), maxAge: 600) == nil)
    }

    @Test("A cancelled refresh stops its one request and saves nothing", .timeLimit(.minutes(1)))
    func cancelledRefreshSavesNothing() async throws {
        await provider.setLatency(.seconds(60))
        try addReminders(at: sameTownFixes(20))

        let service = service
        let refresh = Task { await service.handleBackgroundRefresh() }
        while await provider.requested.isEmpty { await Task.yield() }
        refresh.cancel()
        await refresh.value

        #expect(await provider.requested.count == 1)
        #expect(try sampleCoordinates().isEmpty)
        #expect(await cache.dto(for: CLLocation(latitude: 40.71, longitude: -74.01), maxAge: 600) == nil)
    }
}

private actor PlaceRecordingWeatherAPI: WeatherAPI {
    nonisolated let provider: WeatherProvider = .appleWeatherKit
    private(set) var requested: [CLLocationCoordinate2D] = []
    private var failingLatitudes: Range<Double>?
    private var latency: Duration?

    nonisolated var isAvailable: Bool {
        get async { true }
    }

    func setFailingLatitudes(_ range: Range<Double>) { failingLatitudes = range }
    func setLatency(_ latency: Duration) { self.latency = latency }

    func fetchCurrentWeather(for location: CLLocation) async throws -> WeatherDataDTO {
        try await fetchWeatherData(for: location)
    }

    func fetchForecast(for location: CLLocation, days: Int) async throws -> [ForecastDayDTO] {
        []
    }

    func fetchWeatherData(for location: CLLocation) async throws -> WeatherDataDTO {
        requested.append(location.coordinate)
        if let latency { try await Task.sleep(for: latency) }
        if failingLatitudes?.contains(location.coordinate.latitude) == true {
            throw WeatherError.serviceUnavailable(provider: provider)
        }
        return WeatherDataDTO(
            temperature: 72, feelsLike: 74, humidity: 60, dewPoint: 55,
            pressure: 30, visibility: 10, uvIndex: 5, cloudCover: 30,
            windSpeed: 10, windDirection: 180, precipitationAmount: 0,
            precipitationType: .none, weatherCondition: .clear,
            dataSource: .appleWeatherKit, accuracy: .high, forecast: []
        )
    }
}
