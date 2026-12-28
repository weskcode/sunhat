//
//  WeatherResponseCache.swift
//  SunHat
//

import CoreLocation
import Foundation

/// The latest provider response per place, shared by every WeatherKit caller so
/// trigger evaluation can reuse a fetch the weather service just made.
actor WeatherResponseCache {
    static let shared = WeatherResponseCache()

    private static let retention: TimeInterval = 60 * 60

    private var entries: [String: (fetchedAt: Date, dto: WeatherDataDTO)] = [:]
    /// Bumped by `removeAll`, so a fetch that started before a privacy reset
    /// cannot write its response back afterward.
    private(set) var epoch = 0

    /// Stores the response unless `removeAll` ran after `epoch` was read.
    func store(_ dto: WeatherDataDTO, for location: CLLocation, at fetchedAt: Date = Date(), epoch: Int? = nil) {
        if let epoch, epoch != self.epoch { return }
        entries = entries.filter { fetchedAt.timeIntervalSince($0.value.fetchedAt) <= Self.retention }
        entries[Self.key(for: location)] = (fetchedAt, dto)
    }

    func dto(for location: CLLocation, maxAge: TimeInterval, now: Date = Date()) -> WeatherDataDTO? {
        entry(for: location, maxAge: maxAge, now: now)?.dto
    }

    func entry(for location: CLLocation, maxAge: TimeInterval, now: Date = Date()) -> (fetchedAt: Date, dto: WeatherDataDTO)? {
        guard let entry = entries[Self.key(for: location)] else { return nil }
        let age = now.timeIntervalSince(entry.fetchedAt)
        guard age >= 0, age < maxAge else { return nil }
        return entry
    }

    func removeAll() {
        epoch += 1
        entries.removeAll()
    }

    nonisolated static func key(for location: CLLocation) -> String {
        String(format: "%.2f,%.2f", location.coordinate.latitude, location.coordinate.longitude)
    }
}
