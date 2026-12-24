//
//  LocationDisplayFormatter.swift
//  SunHat
//
//  Created by Wesley Keetch on 6/3/26.
//

import CoreLocation
import Foundation
import MapKit

enum LocationDisplayFormatter {
    private static var currentLocationLabel: String {
        String(localized: "Current Location", comment: "Displayed in place of an exact location when using GPS")
    }

    /// The last resolved name, keyed by the coordinate rounded to about 1 km, so
    /// repeated refreshes at the same place skip the geocoding network call.
    private static var lastGeocodedName: (key: String, name: String)?
    /// Bumped on clear, so a lookup in flight during a privacy reset is not cached.
    private static var cacheEpoch = 0

    static func clearCachedNames() {
        cacheEpoch += 1
        lastGeocodedName = nil
    }

    static func reverseGeocodedName(for location: CLLocation) async -> String {
        await placeName(for: location) ?? currentLocationLabel
    }

    /// The place name, or `nil` when the lookup fails or finds only an exact address.
    static func placeName(for location: CLLocation) async -> String? {
        let key = String(format: "%.2f,%.2f", location.coordinate.latitude, location.coordinate.longitude)
        if let lastGeocodedName, lastGeocodedName.key == key {
            return lastGeocodedName.name
        }

        guard let request = MKReverseGeocodingRequest(location: location) else {
            return nil
        }

        let epoch = cacheEpoch
        do {
            let mapItems = try await request.mapItems
            guard let name = mapItems.compactMap(displayName(from:)).first(where: { $0 != currentLocationLabel }) else {
                return nil
            }
            if epoch == cacheEpoch {
                lastGeocodedName = (key, name)
            }
            return name
        } catch {
            return nil
        }
    }

    static func displayName(from mapItem: MKMapItem) -> String? {
        if let cityName = cleaned(mapItem.addressRepresentations?.cityName) {
            return cityName
        }

        if let contextualCity = cleaned(mapItem.addressRepresentations?.cityWithContext) {
            return privacyPreservingName(from: contextualCity)
        }

        if let shortAddress = cleaned(mapItem.address?.shortAddress) {
            return privacyPreservingName(from: shortAddress)
        }

        return nil
    }

    static func displayName(
        neighborhood: String?,
        city: String?,
        administrativeArea: String?
    ) -> String {
        let cleanNeighborhood = cleaned(neighborhood)
        let cleanCity = cleaned(city)

        if let cleanNeighborhood,
           cleanNeighborhood.localizedCaseInsensitiveCompare(cleanCity ?? "") != .orderedSame {
            return cleanNeighborhood
        }

        if let cleanCity {
            return cleanCity
        }

        return cleaned(administrativeArea) ?? currentLocationLabel
    }

    static func privacyPreservingName(from rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return currentLocationLabel
        }

        if trimmed.localizedCaseInsensitiveContains("current location") {
            return currentLocationLabel
        }

        let components = trimmed
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !components.isEmpty else {
            return currentLocationLabel
        }

        if components.count == 1 {
            return looksLikeExactAddress(components[0]) ? currentLocationLabel : components[0]
        }

        if looksLikeExactAddress(components[0]) {
            return components.dropFirst().first ?? currentLocationLabel
        }

        return components[0]
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let value else {
            return nil
        }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func looksLikeExactAddress(_ value: String) -> Bool {
        let lowercased = value.lowercased()
        let streetMarkers = [
            " street", " st", " avenue", " ave", " boulevard", " blvd",
            " road", " rd", " drive", " dr", " lane", " ln",
            " court", " ct", " circle", " cir", " place", " pl",
            " way", " terrace", " ter"
        ]

        if value.rangeOfCharacter(from: .decimalDigits) != nil {
            return true
        }

        return streetMarkers.contains { marker in
            lowercased.hasSuffix(marker) || lowercased.contains("\(marker) ")
        }
    }
}
