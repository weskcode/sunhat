//
//  WeatherCondition+Display.swift
//  SunHat
//
//  Created by Wesley Keetch on 6/2/26.
//

import SwiftUI

extension WeatherCondition {
    /// Same symbols as `icon`, so every condition, including windy, drizzle,
    /// sleet and hail, shows a real symbol instead of a question mark.
    var iconName: String {
        icon
    }

    /// Night hours use moon symbols for the conditions that show a sun by day.
    func iconName(isDaylight: Bool) -> String {
        guard !isDaylight else { return iconName }
        switch self {
        case .clear: return "moon.stars.fill"
        case .partlyCloudy: return "cloud.moon.fill"
        default: return iconName
        }
    }

    func iconColor(isDaylight: Bool) -> Color {
        guard !isDaylight else { return iconColor }
        switch self {
        case .clear, .partlyCloudy: return .indigo
        default: return iconColor
        }
    }

    var iconColor: Color {
        switch self {
        case .clear:
            return .orange
        case .partlyCloudy:
            return .yellow
        case .cloudy, .overcast:
            return .gray
        case .rain, .drizzle, .thunderstorm:
            return .blue
        case .snow, .sleet, .hail:
            return .cyan
        case .fog:
            return .gray
        case .windy:
            return .teal
        case .unknown:
            return .gray
        }
    }
}
