//
//  SettingsViewModelQuietHoursTests.swift
//  SunHatTests
//

import Foundation
import SwiftData
import Testing
@preconcurrency import UserNotifications
@testable import SunHat

@MainActor
struct SettingsViewModelQuietHoursTests {
    @Test("Settings shows the stored quiet-hours window")
    func settingsLoadsStoredWindow() throws {
        let container = try makeContainer()
        try insertPreferences(startMinutes: 21 * 60 + 30, endMinutes: 6 * 60 + 15, in: container)
        let viewModel = makeViewModel()

        viewModel.configure(modelContext: ModelContext(container))

        #expect(viewModel.quietHoursStartMinutes == 21 * 60 + 30)
        #expect(viewModel.quietHoursEndMinutes == 6 * 60 + 15)
        #expect(UserPreferences.minutesAfterMidnight(of: viewModel.quietHoursStart) == 21 * 60 + 30)
        #expect(UserPreferences.minutesAfterMidnight(of: viewModel.quietHoursEnd) == 6 * 60 + 15)
    }

    @Test("A time picked in Settings is saved as minutes after midnight")
    func pickedTimeIsSavedAsMinutes() throws {
        let container = try makeContainer()
        try insertPreferences(startMinutes: 21 * 60 + 30, endMinutes: 6 * 60 + 15, in: container)
        let viewModel = makeViewModel()
        viewModel.configure(modelContext: ModelContext(container))

        viewModel.quietHoursEnd = UserPreferences.clockDate(minutesAfterMidnight: 6 * 60 + 45)
        viewModel.handleQuietHoursChange()

        let stored = try #require(try ModelContext(container).fetch(FetchDescriptor<UserPreferences>()).first)
        #expect(stored.quietHoursStartMinutes == 21 * 60 + 30)
        #expect(stored.quietHoursEndMinutes == 6 * 60 + 45)
    }

    @Test("Settings converts a row that has no minutes when it saves")
    func savingWritesMinutesForLegacyRow() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let preferences = UserPreferences()
        preferences.quietHoursStartMinutes = nil
        preferences.quietHoursEndMinutes = nil
        preferences.quietHoursStart = try #require(Calendar.current.date(from: DateComponents(hour: 21, minute: 30)))
        preferences.quietHoursEnd = try #require(Calendar.current.date(from: DateComponents(hour: 6, minute: 15)))
        context.insert(preferences)
        try context.save()
        let viewModel = makeViewModel()
        viewModel.configure(modelContext: ModelContext(container))

        #expect(viewModel.quietHoursStartMinutes == 21 * 60 + 30)
        #expect(viewModel.quietHoursEndMinutes == 6 * 60 + 15)
        viewModel.handleQuietHoursChange()

        let stored = try #require(try ModelContext(container).fetch(FetchDescriptor<UserPreferences>()).first)
        #expect(stored.quietHoursStartMinutes == 21 * 60 + 30)
        #expect(stored.quietHoursEndMinutes == 6 * 60 + 15)
    }

    @Test("Reset restores quiet hours to 22:00 to 07:00")
    func resetRestoresDefaultWindow() throws {
        let container = try makeContainer()
        try insertPreferences(startMinutes: 21 * 60 + 30, endMinutes: 6 * 60 + 15, in: container)
        let viewModel = makeViewModel()
        viewModel.configure(modelContext: ModelContext(container))
        // Reset also rewrites the saved appearance, which the host app shares.
        let savedAppearance = UserDefaults.standard.object(forKey: AppearanceMode.defaultsKey)
        defer { UserDefaults.standard.set(savedAppearance, forKey: AppearanceMode.defaultsKey) }

        viewModel.resetAllSettings()

        #expect(viewModel.quietHoursStartMinutes == 22 * 60)
        #expect(viewModel.quietHoursEndMinutes == 7 * 60)
        let stored = try #require(try ModelContext(container).fetch(FetchDescriptor<UserPreferences>()).first)
        #expect(stored.quietHoursStartMinutes == 22 * 60)
        #expect(stored.quietHoursEndMinutes == 7 * 60)
    }

    // MARK: - Helpers

    private func makeViewModel() -> SettingsViewModel {
        SettingsViewModel(notificationPermissions: UndeterminedNotificationPermissions())
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = SunHatModelSchema.schema
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func insertPreferences(startMinutes: Int, endMinutes: Int, in container: ModelContainer) throws {
        let context = ModelContext(container)
        let preferences = UserPreferences()
        preferences.quietHoursStartMinutes = startMinutes
        preferences.quietHoursEndMinutes = endMinutes
        context.insert(preferences)
        try context.save()
    }
}

@MainActor
private final class UndeterminedNotificationPermissions: NotificationPermissionProviding {
    func authorizationStatus() async -> UNAuthorizationStatus {
        .notDetermined
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        false
    }
}
