//
//  StoreQuarantineTests.swift
//  SunHatTests
//

import Foundation
import SwiftData
import Testing
@testable import SunHat

@MainActor
struct StoreQuarantineTests {
    private let schema = SunHatModelSchema.schema

    private func openStore(in directory: URL) throws -> ModelContainer {
        try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, url: directory.appendingPathComponent("default.store"), cloudKitDatabase: .none)
        ])
    }

    @Test("A quarantined store keeps recent reminders and large data, and leaves nothing behind")
    func quarantineKeepsEverything() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let live = root.appendingPathComponent("live", isDirectory: true)
        let crashed = root.appendingPathComponent("crashed", isDirectory: true)
        let quarantine = crashed.appendingPathComponent("Store Recovery/now", isDirectory: true)
        try files.createDirectory(at: live, withIntermediateDirectories: true)

        let largeData = Data(repeating: 7, count: 2_000_000)
        let container = try openStore(in: live)
        for index in 0..<20 {
            container.mainContext.insert(WeatherReminder(title: "Task \(index)"))
        }
        let large = WeatherReminder(title: "Large")
        large.customReminderData = largeData
        container.mainContext.insert(large)
        try container.mainContext.save()

        // Copying while the store is open keeps the write-ahead log, as a crash does.
        try withExtendedLifetime(container) {
            try files.copyItem(at: live, to: crashed)
        }
        #expect(files.fileExists(atPath: crashed.appendingPathComponent("default.store-wal").path))
        #expect(files.fileExists(atPath: crashed.appendingPathComponent(".default_SUPPORT").path))
        try Data().write(to: crashed.appendingPathComponent("unrelated.json"))

        try SunHatApp.moveStoreFiles(from: crashed, to: quarantine)

        #expect(Set(try files.contentsOfDirectory(atPath: crashed.path)) == ["Store Recovery", "unrelated.json"])
        let recovered = try openStore(in: quarantine)
        let reminders = try recovered.mainContext.fetch(FetchDescriptor<WeatherReminder>())
        #expect(reminders.count == 21)
        #expect(reminders.first { $0.title == "Large" }?.customReminderData == largeData)
    }

    @Test(
        "A move that fails partway puts every file back",
        arguments: ["default.store", "default.store-wal", "default.store-shm", ".default_SUPPORT"]
    )
    func failedMoveRestoresStore(blockedName: String) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let quarantine = root.appendingPathComponent("Store Recovery/now", isDirectory: true)
        try files.createDirectory(at: quarantine, withIntermediateDirectories: true)

        let names = ["default.store", "default.store-wal", "default.store-shm", ".default_SUPPORT"]
        for name in names {
            try Data(name.utf8).write(to: root.appendingPathComponent(name))
        }
        try Data("blocker".utf8).write(to: quarantine.appendingPathComponent(blockedName))

        #expect(throws: (any Error).self) {
            try SunHatApp.moveStoreFiles(from: root, to: quarantine)
        }

        for name in names {
            #expect(files.contents(atPath: root.appendingPathComponent(name).path) == Data(name.utf8))
        }
        #expect(try files.contentsOfDirectory(atPath: quarantine.path) == [blockedName])
    }
}
