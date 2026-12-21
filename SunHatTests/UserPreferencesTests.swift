//
//  UserPreferencesTests.swift
//  SunHatTests
//
//  Covers the UserPreferences settings model: activity interest management,
//  quiet hours presentation, and timestamp bookkeeping.
//

import Foundation
import SwiftData
import Testing
@testable import SunHat

@MainActor
struct UserPreferencesTests {

    // MARK: - Defaults

    @Test("A new preferences object starts with no activity interests")
    func defaultsHaveNoInterests() {
        let preferences = UserPreferences()
        #expect(preferences.selectedActivityInterests.isEmpty)
    }

    @Test("Quiet hours are enabled by default with a five-notification daily cap")
    func defaultNotificationLimits() {
        let preferences = UserPreferences()
        #expect(preferences.quietHoursEnabled == true)
        #expect(preferences.maximumDailyNotifications == 5)
    }

    // MARK: - Activity interest management

    @Test("Adding an activity interest records it")
    func addInterest() {
        let preferences = UserPreferences()

        preferences.addActivityInterest(.gardening)

        #expect(preferences.hasActivityInterest(.gardening))
        #expect(preferences.selectedActivityInterests.count == 1)
    }

    @Test("Adding the same interest twice does not create duplicates")
    func addInterestIsIdempotent() {
        let preferences = UserPreferences()

        preferences.addActivityInterest(.gardening)
        preferences.addActivityInterest(.gardening)

        #expect(preferences.selectedActivityInterests.count == 1)
    }

    @Test("Removing an interest clears it")
    func removeInterest() {
        let preferences = UserPreferences()
        preferences.addActivityInterest(.cycling)

        preferences.removeActivityInterest(.cycling)

        #expect(preferences.hasActivityInterest(.cycling) == false)
        #expect(preferences.selectedActivityInterests.isEmpty)
    }

    @Test("Toggling flips an interest on and back off")
    func toggleInterest() {
        let preferences = UserPreferences()

        preferences.toggleActivityInterest(.hiking)
        #expect(preferences.hasActivityInterest(.hiking) == true)

        preferences.toggleActivityInterest(.hiking)
        #expect(preferences.hasActivityInterest(.hiking) == false)
    }

    @Test("Interests are stored by their raw string value")
    func interestsStoredAsRawValues() {
        let preferences = UserPreferences()

        preferences.addActivityInterest(.outdoorDining)

        #expect(preferences.selectedActivityInterests.contains(ActivityInterest.outdoorDining.rawValue))
    }

    // MARK: - Quiet hours description

    @Test("Quiet hours description shows a time range when enabled")
    func quietHoursDescriptionWhenEnabled() {
        let preferences = UserPreferences()
        preferences.quietHoursEnabled = true

        #expect(preferences.quietHoursDescription.contains("-"))
        #expect(preferences.quietHoursDescription != "Disabled")
    }

    @Test("Quiet hours description reads Disabled when turned off")
    func quietHoursDescriptionWhenDisabled() {
        let preferences = UserPreferences()
        preferences.quietHoursEnabled = false

        #expect(preferences.quietHoursDescription == String(localized: "Disabled", comment: "Quiet hours state when the user has turned them off"))
    }

    // MARK: - Quiet hours storage

    private func calendar(in identifier: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: identifier))
        return calendar
    }

    /// A row as an older build saved it: legacy dates only, no minutes.
    private func makeLegacyPreferences(
        start: (hour: Int, minute: Int),
        end: (hour: Int, minute: Int),
        savedWith calendar: Calendar
    ) throws -> UserPreferences {
        let preferences = UserPreferences()
        preferences.quietHoursStartMinutes = nil
        preferences.quietHoursEndMinutes = nil
        preferences.quietHoursStart = try #require(
            calendar.date(from: DateComponents(hour: start.hour, minute: start.minute))
        )
        preferences.quietHoursEnd = try #require(
            calendar.date(from: DateComponents(hour: end.hour, minute: end.minute))
        )
        return preferences
    }

    @Test("New preferences store quiet hours as 22:00 to 07:00 in minutes")
    func newPreferencesStoreDefaultMinutes() {
        let preferences = UserPreferences()

        #expect(preferences.quietHoursStartMinutes == 22 * 60)
        #expect(preferences.quietHoursEndMinutes == 7 * 60)
    }

    @Test("The minutes columns are optional with no default, so older rows read as nil")
    func minutesColumnsHaveNoSchemaDefault() throws {
        let entity = try #require(SunHatModelSchema.schema.entities.first { $0.name == "UserPreferences" })

        for name in ["quietHoursStartMinutes", "quietHoursEndMinutes"] {
            let attribute = try #require(entity.attributesByName[name])
            #expect(attribute.isOptional)
            #expect(attribute.defaultValue == nil)
        }
        // Control: the schema does report an inline default, so the checks above can fail.
        let dailyLimit = try #require(entity.attributesByName["maximumDailyNotifications"])
        #expect(dailyLimit.defaultValue as? Int == 5)
    }

    @Test("Stored minutes give the same window in every time zone")
    func storedMinutesIgnoreTimeZone() throws {
        let preferences = UserPreferences()
        preferences.quietHoursStartMinutes = 21 * 60 + 30
        preferences.quietHoursEndMinutes = 6 * 60 + 15

        for identifier in ["America/Denver", "Asia/Tokyo", "Asia/Kolkata", "Europe/London"] {
            let window = preferences.quietHoursWindow(calendar: try calendar(in: identifier))
            #expect(window.start == 21 * 60 + 30)
            #expect(window.end == 6 * 60 + 15)
        }
    }

    @Test("Legacy quiet hours convert to the clock times the user saved")
    func legacyQuietHoursConvertToSavedClockTimes() throws {
        let home = try calendar(in: "America/Denver")
        let preferences = try makeLegacyPreferences(start: (21, 30), end: (6, 15), savedWith: home)

        #expect(preferences.convertLegacyQuietHours(calendar: home))

        #expect(preferences.quietHoursStartMinutes == 21 * 60 + 30)
        #expect(preferences.quietHoursEndMinutes == 6 * 60 + 15)
    }

    @Test("A converted row is not converted again in another time zone")
    func conversionRunsOnlyOnce() throws {
        let home = try calendar(in: "America/Denver")
        let away = try calendar(in: "Asia/Tokyo")
        let preferences = try makeLegacyPreferences(start: (21, 30), end: (6, 15), savedWith: home)
        preferences.convertLegacyQuietHours(calendar: home)

        #expect(preferences.convertLegacyQuietHours(calendar: away) == false)

        #expect(preferences.quietHoursStartMinutes == 21 * 60 + 30)
        #expect(preferences.quietHoursEndMinutes == 6 * 60 + 15)
    }

    @Test("Conversion leaves minutes that are already stored unchanged")
    func conversionKeepsStoredMinutes() throws {
        let preferences = UserPreferences()
        preferences.quietHoursStartMinutes = 20 * 60
        preferences.quietHoursEndMinutes = 5 * 60 + 45

        #expect(preferences.convertLegacyQuietHours(calendar: try calendar(in: "Asia/Tokyo")) == false)

        #expect(preferences.quietHoursStartMinutes == 20 * 60)
        #expect(preferences.quietHoursEndMinutes == 5 * 60 + 45)
    }

    @Test("Launch conversion saves minutes for a legacy row and keeps other rows")
    func launchConversionPersistsMinutes() throws {
        let home = try calendar(in: "America/Denver")
        let schema = SunHatModelSchema.schema
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let context = ModelContext(container)
        let legacy = try makeLegacyPreferences(start: (21, 30), end: (6, 15), savedWith: home)
        let legacyID = legacy.id
        let current = UserPreferences()
        current.quietHoursStartMinutes = 20 * 60
        current.quietHoursEndMinutes = 5 * 60 + 45
        let currentID = current.id
        context.insert(legacy)
        context.insert(current)
        try context.save()

        try UserPreferences.convertLegacyQuietHours(in: context, calendar: home)

        #expect(context.hasChanges == false)
        let stored = try ModelContext(container).fetch(FetchDescriptor<UserPreferences>())
        let storedLegacy = try #require(stored.first { $0.id == legacyID })
        let storedCurrent = try #require(stored.first { $0.id == currentID })
        #expect(storedLegacy.quietHoursStartMinutes == 21 * 60 + 30)
        #expect(storedLegacy.quietHoursEndMinutes == 6 * 60 + 15)
        #expect(storedCurrent.quietHoursStartMinutes == 20 * 60)
        #expect(storedCurrent.quietHoursEndMinutes == 5 * 60 + 45)
    }

    @Test("Every minute of the day survives the trip through a picker date")
    func clockDateRoundTripsEveryMinute() throws {
        for identifier in ["America/Denver", "Asia/Tokyo", "Asia/Kolkata", "Europe/London"] {
            let calendar = try calendar(in: identifier)
            for minutes in 0..<(24 * 60) {
                let date = UserPreferences.clockDate(minutesAfterMidnight: minutes, calendar: calendar)
                #expect(UserPreferences.minutesAfterMidnight(of: date, calendar: calendar) == minutes)
            }
        }
    }

    @Test("Clock strings use two-digit 24-hour time")
    func clockStringFormat() {
        #expect(UserPreferences.clockString(minutesAfterMidnight: 22 * 60) == "22:00")
        #expect(UserPreferences.clockString(minutesAfterMidnight: 7 * 60) == "07:00")
        #expect(UserPreferences.clockString(minutesAfterMidnight: 6 * 60 + 5) == "06:05")
        #expect(UserPreferences.clockString(minutesAfterMidnight: 0) == "00:00")
    }

    // MARK: - Timestamp bookkeeping

    @Test("Updating the timestamp advances updatedAt")
    func updateTimestampAdvances() async throws {
        let preferences = UserPreferences()
        let original = preferences.updatedAt

        try await Task.sleep(for: .milliseconds(10))
        preferences.updateTimestamp()

        #expect(preferences.updatedAt > original)
    }

    @Test("Mutating activity interests refreshes the timestamp")
    func interestMutationRefreshesTimestamp() async throws {
        let preferences = UserPreferences()
        let original = preferences.updatedAt

        try await Task.sleep(for: .milliseconds(10))
        preferences.addActivityInterest(.sports)

        #expect(preferences.updatedAt > original)
    }
}
