//
//  AppLifecyclePromptCoordinator.swift
//  SunHat
//
//  Created by Wesley Keetch on 7/3/26.
//

import Foundation
import Combine
import StoreKit
import SwiftUI
@preconcurrency import UserNotifications

/// What the notification lifecycle alert should offer. An undetermined system
/// status must get neutral wording ("Continue"), since the button leads into
/// the system permission dialog and a command-style label would pre-answer it
/// (App Store Guideline 5.1.1(iv)). A denied status hands off to Settings.
enum NotificationPromptStage: Hashable {
    case requestPermission
    case openSettings
}

enum LifecyclePrompt: Identifiable, Equatable, Hashable {
    case notification(NotificationPromptStage)

    var id: Self { self }

    var title: String {
        switch self {
        case .notification:
            return String(localized: "Turn On Weather Reminders?", comment: "Lifecycle prompt alert title")
        }
    }
}

@MainActor
final class AppLifecyclePromptCoordinator: ObservableObject {
    /// The at-most-one currently visible lifecycle alert. A single optional
    /// instead of separate booleans makes "only one prompt at a time" a
    /// structural guarantee rather than something every method has to
    /// remember to hand-enforce.
    @Published var activePrompt: LifecyclePrompt?

    private let defaults: UserDefaults
    private let notificationPermissions: NotificationPermissionProviding
    private let settingsOpener: SettingsOpening
    /// Returns whether the request reached an active scene.
    private let requestReview: @MainActor () -> Bool

    private var didCountCurrentForegroundSession = false
    private var didPresentPromptThisSession = false

    private enum DefaultsKey {
        static let appOpenCount = "appLifecyclePrompt.appOpenCount"
        static let lastNotificationPromptOpenCount = "appLifecyclePrompt.lastNotificationPromptOpenCount"
        static let didCompleteReviewFlow = "appLifecyclePrompt.didCompleteReviewFlow"
    }

    init(
        defaults: UserDefaults = .standard,
        notificationPermissions: NotificationPermissionProviding = UserNotificationPermissionProvider(),
        settingsOpener: SettingsOpening = ApplicationSettingsOpener(),
        requestReview: @escaping @MainActor () -> Bool = AppLifecyclePromptCoordinator.requestSystemReview
    ) {
        self.defaults = defaults
        self.notificationPermissions = notificationPermissions
        self.settingsOpener = settingsOpener
        self.requestReview = requestReview
    }

    func recordForegroundOpenIfNeeded() async {
        guard didCountCurrentForegroundSession == false else { return }

        didCountCurrentForegroundSession = true
        let openCount = defaults.integer(forKey: DefaultsKey.appOpenCount) + 1
        defaults.set(openCount, forKey: DefaultsKey.appOpenCount)

        if let stage = await notificationPromptStage(openCount: openCount) {
            activePrompt = .notification(stage)
            didPresentPromptThisSession = true
            defaults.set(openCount, forKey: DefaultsKey.lastNotificationPromptOpenCount)
            return
        }

        // The system decides whether to show the review prompt; asking the user
        // anything first would be review gating (App Store Guideline 5.6.1).
        // A request made before the scene is active is dropped, so the flow
        // only counts as done once a scene actually received it.
        if shouldPromptForReviewFlow(openCount: openCount), requestReview() {
            defaults.set(true, forKey: DefaultsKey.didCompleteReviewFlow)
            didPresentPromptThisSession = true
        }
    }

    func endForegroundSession() {
        didCountCurrentForegroundSession = false
        didPresentPromptThisSession = false
    }

    func handleNotificationPromptChoice(shouldEnable: Bool) {
        activePrompt = nil
        guard shouldEnable else { return }

        Task {
            let status = await notificationPermissions.authorizationStatus()
            switch status {
            case .notDetermined:
                _ = try? await notificationPermissions.requestAuthorization(options: [.alert, .badge, .sound])
            case .denied:
                await openSystemSettings()
            default:
                break
            }
        }
    }

    private func notificationPromptStage(openCount: Int) async -> NotificationPromptStage? {
        guard didPresentPromptThisSession == false else { return nil }
        guard openCount > 0, openCount.isMultiple(of: 5) else { return nil }
        guard defaults.integer(forKey: DefaultsKey.lastNotificationPromptOpenCount) != openCount else { return nil }

        let status = await notificationPermissions.authorizationStatus()
        switch status {
        case .notDetermined:
            return .requestPermission
        case .denied:
            return .openSettings
        default:
            return nil
        }
    }

    private func shouldPromptForReviewFlow(openCount: Int) -> Bool {
        guard didPresentPromptThisSession == false else { return false }
        guard defaults.bool(forKey: DefaultsKey.didCompleteReviewFlow) == false else { return false }
        return openCount >= 7
    }

    private func openSystemSettings() async {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        _ = await settingsOpener.open(url)
    }

    static func requestSystemReview() -> Bool {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene else {
            return false
        }

        if #available(iOS 18.0, *) {
            AppStore.requestReview(in: scene)
        } else {
            SKStoreReviewController.requestReview()
        }
        return true
    }
}
