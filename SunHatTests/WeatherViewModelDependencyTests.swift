//
//  WeatherViewModelDependencyTests.swift
//  SunHatTests
//

import Combine
import CoreLocation
import SwiftData
import Testing
@testable import SunHat

@MainActor
struct WeatherViewModelDependencyTests {
    @Test("WeatherViewModel loads current weather through WeatherProviding")
    func weatherViewModelLoadsThroughWeatherProviding() async throws {
        let weatherData = WeatherData(
            temperature: 72,
            feelsLike: 74,
            humidity: 55
        )
        weatherData.weatherDescription = "Sunny"
        weatherData.weatherCondition = .clear

        let provider = FakeWeatherProvider(weatherData: weatherData)
        let locationManager = FakeLocationManager()

        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: locationManager
        )

        try await waitUntil {
            viewModel.currentTemperature == 72
        }

        #expect(provider.fetchCount == 1)
        #expect(viewModel.locationName == "Test City")
        #expect(viewModel.currentTemperature == 72)
        #expect(viewModel.feelsLikeTemperature == 74)
        #expect(viewModel.weatherDescription == "Sunny")
        #expect(viewModel.weatherIconName == "sun.max.fill")
    }

    @Test("Weekly forecast uses provider forecast days without fabricated padding")
    func weeklyForecastUsesProviderForecastDays() async throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: today))

        let weatherData = WeatherData(
            temperature: 72,
            feelsLike: 74,
            humidity: 55
        )
        weatherData.weatherDescription = "Sunny"
        weatherData.weatherCondition = .clear
        weatherData.forecastDays = [
            makeForecastDay(
                date: tomorrow,
                highTemperature: 78,
                lowTemperature: 61,
                condition: .partlyCloudy,
                description: "Partly cloudy",
                precipitationProbability: 25
            ),
            makeForecastDay(
                date: today,
                highTemperature: 76,
                lowTemperature: 58,
                condition: .clear,
                description: "Sunny",
                precipitationProbability: 5
            )
        ]

        let provider = FakeWeatherProvider(weatherData: weatherData)
        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: FakeLocationManager()
        )

        try await waitUntil {
            viewModel.weeklyForecast.count == 2
        }

        #expect(viewModel.weeklyForecast.map(\.date) == [today, tomorrow])
        #expect(viewModel.weeklyForecast.map(\.condition) == ["Sunny", "Partly cloudy"])
        #expect(viewModel.weeklyForecast.map(\.highTemp) == [76, 78])
        #expect(viewModel.weeklyForecast.map(\.lowTemp) == [58, 61])
        #expect(viewModel.weeklyForecast.map(\.precipitationProbability) == [5, 25])
    }

    @Test("Weekly forecast remains empty when provider has no forecast days")
    func weeklyForecastEmptyWhenProviderHasNoForecastDays() async throws {
        let weatherData = WeatherData(
            temperature: 72,
            feelsLike: 74,
            humidity: 55
        )

        let provider = FakeWeatherProvider(weatherData: weatherData)
        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: FakeLocationManager()
        )

        try await waitUntil {
            provider.fetchCount == 1
        }

        #expect(viewModel.weeklyForecast.isEmpty)
    }

    @Test("Hourly forecast maps real provider hours without synthesis")
    func hourlyForecastMapsProviderHours() async throws {
        let calendar = Calendar.current
        let hourStart = try #require(calendar.dateInterval(of: .hour, for: Date())?.start)
        let nextHour = try #require(calendar.date(byAdding: .hour, value: 1, to: hourStart))

        let provider = FakeWeatherProvider(weatherData: WeatherData(temperature: 72, feelsLike: 74, humidity: 55))
        provider.hourlyToReturn = [
            HourlyForecastDTO(date: hourStart, temperature: 71, precipitationChance: 10, weatherCondition: .clear),
            HourlyForecastDTO(date: nextHour, temperature: 73, precipitationChance: 35, weatherCondition: .partlyCloudy)
        ]

        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: FakeLocationManager()
        )

        try await waitUntil {
            viewModel.hourlyForecast.count == 2
        }

        #expect(viewModel.hourlyForecast.map(\.temperature) == [71, 73])
        #expect(viewModel.hourlyForecast.map(\.precipitationProbability) == [10, 35])
        #expect(viewModel.hourlyForecast.map(\.hour) == [hourStart, nextHour])
    }

    @Test("Night hours from the provider show moon symbols")
    func hourlyForecastUsesNightSymbols() async throws {
        let hourStart = try #require(Calendar.current.dateInterval(of: .hour, for: Date())?.start)
        let provider = FakeWeatherProvider(weatherData: WeatherData(temperature: 72, feelsLike: 74, humidity: 55))
        provider.hourlyToReturn = [
            HourlyForecastDTO(date: hourStart, temperature: 50, precipitationChance: 0, weatherCondition: .clear, isDaylight: false)
        ]

        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: FakeLocationManager()
        )

        try await waitUntil {
            viewModel.hourlyForecast.count == 1
        }

        #expect(viewModel.hourlyForecast.first?.iconName == "moon.stars.fill")
    }

    @Test("Hourly forecast stays empty when the provider has no hourly data")
    func hourlyForecastEmptyWithoutProviderHours() async throws {
        let provider = FakeWeatherProvider(weatherData: WeatherData(temperature: 72, feelsLike: 74, humidity: 55))
        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: FakeLocationManager()
        )

        try await waitUntil {
            provider.fetchCount == 1
        }
        try await Task.sleep(for: .milliseconds(20))

        #expect(viewModel.hourlyForecast.isEmpty)
    }

    @Test("Threshold notices are branded as SunHat advisories, not official warnings")
    func thresholdNoticesAreBrandedAdvisories() async throws {
        let hotWeather = WeatherData(temperature: 101, feelsLike: 104, humidity: 30)
        hotWeather.uvIndex = 10
        hotWeather.weatherCondition = .clear

        let provider = FakeWeatherProvider(weatherData: hotWeather)
        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: FakeLocationManager()
        )

        try await waitUntil {
            viewModel.weatherAlerts.count == 2
        }

        #expect(viewModel.weatherAlerts.allSatisfy { $0.title.hasPrefix("SunHat") })
        #expect(viewModel.weatherAlerts.allSatisfy { $0.severity == .advisory })
        #expect(!viewModel.weatherAlerts.contains { $0.title.contains("Warning") })
    }

    @Test("Historical comparisons stay nil without stored history, no placeholder values")
    func historicalComparisonsNilWithoutStoredHistory() async throws {
        let provider = FakeWeatherProvider(weatherData: WeatherData(temperature: 72, feelsLike: 74, humidity: 55))
        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: FakeLocationManager()
        )

        try await waitUntil {
            provider.fetchCount == 1
        }
        try await Task.sleep(for: .milliseconds(50))

        #expect(viewModel.yesterdayTemp == nil)
        #expect(viewModel.lastWeekTemp == nil)
        #expect(viewModel.historicalAvgTemp == nil)
    }

    @Test("Historical comparisons populate from stored weather at the same location")
    func historicalComparisonsPopulateFromStoredHistory() async throws {
        let container = try makeModelContainer()
        let context = container.mainContext
        let calendar = Calendar.current

        // Matches FakeLocationManager's fixed coordinate exactly.
        let plan: [(daysAgo: Int, temperature: Double)] = [(1, 68), (7, 64), (10, 71)]
        for entry in plan {
            let data = WeatherData(temperature: entry.temperature, feelsLike: entry.temperature - 2, humidity: 55)
            data.timestamp = calendar.date(byAdding: .day, value: -entry.daysAgo, to: Date())!
            data.locationLatitude = 37.3349
            data.locationLongitude = -122.0090
            context.insert(data)
        }
        try context.save()

        let provider = FakeWeatherProvider(weatherData: WeatherData(temperature: 72, feelsLike: 74, humidity: 55))
        let viewModel = WeatherViewModel(
            modelContainer: container,
            weatherService: provider,
            locationManager: FakeLocationManager()
        )

        try await waitUntil {
            provider.fetchCount == 1
        }
        try await waitUntil {
            viewModel.yesterdayTemp != nil
        }

        #expect(viewModel.yesterdayTemp == 68)
        #expect(viewModel.lastWeekTemp == 64)
    }

    @Test("WeatherViewModel refreshes through the selected manual location")
    func weatherViewModelRefreshesSelectedManualLocation() async throws {
        let weatherData = WeatherData(
            temperature: 68,
            feelsLike: 67,
            humidity: 50
        )
        weatherData.weatherDescription = "Clouds clearing"
        weatherData.weatherCondition = .partlyCloudy

        let provider = FakeWeatherProvider(weatherData: weatherData)
        let locationManager = FakeLocationManager()
        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: locationManager
        )

        try await waitUntil {
            provider.fetchCount == 1
        }

        let selectedLocation = ReminderLocation(
            coordinate: CLLocationCoordinate2D(latitude: 40.7128, longitude: -74.0060),
            displayName: "New York",
            fullAddress: "New York, NY",
            isCurrentLocation: false
        )

        await viewModel.updateSelectedLocation(selectedLocation)

        try await waitUntil {
            provider.fetchCount == 2
        }

        let lastCoordinate = try #require(provider.lastCoordinate)
        #expect(abs(lastCoordinate.latitude - 40.7128) < 0.0001)
        #expect(abs(lastCoordinate.longitude - -74.0060) < 0.0001)
        #expect(viewModel.locationName == "New York")
    }

    @Test("A slower previous location load cannot overwrite the latest selection")
    func latestLocationLoadWins() async throws {
        let provider = LocationDelayWeatherProvider()
        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: FakeLocationManager()
        )

        try await waitUntil {
            provider.fetchCount == 1
        }

        let newYork = ReminderLocation(
            coordinate: CLLocationCoordinate2D(latitude: 40.7128, longitude: -74.0060),
            displayName: "New York",
            fullAddress: "New York, NY",
            isCurrentLocation: false
        )

        await viewModel.updateSelectedLocation(newYork)
        #expect(viewModel.locationName == "New York")
        #expect(viewModel.currentTemperature == 74)

        // The original current-location request deliberately finishes last.
        provider.finishOriginalRequest()
        try await waitUntil { provider.originalRequestFinished }

        #expect(viewModel.locationName == "New York")
        #expect(viewModel.currentTemperature == 74)
        #expect(viewModel.isLoading == false)
    }

    @Test("hasWeatherData becomes false when the weather fetch fails")
    func hasWeatherDataFalseAfterFetchFailure() async throws {
        let provider = FakeWeatherProvider(weatherData: WeatherData(temperature: 70, feelsLike: 70, humidity: 50))
        provider.errorToThrow = WeatherError.networkUnavailable
        let locationManager = FakeLocationManager()

        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: locationManager
        )

        try await waitUntil { provider.fetchCount == 1 }
        // Give the failed load a moment to finish updating published state.
        try await Task.sleep(for: .milliseconds(20))

        #expect(viewModel.hasWeatherData == false)
        #expect(viewModel.isLoading == false)
    }

    @Test("hasWeatherData becomes false when no location is available")
    func hasWeatherDataFalseWhenLocationUnavailable() async throws {
        let provider = FakeWeatherProvider(weatherData: WeatherData(temperature: 70, feelsLike: 70, humidity: 50))
        let locationManager = NilLocationManager()

        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: locationManager
        )

        // No location means the fetch is never attempted.
        try await Task.sleep(for: .milliseconds(50))

        #expect(provider.fetchCount == 0)
        #expect(viewModel.hasWeatherData == false)
    }

    @Test("Weather backdrop palette maps clear warm and cloudy cold conditions")
    func weatherBackdropPaletteMapping() {
        let warmClear = WeatherData(temperature: 82, feelsLike: 84, humidity: 44)
        warmClear.weatherCondition = .clear
        warmClear.cloudCover = 12

        let cloudyWarm = WeatherData(temperature: 82, feelsLike: 82, humidity: 65)
        cloudyWarm.weatherCondition = .cloudy
        cloudyWarm.cloudCover = 80

        let coldClear = WeatherData(temperature: 38, feelsLike: 34, humidity: 40)
        coldClear.weatherCondition = .clear
        coldClear.cloudCover = 8

        let rain = WeatherData(temperature: 61, feelsLike: 60, humidity: 88)
        rain.weatherCondition = .rain

        #expect(WeatherBackdropPalette.palette(for: warmClear) == .brightBlue)
        #expect(WeatherBackdropPalette.palette(for: cloudyWarm) == .overcastBlue)
        #expect(WeatherBackdropPalette.palette(for: coldClear) == .frozenBlue)
        #expect(WeatherBackdropPalette.palette(for: rain) == .stormBlue)
    }

    @Test("Pressure displays in inHg and hPa from a correctly-converted stored value")
    func pressureDisplayUsesInchesOfMercury() async throws {
        // Mirrors the hPa -> inHg conversion WeatherAPI applies at ingestion, so this
        // exercises the same physics the production mapping code relies on: 1013.25 hPa
        // (a standard sea-level reading) converts to 29.92 inHg.
        let convertedPressure = Measurement(value: 1013.25, unit: UnitPressure.hectopascals)
            .converted(to: .inchesOfMercury)
            .value

        let weatherData = WeatherData(temperature: 72, feelsLike: 74, humidity: 55)
        weatherData.pressure = convertedPressure

        let provider = FakeWeatherProvider(weatherData: weatherData)
        let viewModel = WeatherViewModel(
            modelContainer: try makeModelContainer(),
            weatherService: provider,
            locationManager: FakeLocationManager()
        )

        try await waitUntil {
            provider.fetchCount == 1
        }

        viewModel.temperatureUnit = .fahrenheit
        #expect(viewModel.pressureDisplay == "29.92 inHg")

        viewModel.temperatureUnit = .celsius
        #expect(viewModel.pressureDisplay == "1,013 hPa")
    }

    @Test("Changing cities hides previous weather while the new request loads")
    func changingCityHidesPreviousWeather() async throws {
        let provider = FakeWeatherProvider(weatherData: WeatherData(temperature: 72, feelsLike: 74, humidity: 55))
        let viewModel = WeatherViewModel(modelContainer: try makeModelContainer(), weatherService: provider, locationManager: FakeLocationManager())
        try await waitUntil { viewModel.hasWeatherData && !viewModel.isLoading }
        provider.shouldSuspendFetch = true
        defer { provider.finishFetch() }
        let selection = ReminderLocation(coordinate: CLLocationCoordinate2D(latitude: 40.7128, longitude: -74.0060), displayName: "New York", fullAddress: "New York, NY", isCurrentLocation: false)
        let request = Task { await viewModel.updateSelectedLocation(selection) }
        try await waitUntil { provider.fetchCount == 2 }
        #expect(!viewModel.hasWeatherData)
        provider.finishFetch()
        await request.value
        #expect(viewModel.hasWeatherData)
    }

    @Test("Missing sun times clear a previously computed day length")
    func missingSunTimesClearDayLength() async throws {
        let data = WeatherData(temperature: 72, feelsLike: 74, humidity: 55)
        data.sunrise = Date()
        data.sunset = Date().addingTimeInterval(36000)
        let provider = FakeWeatherProvider(weatherData: data)
        let viewModel = WeatherViewModel(modelContainer: try makeModelContainer(), weatherService: provider, locationManager: FakeLocationManager())
        try await waitUntil { viewModel.dayLength != nil && !viewModel.isLoading }
        data.sunrise = nil
        data.sunset = nil
        await viewModel.refresh()
        #expect(viewModel.dayLength == nil)
    }

    @Test("Today's high and low do not use the first unsorted forecast day")
    func currentBoundsUseToday() async throws {
        let data = WeatherData(temperature: 72, feelsLike: 74, humidity: 55)
        let today = Calendar.current.startOfDay(for: Date())
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: today))
        data.forecastDays = [ForecastDay(date: tomorrow, highTemperature: 90, lowTemperature: 80), ForecastDay(date: today, highTemperature: 76, lowTemperature: 58)]
        let provider = FakeWeatherProvider(weatherData: data)
        let viewModel = WeatherViewModel(modelContainer: try makeModelContainer(), weatherService: provider, locationManager: FakeLocationManager())
        try await waitUntil { viewModel.hasWeatherData && !viewModel.isLoading }
        #expect(viewModel.highTemperature == 76)
        #expect(viewModel.lowTemperature == 58)
    }

    @Test("Missing daily forecasts clear old high and low values")
    func missingDailyForecastClearsBounds() async throws {
        let data = WeatherData(temperature: 72, feelsLike: 74, humidity: 55)
        data.forecastDays = [ForecastDay(date: Date(), highTemperature: 76, lowTemperature: 58)]
        let provider = FakeWeatherProvider(weatherData: data)
        let viewModel = WeatherViewModel(modelContainer: try makeModelContainer(), weatherService: provider, locationManager: FakeLocationManager())
        try await waitUntil { viewModel.hasWeatherData && !viewModel.isLoading }
        data.forecastDays = []
        await viewModel.refresh()
        #expect(viewModel.highTemperature == nil)
        #expect(viewModel.lowTemperature == nil)
        #expect(viewModel.displayTemperature(viewModel.highTemperature) == "--")
    }

    @Test("The update time is the shown weather's own time and clears when the place changes")
    func updateTimeFollowsShownWeather() async throws {
        let data = WeatherData(temperature: 72, feelsLike: 74, humidity: 55)
        data.timestamp = Date().addingTimeInterval(-3600)
        let provider = FakeWeatherProvider(weatherData: data)
        let viewModel = WeatherViewModel(modelContainer: try makeModelContainer(), weatherService: provider, locationManager: FakeLocationManager())
        try await waitUntil { viewModel.hasWeatherData && !viewModel.isLoading }
        #expect(viewModel.lastUpdateTime == data.timestamp)

        provider.errorToThrow = URLError(.notConnectedToInternet)
        await viewModel.updateSelectedLocation(ReminderLocation(
            coordinate: CLLocationCoordinate2D(latitude: 59.9139, longitude: 10.7522),
            displayName: "Oslo",
            fullAddress: "Oslo, Norway",
            isCurrentLocation: false
        ))
        #expect(viewModel.hasWeatherData == false)
        #expect(viewModel.lastUpdateTime == nil)
    }

    private func makeModelContainer() throws -> ModelContainer {
        let schema = Schema([
            WeatherReminder.self,
            WeatherData.self,
            ForecastDay.self,
            LocationData.self,
            UserPreferences.self,
            TriggerCondition.self,
            NotificationConfig.self,
            ReminderHistory.self
        ])

        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: true
        )

        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let start = ContinuousClock.now

        while ContinuousClock.now - start < timeout {
            if condition() {
                return
            }

            try await Task.sleep(for: .milliseconds(20))
        }

        Issue.record("Condition was not met before timeout")
    }

    private func makeForecastDay(
        date: Date,
        highTemperature: Double,
        lowTemperature: Double,
        condition: WeatherCondition,
        description: String,
        precipitationProbability: Int
    ) -> ForecastDay {
        let forecast = ForecastDay(
            date: date,
            highTemperature: highTemperature,
            lowTemperature: lowTemperature,
            weatherCondition: condition
        )
        forecast.weatherDescription = description
        forecast.precipitationProbability = precipitationProbability
        return forecast
    }
}

@MainActor
private final class FakeWeatherProvider: WeatherProviding {
    @Published private var isLoading = false

    private let weatherData: WeatherData
    var errorToThrow: (any Error)?
    var shouldSuspendFetch = false
    private var fetchContinuation: CheckedContinuation<Void, Never>?
    private(set) var fetchCount = 0
    private(set) var lastCoordinate: CLLocationCoordinate2D?

    var isLoadingPublisher: AnyPublisher<Bool, Never> {
        $isLoading.eraseToAnyPublisher()
    }

    init(weatherData: WeatherData) {
        self.weatherData = weatherData
    }

    func fetchCurrentWeather(for location: CLLocation, forceRefresh: Bool) async throws -> WeatherData {
        fetchCount += 1
        if shouldSuspendFetch {
            await withCheckedContinuation { fetchContinuation = $0 }
        }
        lastCoordinate = location.coordinate
        if let errorToThrow {
            throw errorToThrow
        }
        return weatherData
    }

    func finishFetch() {
        fetchContinuation?.resume()
        fetchContinuation = nil
    }

    var hourlyToReturn: [HourlyForecastDTO] = []

    func fetchHourlyForecast(for location: CLLocation) async -> [HourlyForecastDTO] {
        hourlyToReturn
    }
}

@MainActor
private final class LocationDelayWeatherProvider: WeatherProviding {
    private(set) var fetchCount = 0
    private(set) var originalRequestFinished = false
    private var originalRequestContinuation: CheckedContinuation<Void, Never>?

    var isLoadingPublisher: AnyPublisher<Bool, Never> {
        Just(false).eraseToAnyPublisher()
    }

    func fetchCurrentWeather(
        for location: CLLocation,
        forceRefresh: Bool
    ) async throws -> WeatherData {
        fetchCount += 1

        if abs(location.coordinate.longitude - -122.0090) < 0.001 {
            await withCheckedContinuation { continuation in
                originalRequestContinuation = continuation
            }
            originalRequestFinished = true
            return WeatherData(temperature: 60, feelsLike: 60, humidity: 50)
        }

        return WeatherData(temperature: 74, feelsLike: 74, humidity: 50)
    }

    func finishOriginalRequest() {
        originalRequestContinuation?.resume()
        originalRequestContinuation = nil
    }

    func fetchHourlyForecast(for location: CLLocation) async -> [HourlyForecastDTO] {
        []
    }
}

private struct FakeLocationManager: LocationManaging {
    func currentLocation() async -> (location: CLLocation, name: String)? {
        (
            CLLocation(latitude: 37.3349, longitude: -122.0090),
            "Test City"
        )
    }
}

private struct NilLocationManager: LocationManaging {
    func currentLocation() async -> (location: CLLocation, name: String)? {
        nil
    }
}
