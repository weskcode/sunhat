//
//  DetailedReminderViewModel.swift
//  SunHat
//
//  Created by Wesley Keetch on 7/20/25.
//

import Foundation
import SwiftUI
import SwiftData
import CoreLocation
import Combine
import os

@MainActor
final class DetailedReminderViewModel: ObservableObject {
    // MARK: - Published Properties
    
    @Published var currentWeatherData: WeatherData?
    @Published var triggerHistory: [ReminderHistory] = []
    @Published var livePrediction: LivePrediction?
    @Published var isLoading = false
    /// Failures of user actions (save, pause, history); the view shows them in an alert.
    @Published var errorMessage: String?
    /// Why current weather isn't shown; displayed in place instead of an alert,
    /// since automatic reloads repeat while the reason lasts.
    @Published var weatherUnavailableMessage: String?
    @Published var isPredictionUnavailable = false
    
    @Published var temperatureUnit: TemperatureUnit = .fahrenheit
    
    // MARK: - Private Properties
    
    private let reminder: WeatherReminder
    private var modelContext: ModelContext?
    // Async loads can outlive the view; keep their SwiftData backing store alive.
    private var modelContainer: ModelContainer?
    private var weatherService = WeatherService.shared
    private var locationManager = CLLocationManager()
    private var cancellables = Set<AnyCancellable>()
    private let liveUpdateInterval: TimeInterval = 5 * 60

    // In-flight load ownership: a newer load bumps the generation and cancels
    // the previous task so a stale response can never overwrite newer state.
    private var loadGeneration = 0
    private var weatherLoadTask: Task<Void, Never>?
    private var predictionUpdateTask: Task<Void, Never>?
    private var liveUpdateTask: Task<Void, Never>?
    
    private let logger = Logger(subsystem: "org.wesley.sunhat", category: "DetailedReminderViewModel")
    
    // MARK: - Initialization
    
    init(reminder: WeatherReminder) {
        self.reminder = reminder
    }
    
    // MARK: - Public Methods
    
    func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
        self.modelContainer = modelContext.container
        loadUserPreferences()
        loadCurrentWeather()
    }
    
    func loadTriggerHistory() {
        guard let modelContext = modelContext else { return }

        let thirtyDaysAgo = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let reminderID = reminder.id
        let descriptor = FetchDescriptor<ReminderHistory>(
            predicate: #Predicate { history in
                history.timestamp >= thirtyDaysAgo && history.weatherReminder?.id == reminderID
            },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )

        do {
            triggerHistory = try modelContext.fetch(descriptor)
            logger.info("Loaded \(self.triggerHistory.count) history entries")
        } catch {
            logger.error("Failed to load trigger history: \(error.localizedDescription)")
            errorMessage = String(localized: "Failed to load history", comment: "Error shown when the reminder's history timeline can't be loaded")
        }
    }
    
    /// Reloads weather, and with it the live prediction, every 5 minutes while
    /// the screen is visible. `configure` already ran the first load.
    func startLivePrediction() {
        liveUpdateTask?.cancel()
        let interval = liveUpdateInterval
        liveUpdateTask = Task { [weak self] in
            while true {
                do {
                    try await Task.sleep(for: .seconds(interval))
                } catch {
                    return
                }
                guard let self else { return }
                self.loadCurrentWeather()
            }
        }
    }

    func stopLivePrediction() {
        liveUpdateTask?.cancel()
        liveUpdateTask = nil
        predictionUpdateTask?.cancel()
        predictionUpdateTask = nil
    }

    func stopWeatherRefresh() {
        weatherLoadTask?.cancel()
        weatherLoadTask = nil
    }
    
    func pauseReminder() {
        reminder.pause()
        saveContext()
    }
    
    func resumeReminder() {
        reminder.resume()
        saveContext()
    }
    
    func deleteReminder() async -> Bool {
        guard let modelContext = modelContext else { return false }
        let reminderId = reminder.id
        stopWeatherRefresh()
        stopLivePrediction()

        reminder.deleteOwnedData(from: modelContext)
        guard saveContext(reindexReminder: false) else {
            modelContext.rollback()
            return false
        }
        SunHatSearchIndexer.deleteReminder(id: reminderId)
        await TriggerNotificationManager.shared.cancelNotifications(for: reminderId)
        return true
    }
    
    /// True while the app is running on a throwaway in-memory store; saving
    /// now would silently vanish at termination, so edits must be blocked.
    var isWriteBlocked: Bool {
        StoreRecoveryState.shared.isWriteUnsafe
    }

    func saveChanges(_ editedReminder: EditableReminder, persist: (ModelContext) throws -> Void = { try $0.save() }) async -> Bool {
        guard let modelContext = modelContext else { return false }

        guard editedReminder.isValid else { return false }

        guard !isWriteBlocked else {
            errorMessage = String(localized: "SunHat can't save changes right now because your data couldn't be loaded. Restart SunHat to try again.", comment: "Error shown when trying to edit a reminder while the app is in temporary in-memory recovery mode")
            return false
        }

        let original = EditableReminder(from: reminder)
        let originalModified = reminder.lastModified
        let originalLocation = reminder.location
        let originalCondition = reminder.triggerCondition
        let originalConfig = reminder.notificationConfig
        let originalHours = originalConfig.map { ($0.avoidNighttime, $0.preferredStartHour, $0.preferredEndHour) }
        let originalHistory = reminder.history

        do {
            applyEditableValues(editedReminder)
            
            // Update location if changed
            if editedReminder.location.hasChanged {
                let locationData = LocationData(
                    latitude: editedReminder.location.coordinate.latitude,
                    longitude: editedReminder.location.coordinate.longitude,
                    city: editedReminder.location.displayName
                )
                locationData.displayName = editedReminder.location.displayName
                reminder.location = locationData
            }
            
            // Record the history entry before saving so it persists with the edit
            reminder.addHistoryEntry(.modified, details: String(localized: "Reminder updated", comment: "Reminder history timeline entry"))

            try persist(modelContext)
            SunHatSearchIndexer.index(reminder: reminder)

            // Reload current weather if location changed
            if editedReminder.location.hasChanged {
                loadCurrentWeather()
            }
            
            logger.info("Successfully saved reminder changes")
            return true
            
        } catch {
            let addedHistory = reminder.history.filter { entry in !originalHistory.contains { $0 === entry } }
            let addedLocation = editedReminder.location.hasChanged ? reminder.location : nil
            let addedConfig = originalConfig == nil ? reminder.notificationConfig : nil
            let addedCondition = originalCondition == nil ? reminder.triggerCondition : nil
            applyEditableValues(original)
            reminder.lastModified = originalModified
            reminder.location = originalLocation
            reminder.notificationConfig = originalConfig
            reminder.triggerCondition = originalCondition
            if let originalHours, let originalConfig {
                originalConfig.avoidNighttime = originalHours.0
                originalConfig.preferredStartHour = originalHours.1
                originalConfig.preferredEndHour = originalHours.2
            }
            reminder.history = originalHistory
            for entry in addedHistory { modelContext.delete(entry) }
            if let addedLocation { modelContext.delete(addedLocation) }
            if let addedConfig { modelContext.delete(addedConfig) }
            if let addedCondition { modelContext.delete(addedCondition) }
            logger.error("Failed to save changes: \(error.localizedDescription)")
            errorMessage = String(localized: "Failed to save changes", comment: "Error shown when edits to a reminder can't be saved")
            return false
        }
    }

    private func applyEditableValues(_ editedReminder: EditableReminder) {
        // Update reminder properties
        reminder.title = editedReminder.title
        reminder.reminderDescription = editedReminder.description
        reminder.category = editedReminder.category
        reminder.lastModified = Date()

        // Update trigger condition
        let condition = reminder.triggerCondition ?? TriggerCondition()
        reminder.triggerCondition = condition
        condition.triggerType = editedReminder.triggerCondition.triggerType
        condition.targetTemperature = editedReminder.triggerCondition.targetTemperature
        condition.comparisonType = editedReminder.triggerCondition.comparisonType
        condition.temperatureTolerance = editedReminder.triggerCondition.temperatureTolerance
        condition.useFeelsLike = editedReminder.triggerCondition.useFeelsLike
        condition.minTemperature = editedReminder.triggerCondition.minTemperature
        condition.maxTemperature = editedReminder.triggerCondition.maxTemperature

        // Update notification config, creating one for reminders saved
        // before configs were attached at creation time.
        let config = reminder.notificationConfig ?? {
            let newConfig = NotificationConfig(title: "", message: "")
            reminder.notificationConfig = newConfig
            return newConfig
        }()
        config.title = editedReminder.notificationConfig.title
        config.message = editedReminder.notificationConfig.message
        config.cooldownPeriodHours = editedReminder.notificationConfig.cooldownPeriodHours
        config.enableBadge = editedReminder.notificationConfig.enableBadge
        config.enableSound = editedReminder.notificationConfig.enableSound
        config.respectsQuietHours = editedReminder.notificationConfig.respectsQuietHours
        let timeRange = editedReminder.notificationConfig.preferredTimeRange
        config.avoidNighttime = timeRange != .allDay
        config.preferredStartHour = timeRange.hours.lowerBound
        config.preferredEndHour = timeRange.hours.upperBound

    }
    
    // MARK: - Private Methods
    
    private func loadUserPreferences() {
        guard let modelContext = modelContext else { return }
        
        let descriptor = FetchDescriptor<UserPreferences>()
        
        do {
            let preferences = try modelContext.fetch(descriptor)
            temperatureUnit = preferences.first?.temperatureUnit ?? .fahrenheit
        } catch {
            temperatureUnit = Locale.current.measurementSystem == .metric ? .celsius : .fahrenheit
        }
    }
    
    private func loadCurrentWeather() {
        isLoading = true
        loadGeneration += 1
        let generation = loadGeneration

        weatherLoadTask?.cancel()
        weatherLoadTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                guard let location = getCurrentLocation() else {
                    guard generation == loadGeneration else { return }
                    weatherUnavailableMessage = String(localized: "Add a location or enable Location Services to load accurate weather for this reminder.", comment: "Error shown on the reminder detail screen when no location is available for a weather load")
                    isPredictionUnavailable = livePrediction == nil
                    isLoading = false
                    logger.warning("Skipped current weather load because no reminder or device location is available")
                    return
                }

                let weatherData = try await weatherService.fetchCurrentWeather(for: location)

                // A newer load supersedes this one; never overwrite its result.
                guard generation == loadGeneration else { return }
                currentWeatherData = weatherData
                weatherUnavailableMessage = nil
                isLoading = false
                calculateLivePrediction()
            } catch is CancellationError {
                return
            } catch {
                guard generation == loadGeneration else { return }
                if currentWeatherData == nil {
                    weatherUnavailableMessage = String(localized: "Weather couldn't be loaded. SunHat will try again shortly.", comment: "Shown on the reminder detail screen when current weather fails to load")
                }
                isPredictionUnavailable = livePrediction == nil
                isLoading = false
                logger.error("Failed to load current weather: \(error.localizedDescription)")
            }
        }
    }
    
    private func getCurrentLocation() -> CLLocation? {
        if let reminderLocation = reminder.location {
            return CLLocation(
                latitude: reminderLocation.latitude,
                longitude: reminderLocation.longitude
            )
        }

        return locationManager.location
    }
    
    private func calculateLivePrediction() {
        guard let condition = reminder.triggerCondition else {
            isPredictionUnavailable = true
            return
        }

        let generation = loadGeneration
        predictionUpdateTask?.cancel()
        predictionUpdateTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                // Fetch forecast data
                guard let location = getCurrentLocation() else {
                    logger.warning("Skipped live prediction because no reminder or device location is available")
                    isPredictionUnavailable = livePrediction == nil
                    return
                }

                let weatherData = try await weatherService.fetchWeatherData(for: location)

                // Calculate next trigger prediction
                let prediction = await calculateNextTrigger(
                    condition: condition,
                    forecast: weatherData.forecastDays
                )

                guard generation == loadGeneration, !Task.isCancelled else { return }
                livePrediction = prediction
                isPredictionUnavailable = false
            } catch is CancellationError {
                return
            } catch {
                isPredictionUnavailable = livePrediction == nil
                logger.error("Failed to calculate live prediction: \(error.localizedDescription)")
            }
        }
    }
    
    func calculateNextTrigger(
        condition: TriggerCondition,
        forecast: [ForecastDay],
        now: Date = Date()
    ) async -> LivePrediction {
        var nextTriggerDate: Date?
        var confidence: Double = 0.0
        var matchingDays = 0
        
        // Check next 7 days
        let startOfToday = Calendar.current.startOfDay(for: now)
        let sortedForecast = forecast.filter { $0.date >= startOfToday }.sorted { $0.date < $1.date }.prefix(7)
        
        for day in sortedForecast {
            let weatherData = createWeatherDataFromForecast(day)
            
            if weatherData.evaluateCondition(condition) {
                if nextTriggerDate == nil {
                    nextTriggerDate = day.date
                }
                matchingDays += 1
            }
        }
        
        // Calculate confidence based on matching days
        let dayCount = min(sortedForecast.count, 7)
        confidence = dayCount > 0 ? Double(matchingDays) / Double(dayCount) : 0.0
        
        return LivePrediction(
            nextTriggerDate: nextTriggerDate,
            confidence: confidence,
            matchingDays: matchingDays,
            totalDays: min(sortedForecast.count, 7),
            description: generatePredictionDescription(
                nextTriggerDate: nextTriggerDate,
                confidence: confidence,
                now: now
            )
        )
    }
    
    private func createWeatherDataFromForecast(_ day: ForecastDay) -> WeatherData {
        let weatherData = WeatherData(
            temperature: day.highTemperature,
            feelsLike: day.highTemperature, // Simplified
            humidity: day.humidity
        )
        weatherData.weatherCondition = WeatherCondition(rawValue: day.weatherCondition.rawValue) ?? .clear
        return weatherData
    }
    
    private func generatePredictionDescription(
        nextTriggerDate: Date?,
        confidence: Double,
        now: Date
    ) -> String {
        if let nextDate = nextTriggerDate {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            
            formatter.dateTimeStyle = .named
            let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: Calendar.current.startOfDay(for: nextDate))
            let relativeString = formatter.localizedString(from: days)
            
            let confidenceText = confidence > 0.7 ? String(localized: "Very likely", comment: "Prediction confidence level for when a reminder will next trigger") :
                                confidence > 0.4 ? String(localized: "Likely", comment: "Prediction confidence level for when a reminder will next trigger") : String(localized: "Possibly", comment: "Prediction confidence level for when a reminder will next trigger")

            return String(localized: "\(confidenceText) to trigger \(relativeString)", comment: "Live prediction description, e.g. 'Very likely to trigger in 2 days'")
        } else {
            return String(localized: "No triggers expected in the next 7 days", comment: "Live prediction description shown when no trigger is expected in the forecast window")
        }
    }
    
    @discardableResult
    private func saveContext(reindexReminder: Bool = true) -> Bool {
        guard let modelContext = modelContext else { return false }
        
        do {
            try modelContext.save()
            if reindexReminder {
                SunHatSearchIndexer.index(reminder: reminder)
            }
            return true
        } catch {
            logger.error("Failed to save context: \(error.localizedDescription)")
            errorMessage = String(localized: "Couldn't save changes. Please try again.", comment: "Error shown when a reminder state change can't be persisted")
            return false
        }
    }

}

// MARK: - Supporting Data Models

struct LivePrediction {
    let nextTriggerDate: Date?
    let confidence: Double
    let matchingDays: Int
    let totalDays: Int
    let description: String
    
    var confidenceColor: Color {
        switch confidence {
        case 0.7...1.0: return .green
        case 0.4..<0.7: return .orange
        case 0.1..<0.4: return .red
        default: return .gray
        }
    }
    
    var confidenceText: String {
        "\(Int(confidence * 100))%"
    }
}

struct EditableReminder {
    var title: String
    var description: String
    var category: ReminderCategory
    var triggerCondition: EditableTriggerCondition
    var notificationConfig: EditableNotificationConfig
    var location: EditableLocation
    
    var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        triggerCondition.isValid
    }
    
    init(from reminder: WeatherReminder) {
        self.title = reminder.title
        self.description = reminder.reminderDescription
        self.category = reminder.category
        self.triggerCondition = EditableTriggerCondition(from: reminder.triggerCondition)
        self.notificationConfig = EditableNotificationConfig(from: reminder.notificationConfig)
        self.location = EditableLocation(from: reminder.location)
    }
}

struct EditableTriggerCondition {
    var triggerType: TriggerType
    var targetTemperature: Double
    var comparisonType: ComparisonType
    var temperatureTolerance: Double
    var useFeelsLike: Bool
    var minTemperature: Double?
    var maxTemperature: Double?
    
    var isValid: Bool {
        if triggerType == .temperatureRange || comparisonType == .between {
            guard let minTemperature, let maxTemperature else { return false }
            return minTemperature.isFinite && maxTemperature.isFinite &&
                (-50...150).contains(minTemperature) && (-50...150).contains(maxTemperature) &&
                minTemperature <= maxTemperature
        }
        return targetTemperature.isFinite && (-50...150).contains(targetTemperature)
    }
    
    init(from condition: TriggerCondition?) {
        self.triggerType = condition?.triggerType ?? .exactTemperature
        self.targetTemperature = condition?.targetTemperature ?? 70.0
        self.comparisonType = condition?.comparisonType ?? .equals
        self.temperatureTolerance = condition?.temperatureTolerance ?? 1.0
        self.useFeelsLike = condition?.useFeelsLike ?? false
        self.minTemperature = condition?.minTemperature
        self.maxTemperature = condition?.maxTemperature
    }
}

struct EditableNotificationConfig {
    var title: String
    var message: String
    var cooldownPeriodHours: Int
    var enableBadge: Bool
    var enableSound: Bool
    var respectsQuietHours: Bool
    var preferredTimeRange: TimeRange

    init(from config: NotificationConfig?) {
        self.title = config?.title ?? ""
        self.message = config?.message ?? ""
        self.cooldownPeriodHours = config?.cooldownPeriodHours ?? 2
        self.enableBadge = config?.enableBadge ?? true
        self.enableSound = config?.enableSound ?? true
        self.respectsQuietHours = config?.respectsQuietHours ?? true
        self.preferredTimeRange = config?.preferredTimeRange ?? .allDay
    }
}

struct EditableLocation {
    var coordinate: CLLocationCoordinate2D
    var displayName: String
    var fullAddress: String?
    var isCurrentLocation: Bool
    var hasChanged: Bool = false
    
    init(from location: LocationData?) {
        if let location = location {
            self.coordinate = CLLocationCoordinate2D(
                latitude: location.latitude,
                longitude: location.longitude
            )
            self.displayName = location.displayName.isEmpty ? location.city : location.displayName
            self.fullAddress = [location.city, location.state, location.country].filter { !$0.isEmpty }.joined(separator: ", ")
            self.isCurrentLocation = false
        } else {
            self.coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
            self.displayName = String(localized: "Current Location", comment: "Location label shown when using the device's current location")
            self.fullAddress = nil
            self.isCurrentLocation = true
        }
    }
}
