//
//  AppLifecyclePromptCoordinatorTests.swift
//  SunHatTests
//
//  Created by Wesley Keetch on 7/3/26.
//

import Foundation
import Testing
@preconcurrency import UserNotifications
@testable import SunHat

@MainActor
struct AppLifecyclePromptCoordinatorTests {
    @Test("Disabled notifications prompt on every fifth foreground open")
    func notificationPromptAppearsOnFifthOpen() async {
        let defaults = makeDefaults()
        defaults.set(4, forKey: "appLifecyclePrompt.appOpenCount")
        let permissions = StubPromptNotificationPermissionProvider(status: .denied)
        let coordinator = AppLifecyclePromptCoordinator(
            defaults: defaults,
            notificationPermissions: permissions,
            settingsOpener: RecordingPromptSettingsOpener()
        )

        await coordinator.recordForegroundOpenIfNeeded()

        #expect(coordinator.activePrompt == .notification(.openSettings))
    }

    @Test("An undetermined status uses the neutral request stage before the system dialog")
    func notificationPromptUsesRequestStageWhenUndetermined() async {
        let defaults = makeDefaults()
        defaults.set(4, forKey: "appLifecyclePrompt.appOpenCount")
        let permissions = StubPromptNotificationPermissionProvider(status: .notDetermined)
        let coordinator = AppLifecyclePromptCoordinator(
            defaults: defaults,
            notificationPermissions: permissions,
            settingsOpener: RecordingPromptSettingsOpener()
        )

        await coordinator.recordForegroundOpenIfNeeded()

        #expect(coordinator.activePrompt == .notification(.requestPermission))
    }

    @Test("Notification prompt is suppressed when system notifications are enabled")
    func notificationPromptRequiresDisabledSystemStatus() async {
        let defaults = makeDefaults()
        defaults.set(4, forKey: "appLifecyclePrompt.appOpenCount")
        let permissions = StubPromptNotificationPermissionProvider(status: .authorized)
        let coordinator = AppLifecyclePromptCoordinator(
            defaults: defaults,
            notificationPermissions: permissions,
            settingsOpener: RecordingPromptSettingsOpener()
        )

        await coordinator.recordForegroundOpenIfNeeded()

        #expect(coordinator.activePrompt == nil)
    }

    @Test("A foreground session is counted once")
    func foregroundSessionCountsOnce() async {
        let defaults = makeDefaults()
        let permissions = StubPromptNotificationPermissionProvider(status: .denied)
        let coordinator = AppLifecyclePromptCoordinator(
            defaults: defaults,
            notificationPermissions: permissions,
            settingsOpener: RecordingPromptSettingsOpener()
        )

        await coordinator.recordForegroundOpenIfNeeded()
        await coordinator.recordForegroundOpenIfNeeded()

        #expect(defaults.integer(forKey: "appLifecyclePrompt.appOpenCount") == 1)
    }

    @Test("Notification prompt is not repeated for an open count already prompted")
    func notificationPromptDoesNotRepeatForSameOpenCount() async {
        let defaults = makeDefaults()
        defaults.set(4, forKey: "appLifecyclePrompt.appOpenCount")
        defaults.set(5, forKey: "appLifecyclePrompt.lastNotificationPromptOpenCount")
        let permissions = StubPromptNotificationPermissionProvider(status: .denied)
        let coordinator = AppLifecyclePromptCoordinator(
            defaults: defaults,
            notificationPermissions: permissions,
            settingsOpener: RecordingPromptSettingsOpener()
        )

        await coordinator.recordForegroundOpenIfNeeded()

        #expect(coordinator.activePrompt == nil)
    }

    @Test("Seventh open asks the system for a review directly, without a custom question")
    func seventhOpenRequestsSystemReviewDirectly() async {
        let defaults = makeDefaults()
        defaults.set(6, forKey: "appLifecyclePrompt.appOpenCount")
        let reviewRequests = ReviewRequestCounter()
        let coordinator = AppLifecyclePromptCoordinator(
            defaults: defaults,
            notificationPermissions: StubPromptNotificationPermissionProvider(status: .authorized),
            settingsOpener: RecordingPromptSettingsOpener(),
            requestReview: { reviewRequests.count += 1; return true }
        )

        await coordinator.recordForegroundOpenIfNeeded()

        #expect(reviewRequests.count == 1)
        #expect(coordinator.activePrompt == nil)
        #expect(defaults.bool(forKey: "appLifecyclePrompt.didCompleteReviewFlow") == true)
    }

    @Test("A review request that no active scene received is retried on a later open")
    func droppedReviewRequestIsNotMarkedComplete() async {
        let defaults = makeDefaults()
        defaults.set(6, forKey: "appLifecyclePrompt.appOpenCount")
        let coordinator = AppLifecyclePromptCoordinator(
            defaults: defaults,
            notificationPermissions: StubPromptNotificationPermissionProvider(status: .authorized),
            settingsOpener: RecordingPromptSettingsOpener(),
            requestReview: { false }
        )

        await coordinator.recordForegroundOpenIfNeeded()

        #expect(defaults.bool(forKey: "appLifecyclePrompt.didCompleteReviewFlow") == false)
    }

    @Test("Review flow is suppressed once it has already completed")
    func reviewFlowSuppressedAfterCompletion() async {
        let defaults = makeDefaults()
        defaults.set(6, forKey: "appLifecyclePrompt.appOpenCount")
        defaults.set(true, forKey: "appLifecyclePrompt.didCompleteReviewFlow")
        let reviewRequests = ReviewRequestCounter()
        let coordinator = AppLifecyclePromptCoordinator(
            defaults: defaults,
            notificationPermissions: StubPromptNotificationPermissionProvider(status: .authorized),
            settingsOpener: RecordingPromptSettingsOpener(),
            requestReview: { reviewRequests.count += 1; return true }
        )

        await coordinator.recordForegroundOpenIfNeeded()

        #expect(reviewRequests.count == 0)
        #expect(coordinator.activePrompt == nil)
    }

    @Test("Enabling notifications with an undetermined system status requests authorization")
    func enablingNotificationsRequestsAuthorizationWhenNotDetermined() async throws {
        let permissions = StubPromptNotificationPermissionProvider(status: .notDetermined)
        let coordinator = AppLifecyclePromptCoordinator(
            defaults: makeDefaults(),
            notificationPermissions: permissions,
            settingsOpener: RecordingPromptSettingsOpener()
        )

        coordinator.handleNotificationPromptChoice(shouldEnable: true)

        try await waitUntil { permissions.requestedOptions.isEmpty == false }
        #expect(coordinator.activePrompt == nil)
    }

    @Test("Enabling notifications when the system has denied them opens Settings instead of re-prompting")
    func enablingNotificationsOpensSettingsWhenDenied() async throws {
        let opener = RecordingPromptSettingsOpener()
        let permissions = StubPromptNotificationPermissionProvider(status: .denied)
        let coordinator = AppLifecyclePromptCoordinator(
            defaults: makeDefaults(),
            notificationPermissions: permissions,
            settingsOpener: opener
        )

        coordinator.handleNotificationPromptChoice(shouldEnable: true)

        try await waitUntil { opener.openedURLs.isEmpty == false }
        #expect(permissions.requestedOptions.isEmpty)
    }

    @Test("Declining the notification prompt neither requests authorization nor opens Settings")
    func decliningNotificationPromptTakesNoAction() async throws {
        let opener = RecordingPromptSettingsOpener()
        let permissions = StubPromptNotificationPermissionProvider(status: .denied)
        let coordinator = AppLifecyclePromptCoordinator(
            defaults: makeDefaults(),
            notificationPermissions: permissions,
            settingsOpener: opener
        )

        coordinator.handleNotificationPromptChoice(shouldEnable: false)

        // Give any stray async work a chance to run before asserting nothing happened.
        try await Task.sleep(for: .milliseconds(50))
        #expect(coordinator.activePrompt == nil)
        #expect(permissions.requestedOptions.isEmpty)
        #expect(opener.openedURLs.isEmpty)
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "AppLifecyclePromptCoordinatorTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let start = ContinuousClock.now
        while ContinuousClock.now - start < timeout {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Condition was not met before timeout")
    }
}

@MainActor
private final class StubPromptNotificationPermissionProvider: NotificationPermissionProviding {
    var status: UNAuthorizationStatus
    private(set) var requestedOptions: [UNAuthorizationOptions] = []

    init(status: UNAuthorizationStatus) {
        self.status = status
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        status
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        requestedOptions.append(options)
        status = .authorized
        return true
    }
}

@MainActor
private final class ReviewRequestCounter {
    var count = 0
}

@MainActor
private final class RecordingPromptSettingsOpener: SettingsOpening {
    private(set) var openedURLs: [URL] = []

    func open(_ url: URL) async -> Bool {
        openedURLs.append(url)
        return true
    }
}
