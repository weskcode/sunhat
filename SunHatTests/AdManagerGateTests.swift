//
//  AdManagerGateTests.swift
//  SunHatTests
//
//  Covers the gate every banner slot actually reads — AdManager's decision to
//  start the Google Mobile Ads SDK — using the manager's injection seam so no
//  real SDK call is made. The pure timing rules live in
//  AdActivationPolicyTests; this pins the wiring around them, including the
//  consent gate's fail-closed default.
//

import Foundation
import Testing
import UserMessagingPlatform
@testable import SunHat

@MainActor
private final class StubTrackingAuthorizer: TrackingAuthorizing {
    var statusKind: TrackingStatusKind
    private(set) var requestCount = 0
    var onRequest: (() -> Void)?

    init(statusKind: TrackingStatusKind) {
        self.statusKind = statusKind
    }

    func requestAuthorization() async {
        requestCount += 1
        onRequest?()
        statusKind = .denied
    }
}

@MainActor
@Suite(.serialized)
struct AdManagerGateTests {

    private static let suiteName = "AdManagerGateTests"

    private func makeManager(
        appOpenCount: Int,
        trackingStatus: TrackingStatusKind = .denied,
        consentUpdateDelayMilliseconds: UInt64 = 0,
        canRequestAds: Bool = true
    ) -> (AdManager, StubTrackingAuthorizer, Box) {
        let box = Box()
        box.canRequestAds = canRequestAds
        return makeManager(appOpenCount: appOpenCount, trackingStatus: trackingStatus, consentUpdateDelayMilliseconds: consentUpdateDelayMilliseconds, box: box)
    }

    private func makeManager(
        appOpenCount: Int,
        trackingStatus: TrackingStatusKind,
        consentUpdateDelayMilliseconds: UInt64,
        box: Box
    ) -> (AdManager, StubTrackingAuthorizer, Box) {
        let defaults = UserDefaults(suiteName: Self.suiteName)!
        defaults.removePersistentDomain(forName: Self.suiteName)
        defaults.set(appOpenCount, forKey: "appLifecyclePrompt.appOpenCount")

        let tracking = StubTrackingAuthorizer(statusKind: trackingStatus)
        tracking.onRequest = { box.events.append("tracking") }
        let manager = AdManager(
            userDefaults: defaults,
            tracking: tracking,
            startSDK: {
                box.events.append("sdkStart")
                box.startCount += 1
            },
            requestConsentInfoUpdate: { _ in
                // A small delay proves the SDK start genuinely awaits this
                // rather than the two happening to record in call order.
                if consentUpdateDelayMilliseconds > 0 {
                    try? await Task.sleep(for: .milliseconds(consentUpdateDelayMilliseconds))
                }
                box.events.append("consentUpdate")
            },
            canRequestAds: { box.canRequestAds }
        )
        return (manager, tracking, box)
    }

    final class Box {
        var canRequestAds = true
        var startCount = 0
        var events: [String] = []
    }

    /// Polls instead of assuming one yield: evaluateActivation commits its
    /// work inside an unstructured Task.
    private func settle(_ condition: () -> Bool, attempts: Int = 50) async {
        for _ in 0..<attempts {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("A subscriber never starts the ad SDK and never shows a slot")
    func subscriberNeverStartsSDK() async {
        let (manager, _, box) = makeManager(appOpenCount: 5)
        StoreManager.shared.overrideEntitlementStateForTesting(.active)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { box.startCount > 0 }

        #expect(box.startCount == 0)
        #expect(!manager.isStarted)
        #expect(!manager.shouldShowAdSlots)
    }

    @Test("Unresolved entitlement fails closed — no SDK start, no slot")
    func unknownEntitlementFailsClosed() async {
        let (manager, _, box) = makeManager(appOpenCount: 5)
        StoreManager.shared.overrideEntitlementStateForTesting(.unknown)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { box.startCount > 0 }

        #expect(box.startCount == 0)
        #expect(!manager.shouldShowAdSlots)
    }

    @Test("A non-subscriber starts the SDK exactly once across repeated evaluations")
    func nonSubscriberStartsSDKOnce() async {
        let (manager, _, box) = makeManager(appOpenCount: 5)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { manager.isStarted }
        manager.sceneDidChange(active: true)
        manager.evaluateActivation()
        await settle { box.startCount > 1 }

        #expect(box.startCount == 1)
        #expect(manager.isStarted)
    }

    @Test("The SDK stays off while consent does not allow ad requests")
    func sdkWaitsForConsent() async {
        let (manager, _, box) = makeManager(appOpenCount: 5, canRequestAds: false)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { box.events.contains("consentUpdate") }
        await settle { box.startCount > 0 }

        #expect(box.events.contains("consentUpdate"))
        #expect(box.startCount == 0)
        #expect(!manager.isStarted)
    }

    @Test("The SDK starts on a later foreground once consent allows ad requests")
    func sdkStartsWhenConsentArrivesLater() async {
        let (manager, _, box) = makeManager(appOpenCount: 5, canRequestAds: false)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { box.events.contains("consentUpdate") }
        await settle { box.startCount > 0 }
        #expect(box.startCount == 0)

        box.canRequestAds = true
        manager.sceneDidChange(active: false)
        manager.sceneDidChange(active: true)
        await settle { manager.isStarted }

        #expect(box.startCount == 1)
        #expect(manager.isStarted)
    }

    @Test("A stale free-tier cache cannot start ads or tracking before StoreKit resolves")
    func staleFreeCacheDoesNotStartAds() async throws {
        let (manager, tracking, box) = makeManager(appOpenCount: 5, trackingStatus: .notDetermined)
        let defaults = try #require(UserDefaults(suiteName: Self.suiteName))
        defaults.set(AdFreeEntitlementState.notEntitled.rawValue, forKey: StoreManager.cachedEntitlementStateKey)
        StoreManager.shared.overrideEntitlementStateForTesting(.unknown)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { !box.events.isEmpty || tracking.requestCount > 0 }

        #expect(box.events.isEmpty)
        #expect(tracking.requestCount == 0)
        #expect(!manager.shouldShowAdSlots)
    }

    @Test("Queued tracking requests stop when entitlement changes before execution",
          arguments: [AdFreeEntitlementState.active, .unknown])
    func queuedTrackingRespectsCurrentEntitlement(_ entitlement: AdFreeEntitlementState) async {
        let (manager, tracking, box) = makeManager(appOpenCount: 5, trackingStatus: .notDetermined)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        StoreManager.shared.overrideEntitlementStateForTesting(entitlement)
        await settle { tracking.requestCount > 0 || !box.events.isEmpty }

        #expect(tracking.requestCount == 0)
        #expect(box.events.isEmpty)
        #expect(!manager.shouldShowAdSlots)
    }

    @Test("Subscribing suppresses slots and foreground consent work after SDK startup")
    func subscribingStopsAdWork() async {
        let (manager, _, box) = makeManager(appOpenCount: 5)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }
        manager.sceneDidChange(active: true)
        await settle { manager.isStarted }
        #expect(manager.isStarted)

        StoreManager.shared.overrideEntitlementStateForTesting(.active)
        let before = box.events.count
        manager.sceneDidChange(active: false)
        manager.sceneDidChange(active: true)
        await settle { box.events.count > before }

        #expect(!manager.shouldShowAdSlots)
        #expect(box.events.count == before)
        #expect(box.startCount == 1)
    }

    @Test("A started SDK still shows no slots while consent blocks ads")
    func consentGateSuppressesSlots() async {
        let (manager, _, _) = makeManager(appOpenCount: 5)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { manager.isStarted }

        // consentBlocksAds is seeded from UMP's persisted verdict; whatever it
        // says, the invariant is that a blocking verdict hides every slot.
        if manager.consentBlocksAds {
            #expect(!manager.shouldShowAdSlots)
        } else {
            #expect(manager.shouldShowAdSlots)
        }
    }

    @Test("ATT is never requested in the app's first session")
    func firstSessionNeverRequestsTracking() async {
        let (manager, tracking, _) = makeManager(appOpenCount: 1, trackingStatus: .notDetermined)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { manager.isStarted }

        #expect(tracking.requestCount == 0)
    }

    @Test("A later session with an active scene does request ATT")
    func laterSessionRequestsTracking() async {
        let (manager, tracking, _) = makeManager(appOpenCount: 3, trackingStatus: .notDetermined)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { tracking.requestCount > 0 }

        #expect(tracking.requestCount == 1)
    }

    @Test("A later session asks for tracking after the consent step and before the SDK starts")
    func trackingFollowsConsentAndPrecedesSDKStart() async {
        let (manager, _, box) = makeManager(appOpenCount: 3, trackingStatus: .notDetermined)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { manager.isStarted }

        #expect(box.events == ["consentUpdate", "tracking", "sdkStart"])
    }

    @Test("Tracking is never requested while consent does not allow ads")
    func noTrackingWithoutConsent() async {
        let (manager, tracking, box) = makeManager(appOpenCount: 3, trackingStatus: .notDetermined, canRequestAds: false)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { box.events.contains("consentUpdate") }
        await settle { tracking.requestCount > 0 }

        #expect(tracking.requestCount == 0)
        #expect(!manager.isStarted)
    }

    @Test("Once the SDK has started, a later foreground asks for tracking directly")
    func startedSDKAsksTrackingOnLaterForeground() async {
        let (manager, _, box) = makeManager(appOpenCount: 3, trackingStatus: .notDetermined)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.evaluateActivation()
        await settle { manager.isStarted }
        manager.sceneDidChange(active: true)
        await settle { box.events.contains("tracking") }

        // A later consent refresh may follow; the order of these three is what matters.
        #expect(Array(box.events.prefix(3)) == ["consentUpdate", "sdkStart", "tracking"])
    }

    @Test("Revoked consent stops a later tracking request")
    func revokedConsentStopsTracking() async {
        let (manager, tracking, box) = makeManager(appOpenCount: 3, trackingStatus: .notDetermined)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.evaluateActivation()
        await settle { manager.isStarted }
        box.canRequestAds = false
        manager.sceneDidChange(active: true)
        await settle { tracking.requestCount > 0 }

        #expect(tracking.requestCount == 0)
    }

    @Test("A scene that becomes active during the consent fetch still gets the tracking request")
    func trackingSurvivesOverlappingEvaluation() async {
        let (manager, _, box) = makeManager(appOpenCount: 3, trackingStatus: .notDetermined, consentUpdateDelayMilliseconds: 100)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.evaluateActivation()
        manager.sceneDidChange(active: true)
        await settle { manager.isStarted }

        #expect(box.events == ["consentUpdate", "tracking", "sdkStart"])
    }

    /// Pins Google's documented order (UMP consent fetched before the SDK
    /// starts) against the bug where `startSDK()` ran, then only
    /// concurrently kicked off the UMP fetch — the SDK never actually waited
    /// on a fresh consent verdict.
    @Test("UMP's consent fetch completes before the ad SDK starts")
    func consentUpdateHappensBeforeSDKStart() async {
        let (manager, _, box) = makeManager(appOpenCount: 5, consentUpdateDelayMilliseconds: 50)
        StoreManager.shared.overrideEntitlementStateForTesting(.notEntitled)
        defer { StoreManager.shared.clearEntitlementOverrideForTesting() }

        manager.sceneDidChange(active: true)
        await settle { manager.isStarted }

        #expect(box.events == ["consentUpdate", "sdkStart"])
    }
}
