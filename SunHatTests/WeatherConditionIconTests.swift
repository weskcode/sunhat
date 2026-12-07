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
}
