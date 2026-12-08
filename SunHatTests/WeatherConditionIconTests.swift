//
//  WeatherConditionIconTests.swift
//  SunHatTests
//

import SwiftUI
import Testing
@testable import SunHat

@MainActor
struct WeatherConditionIconTests {
    private let knownConditions: [WeatherCondition] = [
        .clear, .partlyCloudy, .cloudy, .overcast, .fog, .rain, .drizzle,
        .snow, .sleet, .hail, .thunderstorm, .windy
    ]

    @Test("Every known condition has a real symbol, never the question-mark fallback")
    func knownConditionsHaveRealSymbols() {
        for condition in knownConditions {
            #expect(!condition.iconName.contains("questionmark"), "\(condition) still shows a question mark")
        }
    }

    @Test("Night hours use moon symbols where the day symbol shows a sun")
    func nightHoursUseMoonSymbols() {
        #expect(WeatherCondition.clear.iconName(isDaylight: false) == "moon.stars.fill")
        #expect(WeatherCondition.partlyCloudy.iconName(isDaylight: false) == "cloud.moon.fill")
        #expect(WeatherCondition.clear.iconName(isDaylight: true) == WeatherCondition.clear.iconName)
        #expect(WeatherCondition.snow.iconName(isDaylight: false) == WeatherCondition.snow.iconName)
        #expect(WeatherCondition.rain.iconName(isDaylight: false) == WeatherCondition.rain.iconName)
        #expect(WeatherCondition.clear.iconColor(isDaylight: false) == .indigo)
        #expect(WeatherCondition.clear.iconColor(isDaylight: true) == WeatherCondition.clear.iconColor)
    }

    @Test("Current weather is daylight only between today's sunrise and sunset")
    func currentWeatherDaylightUsesSunTimes() {
        let sunrise = Date(timeIntervalSince1970: 1_800_000_000)
        let sunset = sunrise.addingTimeInterval(10 * 3600)
        let weather = WeatherData(temperature: 50, feelsLike: 50, humidity: 40)
        weather.sunrise = sunrise
        weather.sunset = sunset

        #expect(weather.isDaylight(at: sunrise.addingTimeInterval(-60)) == false)
        #expect(weather.isDaylight(at: sunrise.addingTimeInterval(3600)) == true)
        #expect(weather.isDaylight(at: sunset.addingTimeInterval(60)) == false)

        weather.sunrise = nil
        #expect(weather.isDaylight(at: sunset.addingTimeInterval(60)) == true)
    }
}
