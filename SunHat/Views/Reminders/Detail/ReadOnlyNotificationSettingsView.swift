//
//  ReadOnlyNotificationSettingsView.swift
//  SunHat
//

import SwiftUI

struct ReadOnlyNotificationSettingsView: View {
    let config: NotificationConfig?
    /// Shown when the notification has no custom title, matching what the
    /// delivered notification uses.
    let reminderTitle: String

    /// The default placeholder message is never delivered, so it isn't shown either.
    private var displayedMessage: String? {
        guard let message = config?.message, !message.isEmpty else { return nil }
        let defaultMessage = String(localized: "Your weather condition has been met!", comment: "Default notification body")
        return message == defaultMessage ? nil : message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let config = config {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "bell.fill")
                            .font(.title3)
                            .foregroundStyle(.blue)

                        Text(config.title.isEmpty ? reminderTitle : config.title)
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                    }

                    if let displayedMessage {
                        Text(displayedMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 28)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Cooldown:")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text("\(config.cooldownPeriodHours) hours")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                    }

                    HStack {
                        if config.enableBadge {
                            Label("Badge", systemImage: "app.badge")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                        }

                        if config.enableSound {
                            Label("Sound", systemImage: "speaker.wave.2")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                        }
                    }

                    HStack {
                        Label(preferredTimeRangeDisplayName, systemImage: "clock")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        if config.respectsQuietHours {
                            Label("Quiet hours respected", systemImage: "moon.zzz")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Text("Default notification settings")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .glassEffect(.regular.tint(.blue.opacity(0.05)), in: .rect(cornerRadius: 10))
    }

    private var preferredTimeRangeDisplayName: String {
        (config?.preferredTimeRange ?? .allDay).displayName
    }
}
