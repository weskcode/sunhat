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

    func clearAllNotificationData() async throws { clearCount += 1 }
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
