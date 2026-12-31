//
//  ManualLocationDraftTests.swift
//  SunHatTests
//

import CoreLocation
import Testing
@testable import SunHat

@MainActor
struct ManualLocationDraftTests {
    private let provo = CLLocationCoordinate2D(latitude: 40.2338, longitude: -111.6585)
    private let denver = CLLocationCoordinate2D(latitude: 39.7392, longitude: -104.9903)

    @Test("An example's name never stays on the current location")
    func exampleNameIsReplaced() {
        var draft = ManualLocationDraft()
        draft.fill(name: "London", latitude: "51.5074", longitude: "-0.1278")

        draft.useCoordinate(provo)
        #expect(draft.name.isEmpty)
        #expect(draft.latitudeText == "40.233800")

        draft.applyPlaceName("Provo", for: provo)
        #expect(draft.name == "Provo")
    }

    @Test("A looked-up name is replaced after the user moves")
    func lookedUpNameIsReplaced() {
        var draft = ManualLocationDraft()
        draft.useCoordinate(provo)
        draft.applyPlaceName("Provo", for: provo)

        draft.useCoordinate(denver)
        #expect(draft.name.isEmpty)
    }

    @Test("A name the user typed is kept")
    func typedNameIsKept() {
        var draft = ManualLocationDraft()
        draft.name = "Cabin"
        draft.useCoordinate(provo)
        draft.applyPlaceName("Provo", for: provo)

        #expect(draft.name == "Cabin")
    }

    @Test("A late name is ignored after the coordinate changes")
    func lateNameIsIgnored() {
        var draft = ManualLocationDraft()
        draft.useCoordinate(provo)
        draft.latitudeText = "10"
        draft.applyPlaceName("Provo", for: provo)

        #expect(draft.name.isEmpty)
    }
}
