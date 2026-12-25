//
//  TriggerEngineParallelEvaluationTests.swift
//  SunHatTests
//

import CoreLocation
import Foundation
import SwiftData
import Testing
@testable import SunHat

@MainActor
struct TriggerEngineParallelEvaluationTests {
    private static let distinctPlaces = (0..<8).map { (latitude: 30.0 + Double($0), longitude: -100.0) }
    private static let sameTown = (0..<6).map { (latitude: 40.7101 + Double($0) * 0.0005, longitude: -74.0062) }

    private func makeEngine(
        places: [(latitude: Double, longitude: Double)],
        provider: PlaceWeatherAPI
    ) async throws -> TriggerEngine {
        let schema = SunHatModelSchema.schema
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        for place in places {
            let reminder = WeatherReminder(title: "Reminder")
            reminder.triggerCondition = TriggerCondition(
                triggerType: .exactTemperature, targetTemperature: 60, comparisonType: .above
            )
            reminder.location = LocationData(latitude: place.latitude, longitude: place.longitude)
            container.mainContext.insert(reminder)
        }
        try container.mainContext.save()
        return await TriggerEngine.shared(
            modelContainer: container,
            weatherAPI: CachingWeatherAPI(base: provider, cache: WeatherResponseCache(), maxAge: 600)
        )
    }

    @Test("Distinct places are requested at the same time, once each")
    func distinctPlacesRunInParallel() async throws {
        let provider = PlaceWeatherAPI(waitsForCallers: Self.distinctPlaces.count)
        let engine = try await makeEngine(places: Self.distinctPlaces, provider: provider)

        let results = await engine.evaluateAllActiveReminders()

        #expect(results.count == Self.distinctPlaces.count)
        #expect(await provider.peakCallers == Self.distinctPlaces.count)
        #expect(await provider.fetchCount == Self.distinctPlaces.count)
    }

    @Test("Reminders in one town share one request and keep their own coordinates")
    func sameTownSharesOneRequest() async throws {
        let provider = PlaceWeatherAPI()
        let engine = try await makeEngine(places: Self.sameTown, provider: provider)

        let results = await engine.evaluateAllActiveReminders()

        #expect(await provider.fetchCount == 1)
        #expect(Set(results.compactMap { $0.weatherData?.locationLatitude }) == Set(Self.sameTown.map(\.latitude)))
        #expect(results.allSatisfy { $0.triggered })
    }

    @Test("A failed place is requested once and does not drop another place's results")
    func failedPlaceIsRequestedOnce() async throws {
        let provider = PlaceWeatherAPI(failingLatitudes: 40..<41)
        let engine = try await makeEngine(places: Self.sameTown + Self.distinctPlaces, provider: provider)

        let results = await engine.evaluateAllActiveReminders()

        #expect(await provider.fetchCount == Self.distinctPlaces.count + 1)
        #expect(Set(results.compactMap { $0.weatherData?.locationLatitude }) == Set(Self.distinctPlaces.map(\.latitude)))
    }

    @Test("Results follow the reminder fetch order, whichever place answers first")
    func resultsKeepFetchOrder() async throws {
        let engine = try await makeEngine(places: Self.distinctPlaces, provider: PlaceWeatherAPI())
        let expected = try await engine.modelActor.fetchActiveRemindersData().map(\.reminderId)

        let results = await engine.evaluateAllActiveReminders()

        #expect(results.map(\.reminderId) == expected)
    }

    @Test("Cancelling a pass stops the request of every place")
    func cancellationStopsEveryPlace() async throws {
        let provider = PlaceWeatherAPI(waitsForCallers: .max)
        let engine = try await makeEngine(places: Self.distinctPlaces, provider: provider)
        let pass = Task { await engine.evaluateAllActiveReminders() }
        defer { pass.cancel() }

        for _ in 0..<1_000 where await provider.fetchCount < Self.distinctPlaces.count {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await provider.fetchCount == Self.distinctPlaces.count)
        pass.cancel()

        #expect(await pass.value.isEmpty)
        #expect(await provider.cancelledCount == Self.distinctPlaces.count)
        #expect(await provider.fetchCount == Self.distinctPlaces.count)
    }
}

/// Holds each request until `waitsForCallers` requests are open, or for 30 seconds.
private actor PlaceWeatherAPI: WeatherAPI {
    nonisolated let provider: WeatherProvider = .appleWeatherKit
    nonisolated var isAvailable: Bool { get async { true } }

    private let waitsForCallers: Int
    private let failingLatitudes: Range<Double>
    private var callers = 0
    private(set) var peakCallers = 0
    private(set) var fetchCount = 0
    private(set) var cancelledCount = 0

    init(waitsForCallers: Int = 1, failingLatitudes: Range<Double> = 0..<0) {
        self.waitsForCallers = waitsForCallers
        self.failingLatitudes = failingLatitudes
    }

    func fetchCurrentWeather(for location: CLLocation) async throws -> WeatherDataDTO {
        try await fetchWeatherData(for: location)
    }

    func fetchForecast(for location: CLLocation, days: Int) async throws -> [ForecastDayDTO] {
        []
    }

    func fetchWeatherData(for location: CLLocation) async throws -> WeatherDataDTO {
        fetchCount += 1
        callers += 1
        peakCallers = max(peakCallers, callers)
        defer { callers -= 1 }

        let deadline = ContinuousClock.now + .seconds(30)
        while peakCallers < waitsForCallers, ContinuousClock.now < deadline {
            do {
                try await Task.sleep(for: .milliseconds(10))
            } catch {
                cancelledCount += 1
                throw error
            }
        }
        if failingLatitudes.contains(location.coordinate.latitude) {
            throw WeatherError.networkUnavailable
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
