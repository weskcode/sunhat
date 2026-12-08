//
//  WeatherData.swift
//  SunHat
//
//  Created by Wesley Keetch on 7/20/25.
//

import Foundation
import SwiftData

@Model
class WeatherData {
    @Attribute(.unique) var id: UUID = UUID()
    
    // Timestamp and validity
    var timestamp: Date = Date()
    var observationTime: Date = Date()
    var isValid: Bool = true
    var expiresAt: Date?
    
    // Current temperature data
    var temperature: Double = 0.0
    var feelsLike: Double = 0.0
    var dewPoint: Double = 0.0
    var heatIndex: Double?
    var windChill: Double?
    
    // Atmospheric conditions
    var humidity: Int = 0
    var pressure: Double = 0.0
    var visibility: Double = 0.0
    var uvIndex: Double = 0.0
    var cloudCover: Int = 0
    // Unused in code, but retained intentionally. Removing it is a SwiftData
    // schema change against an existing persistent app-group store; the benefit
    // (one unused column) does not justify a schema migration for shipped/TestFlight
    // installs. Safe to remove later alongside a deliberate migration pass.
    var cloudCoverage: Int = 0

    // Wind data
    var windSpeed: Double = 0.0
    var windDirection: Int = 0
    var windDirectionDegrees: Double = 0.0
    var windGust: Double?
    
    // Precipitation
    var precipitationAmount: Double = 0.0
    var precipitationProbability: Int = 0
    var precipitationType: PrecipitationType
    var snowDepth: Double?
    
    // Weather description
    var weatherCondition: WeatherCondition
    var weatherDescription: String = ""
    var iconName: String = ""
    
    // Air quality (optional)
    var airQualityIndex: Int?
    var pm25: Double?
    var ozone: Double?
    var pollenCount: Int?
    
    // Sun data
    var sunrise: Date?
    var sunset: Date?
    var dayLength: TimeInterval?
    
    // Data source metadata
    var dataSource: WeatherDataSource
    var accuracy: WeatherAccuracy
    var lastUpdated: Date = Date()
    
    // CloudKit optimization
    @Attribute(.externalStorage) var rawWeatherData: Data?
    
    // Location coordinates (for backward compatibility)
    var locationLatitude: Double = 0.0
    var locationLongitude: Double = 0.0
    
    // Relationships
    var location: LocationData?
    var forecastDays: [ForecastDay] = []
    
    init(
        temperature: Double,
        feelsLike: Double,
        humidity: Int,
        location: LocationData? = nil
    ) {
        self.temperature = temperature
        self.feelsLike = feelsLike
        self.humidity = humidity
        self.location = location
        
        // Set location coordinates if location is provided
        if let location = location {
            self.locationLatitude = location.latitude
            self.locationLongitude = location.longitude
        }
        
        self.precipitationType = .none
        self.weatherCondition = .clear
        self.dataSource = .unknown
        self.accuracy = .medium
        self.expiresAt = Calendar.current.date(byAdding: .hour, value: 6, to: Date())
    }
}

@Model
class ForecastDay {
    @Attribute(.unique) var id: UUID = UUID()
    
    // Date for this forecast
    var date: Date = Date()
    var dayOfWeek: String = ""
    
    // Temperature range
    var highTemperature: Double = 0.0
    var lowTemperature: Double = 0.0
    var averageTemperature: Double = 0.0
    
    // Conditions
    var weatherCondition: WeatherCondition
    var weatherDescription: String = ""
    var iconName: String = ""
    
    // Precipitation
    var precipitationProbability: Int = 0
    var precipitationAmount: Double = 0.0
    var precipitationType: PrecipitationType
    
    // Wind
    var windSpeed: Double = 0.0
    var windDirection: Int = 0
    
    // Other conditions
    var humidity: Int = 0
    var uvIndex: Double = 0.0
    var cloudCover: Int = 0
    
    // Confidence and accuracy
    var confidence: ForecastConfidence
    var lastUpdated: Date = Date()
    
    // Relationship
    var weatherData: WeatherData?
    
    init(
        date: Date,
        highTemperature: Double,
        lowTemperature: Double,
        weatherCondition: WeatherCondition = .clear
    ) {
        self.date = date
        self.highTemperature = highTemperature
        self.lowTemperature = lowTemperature
        self.averageTemperature = (highTemperature + lowTemperature) / 2
        self.weatherCondition = weatherCondition
        self.precipitationType = .none
        self.confidence = .medium
        
        self.dayOfWeek = date.formatted(.dateTime.weekday(.wide))
    }
}



enum WeatherCondition: String, Codable, CaseIterable {
    case clear = "clear"
    case partlyCloudy = "partly_cloudy"
    case cloudy = "cloudy"
    case overcast = "overcast"
    case fog = "fog"
    case rain = "rain"
    case drizzle = "drizzle"
    case snow = "snow"
    case sleet = "sleet"
    case hail = "hail"
    case thunderstorm = "thunderstorm"
    case windy = "windy"
    case unknown = "unknown"
    
    nonisolated var displayName: String {
        switch self {
        case .clear:
            return String(localized: "Clear", comment: "Weather condition name")
        case .partlyCloudy:
            return String(localized: "Partly Cloudy", comment: "Weather condition name")
        case .cloudy:
            return String(localized: "Cloudy", comment: "Weather condition name")
        case .overcast:
            return String(localized: "Overcast", comment: "Weather condition name")
        case .fog:
            return String(localized: "Fog", comment: "Weather condition name")
        case .rain:
            return String(localized: "Rain", comment: "Weather condition name")
        case .drizzle:
            return String(localized: "Drizzle", comment: "Weather condition name")
        case .snow:
            return String(localized: "Snow", comment: "Weather condition name")
        case .sleet:
            return String(localized: "Sleet", comment: "Weather condition name")
        case .hail:
            return String(localized: "Hail", comment: "Weather condition name")
        case .thunderstorm:
            return String(localized: "Thunderstorm", comment: "Weather condition name")
        case .windy:
            return String(localized: "Windy", comment: "Weather condition name")
        case .unknown:
            return String(localized: "Unknown", comment: "Weather condition name")
        }
    }
    
    var icon: String {
        switch self {
        case .clear:
            return "sun.max.fill"
        case .partlyCloudy:
            return "cloud.sun.fill"
        case .cloudy:
            return "cloud.fill"
        case .overcast:
            return "cloud.fill"
        case .fog:
            return "cloud.fog.fill"
        case .rain:
            return "cloud.rain.fill"
        case .drizzle:
            return "cloud.drizzle.fill"
        case .snow:
            return "cloud.snow.fill"
        case .sleet:
            return "cloud.sleet.fill"
        case .hail:
            return "cloud.hail.fill"
        case .thunderstorm:
            return "cloud.bolt.rain.fill"
        case .windy:
            return "wind"
        case .unknown:
            return "questionmark.circle.fill"
        }
    }
}

enum PrecipitationType: String, Codable, CaseIterable {
    case none = "none"
    case rain = "rain"
    case snow = "snow"
    case sleet = "sleet"
    case hail = "hail"
    case freezingRain = "freezing_rain"
    case mixed = "mixed"
}

enum WeatherDataSource: String, Codable, CaseIterable {
    case appleWeatherKit = "apple_weather_kit"
    case openWeatherMap = "open_weather_map"
    case weatherUnderground = "weather_underground"
    case nationalWeatherService = "national_weather_service"
    case personalWeatherStation = "personal_weather_station"
    case unknown = "unknown"
}

enum WeatherAccuracy: String, Codable, CaseIterable {
    case low = "low"
    case medium = "medium"
    case high = "high"
    case veryHigh = "very_high"
}

enum ForecastConfidence: String, Codable, CaseIterable {
    case low = "low"
    case medium = "medium"
    case high = "high"
}

extension WeatherData {
    /// Daylight from today's sunrise and sunset; assumes day when either is unknown.
    func isDaylight(at date: Date = Date()) -> Bool {
        guard let sunrise, let sunset else { return true }
        return date >= sunrise && date < sunset
    }

    var isExpired: Bool {
        guard let expiresAt = expiresAt else { return false }
        return Date() > expiresAt
    }
    
    var apparentTemperature: Double {
        if let windChill = windChill, temperature < 50 {
            return windChill
        } else if let heatIndex = heatIndex, temperature > 80 {
            return heatIndex
        } else {
            return feelsLike
        }
    }
    
    var windDirectionCardinal: String {
        let directions = [
            String(localized: "N", comment: "Wind direction abbreviation: North"),
            String(localized: "NNE", comment: "Wind direction abbreviation: North-northeast"),
            String(localized: "NE", comment: "Wind direction abbreviation: Northeast"),
            String(localized: "ENE", comment: "Wind direction abbreviation: East-northeast"),
            String(localized: "E", comment: "Wind direction abbreviation: East"),
            String(localized: "ESE", comment: "Wind direction abbreviation: East-southeast"),
            String(localized: "SE", comment: "Wind direction abbreviation: Southeast"),
            String(localized: "SSE", comment: "Wind direction abbreviation: South-southeast"),
            String(localized: "S", comment: "Wind direction abbreviation: South"),
            String(localized: "SSW", comment: "Wind direction abbreviation: South-southwest"),
            String(localized: "SW", comment: "Wind direction abbreviation: Southwest"),
            String(localized: "WSW", comment: "Wind direction abbreviation: West-southwest"),
            String(localized: "W", comment: "Wind direction abbreviation: West"),
            String(localized: "WNW", comment: "Wind direction abbreviation: West-northwest"),
            String(localized: "NW", comment: "Wind direction abbreviation: Northwest"),
            String(localized: "NNW", comment: "Wind direction abbreviation: North-northwest")
        ]
        let index = Int((Double(windDirection) + 11.25) / 22.5) % 16
        return directions[index]
    }
    
    var isFreezingTemperature: Bool {
        return temperature <= 32.0
    }
    
    var precipitationDescription: String {
        switch precipitationType {
        case .none:
            return String(localized: "No precipitation", comment: "Precipitation description")
        case .rain:
            return precipitationAmount > 0.1
                ? String(localized: "Rain", comment: "Precipitation description")
                : String(localized: "Light rain", comment: "Precipitation description")
        case .snow:
            return precipitationAmount > 0.1
                ? String(localized: "Snow", comment: "Precipitation description")
                : String(localized: "Light snow", comment: "Precipitation description")
        case .sleet:
            return String(localized: "Sleet", comment: "Precipitation description")
        case .hail:
            return String(localized: "Hail", comment: "Precipitation description")
        case .freezingRain:
            return String(localized: "Freezing rain", comment: "Precipitation description")
        case .mixed:
            return String(localized: "Mixed precipitation", comment: "Precipitation description")
        }
    }
    
    func evaluateCondition(_ triggerCondition: TriggerCondition) -> Bool {
        if triggerCondition.hasSkyConditionFilter {
            let selected = triggerCondition.selectedSkyConditions
            if !selected.isEmpty {
                let sky: SkyCondition
                switch weatherCondition {
                case .clear, .windy, .unknown: sky = .sunny
                case .partlyCloudy: sky = .partlyCloudy
                case .cloudy, .overcast, .fog: sky = .cloudy
                case .rain, .drizzle, .thunderstorm: sky = .rainy
                case .snow, .sleet, .hail: sky = .snowy
                }
                let matches = selected.contains(sky)
                if triggerCondition.conditionMode == .include ? !matches : matches { return false }
            }
        }
        switch triggerCondition.triggerType {
        case .exactTemperature:
            return evaluateTemperatureCondition(triggerCondition)
            
        case .temperatureRange:
            let checkTemp = triggerCondition.useFeelsLike ? feelsLike : temperature
            if let min = triggerCondition.minTemperature, let max = triggerCondition.maxTemperature {
                return checkTemp >= min && checkTemp <= max
            }
            return false
            
        case .composite:
            var conditionsMet = true
            
            // Temperature check
            let tempCheck = evaluateTemperatureCondition(triggerCondition)
            conditionsMet = conditionsMet && tempCheck
            
            // Humidity check
            if triggerCondition.requiresHumidity {
                if let targetHumidity = triggerCondition.targetHumidity {
                    let humidityDiff = abs(Double(humidity) - targetHumidity)
                    conditionsMet = conditionsMet && (humidityDiff <= triggerCondition.humidityTolerance)
                }
            }
            
            // Wind speed check
            if triggerCondition.requiresWindSpeed {
                if let maxWind = triggerCondition.maxWindSpeed {
                    conditionsMet = conditionsMet && (windSpeed <= maxWind)
                }
            }
            
            // Precipitation check
            if triggerCondition.requiresPrecipitation {
                let precipConditionMet = evaluatePrecipitationCondition(triggerCondition.precipitationRequirement)
                conditionsMet = conditionsMet && precipConditionMet
            }
            
            return conditionsMet
            
        default:
            return evaluateTemperatureCondition(triggerCondition)
        }
    }
    
    private func evaluateTemperatureCondition(_ condition: TriggerCondition) -> Bool {
        let checkTemp = condition.useFeelsLike ? feelsLike : temperature
        
        switch condition.comparisonType {
        case .above:
            return checkTemp > condition.targetTemperature
        case .below:
            return checkTemp < condition.targetTemperature
        case .equals:
            return abs(checkTemp - condition.targetTemperature) <= condition.temperatureTolerance
        case .between:
            if let min = condition.minTemperature, let max = condition.maxTemperature {
                return checkTemp >= min && checkTemp <= max
            }
            return false
        }
    }
    
    private func evaluatePrecipitationCondition(_ requirement: PrecipitationRequirement) -> Bool {
        switch requirement {
        case .none:
            return true
        case .dry:
            return precipitationAmount == 0 && precipitationType == .none
        case .anyPrecipitation:
            return precipitationAmount > 0 || precipitationType != .none
        case .rain:
            return precipitationType == .rain && precipitationAmount > 0
        case .snow:
            return precipitationType == .snow && precipitationAmount > 0
        case .noPrecipitationFor24Hours, .noPrecipitationFor48Hours:
            return precipitationAmount == 0 && precipitationType == .none
        }
    }
}
