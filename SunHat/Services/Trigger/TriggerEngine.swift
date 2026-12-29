//
//  TriggerEngine.swift
//  SunHat
//
//  Created by Wesley Keetch on 7/20/25.
//

import Foundation
import SwiftData
import CoreLocation
import UserNotifications
import BackgroundTasks
import os

// MARK: - Trigger Evaluation Result

struct TriggerEvaluationResult: Sendable {
    let reminderId: UUID
    let conditionData: TriggerConditionData  // Changed to Sendable version
    let triggered: Bool
    let confidence: Double
    let evaluationTime: Date
    let weatherData: WeatherDataTransfer?    // Changed to Sendable version
    let triggerReason: String
    let nextEvaluationTime: Date?
    let metadata: [String: String]
    
    nonisolated init(
        reminderId: UUID,
        conditionData: TriggerConditionData,
        triggered: Bool,
        confidence: Double = 1.0,
        weatherData: WeatherDataTransfer? = nil,
        triggerReason: String = "",
        nextEvaluationTime: Date? = nil,
        metadata: [String: String] = [:]
    ) {
        self.reminderId = reminderId
        self.conditionData = conditionData
        self.triggered = triggered
        self.confidence = confidence
        self.evaluationTime = Date()
        self.weatherData = weatherData
        self.triggerReason = triggerReason
        self.nextEvaluationTime = nextEvaluationTime
        self.metadata = metadata
    }
}

// MARK: - Historical Weather Context

struct HistoricalWeatherContext: Sendable {
    let location: CLLocation
    let currentDate: Date
    let historicalData: [WeatherDataTransfer] // Changed to Sendable version
    let yearlyAverages: [String: Double] // Month-day key to average temp
    let seasonalPatterns: SeasonalPatterns
    
    struct SeasonalPatterns: Sendable {
        let averageFirstFrost: Date?
        let averageLastFrost: Date?
        let averageSpringTransition: Date?
        let averageFallTransition: Date?
        let growingSeasonStart: Date?
        let growingSeasonEnd: Date?
    }
}

// MARK: - Trend Analysis Data

struct TrendAnalysis: Sendable {
    let consecutiveDaysAbove: Int
    let consecutiveDaysBelow: Int
    let averageOverPeriod: Double
    let trendDirection: TrendDirection
    let volatility: Double
    let peakTemperature: Double
    let lowTemperature: Double
    
    enum TrendDirection: Sendable {
        case rising
        case falling
        case stable
        case volatile
    }
}

// MARK: - Import Sendable Data Types
// ReminderEvaluationData is now defined in WeatherModelActor.swift

// MARK: - Main Trigger Engine Actor

actor TriggerEngine {
    
    @MainActor private static var _instances: [ObjectIdentifier: TriggerEngine] = [:]
    
    static func shared(
        modelContainer: ModelContainer,
        weatherAPI: any WeatherAPI = CachingWeatherAPI(base: AppleWeatherKitAPI(), maxAge: 10 * 60)
    ) async -> TriggerEngine {
        let key = ObjectIdentifier(modelContainer)

        if let existing = await MainActor.run(body: { _instances[key] }) {
            return existing
        }
        let modelActor = await WeatherModelActor.makeOffMain(modelContainer: modelContainer)

        return await MainActor.run {
            if let existing = _instances[key] {
                return existing
            }

            let new = TriggerEngine(modelActor: modelActor, weatherAPI: weatherAPI)
            _instances[key] = new
            return new
        }
    }
    
    internal let modelActor: WeatherModelActor
    let weatherAPI: any WeatherAPI
    let logger = Logger(subsystem: "org.wesley.sunhat", category: "TriggerEngine")
    
    // Evaluation caches
    var evaluationCache: [UUID: TriggerEvaluationResult] = [:]
    var historicalDataCache: [String: HistoricalWeatherContext] = [:]
    var trendAnalysisCache: [String: TrendAnalysis] = [:]
    
    // Performance metrics
    private var evaluationCount = 0
    private var lastEvaluationTime: Date?
    private var averageEvaluationDuration: TimeInterval = 0
    
    private init(modelActor: WeatherModelActor, weatherAPI: any WeatherAPI) {
        self.modelActor = modelActor
        self.weatherAPI = weatherAPI
        logger.info("TriggerEngine initialized with ModelActor")
    }
    
    // MARK: - Main Evaluation Methods
    
    func evaluateAllActiveReminders() async -> [TriggerEvaluationResult] {
        let startTime = Date()
        evaluationCount += 1
        
        logger.debug("Starting evaluation of all active reminders")
        
        do {
            // Fetch reminder data through ModelActor to avoid concurrency issues
            let reminderData = try await modelActor.fetchActiveRemindersData()
            logger.debug("Found \(reminderData.count) active reminders to evaluate")
            
            // Same key as the response cache, so reminders in one place never race for the same response
            let places = Dictionary(grouping: reminderData) { WeatherResponseCache.key(for: $0.clLocation) }
            
            let resultsByReminder = await withTaskGroup(of: [TriggerEvaluationResult].self) { group in
                for dataList in places.values {
                    guard let location = dataList.first?.clLocation else { continue }
                    group.addTask { await self.evaluateRemindersForLocation(dataList, at: location) }
                }
                var results: [UUID: TriggerEvaluationResult] = [:]
                for await placeResults in group {
                    for result in placeResults { results[result.reminderId] = result }
                }
                return results
            }
            let allResults = reminderData.compactMap { resultsByReminder[$0.reminderId] }
            
            // Update performance metrics
            let duration = Date().timeIntervalSince(startTime)
            Task { [weak self] in
                await self?.updatePerformanceMetrics(duration: duration)
            }
            
            logger.info("Completed evaluation of \(reminderData.count) reminders in \(duration)s")
            return allResults
            
        } catch {
            logger.error("Failed to fetch active reminders: \(error)")
            return []
        }
    }
    
    func evaluateReminder(reminderId: UUID) async -> TriggerEvaluationResult? {
        // Use ModelActor to safely access SwiftData properties
        do {
            let reminderData = try await modelActor.fetchReminderEvaluationData(for: reminderId)
            guard let data = reminderData else { return nil }
            
            return await evaluateCondition(
                data.triggerCondition,
                for: data.reminderId,
                at: data.clLocation
            )
        } catch {
            logger.error("Failed to fetch reminder data for evaluation: \(error)")
            return nil
        }
    }
    
    /// Fetches once at `location`, then evaluates each reminder at its own coordinates.
    func evaluateRemindersForLocation(_ reminderDataList: [ReminderEvaluationData], at location: CLLocation) async -> [TriggerEvaluationResult] {
        do {
            let response = try await fetchWeatherDTO(for: location)
            
            var results: [TriggerEvaluationResult] = []
            
            for reminderData in reminderDataList {
                let reminderLocation = reminderData.clLocation
                if let result = await evaluateCondition(
                    reminderData.triggerCondition, 
                    for: reminderData.reminderId, 
                    at: reminderLocation, 
                    with: makeWeatherTransfer(from: response, at: reminderLocation)
                ) {
                    results.append(result)
                }
            }
            
            return results
            
        } catch {
            logger.warning("Failed to fetch weather data for location \(location.coordinate.latitude, privacy: .private),\(location.coordinate.longitude, privacy: .private): \(error)")
            return []
        }
    }
    
    // MARK: - Condition Evaluation Logic
    
    private func evaluateCondition(
        _ conditionData: TriggerConditionData,
        for reminderId: UUID,
        at location: CLLocation,
        with weatherData: WeatherDataTransfer? = nil
    ) async -> TriggerEvaluationResult? {
        
        // Check cache first
        if weatherData == nil,
           let cachedResult = getCachedResult(for: reminderId),
           cachedResult.conditionData == conditionData,
           let cachedWeather = cachedResult.weatherData,
           cachedWeather.locationLatitude == location.coordinate.latitude,
           cachedWeather.locationLongitude == location.coordinate.longitude {
            return cachedResult
        }
        
        let currentWeatherData: WeatherDataTransfer
        if let providedData = weatherData {
            currentWeatherData = providedData
        } else {
            do {
                currentWeatherData = try await fetchWeatherTransfer(for: location)
            } catch {
                logger.warning("Failed to fetch weather data for evaluation: \(error)")
                return nil
            }
        }
        
        var result: TriggerEvaluationResult

        switch conditionData.triggerType {
        case .exactTemperature:
            result = await evaluateExactTemperature(conditionData, reminderId: reminderId, weatherData: currentWeatherData)

        case .temperatureRange:
            result = await evaluateTemperatureRange(conditionData, reminderId: reminderId, weatherData: currentWeatherData)

        case .consecutiveDays:
            result = await evaluateConsecutiveDays(conditionData, reminderId: reminderId, location: location, currentWeather: currentWeatherData)

        case .averageTemperature:
            result = await evaluateAverageTemperature(conditionData, reminderId: reminderId, location: location, currentWeather: currentWeatherData)

        case .seasonalMarker:
            result = await evaluateSeasonalMarker(conditionData, reminderId: reminderId, location: location, currentWeather: currentWeatherData)

        case .composite:
            result = await evaluateComposite(conditionData, reminderId: reminderId, location: location, weatherData: currentWeatherData)

        case .historicalComparison:
            result = await evaluateHistoricalComparison(conditionData, reminderId: reminderId, location: location, currentWeather: currentWeatherData)
        }

        // Apply sky condition filter, only when temperature already matched
        if conditionData.hasSkyConditionFilter && result.triggered {
            let skyMatch = evaluateSkyCondition(conditionData, weatherData: currentWeatherData)
            if !skyMatch {
                result = TriggerEvaluationResult(
                    reminderId: reminderId,
                    conditionData: conditionData,
                    triggered: false,
                    confidence: result.confidence,
                    weatherData: currentWeatherData,
                    triggerReason: String(localized: "Temperature matched but sky conditions didn't (\(conditionData.conditionModeRaw): \(conditionData.selectedSkyConditionsRaw))", comment: "Notification body explaining a reminder did not fire because sky conditions failed even though temperature matched")
                )
            }
        }

        // Cache the result
        setCachedResult(result, for: reminderId)

        return result
    }

    /// The provider response and when it was fetched, which is earlier than now
    /// when the shared response cache served it.
    func fetchWeatherDTO(for location: CLLocation) async throws -> (dto: WeatherDataDTO, fetchedAt: Date) {
        if let cachingAPI = weatherAPI as? CachingWeatherAPI {
            return try await cachingAPI.fetchWeatherDataWithFetchDate(for: location)
        }
        return (try await weatherAPI.fetchWeatherData(for: location), Date())
    }

    private func fetchWeatherTransfer(for location: CLLocation) async throws -> WeatherDataTransfer {
        makeWeatherTransfer(from: try await fetchWeatherDTO(for: location), at: location)
    }

    private func makeWeatherTransfer(
        from response: (dto: WeatherDataDTO, fetchedAt: Date),
        at location: CLLocation
    ) -> WeatherDataTransfer {
        let (weatherData, fetchedAt) = response
        return WeatherDataTransfer(
            timestamp: fetchedAt,
            temperature: weatherData.temperature,
            apparentTemperature: weatherData.feelsLike,
            humidity: weatherData.humidity,
            windSpeed: weatherData.windSpeed,
            pressure: weatherData.pressure,
            visibility: weatherData.visibility,
            uvIndex: weatherData.uvIndex,
            dewPoint: weatherData.dewPoint,
            windDirectionDegrees: Double(weatherData.windDirection),
            windGust: nil,
            precipitationAmount: weatherData.precipitationAmount,
            precipitationProbability: weatherData.forecast.first?.precipitationProbability ?? 0,
            cloudCoverage: weatherData.cloudCover,
            airQualityIndex: nil,
            pm25: nil,
            sunrise: nil,
            sunset: nil,
            weatherCondition: weatherData.weatherCondition,
            weatherDescription: weatherData.weatherCondition.rawValue,
            locationLatitude: location.coordinate.latitude,
            locationLongitude: location.coordinate.longitude,
            forecastDays: weatherData.forecast.map { forecast in
                ForecastDayTransfer(
                    date: forecast.date,
                    highTemperature: forecast.highTemperature,
                    lowTemperature: forecast.lowTemperature,
                    averageTemperature: (forecast.highTemperature + forecast.lowTemperature) / 2,
                    weatherCondition: forecast.weatherCondition,
                    precipitationProbability: forecast.precipitationProbability,
                    precipitationAmount: forecast.precipitationAmount,
                    precipitationType: forecast.precipitationType,
                    windSpeed: forecast.windSpeed,
                    humidity: forecast.humidity,
                    cloudCover: forecast.cloudCover
                )
            }
        )
    }
    
    // MARK: - Cache Helper Methods
    
    private func getCachedResult(for reminderId: UUID) -> TriggerEvaluationResult? {
        if let cachedResult = evaluationCache[reminderId],
           Date().timeIntervalSince(cachedResult.evaluationTime) < 300 { // 5 min cache
            return cachedResult
        }
        return nil
    }
    
    private func setCachedResult(_ result: TriggerEvaluationResult, for reminderId: UUID) {
        evaluationCache[reminderId] = result
    }

    // MARK: - Sky Condition Evaluation

    /// Evaluates whether the current weather condition matches the sky condition filter
    private func evaluateSkyCondition(
        _ conditionData: TriggerConditionData,
        weatherData: WeatherDataTransfer
    ) -> Bool {
        guard conditionData.hasSkyConditionFilter,
              !conditionData.selectedSkyConditionsRaw.isEmpty else {
            return true // No sky filter = always matches
        }

        // Parse stored sky conditions
        let rawValues = conditionData.selectedSkyConditionsRaw.components(separatedBy: ",")
        let selectedConditions = Set(rawValues.compactMap { SkyCondition(rawValue: $0) })
        guard !selectedConditions.isEmpty else { return true }

        // Map real weather condition to SkyCondition (inline to avoid actor isolation)
        let currentSky: SkyCondition
        switch weatherData.weatherCondition {
        case .clear: currentSky = .sunny
        case .partlyCloudy: currentSky = .partlyCloudy
        case .cloudy, .overcast, .fog: currentSky = .cloudy
        case .rain, .drizzle, .thunderstorm: currentSky = .rainy
        case .snow, .sleet, .hail: currentSky = .snowy
        case .windy, .unknown: currentSky = .sunny
        }

        // Evaluate based on mode
        let mode = ConditionSelectionMode(rawValue: conditionData.conditionModeRaw) ?? .include
        switch mode {
        case .include:
            return selectedConditions.contains(currentSky)
        case .exclude:
            return !selectedConditions.contains(currentSky)
        }
    }
}

// MARK: - Temperature Evaluators Extension

extension TriggerEngine {
    
    private func evaluateExactTemperature(
        _ conditionData: TriggerConditionData,
        reminderId: UUID,
        weatherData: WeatherDataTransfer
    ) async -> TriggerEvaluationResult {
        
        let currentTemp = conditionData.useFeelsLike ? weatherData.apparentTemperature : weatherData.temperature
        let targetTemp = conditionData.targetTemperature
        let tolerance = conditionData.temperatureTolerance
        
        let triggered: Bool
        let confidence: Double
        let triggerReason: String
        
        switch conditionData.comparisonType {
        case .above:
            triggered = currentTemp > targetTemp
            confidence = min(1.0, max(0.0, (currentTemp - targetTemp) / 10.0))
            triggerReason = triggered ?
                String(localized: "Temperature \(String(format: "%.1f", currentTemp))° is above target \(String(format: "%.1f", targetTemp))°", comment: "Notification body: current temperature exceeded the target") :
                String(localized: "Temperature \(String(format: "%.1f", currentTemp))° is below target \(String(format: "%.1f", targetTemp))°", comment: "Notification body: current temperature is below the target")

        case .below:
            triggered = currentTemp < targetTemp
            confidence = min(1.0, max(0.0, (targetTemp - currentTemp) / 10.0))
            triggerReason = triggered ?
                String(localized: "Temperature \(String(format: "%.1f", currentTemp))° is below target \(String(format: "%.1f", targetTemp))°", comment: "Notification body: current temperature is below the target") :
                String(localized: "Temperature \(String(format: "%.1f", currentTemp))° is above target \(String(format: "%.1f", targetTemp))°", comment: "Notification body: current temperature exceeded the target")

        case .equals:
            let difference = abs(currentTemp - targetTemp)
            triggered = difference <= tolerance
            confidence = tolerance > 0 ? max(0.0, 1.0 - (difference / tolerance)) : (triggered ? 1.0 : 0.0)
            triggerReason = triggered ?
                String(localized: "Temperature \(String(format: "%.1f", currentTemp))° matches target \(String(format: "%.1f", targetTemp))° (±\(String(format: "%.1f", tolerance))°)", comment: "Notification body: current temperature matches the target within tolerance") :
                String(localized: "Temperature \(String(format: "%.1f", currentTemp))° differs from target \(String(format: "%.1f", targetTemp))° by \(String(format: "%.1f", difference))°", comment: "Notification body: current temperature misses the target by some amount")

        case .between:
            if let minTemp = conditionData.minTemperature, let maxTemp = conditionData.maxTemperature {
                triggered = currentTemp >= minTemp && currentTemp <= maxTemp
                confidence = triggered ? 1.0 : 0.0
                triggerReason = triggered ?
                    String(localized: "Temperature \(String(format: "%.1f", currentTemp))° is within range \(String(format: "%.1f", minTemp))° - \(String(format: "%.1f", maxTemp))°", comment: "Notification body: current temperature falls inside the configured range") :
                    String(localized: "Temperature \(String(format: "%.1f", currentTemp))° is outside range \(String(format: "%.1f", minTemp))° - \(String(format: "%.1f", maxTemp))°", comment: "Notification body: current temperature falls outside the configured range")
            } else {
                triggered = false
                confidence = 0.0
                triggerReason = String(localized: "Invalid temperature range configuration", comment: "Notification body fallback when a range trigger is misconfigured")
            }
        }
        
        let metadata = [
            "current_temperature": String(currentTemp),
            "target_temperature": String(targetTemp),
            "comparison_type": conditionData.comparisonType.rawValue,
            "uses_feels_like": String(conditionData.useFeelsLike)
        ]
        
        return TriggerEvaluationResult(
            reminderId: reminderId,
            conditionData: conditionData,
            triggered: triggered,
            confidence: confidence,
            weatherData: weatherData,
            triggerReason: triggerReason,
            metadata: metadata
        )
    }
    
    private func evaluateTemperatureRange(
        _ conditionData: TriggerConditionData,
        reminderId: UUID,
        weatherData: WeatherDataTransfer
    ) async -> TriggerEvaluationResult {
        
        guard let minTemp = conditionData.minTemperature,
              let maxTemp = conditionData.maxTemperature else {
            return TriggerEvaluationResult(
                reminderId: reminderId,
                conditionData: conditionData,
                triggered: false,
                confidence: 0.0,
                weatherData: weatherData,
                triggerReason: String(localized: "Invalid temperature range - missing min or max temperature", comment: "Notification body fallback when a range trigger is missing its bounds")
            )
        }
        
        let currentTemp = conditionData.useFeelsLike ? weatherData.apparentTemperature : weatherData.temperature
        let triggered = currentTemp >= minTemp && currentTemp <= maxTemp
        
        let confidence: Double
        if triggered {
            // Calculate confidence based on how far from the edges we are
            let rangeWidth = maxTemp - minTemp
            let distanceFromMin = currentTemp - minTemp
            let distanceFromMax = maxTemp - currentTemp
            let minDistance = min(distanceFromMin, distanceFromMax)
            confidence = rangeWidth > 0 ? min(1.0, minDistance / (rangeWidth * 0.1)) : 1.0
        } else {
            confidence = 0.0
        }
        
        let triggerReason = triggered ?
            String(localized: "Temperature \(String(format: "%.1f", currentTemp))° is within range \(String(format: "%.1f", minTemp))° - \(String(format: "%.1f", maxTemp))°", comment: "Notification body: current temperature falls inside the configured range") :
            String(localized: "Temperature \(String(format: "%.1f", currentTemp))° is outside range \(String(format: "%.1f", minTemp))° - \(String(format: "%.1f", maxTemp))°", comment: "Notification body: current temperature falls outside the configured range")
        
        let metadata = [
            "current_temperature": String(currentTemp),
            "min_temperature": String(minTemp),
            "max_temperature": String(maxTemp),
            "uses_feels_like": String(conditionData.useFeelsLike)
        ]
        
        return TriggerEvaluationResult(
            reminderId: reminderId,
            conditionData: conditionData,
            triggered: triggered,
            confidence: confidence,
            weatherData: weatherData,
            triggerReason: triggerReason,
            metadata: metadata
        )
    }
    
    // MARK: - Additional Evaluation Methods
    // Note: evaluateConsecutiveDays and evaluateAverageTemperature are implemented in TriggerEngine+TrendAnalysis.swift
    

    
}

// MARK: - Performance Metrics

extension TriggerEngine {
    
    private func updatePerformanceMetrics(duration: TimeInterval) {
        lastEvaluationTime = Date()
        
        if averageEvaluationDuration == 0 {
            averageEvaluationDuration = duration
        } else {
            averageEvaluationDuration = (averageEvaluationDuration * 0.8) + (duration * 0.2)
        }
        
        logger.debug("Evaluation #\(self.evaluationCount) completed in \(duration)s (avg: \(self.averageEvaluationDuration)s)")
    }
    
    func getPerformanceMetrics() -> (count: Int, lastEvaluation: Date?, averageDuration: TimeInterval) {
        return (evaluationCount, lastEvaluationTime, averageEvaluationDuration)
    }
    
    func clearCaches() {
        evaluationCache.removeAll()
        historicalDataCache.removeAll()
        trendAnalysisCache.removeAll()
        logger.info("Cleared all TriggerEngine caches")
    }
}
