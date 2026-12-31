//
//  WeatherHistoryDeletionTests.swift
//  SunHatTests
//

import Foundation
import SQLite3
import SwiftData
import Synchronization
import Testing
@testable import SunHat

@MainActor
struct WeatherHistoryDeletionTests {
    private let cutoff = Date().addingTimeInterval(-35 * 86400)

    @Test("Cleanup removes exactly the expired samples and their forecasts, linked to a location or not")
    func cleanupKeepsFreshSamples() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let place = LocationData(latitude: 40.71, longitude: -74.01, city: "New York")
        context.insert(place)
        let fresh = [insertSample(daysAgo: 1, in: context), insertSample(daysAgo: 34, location: place, in: context)]
        insertSample(daysAgo: 36, in: context)
        insertSample(daysAgo: 40, location: place, in: context)
        try context.save()
        let expectedChildren = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, Set($0.forecastDays.map(\.id))) })

        let removed = try await makeStore(container).cleanup(olderThan: cutoff)

        #expect(removed == 2)
        let reader = ModelContext(container)
        let kept = try reader.fetch(FetchDescriptor<WeatherData>())
        #expect(Dictionary(uniqueKeysWithValues: kept.map { ($0.id, Set($0.forecastDays.map(\.id))) }) == expectedChildren)
        #expect(kept.compactMap(\.location).map(\.id) == [place.id])
        #expect(try reader.fetchCount(FetchDescriptor<ForecastDay>()) == 4)
        #expect(try reader.fetchCount(FetchDescriptor<LocationData>()) == 1)
    }

    @Test("Cleanup removes forecasts without a sample even when no sample is expired")
    func cleanupRemovesOrphans() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        insertSample(daysAgo: 1, in: context)
        context.insert(ForecastDay(date: Date(), highTemperature: 80, lowTemperature: 60))
        try context.save()

        let removed = try await makeStore(container).cleanup(olderThan: cutoff)

        #expect(removed == 0)
        let reader = ModelContext(container)
        #expect(try reader.fetchCount(FetchDescriptor<WeatherData>()) == 1)
        #expect(try reader.fetchCount(FetchDescriptor<ForecastDay>()) == 2)
        #expect(try reader.fetchCount(FetchDescriptor<ForecastDay>(predicate: #Predicate { $0.weatherData == nil })) == 0)
    }

    @Test("Removing all history leaves no sample and no forecast, and keeps the location")
    func removeAllEmptiesHistory() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let place = LocationData(latitude: 40.71, longitude: -74.01, city: "New York")
        context.insert(place)
        insertSample(daysAgo: 1, in: context)
        insertSample(daysAgo: 2, location: place, in: context)
        context.insert(ForecastDay(date: Date(), highTemperature: 80, lowTemperature: 60))
        try context.save()

        try await makeStore(container).removeAll(generation: 1)

        let reader = ModelContext(container)
        #expect(try reader.fetchCount(FetchDescriptor<WeatherData>()) == 0)
        #expect(try reader.fetchCount(FetchDescriptor<ForecastDay>()) == 0)
        #expect(try reader.fetchCount(FetchDescriptor<LocationData>()) == 1)
    }

    @Test("Cleanup and delete-all remove history in the store, not object by object")
    func historyIsNotDeletedByObject() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        insertSample(daysAgo: 1, in: context)
        insertSample(daysAgo: 40, in: context)
        context.insert(WeatherReminder(title: "Water plants"))
        try context.save()
        let deletions = DeletedEntityLog()
        let observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) {
            deletions.record($0)
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let viewModel = makeViewModel(context: context, cleaner: CountingPrivacyCleaner())

        let removed = try await makeStore(container).cleanup(olderThan: cutoff)
        await viewModel.deleteAllUserData()

        #expect(removed == 1)
        #expect(viewModel.errorMessage == nil)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<WeatherData>()) == 0)
        let deletedByObject = deletions.entityNames(in: container)
        #expect(deletedByObject.contains("WeatherReminder"))
        #expect(deletedByObject.isDisjoint(with: ["WeatherData", "ForecastDay"]))
    }

    @Test("A failed delete-all reports the error, keeps the reminders, and finishes on the next try")
    func failedDeleteAllCanBeRetried() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("history.store")
        let container = try makeContainer(url: url)
        let context = container.mainContext
        context.insert(WeatherReminder(title: "Water plants"))
        insertSample(daysAgo: 1, in: context)
        try context.save()
        let cleaner = CountingPrivacyCleaner()
        let viewModel = makeViewModel(context: context, cleaner: cleaner)

        try execute("CREATE TRIGGER block_forecasts BEFORE DELETE ON ZFORECASTDAY BEGIN SELECT RAISE(ABORT, 'blocked'); END", at: url)
        await viewModel.deleteAllUserData()

        #expect(viewModel.errorMessage?.isEmpty == false)
        #expect(viewModel.statusMessage.isEmpty)
        #expect(cleaner.clearCount == 0)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<WeatherReminder>()) == 1)

        try execute("DROP TRIGGER block_forecasts", at: url)
        viewModel.deleteConfirmationText = "DELETE"
        await viewModel.deleteAllUserData()

        #expect(viewModel.errorMessage == nil)
        #expect(!viewModel.statusMessage.isEmpty)
        let reader = ModelContext(container)
        #expect(try reader.fetchCount(FetchDescriptor<WeatherReminder>()) == 0)
        #expect(try reader.fetchCount(FetchDescriptor<WeatherData>()) == 0)
        #expect(try reader.fetchCount(FetchDescriptor<ForecastDay>()) == 0)
    }

    @Test("A delete-all that fails after marking the reminders leaves no pending delete behind")
    func failedDeleteAllRollsBack() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).store")
        let container = try makeContainer(url: url)
        let context = container.mainContext
        context.insert(WeatherReminder(title: "Water plants"))
        try context.save()
        let viewModel = makeViewModel(context: context, cleaner: CountingPrivacyCleaner())

        try execute("ALTER TABLE ZLOCATIONHISTORY RENAME TO ZBLOCKED", at: url)
        await viewModel.deleteAllUserData()

        #expect(viewModel.errorMessage?.isEmpty == false)
        #expect(!context.hasChanges)
        try context.save()
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<WeatherReminder>()) == 1)
    }

    @Test("A failure after the delete is saved keeps what another task added meanwhile")
    func lateFailureKeepsUnrelatedChanges() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        context.insert(WeatherReminder(title: "Water plants"))
        try context.save()
        let added = LocationData(latitude: 40.71, longitude: -74.01, city: "New York")
        let cleaner = CountingPrivacyCleaner {
            context.insert(added)
            throw CocoaError(.featureUnsupported)
        }
        let viewModel = makeViewModel(context: context, cleaner: cleaner)

        await viewModel.deleteAllUserData()
        try context.save()

        #expect(viewModel.errorMessage?.isEmpty == false)
        let reader = ModelContext(container)
        #expect(try reader.fetch(FetchDescriptor<LocationData>()).map(\.city) == ["New York"])
        #expect(try reader.fetchCount(FetchDescriptor<WeatherReminder>()) == 0)
    }

    @Test("A failed cleanup leaves no delete for the next recorded sample to commit")
    func failedCleanupIsNotCommittedLater() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).store")
        let container = try makeContainer(url: url)
        let context = container.mainContext
        let place = LocationData(latitude: 40.71, longitude: -74.01, city: "New York")
        context.insert(place)
        insertSample(daysAgo: 40, location: place, in: context)
        try context.save()
        let store = await makeStore(container)

        try execute(failingTrigger("DELETE ON ZWEATHERDATA"), at: url)
        await #expect(throws: (any Error).self) { try await store.cleanup(olderThan: cutoff) }
        try execute("DROP TRIGGER fail_write", at: url)
        let recorded = try await recordSample(latitude: 10, in: store)

        #expect(recorded)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<WeatherData>()) == 2)
    }

    @Test("A sample that failed to save is not stored by a later save")
    func failedSampleIsNotCommittedLater() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).store")
        let container = try makeContainer(url: url)
        let store = await makeStore(container)

        try execute(failingTrigger("INSERT ON ZWEATHERDATA"), at: url)
        await #expect(throws: (any Error).self) { try await recordSample(latitude: 10, in: store) }
        try execute("DROP TRIGGER fail_write", at: url)
        try await recordSample(latitude: 20, in: store)

        #expect(try ModelContext(container).fetch(FetchDescriptor<WeatherData>()).map(\.locationLatitude) == [20])
    }

    @Test("A failed delete-all keeps an edit that was not saved when it started")
    func failedDeleteAllKeepsPendingEdit() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).store")
        let container = try makeContainer(url: url)
        let context = container.mainContext
        context.autosaveEnabled = false
        let place = LocationData(latitude: 40.71, longitude: -74.01, city: "New York")
        context.insert(place)
        insertSample(daysAgo: 1, location: place, in: context)
        try context.save()
        let viewModel = makeViewModel(context: context, cleaner: CountingPrivacyCleaner())
        context.insert(WeatherReminder(title: "Water plants"))

        try execute(failingTrigger("DELETE ON ZWEATHERDATA"), at: url)
        await viewModel.deleteAllUserData()

        #expect(viewModel.errorMessage?.isEmpty == false)
        #expect(!context.hasChanges)
        let reader = ModelContext(container)
        #expect(try reader.fetch(FetchDescriptor<WeatherReminder>()).map(\.title) == ["Water plants"])
        #expect(try reader.fetchCount(FetchDescriptor<WeatherData>()) == 1)
    }

    @Test("Delete-all changes nothing when the edits before it cannot be saved")
    func unsavablePendingEditStaysPending() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).store")
        let container = try makeContainer(url: url)
        let context = container.mainContext
        context.autosaveEnabled = false
        insertSample(daysAgo: 1, in: context)
        try context.save()
        let viewModel = makeViewModel(context: context, cleaner: CountingPrivacyCleaner())
        context.insert(WeatherReminder(title: "Water plants"))

        try execute(failingTrigger("INSERT ON ZWEATHERREMINDER"), at: url)
        await viewModel.deleteAllUserData()
        try execute("DROP TRIGGER fail_write", at: url)

        #expect(viewModel.errorMessage?.isEmpty == false)
        try context.save()
        let reader = ModelContext(container)
        #expect(try reader.fetchCount(FetchDescriptor<WeatherReminder>()) == 1)
        #expect(try reader.fetchCount(FetchDescriptor<WeatherData>()) == 1)
    }

    @Test("Cleanup keeps a sample that is exactly at the cutoff")
    func cleanupKeepsSampleAtCutoff() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let place = LocationData(latitude: 40.71, longitude: -74.01, city: "New York")
        context.insert(place)
        for location in [nil, place] {
            insertSample(daysAgo: 0, location: location, in: context).timestamp = cutoff
            insertSample(daysAgo: 0, location: location, in: context).timestamp = cutoff.addingTimeInterval(-1)
        }
        try context.save()

        let removed = try await makeStore(container).cleanup(olderThan: cutoff)

        #expect(removed == 2)
        #expect(try ModelContext(container).fetch(FetchDescriptor<WeatherData>()).map(\.timestamp) == [cutoff, cutoff])
    }

    @Test("A context that already loaded the history sees it gone after the store removes it")
    func loadedContextSeesRemoval() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let place = LocationData(latitude: 40.71, longitude: -74.01, city: "New York")
        context.insert(place)
        insertSample(daysAgo: 1, in: context)
        insertSample(daysAgo: 2, location: place, in: context)
        try context.save()
        let loaded = try context.fetch(FetchDescriptor<WeatherData>())
        try #require(loaded.count == 2)

        try await makeStore(container).removeAll(generation: 1)

        #expect(try context.fetch(FetchDescriptor<WeatherData>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<ForecastDay>()).isEmpty)
        place.city = "Boston"
        try context.save()
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<WeatherData>()) == 0)
        withExtendedLifetime(loaded) {}
    }

    private func makeContainer(url: URL? = nil) throws -> ModelContainer {
        let schema = SunHatModelSchema.schema
        let configuration = url.map { ModelConfiguration(schema: schema, url: $0, cloudKitDatabase: .none) }
            ?? ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func makeViewModel(context: ModelContext, cleaner: CountingPrivacyCleaner) -> DataPrivacyViewModel {
        let defaults = UserDefaults(suiteName: "WeatherHistoryDeletionTests.\(UUID().uuidString)")!
        let viewModel = DataPrivacyViewModel(
            locationPermissionManager: LocationPermissionManager(userDefaults: defaults),
            notificationDataCleaner: cleaner,
            runtimeDataCleaner: cleaner
        )
        viewModel.configure(modelContext: context)
        viewModel.deleteConfirmationText = "DELETE"
        return viewModel
    }

    private func makeStore(_ container: ModelContainer) async -> WeatherHistoryStore {
        await Task.detached { WeatherHistoryStore(modelContainer: container) }.value
    }

    @discardableResult
    private func recordSample(latitude: Double, in store: WeatherHistoryStore) async throws -> Bool {
        let sample = WeatherDataDTO(
            temperature: 72, feelsLike: 74, humidity: 60, dewPoint: 55,
            pressure: 30, visibility: 10, uvIndex: 5, cloudCover: 30,
            windSpeed: 10, windDirection: 180, precipitationAmount: 0,
            precipitationType: .none, weatherCondition: .clear,
            dataSource: .appleWeatherKit, accuracy: .high, forecast: []
        )
        return try await store.recordSample(
            sample, id: UUID(), latitude: latitude, longitude: 10, at: Date(), dedupeInterval: 60, generation: 0
        )
    }

    /// Writes to a missing table, so the save throws. `RAISE(ABORT)` makes Core Data stop the process.
    private func failingTrigger(_ event: String) -> String {
        "CREATE TRIGGER fail_write BEFORE \(event) BEGIN INSERT INTO MISSING VALUES (1); END"
    }

    @discardableResult
    private func insertSample(daysAgo: Double, location: LocationData? = nil, in context: ModelContext) -> WeatherData {
        let sample = WeatherData(temperature: 70, feelsLike: 70, humidity: 50, location: location)
        sample.timestamp = Date().addingTimeInterval(-daysAgo * 86400)
        sample.forecastDays = (0..<2).map {
            ForecastDay(date: Date().addingTimeInterval(Double($0) * 86400), highTemperature: 75, lowTemperature: 60)
        }
        context.insert(sample)
        return sample
    }

    private func execute(_ sql: String, at url: URL) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    }
}

@MainActor
private final class CountingPrivacyCleaner: NotificationDataClearing, PrivacyRuntimeDataClearing {
    private(set) var clearCount = 0
    private let onClearNotifications: () throws -> Void

    init(onClearNotifications: @escaping () throws -> Void = {}) {
        self.onClearNotifications = onClearNotifications
    }

    func clearAllNotificationData() async throws {
        clearCount += 1
        try onClearNotifications()
    }
    func clearPrivacyRuntimeData() async { clearCount += 1 }
}

/// Entity names of the objects that contexts report as deleted when they save.
private final class DeletedEntityLog: Sendable {
    private let names = Mutex<[ObjectIdentifier: Set<String>]>([:])

    func record(_ notification: Notification) {
        guard let context = notification.object as? ModelContext else { return }
        let key = ModelContext.NotificationKey.deletedIdentifiers.rawValue
        let deleted = notification.userInfo?[key] as? [PersistentIdentifier] ?? []
        let container = ObjectIdentifier(context.container)
        let entities = Set(deleted.map(\.entityName))
        names.withLock { $0[container, default: []].formUnion(entities) }
    }

    func entityNames(in container: ModelContainer) -> Set<String> {
        let key = ObjectIdentifier(container)
        return names.withLock { $0[key] ?? [] }
    }
}
