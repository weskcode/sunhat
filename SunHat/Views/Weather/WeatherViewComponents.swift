//
//  WeatherViewComponents.swift
//  SunHat
//
//  Created by Wesley Keetch on 7/20/25.
//

import SwiftUI
import Foundation

// MARK: - Detailed Metric Card

struct DetailedMetricCard: View {
    let icon: String
    let title: String
    let value: String
    let description: String
    let color: Color
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon)
                    .font(AppFontStyle.title3.font)
                    .foregroundStyle(color)

                Spacer()
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(AppFontStyle.title3.font)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)

                Text(title)
                    .font(AppFontStyle.caption.font)
                    .foregroundStyle(.secondary)

                Text(description)
                    .font(AppFontStyle.caption2.font)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.thickMaterial)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value), \(description)")
    }
}

// MARK: - Hourly Forecast Card

struct HourlyForecastCard: View {
    let hourData: HourlyWeatherData
    
    var body: some View {
        VStack(spacing: 8) {
            // Time
            Text(hourData.timeLabel)
                .font(AppFontStyle.caption.font)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
            
            // Weather icon
            Image(systemName: hourData.iconName)
                .font(AppFontStyle.title3.font)
                .foregroundStyle(hourData.iconColor)
                .symbolRenderingMode(.hierarchical)
                .frame(height: 24)
            
            // Temperature
            Text("\(hourData.temperature, specifier: "%.0f")°")
                .font(AppFontStyle.subheadline.font)
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
            
            // Precipitation probability (always reserve space)
            HStack(spacing: 2) {
                Image(systemName: "drop.fill")
                    .font(.caption2)
                    .foregroundStyle(.blue)

                Text("\(hourData.precipitationProbability)%")
                    .font(.caption2)
                    .foregroundStyle(.blue)
            }
            .opacity(hourData.precipitationProbability > 0 ? 1 : 0)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.thinMaterial)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(hourlyAccessibilityLabel)
    }

    private var hourlyAccessibilityLabel: String {
        let time = hourData.timeLabel
        let temperature = hourData.temperature.formatted(.number.precision(.fractionLength(0)))
        let condition = hourData.condition
        if hourData.precipitationProbability > 0 {
            return String(localized: "At \(time): \(temperature) degrees, \(condition), \(hourData.precipitationProbability) percent chance of precipitation", comment: "VoiceOver label for one hour in the hourly forecast, including precipitation chance")
        }
        return String(localized: "At \(time): \(temperature) degrees, \(condition)", comment: "VoiceOver label for one hour in the hourly forecast")
    }
}

// MARK: - Weekly Forecast Row

struct WeeklyForecastRow: View {
    let dayData: DailyWeatherData
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: dayData.iconName)
                    .font(.title3)
                    .foregroundStyle(dayData.iconColor)
                    .symbolRenderingMode(.hierarchical)
                    .accessibilityHidden(true)

                Text(dayData.dayOfWeek)
                    .font(.headline)

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    Text("L \(dayData.lowTemp, specifier: "%.0f")°")
                        .foregroundStyle(.secondary)

                    Text("H \(dayData.highTemp, specifier: "%.0f")°")
                        .bold()
                }
                .font(.subheadline)
            }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(dayData.condition)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                if dayData.precipitationProbability > 0 {
                    Label("\(dayData.precipitationProbability)%", systemImage: "drop.fill")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(weeklyRowAccessibilityLabel)
    }

    private var weeklyRowAccessibilityLabel: String {
        var label = String(localized: "\(dayData.dayOfWeek): \(dayData.condition), high \(Int(dayData.highTemp.rounded())), low \(Int(dayData.lowTemp.rounded())) degrees", comment: "Accessibility label for a weekly forecast row, e.g. 'Monday: Sunny, high 75, low 60 degrees'")
        if dayData.precipitationProbability > 0 {
            label += String(localized: ", \(dayData.precipitationProbability) percent chance of precipitation", comment: "Accessibility label suffix noting the chance of precipitation for a weekly forecast row")
        }
        return label
    }
}

// Note: WeatherAlertDetailCard is defined in WeatherAlertDetailCard.swift to avoid duplication

// MARK: - Air Quality Card

struct AirQualityCard: View {
    let aqi: Int?
    let pm25: Double?
    let description: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "leaf.fill")
                    .font(AppFontStyle.title3.font)
                    .foregroundStyle(aqiColor)

                Spacer()

                Text("AQI")
                    .font(AppFontStyle.caption.font)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                if let aqi, let description {
                    Text("\(aqi)")
                        .font(.title2)
                        .fontWeight(.bold)
                        .foregroundStyle(.primary)

                    Text(description)
                        .font(AppFontStyle.caption.font)
                        .fontWeight(.medium)
                        .foregroundStyle(aqiColor)

                    if let pm25 = pm25 {
                        Text("PM2.5: \(pm25, specifier: "%.1f") μg/m³")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Unavailable")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.thickMaterial)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            aqi != nil && description != nil
                ? "Air quality index: \(aqi!), \(description!)"
                : "Air quality index unavailable"
        )
    }

    private var aqiColor: Color {
        guard let aqi else { return .secondary }
        switch aqi {
        case 0...50: return .green
        case 51...100: return .yellow
        case 101...150: return .orange
        case 151...200: return .red
        case 201...300: return .purple
        default: return .brown
        }
    }
}

// MARK: - Sun Times Card

struct SunTimesCard: View {
    let sunrise: Date?
    let sunset: Date?
    let dayLength: TimeInterval?
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "sun.and.horizon.fill")
                    .font(AppFontStyle.title3.font)
                    .foregroundStyle(.orange)
                
                Spacer()
                
                Text("Sun")
                    .font(AppFontStyle.caption.font)
                    .foregroundStyle(.secondary)
            }
            
            VStack(alignment: .leading, spacing: 6) {
                if let sunrise = sunrise {
                    HStack(spacing: 6) {
                        Image(systemName: "sunrise.fill")
                            .font(AppFontStyle.caption.font)
                            .foregroundStyle(.orange)
                        
                        Text(sunrise, style: .time)
                            .font(.callout)
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                    }
                }
                
                if let sunset = sunset {
                    HStack(spacing: 6) {
                        Image(systemName: "sunset.fill")
                            .font(AppFontStyle.caption.font)
                            .foregroundStyle(.orange)
                        
                        Text(sunset, style: .time)
                            .font(.callout)
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                    }
                }
                
                if let dayLength = dayLength {
                    let hours = Int(dayLength / 3600)
                    let minutes = Int((dayLength.truncatingRemainder(dividingBy: 3600)) / 60)
                    
                    Text("\(hours)h \(minutes)m daylight")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.thickMaterial)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Historical Comparison Row

struct HistoricalComparisonRow: View {
    let title: String
    let currentTemp: Double
    let historicalTemp: Double
    let timeframe: String
    
    private var difference: Double {
        currentTemp - historicalTemp
    }
    
    private var differenceText: String {
        let absValue = String(format: "%.1f", abs(difference))
        return difference > 0
            ? String(localized: "\(absValue)° warmer", comment: "Historical temperature comparison, e.g. '3.0° warmer'")
            : String(localized: "\(absValue)° cooler", comment: "Historical temperature comparison, e.g. '3.0° cooler'")
    }
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                
                Text(timeframe)
                    .font(AppFontStyle.caption.font)
                    .foregroundStyle(.secondary)
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: difference > 0 ? "arrow.up" : difference < 0 ? "arrow.down" : "minus")
                        .font(AppFontStyle.caption.font)
                        .foregroundStyle(difference > 0 ? .red : difference < 0 ? .blue : .secondary)
                    
                    Text(differenceText)
                        .font(.callout)
                        .fontWeight(.semibold)
                        .foregroundStyle(difference > 0 ? .red : difference < 0 ? .blue : .secondary)
                }
                
                Text("\(historicalTemp, specifier: "%.1f")° then")
                    .font(AppFontStyle.caption.font)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): current temperature is \(differenceText) than \(timeframe)")
    }
}

// MARK: - Trigger Prediction Card

struct TriggerPredictionCard: View {
    let prediction: TriggerPrediction
    
    var body: some View {
        HStack(spacing: 12) {
            // Reminder category icon
            Image(systemName: prediction.reminderIcon)
                .font(AppFontStyle.title3.font)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
            
            VStack(alignment: .leading, spacing: 4) {
                Text(prediction.reminderTitle)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                
                Text(prediction.conditionDescription)
                    .font(AppFontStyle.caption.font)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                
                if let triggerTime = prediction.estimatedTriggerTime {
                    HStack(spacing: 4) {
                        Image(systemName: "clock")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        
                        Text("Expected \(triggerTime, style: .relative)")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 4) {
                // Likelihood indicator
                HStack(spacing: 4) {
                    Circle()
                        .fill(likelihoodColor)
                        .frame(width: 8, height: 8)
                    
                    Text(likelihoodText)
                        .font(AppFontStyle.caption.font)
                        .fontWeight(.medium)
                        .foregroundStyle(likelihoodColor)
                }
                
                // Current vs target temperature difference
                if let targetTemp = prediction.targetTemperature {
                    let difference = prediction.currentTemperature - targetTemp
                    Text("\(difference > 0 ? "+" : "")\(difference, specifier: "%.0f")°")
                        .font(AppFontStyle.caption.font)
                        .foregroundStyle(difference > 0 ? .red : .blue)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.secondarySystemBackground))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Reminder \(prediction.reminderTitle): \(likelihoodText) likelihood to trigger")
    }
    
    private var likelihoodColor: Color {
        switch prediction.likelihood {
        case 0..<0.3: return .gray
        case 0.3..<0.6: return .yellow
        case 0.6..<0.8: return .orange
        default: return .green
        }
    }
    
    private var likelihoodText: String {
        switch prediction.likelihood {
        case 0..<0.3: return String(localized: "Low", comment: "Likelihood that a reminder's weather condition will be met")
        case 0.3..<0.6: return String(localized: "Medium", comment: "Likelihood that a reminder's weather condition will be met")
        case 0.6..<0.8: return String(localized: "High", comment: "Likelihood that a reminder's weather condition will be met")
        default: return String(localized: "Very High", comment: "Likelihood that a reminder's weather condition will be met")
        }
    }
}

// MARK: - Empty Trigger Predictions View

struct EmptyTriggerPredictionsView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "bell.slash")
                .font(.title2)
                .foregroundStyle(.secondary)
            
            Text("No active reminders")
                .font(.subheadline)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
            
            Text("Create weather-triggered reminders to see predictions here")
                .font(AppFontStyle.caption.font)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 20)
    }
}

// MARK: - Data Models for Components

struct HourlyWeatherData {
    let hour: Date
    let temperature: Double
    let condition: String
    let iconName: String
    let iconColor: Color
    let precipitationProbability: Int
    
    var timeLabel: String {
        hour.formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated))).lowercased()
    }
}

struct DailyWeatherData {
    let date: Date
    let dayOfWeek: String
    let condition: String
    let iconName: String
    let iconColor: Color
    let highTemp: Double
    let lowTemp: Double
    let precipitationProbability: Int
}

struct TriggerPrediction {
    let reminderId: UUID
    let reminderTitle: String
    let reminderIcon: String
    let conditionDescription: String
    let currentTemperature: Double
    let targetTemperature: Double?
    let likelihood: Double
    let estimatedTriggerTime: Date?
}
