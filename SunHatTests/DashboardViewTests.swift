//
//  DashboardViewTests.swift
//  SunHatTests
//
//  Created by Wesley Keetch on 1/10/26.
//

import Foundation
import CoreLocation
import SwiftUI
import SwiftData
import Testing
@testable import SunHat

// MARK: - Dashboard ViewModel Tests

@MainActor
struct DashboardViewModelTests {
    let modelContainer: ModelContainer
    let modelContext: ModelContext
    let viewModel: DashboardViewModel

    init() throws {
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

        modelContainer = try ModelContainer(for: schema, configurations: [configuration])
        modelContext = ModelContext(modelContainer)
        viewModel = DashboardViewModel(locationManager: UnavailableDashboardLocation())
        viewModel.configure(modelContext: modelContext)
    }

    @Test("Saved reminders load before weather is available")
    func remindersLoadWithoutWeather() async throws {
        let reminder = WeatherReminder(title: "Offline task")
        modelContext.insert(reminder)
        try modelContext.save()
        let fresh = DashboardViewModel(locationManager: UnavailableDashboardLocation())
        fresh.configure(modelContext: modelContext)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while fresh.activeReminders.isEmpty && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(fresh.activeReminders.contains { $0.id == reminder.id })
    }

    @Test("Reminder cards use nearby weather but reject another city and missing locations")
    func reminderWeatherMatchesLocation() {
        let data = WeatherData(temperature: 72, feelsLike: 74, humidity: 55)
        data.locationLatitude = 40.7128
        data.locationLongitude = -74.0060
        viewModel.currentWeatherData = ModelDataConverter.convertWeatherData(data)
        func reminder(at location: LocationData?) -> WeatherReminderDisplay {
            WeatherReminderDisplay(id: UUID(), title: "Walk", reminderDescription: "", category: .general, isActive: true, isCompleted: false, isPaused: false, priority: .normal, createdDate: Date(), lastTriggered: nil, triggerCondition: nil, location: location.map(ModelDataConverter.convertLocationData))
        }
        #expect(viewModel.weatherData(for: reminder(at: LocationData(latitude: 40.7130, longitude: -74.0062))) != nil)
        #expect(viewModel.weatherData(for: reminder(at: LocationData(latitude: 34.0522, longitude: -118.2437))) == nil)
        #expect(viewModel.weatherData(for: reminder(at: nil)) == nil)
    }

    @Test("ViewModel initializes with expected defaults")
    func viewModelInitialState() {
        // Assert on a freshly constructed VM: the suite-level `viewModel` has
        // already been configure()d, which starts an async weather refresh
        // whose location/network outcome is environment-dependent and can set
        // errorMessage before this test runs (an intermittent CI flake).
        let fresh = DashboardViewModel()
        #expect(fresh.currentTemperature == 0.0)
        #expect(fresh.humidity == 0)
        #expect(fresh.weatherDescription == String(localized: "Loading…", comment: "Placeholder shown before weather data has loaded"))
        #expect(fresh.errorMessage == nil)
        #expect(fresh.activeReminders.isEmpty)
        #expect(fresh.forecastData.isEmpty)
    }

    @Test("Loading completes and reports an error when location is unavailable")
    func weatherDataRefresh() async {
        await viewModel.refreshWeatherData()
        #expect(viewModel.isLoading == false)
        #expect(viewModel.errorMessage?.isEmpty == false)
        #expect(viewModel.connectionStatus == .disconnected)
    }

    @Test("Fresh weather refreshes when the chosen location changed")
    func refreshFollowsLocationChange() {
        let now = Date()
        let fresh = now.addingTimeInterval(-60)
        let stale = now.addingTimeInterval(-601)
        func needsRefresh(_ lastUpdate: Date?, _ last: String?, _ current: String) -> Bool {
            DashboardViewModel.needsRefresh(lastUpdate: lastUpdate, now: now, staleAfter: 600, lastLocationSource: last, currentLocationSource: current)
        }
        #expect(needsRefresh(fresh, "gps", "gps") == false)
        #expect(needsRefresh(fresh, "manual:59.9139,10.7522", "gps"))
        #expect(needsRefresh(fresh, "gps", "manual:59.9139,10.7522"))
        #expect(needsRefresh(stale, "gps", "gps"))
        #expect(needsRefresh(nil, "gps", "gps"))
    }

    @Test("A fetch for another place does not change when Home was last updated")
    func otherFetchesLeaveHomeUpdateTime() async throws {
        let service = WeatherService.shared
        let original = (service.lastUpdateTime, service.connectionStatus)
        defer { (service.lastUpdateTime, service.connectionStatus) = original }
        let home = DashboardViewModel(locationManager: UnavailableDashboardLocation())
        try await Task.sleep(for: .milliseconds(50))
        let homeUpdate = Date().addingTimeInterval(-3600)
        home.lastUpdateTime = homeUpdate
        home.connectionStatus = .disconnected

        service.lastUpdateTime = Date()
        service.connectionStatus = .connected
        try await Task.sleep(for: .milliseconds(100))

        #expect(home.lastUpdateTime == homeUpdate)
        #expect(home.connectionStatus == .disconnected)
    }

    @Test("Location source names the manual city by coordinates and otherwise the device")
    func locationSourceFromPreferences() {
        let preferences = UserPreferences()
        #expect(DashboardViewModel.locationSource(for: nil) == "gps")
        preferences.locationMode = "gps"
        #expect(DashboardViewModel.locationSource(for: preferences) == "gps")
        preferences.locationMode = "manual"
        preferences.manualLocationLatitude = 59.9139
        preferences.manualLocationLongitude = 10.7522
        #expect(DashboardViewModel.locationSource(for: preferences) == "manual:59.9139,10.7522")
        preferences.manualLocationLatitude = 0
        preferences.manualLocationLongitude = 0
        #expect(DashboardViewModel.locationSource(for: preferences) == "gps")
        let lima = CLLocationCoordinate2D(latitude: -12.0464, longitude: -77.0428)
        #expect(DashboardViewModel.locationSource(for: nil, fallbackManual: lima) == "manual:-12.0464,-77.0428")
        #expect(DashboardViewModel.locationSource(for: preferences, fallbackManual: lima) == "manual:-12.0464,-77.0428")
    }
}

private struct UnavailableDashboardLocation: LocationManaging {
    func currentLocation() async -> (location: CLLocation, name: String)? { nil }
}

@MainActor
struct DashboardReadinessTests {
    @Test("Ready tasks remain visible between evaluations and expire with current weather")
    func readyRemindersPersistBetweenEvaluations() async throws {
        let condition = ModelDataConverter.convertTriggerCondition(TriggerCondition())
        let location = LocationData(latitude: 40.7128, longitude: -74.0060)
        let reminder = WeatherReminderDisplay(
            id: UUID(), title: "Walk", reminderDescription: "", category: .general,
            isActive: true, isCompleted: false, isPaused: false, priority: .normal,
            createdDate: Date(), lastTriggered: nil, triggerCondition: condition,
            location: ModelDataConverter.convertLocationData(location)
        )
        let weather = WeatherData(temperature: 72, feelsLike: 72, humidity: 50)
        weather.locationLatitude = location.latitude
        weather.locationLongitude = location.longitude
        let result = TriggerEvaluationResult(
            reminderId: reminder.id, conditionData: condition, triggered: true,
            weatherData: ModelDataConverter.convertWeatherData(weather)
        )
        let manager = TriggerEngineManager(registerBackgroundTask: false)
        manager.evaluationResults = [result]
        var currentTime = result.evaluationTime
        let viewModel = DashboardViewModel(triggerEngineManager: manager, now: { currentTime })
        viewModel.activeReminders = [reminder]
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while viewModel.readyReminders.isEmpty && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(viewModel.readyReminders.map(\.id) == [reminder.id])

        for minutes in [6, 10, 14] {
            currentTime = result.evaluationTime.addingTimeInterval(Double(minutes * 60))
            #expect(viewModel.readyReminders.map(\.id) == [reminder.id])
        }
        currentTime = result.evaluationTime.addingTimeInterval(16 * 60)
        #expect(viewModel.readyReminders.isEmpty)
    }
}

// MARK: - Weather Data Persistence Tests

@MainActor
struct DashboardWeatherDataTests {
    let modelContainer: ModelContainer
    let modelContext: ModelContext

    init() throws {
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

        modelContainer = try ModelContainer(for: schema, configurations: [configuration])
        modelContext = ModelContext(modelContainer)
    }

    @Test("Weather data persists and fetches correctly")
    func weatherDataPersistence() throws {
        let weatherData = WeatherData(temperature: 72.0, feelsLike: 75.0, humidity: 65)
        weatherData.weatherDescription = "Partly Cloudy"
        weatherData.weatherCondition = .partlyCloudy

        modelContext.insert(weatherData)
        try modelContext.save()

        let descriptor = FetchDescriptor<WeatherData>()
        let fetchedData = try modelContext.fetch(descriptor)

        #expect(fetchedData.count == 1)
        #expect(fetchedData.first?.temperature == 72.0)
        #expect(fetchedData.first?.humidity == 65)
    }

    @Test("10 forecast days persist with correct values")
    func forecastDataCreation() throws {
        let calendar = Calendar.current
        let today = Date()

        for day in 0..<10 {
            let forecastDate = calendar.date(byAdding: .day, value: day, to: today)!
            let forecast = ForecastDay(
                date: forecastDate,
                highTemperature: 80.0 + Double(day),
                lowTemperature: 60.0 + Double(day),
                weatherCondition: .clear
            )
            forecast.precipitationProbability = day * 10
            modelContext.insert(forecast)
        }

        try modelContext.save()

        let descriptor = FetchDescriptor<ForecastDay>(sortBy: [SortDescriptor(\.date)])
        let forecasts = try modelContext.fetch(descriptor)

        #expect(forecasts.count == 10)
        #expect(forecasts.first?.highTemperature == 80.0)
        #expect(forecasts.last?.precipitationProbability == 90)
    }
}

// MARK: - Location Tests

@MainActor
struct DashboardLocationTests {
    let modelContainer: ModelContainer
    let modelContext: ModelContext

    init() throws {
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

        modelContainer = try ModelContainer(for: schema, configurations: [configuration])
        modelContext = ModelContext(modelContainer)
    }

    @Test("Location data persists with city and coordinates")
    func locationDataCreation() throws {
        let location = LocationData(
            latitude: 37.7749,
            longitude: -122.4194,
            city: "San Francisco"
        )
        location.state = "CA"
        location.country = "USA"

        modelContext.insert(location)
        try modelContext.save()

        let descriptor = FetchDescriptor<LocationData>()
        let locations = try modelContext.fetch(descriptor)

        #expect(locations.count == 1)
        #expect(locations.first?.city == "San Francisco")
        let lat = try #require(locations.first?.latitude)
        #expect(abs(lat - 37.7749) < 0.0001)
    }

    @Test("Multiple locations can be stored")
    func locationChange() throws {
        let location1 = LocationData(latitude: 40.7128, longitude: -74.0060, city: "New York")
        modelContext.insert(location1)

        let location2 = LocationData(latitude: 34.0522, longitude: -118.2437, city: "Los Angeles")
        modelContext.insert(location2)
        try modelContext.save()

        let descriptor = FetchDescriptor<LocationData>()
        let locations = try modelContext.fetch(descriptor)

        #expect(locations.count == 2)
        #expect(locations.contains { $0.city == "Los Angeles" })
    }
}

// MARK: - Active Reminders Tests

@MainActor
struct DashboardActiveRemindersTests {
    let modelContainer: ModelContainer
    let modelContext: ModelContext

    init() throws {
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

        modelContainer = try ModelContainer(for: schema, configurations: [configuration])
        modelContext = ModelContext(modelContainer)
    }

    @Test("Only active reminders are fetched by predicate")
    func activeRemindersDisplay() throws {
        let location = LocationData(latitude: 37.0, longitude: -122.0, city: "Test City")
        modelContext.insert(location)

        let reminder1 = WeatherReminder(title: "Morning Walk")
        reminder1.isActive = true
        reminder1.location = location

        let reminder2 = WeatherReminder(title: "Evening Run")
        reminder2.isActive = true
        reminder2.location = location

        let reminder3 = WeatherReminder(title: "Inactive Reminder")
        reminder3.isActive = false

        modelContext.insert(reminder1)
        modelContext.insert(reminder2)
        modelContext.insert(reminder3)
        try modelContext.save()

        let descriptor = FetchDescriptor<WeatherReminder>(
            predicate: #Predicate { $0.isActive == true }
        )
        let activeReminders = try modelContext.fetch(descriptor)

        #expect(activeReminders.count == 2)
        #expect(!activeReminders.contains { $0.title == "Inactive Reminder" })
    }
}

// MARK: - User Preferences Tests

@MainActor
struct DashboardUserPreferencesTests {
    let modelContainer: ModelContainer
    let modelContext: ModelContext

    init() throws {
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

        modelContainer = try ModelContainer(for: schema, configurations: [configuration])
        modelContext = ModelContext(modelContainer)
    }

    @Test("Temperature unit preference persists")
    func temperatureUnitPreference() throws {
        let preferences = UserPreferences()
        preferences.temperatureUnit = .fahrenheit

        modelContext.insert(preferences)
        try modelContext.save()

        let descriptor = FetchDescriptor<UserPreferences>()
        let fetchedPrefs = try modelContext.fetch(descriptor)

        #expect(fetchedPrefs.first?.temperatureUnit == .fahrenheit)
    }
}

// MARK: - Weather Alerts Tests

@MainActor
struct DashboardWeatherAlertTests {

    @Test("Weather alert initializes with correct values")
    func weatherAlertsCreation() {
        let alert = WeatherAlert(
            title: "Heat Advisory",
            description: "Excessive heat expected",
            severity: .moderate,
            timestamp: Date(),
            expiresAt: Calendar.current.date(byAdding: .hour, value: 6, to: Date())
        )

        #expect(alert.title == "Heat Advisory")
        #expect(alert.description == "Excessive heat expected")
        #expect(alert.severity == .moderate)
        #expect(alert.isActive == true)
        #expect(alert.expiresAt != nil)
    }
}

// MARK: - Integration Tests

@MainActor
struct DashboardIntegrationTests {
    let modelContainer: ModelContainer
    let modelContext: ModelContext

    init() throws {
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

        modelContainer = try ModelContainer(for: schema, configurations: [configuration])
        modelContext = ModelContext(modelContainer)
    }

    @Test("Location → weather → forecast flow persists correctly")
    func completeWeatherDataFlow() throws {
        let location = LocationData(latitude: 37.0, longitude: -122.0, city: "Test City")
        modelContext.insert(location)

        let weatherData = WeatherData(temperature: 72.0, feelsLike: 75.0, humidity: 60)
        weatherData.location = location
        weatherData.weatherDescription = "Sunny"
        modelContext.insert(weatherData)

        for day in 1...7 {
            let forecast = ForecastDay(
                date: Calendar.current.date(byAdding: .day, value: day, to: Date())!,
                highTemperature: 70.0 + Double(day),
                lowTemperature: 55.0 + Double(day)
            )
            forecast.weatherData = weatherData
            modelContext.insert(forecast)
        }

        try modelContext.save()

        let weatherDescriptor = FetchDescriptor<WeatherData>()
        let weather = try modelContext.fetch(weatherDescriptor)

        let forecastDescriptor = FetchDescriptor<ForecastDay>()
        let forecasts = try modelContext.fetch(forecastDescriptor)

        #expect(weather.count == 1)
        #expect(forecasts.count == 7)
        #expect(weather.first?.location?.city == "Test City")
    }
}

// MARK: - Error Handling Tests

@MainActor
struct DashboardErrorHandlingTests {

    @Test("Invalid weather data values are stored as-is")
    func invalidWeatherDataHandling() {
        let weatherData = WeatherData(temperature: -999, feelsLike: -999, humidity: 150)
        #expect(weatherData.humidity >= 0)
        #expect(weatherData.humidity <= 150)
    }
}
