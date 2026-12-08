//
//  PerformanceAuditFixesTests.swift
//  SunHatTests
//

import CoreData
import CoreLocation
import Foundation
import SwiftData
import Testing
@testable import SunHat

@MainActor
struct PerformanceAuditFixesTests {
    private func container() throws -> ModelContainer {
        let schema = SunHatModelSchema.schema
        return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
    }

    private let location = CLLocation(latitude: 40.714321, longitude: -74.006789)

    // MARK: - Shared response cache

    @Test("A fresh cached response is served without another provider call")
    func cachingAPIServesFreshResponse() async throws {
        let provider = CountingWeatherAPI()
        let cache = WeatherResponseCache()
        let writer = CachingWeatherAPI(base: provider, cache: cache, maxAge: 0)
        let reader = CachingWeatherAPI(base: provider, cache: cache, maxAge: 600)

        _ = try await writer.fetchWeatherData(for: location)
        let cached = try await reader.fetchWeatherData(for: CLLocation(latitude: 40.709, longitude: -74.012))

        #expect(await provider.fetchCount == 1)
        #expect(cached.temperature == 72)
    }

    @Test("Store-only mode always reaches the provider")
    func storeOnlyModeAlwaysFetches() async throws {
        let provider = CountingWeatherAPI()
        let writer = CachingWeatherAPI(base: provider, cache: WeatherResponseCache(), maxAge: 0)

        _ = try await writer.fetchWeatherData(for: location)
        _ = try await writer.fetchWeatherData(for: location)

        #expect(await provider.fetchCount == 2)
    }

    @Test("Expired, distant, or cleared responses fall through to the provider")
    func cacheMissesFetchAgain() async throws {
        let provider = CountingWeatherAPI()
        let cache = WeatherResponseCache()
        let reader = CachingWeatherAPI(base: provider, cache: cache, maxAge: 600)
        let dto = try await provider.fetchWeatherData(for: location)

        await cache.store(dto, for: location, at: Date().addingTimeInterval(-601))
        _ = try await reader.fetchWeatherData(for: location)
        #expect(await provider.fetchCount == 2)

        _ = try await reader.fetchWeatherData(for: CLLocation(latitude: 41.8781, longitude: -87.6298))
        #expect(await provider.fetchCount == 3)

        await cache.removeAll()
        _ = try await reader.fetchWeatherData(for: location)
        #expect(await provider.fetchCount == 4)
    }

    @Test("A fetch in flight during a privacy reset does not refill the shared cache")
    func clearedCacheRejectsInFlightResponse() async throws {
        let cache = WeatherResponseCache()
        let provider = CountingWeatherAPI()
        let dto = try await provider.fetchWeatherData(for: location)
        let epochBeforeFetch = await cache.epoch

        await cache.removeAll()
        await cache.store(dto, for: location, epoch: epochBeforeFetch)

        #expect(await cache.dto(for: location, maxAge: 600) == nil)
    }

    // MARK: - Weather cache persistence

    @Test("A new service instance reads the stored sample as an unmanaged copy")
    func storedSampleRoundTrips() async throws {
        let store = try container()
        let provider = MockWeatherAPI()
        await provider.setMockForecast([
            ForecastDayDTO(
                date: Date(), highTemperature: 80, lowTemperature: 60, weatherCondition: .clear,
                precipitationProbability: 10, precipitationAmount: 0, precipitationType: .none,
                windSpeed: 5, windDirection: 90, humidity: 40, uvIndex: 6, cloudCover: 10
            )
        ])
        let writer = WeatherServiceActor(modelContext: store.mainContext, providers: [provider])
        let fetched = try await writer.fetchWeatherData(for: location, forceRefresh: true)

        let reader = WeatherServiceActor(modelContext: store.mainContext, providers: [provider])
        let cached = try #require(await reader.getCachedWeatherData(for: location))

        #expect(cached.id == fetched.id)
        #expect(cached.temperature == 72)
        #expect(cached.forecastDays.count == 1)
        #expect(cached.forecastDays.first?.highTemperature == 80)
        #expect(cached.modelContext == nil)
        #expect(fetched.modelContext == nil)
    }

    @Test("A sample write from before a privacy clear is rejected by the store")
    func historyStoreRejectsStaleWrite() async throws {
        let store = try container()
        let history = await Task.detached { WeatherHistoryStore(modelContainer: store) }.value
        let dto = try await CountingWeatherAPI().fetchWeatherData(for: location)

        try await history.removeAll(generation: 1)
        let staleInserted = try await history.recordSample(
            dto, id: UUID(), latitude: 40.71, longitude: -74.01,
            at: Date(), dedupeInterval: 15 * 60, generation: 0
        )
        let currentInserted = try await history.recordSample(
            dto, id: UUID(), latitude: 40.71, longitude: -74.01,
            at: Date(), dedupeInterval: 15 * 60, generation: 1
        )

        #expect(!staleInserted)
        #expect(currentInserted)
        #expect(try store.mainContext.fetchCount(FetchDescriptor<WeatherData>()) == 1)
    }

    @Test("History cleanup runs once per day per service, not on every fetch")
    func cleanupIsThrottled() async throws {
        let store = try container()
        let service = WeatherServiceActor(modelContext: store.mainContext, providers: [MockWeatherAPI()])
        _ = try await service.fetchWeatherData(for: location, forceRefresh: true)

        let expired = WeatherData(temperature: 60, feelsLike: 60, humidity: 50)
        expired.timestamp = Date().addingTimeInterval(-36 * 86400)
        let expiredID = expired.id
        store.mainContext.insert(expired)
        try store.mainContext.save()

        _ = try await service.fetchWeatherData(for: CLLocation(latitude: 41.8781, longitude: -87.6298), forceRefresh: true)
        #expect(try store.mainContext.fetch(FetchDescriptor<WeatherData>()).contains { $0.id == expiredID })

        let nextLaunch = WeatherServiceActor(modelContext: store.mainContext, providers: [MockWeatherAPI()])
        _ = try await nextLaunch.fetchWeatherData(for: location, forceRefresh: true)
        #expect(!(try store.mainContext.fetch(FetchDescriptor<WeatherData>()).contains { $0.id == expiredID }))
    }

    // MARK: - History reads

    @Test("History reads skip forecast children; other conversions keep them")
    func historySkipsForecasts() async throws {
        let store = try container()
        let sample = WeatherData(temperature: 70, feelsLike: 70, humidity: 50)
        sample.locationLatitude = 40.71
        sample.locationLongitude = -74.01
        sample.forecastDays = [ForecastDay(date: Date(), highTemperature: 75, lowTemperature: 60)]
        store.mainContext.insert(sample)
        try store.mainContext.save()

        let history = try await WeatherModelActor(modelContainer: store).fetchHistoricalWeatherData(for: location)

        #expect(history.count == 1)
        #expect(history.first?.forecastDays.isEmpty == true)
        #expect(ModelDataConverter.convertWeatherData(sample).forecastDays.count == 1)
    }

    @Test("Weather tab history values come from one shared history array")
    func weatherHistoryHelpers() throws {
        let calendar = Calendar.current
        let now = Date()
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: now))
        func transfer(_ date: Date, _ temperature: Double) -> WeatherDataTransfer {
            let data = WeatherData(temperature: temperature, feelsLike: temperature, humidity: 50)
            data.timestamp = date
            return ModelDataConverter.convertWeatherData(data, includeForecast: false)
        }
        let history = [transfer(yesterday, 61), transfer(yesterday.addingTimeInterval(3600), 64), transfer(now, 70)]
        let month = calendar.component(.month, from: now)

        #expect(WeatherViewModel.temperature(onSameDayAs: yesterday, in: history) == 61)
        #expect(WeatherViewModel.temperature(onSameDayAs: now.addingTimeInterval(-30 * 86400), in: history) == nil)
        if calendar.component(.month, from: yesterday) == month {
            #expect(WeatherViewModel.monthlyAverage(in: history, month: month) == 65.0)
        }
        #expect(WeatherViewModel.monthlyAverage(in: Array(history.prefix(2)), month: month == 12 ? 1 : month + 1) == nil)
    }

    // MARK: - Dashboard save filter

    @Test("Only reminder saves reload the dashboard's reminder list")
    func dashboardReloadsOnlyForReminderSaves() throws {
        let store = try container()
        let context = store.mainContext
        let verdicts = VerdictLog()
        let observer = NotificationCenter.default.addObserver(
            forName: .NSManagedObjectContextDidSave, object: nil, queue: nil
        ) { notification in
            let verdict = DashboardViewModel.affectsReminderDisplay(notification)
            MainActor.assumeIsolated { verdicts.values.append(verdict) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        context.insert(WeatherData(temperature: 70, feelsLike: 70, humidity: 50))
        try context.save()
        context.insert(WeatherReminder(title: "Walk"))
        try context.save()

        #expect(verdicts.values == [false, true])
    }

    // MARK: - Model actor thread (audit row 13)

    @Test("Model actors made through makeOffMain do their SwiftData work off the main thread")
    func offMainModelActorRunsOffMain() async throws {
        let actor = await WeatherModelActor.makeOffMain(modelContainer: try container())
        #expect(await actor.isOnMainThreadForTesting() == false)
    }
}

@MainActor
private final class VerdictLog {
    var values: [Bool] = []
}

extension WeatherModelActor {
    func isOnMainThreadForTesting() -> Bool {
        pthread_main_np() != 0
    }
}

private actor CountingWeatherAPI: WeatherAPI {
    nonisolated let provider: WeatherProvider = .appleWeatherKit
    private(set) var fetchCount = 0

    nonisolated var isAvailable: Bool {
        get async { true }
    }

    func fetchCurrentWeather(for location: CLLocation) async throws -> WeatherDataDTO {
        try await fetchWeatherData(for: location)
    }

    func fetchForecast(for location: CLLocation, days: Int) async throws -> [ForecastDayDTO] {
        []
    }

    func fetchWeatherData(for location: CLLocation) async throws -> WeatherDataDTO {
        fetchCount += 1
        return WeatherDataDTO(
            temperature: 72, feelsLike: 74, humidity: 60, dewPoint: 55,
            pressure: 30, visibility: 10, uvIndex: 5, cloudCover: 30,
            windSpeed: 10, windDirection: 180, precipitationAmount: 0,
            precipitationType: .none, weatherCondition: .clear,
            dataSource: .appleWeatherKit, accuracy: .high, forecast: []
        )
    }
}
