//
//  LocationDisplayFormatterTests.swift
//  SunHatTests
//
//  Created by Wesley Keetch on 6/3/26.
//

import CoreLocation
import Foundation
import Testing
@testable import SunHat

@MainActor
struct LocationDisplayFormatterTests {
    @Test("Neighborhood is preferred over city for current location display")
    func neighborhoodDisplayName() {
        let displayName = LocationDisplayFormatter.displayName(
            neighborhood: "Capitol Hill",
            city: "Seattle",
            administrativeArea: "WA"
        )

        #expect(displayName == "Capitol Hill")
    }

    @Test("City is used when no neighborhood is available")
    func cityDisplayName() {
        let displayName = LocationDisplayFormatter.displayName(
            neighborhood: nil,
            city: "Portland",
            administrativeArea: "OR"
        )

        #expect(displayName == "Portland")
    }

    @Test("Exact manual address is reduced to city")
    func exactManualAddressIsReduced() {
        let displayName = LocationDisplayFormatter.privacyPreservingName(
            from: "123 Main Street, Denver, CO"
        )

        #expect(displayName == "Denver")
    }

    @Test("Coordinate display is reduced to current location")
    func coordinateDisplayIsReduced() {
        let displayName = LocationDisplayFormatter.privacyPreservingName(
            from: "Current Location (37.77, -122.42)"
        )

        #expect(displayName == String(localized: "Current Location", comment: "Displayed in place of an exact location when using GPS"))
    }

    @Test("A failed lookup gives no place name, so a label is never saved as one")
    func failedLookupHasNoPlaceName() async {
        let nowhere = CLLocation(latitude: 200, longitude: 400)

        #expect(await LocationDisplayFormatter.placeName(for: nowhere) == nil)
        #expect(
            await LocationDisplayFormatter.reverseGeocodedName(for: nowhere)
                == String(localized: "Current Location", comment: "Displayed in place of an exact location when using GPS")
        )
    }
}
