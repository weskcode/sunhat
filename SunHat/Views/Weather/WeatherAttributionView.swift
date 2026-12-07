//
//  WeatherAttributionView.swift
//  SunHat
//
//  App Review Guideline 5.2.5: any screen displaying WeatherKit data must
//  show Apple's "Weather" mark and a link to the current data-source
//  attribution page. Fetched fresh (not hardcoded) since Apple can update
//  the mark asset and legal page without an app update.
//

import SwiftUI
import WeatherKit
import OSLog

struct WeatherAttributionView: View {
    private static let logger = Logger(subsystem: "org.wesley.sunhat", category: "WeatherAttributionView")
    /// Apple's published attribution page, used only when WeatherKit's own
    /// attribution can't be loaded (for example offline).
    private static let fallbackLegalPageURL = URL(string: "https://weatherkit.apple.com/legal-attribution.html")!

    @Environment(\.colorScheme) private var colorScheme
    @State private var attribution: WeatherKit.WeatherAttribution?
    @State private var didFailToLoad = false

    var body: some View {
        VStack(spacing: 4) {
            mark

            if attribution != nil || didFailToLoad {
                Link(destination: attribution?.legalPageURL ?? Self.fallbackLegalPageURL) {
                    Text("Other data sources", comment: "Link to Apple Weather's legal attribution page, shown under the Apple Weather mark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .underline()
                }
            }
        }
        .task {
            do {
                attribution = try await WeatherKit.WeatherService.shared.attribution
            } catch {
                didFailToLoad = true
                Self.logger.error("Failed to load WeatherKit attribution: \(error.localizedDescription)")
            }
        }
    }

    /// The Apple Weather mark, or the plain-text mark when the image can't be
    /// shown, so weather data is never displayed without attribution.
    @ViewBuilder
    private var mark: some View {
        if let attribution {
            Link(destination: attribution.legalPageURL) {
                AsyncImage(url: markURL(for: attribution)) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(height: 20)
                    case .failure:
                        textMark
                    default:
                        Color.clear
                            .frame(height: 20)
                    }
                }
            }
            .accessibilityLabel(Text("Weather data attribution", comment: "Accessibility label for the Apple Weather attribution link"))
        } else if didFailToLoad {
            textMark
        } else {
            Color.clear
                .frame(height: 20)
        }
    }

    private var textMark: some View {
        Text(verbatim: "\u{F8FF} Weather")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(minHeight: 20)
            .accessibilityLabel(Text("Apple Weather", comment: "Accessibility label for the text form of the Apple Weather mark"))
    }

    private func markURL(for attribution: WeatherKit.WeatherAttribution) -> URL {
        colorScheme == .dark ? attribution.combinedMarkDarkURL : attribution.combinedMarkLightURL
    }
}
