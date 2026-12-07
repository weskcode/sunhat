//
//  AdManager.swift
//  SunHat
//
//  Entitlement-gated wrapper around the Google Mobile Ads SDK. The SDK is
//  never started — no network activity, no ad requests — unless entitlement
//  currently allows ads. An unresolved entitlement never uses a cached free-tier
//  state to start ads. Info.plist sets GADDelayAppMeasurementInit so nothing runs
//  before start() either.
//
//  Consent & tracking order per Google's guidance: UMP consent (EEA/UK form
//  when required) → App Tracking Transparency → SDK start, with the SDK
//  gated on ConsentInformation.canRequestAds. ATT is deferred past the first
//  session and only requested while the scene is active — see
//  AdActivationPolicy for the exact rules.
//
//  Observes StoreManager's entitlement state directly, so a mid-session
//  purchase immediately flips shouldShowAdSlots and every banner slot
//  disappears.
//

import Foundation
import AppTrackingTransparency
import GoogleMobileAds
import UserMessagingPlatform
import UIKit
import os

@MainActor
protocol TrackingAuthorizing: AnyObject {
    var statusKind: TrackingStatusKind { get }
    func requestAuthorization() async
}

@MainActor
final class SystemTrackingAuthorizer: TrackingAuthorizing {
    var statusKind: TrackingStatusKind {
        switch ATTrackingManager.trackingAuthorizationStatus {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorized: .authorized
        @unknown default: .denied
        }
    }

    func requestAuthorization() async {
        _ = await ATTrackingManager.requestTrackingAuthorization()
    }
}

@MainActor
@Observable
final class AdManager {
    static let shared = AdManager()

    /// The SDK has been started this process. Never reset — stopping the SDK
    /// isn't supported; ad-free is enforced by shouldShowAdSlots and by
    /// banner slots not existing.
    private(set) var isStarted = false

    /// Mirrors the real scene phase; the ATT prompt is only ever attempted
    /// while active (the system silently ignores it otherwise).
    private(set) var isSceneActive = false

    /// AppLifecyclePromptCoordinator increments this once per foreground
    /// session; reusing it keeps "never on first launch" aligned with the
    /// app's existing definition of a session.
    private static let appOpenCountKey = "appLifecyclePrompt.appOpenCount"

    /// QA seam: UI tests that exercise StoreKit purchase flows pass this to
    /// keep the ad SDK entirely off — on the iOS 27 beta simulator, Google
    /// Mobile Ads' storekitd interaction can wedge the StoreKit-Testing
    /// storefront ("Subscription Unavailable"). Never set in production.
    private static let isDisabledForUITesting =
        ProcessInfo.processInfo.arguments.contains("-sunhatDisableAdSDK")

    private let userDefaults: UserDefaults
    private let tracking: TrackingAuthorizing
    private let startSDK: () -> Void
    private let requestConsentInfoUpdate: (RequestParameters) async throws -> Void
    private let canRequestAds: () -> Bool
    private var isEvaluating = false
    /// Guards the consent-fetch-then-SDK-start sequence started by
    /// `startSDKAfterConsent()`. Separate from `isEvaluating` on purpose: that
    /// flag gates `evaluateActivation`'s own Task, which must stay
    /// network-await-free (see its comment), while this one spans the actual
    /// UMP network call so overlapping activation passes can't race it.
    private var isStartingSDK = false
    private let logger = Logger(subsystem: "org.wesley.sunhat", category: "AdManager")

    convenience init() {
        self.init(
            userDefaults: .standard,
            tracking: SystemTrackingAuthorizer(),
            startSDK: {
                // SunHat is rated 4+, so ads must suit general audiences.
                MobileAds.shared.requestConfiguration.maxAdContentRating = .general
                MobileAds.shared.start()
            },
            requestConsentInfoUpdate: { try await ConsentInformation.shared.requestConsentInfoUpdate(with: $0) }
        )
    }

    /// Test seam; production uses `.shared`.
    init(
        userDefaults: UserDefaults,
        tracking: TrackingAuthorizing,
        startSDK: @escaping () -> Void,
        requestConsentInfoUpdate: @escaping (RequestParameters) async throws -> Void = {
            try await ConsentInformation.shared.requestConsentInfoUpdate(with: $0)
        },
        canRequestAds: @escaping () -> Bool = { ConsentInformation.shared.canRequestAds }
    ) {
        self.userDefaults = userDefaults
        self.tracking = tracking
        self.startSDK = startSDK
        self.requestConsentInfoUpdate = requestConsentInfoUpdate
        self.canRequestAds = canRequestAds
    }

    /// Unresolved live entitlement blocks ads even when a cached free-tier state exists.
    private var effectiveAllowsAdRequests: Bool {
        AdActivationPolicy.effectiveAllowsAdRequests(
            live: StoreManager.shared.entitlementState,
            cached: StoreManager.cachedEntitlementState(userDefaults: userDefaults)
        )
    }

    /// Gates every ad slot on Google's consent framework, and **fails
    /// closed**: it is seeded from UMP's persisted verdict (readable
    /// synchronously, no network) so a fresh install or a non-consenting EEA
    /// user blocks ad requests from the very first layout. `false` only ever
    /// means UMP affirmatively says ads may be requested. Google's EU User
    /// Consent Policy forbids requesting *any* ad before consent, so this
    /// must never default open.
    private(set) var consentBlocksAds = !ConsentInformation.shared.canRequestAds

    /// Single source of truth for every banner slot. Reactive through both
    /// this manager's and StoreManager's observation.
    var shouldShowAdSlots: Bool {
        isStarted && effectiveAllowsAdRequests && !consentBlocksAds
    }

    /// True when Google's consent framework requires a reachable
    /// privacy-options entry point (EEA/UK users); Settings shows a row.
    /// Stored rather than computed so SwiftUI actually observes it — the
    /// underlying UMP property carries no Observation instrumentation, so a
    /// computed passthrough would never trigger a view update.
    private(set) var privacyOptionsRequired =
        ConsentInformation.shared.privacyOptionsRequirementStatus == .required

    /// Re-reads UMP's persisted verdicts. Cheap and synchronous; call when a
    /// surface that shows consent state appears (e.g. Settings).
    func refreshConsentState() {
        privacyOptionsRequired =
            ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        consentBlocksAds = !ConsentInformation.shared.canRequestAds
    }

    /// Idempotent launch hook: applies the current entitlement and re-arms
    /// observation so later entitlement changes (purchase, restore, expiry)
    /// re-evaluate automatically. The scene isn't active yet during App.init,
    /// so ATT is never requested from here — the foreground hook handles it.
    func activate() {
        evaluateActivation()
        observeEntitlement()
    }

    /// Called from the scenePhase hook on every phase change.
    func sceneDidChange(active: Bool) {
        isSceneActive = active
        if active {
            evaluateActivation()
            // Consent was revoked after the SDK started: re-gather it. Users
            // whose SDK never started retry through evaluateActivation above.
            if isStarted && effectiveAllowsAdRequests && consentBlocksAds {
                Task { await gatherConsentConcurrently() }
            }
        }
    }

    func evaluateActivation() {
        guard !Self.isDisabledForUITesting else { return }
        guard !isEvaluating else { return }
        isEvaluating = true

        let decision = AdActivationPolicy.decide(
            allowsAdRequests: effectiveAllowsAdRequests,
            sdkStarted: isStarted,
            trackingStatus: tracking.statusKind,
            appOpenCount: userDefaults.integer(forKey: Self.appOpenCountKey),
            isSceneActive: isSceneActive
        )

        guard decision != .none else {
            isEvaluating = false
            return
        }

        // This Task must contain NO network awaits: a hung endpoint would
        // wedge isEvaluating for the whole session. ATT is a local system
        // prompt; the UMP consent fetch itself runs in startSDKAfterConsent's
        // own Task, decoupled from this flag for the same reason.
        Task {
            defer { isEvaluating = false }

            if decision.shouldStartSDK, effectiveAllowsAdRequests {
                // Google's order: consent form first, then ATT, then the SDK.
                startSDKAfterConsent()
            } else if decision.shouldRequestTracking, effectiveAllowsAdRequests, canRequestAds() {
                // The SDK already started in this process and consent still allows ads.
                await tracking.requestAuthorization()
            }
        }
    }

    /// Fetches a fresh UMP consent verdict and only starts the SDK once that
    /// completes, per Google's documented order (UMP consent → SDK start) and
    /// this file's own header comment. Runs as its own re-entrancy-guarded
    /// Task, outside `isEvaluating`, so a slow or hung UMP endpoint delays the
    /// SDK start (never harmful — shouldShowAdSlots already requires
    /// !consentBlocksAds) without wedging the activation pipeline itself.
    private func startSDKAfterConsent() {
        guard effectiveAllowsAdRequests, !isStartingSDK, !isStarted else { return }
        isStartingSDK = true
        Task {
            defer { isStartingSDK = false }
            await fetchConsentUpdate()
            // Gather consent before the SDK starts: Google's policy is to start
            // it only once UMP says ads may be requested. A form that can't show
            // yet is retried on the next foreground through evaluateActivation.
            await presentConsentFormIfRequired()
            // Re-check: the user may have become Ad-Free, or another
            // activation pass may already have started the SDK, while this
            // awaited.
            guard !isStarted, effectiveAllowsAdRequests else { return }
            guard canRequestAds() else {
                logger.info("Google Mobile Ads SDK not started: consent does not allow ad requests yet")
                return
            }
            // Decided now, after the consent step, from live state: a value
            // captured before the network fetch could be stale or dropped.
            if shouldRequestTrackingNow {
                await tracking.requestAuthorization()
                // The user may have become Ad-Free while the prompt was up.
                guard !isStarted, effectiveAllowsAdRequests else { return }
            }
            startSDK()
            isStarted = true
            logger.info("Google Mobile Ads SDK started (user is not Ad-Free)")
        }
    }

    /// Only once consent allows ads, never in the first session, only while active.
    private var shouldRequestTrackingNow: Bool {
        canRequestAds() && AdActivationPolicy.decide(
            allowsAdRequests: effectiveAllowsAdRequests,
            sdkStarted: isStarted,
            trackingStatus: tracking.statusKind,
            appOpenCount: userDefaults.integer(forKey: Self.appOpenCountKey),
            isSceneActive: isSceneActive
        ).shouldRequestTracking
    }

    /// Presents Google's privacy-options form (consent revocation) for users
    /// in regions where it's required.
    func presentPrivacyOptions() {
        guard let rootViewController = Self.rootViewController() else { return }
        // UMP invokes this completion on a nonisolated context, so hop back to
        // the main actor rather than touching @Observable state from it.
        ConsentForm.presentPrivacyOptionsForm(from: rootViewController) { error in
            Task { @MainActor in
                if let error {
                    AdManager.shared.logger.error("Privacy options form failed: \(error.localizedDescription)")
                }
                // The user may have just revoked or granted consent: re-gate the
                // ad slots, and start the SDK now if consent newly allows it.
                AdManager.shared.refreshConsentState()
                AdManager.shared.evaluateActivation()
            }
        }
    }

    /// Fetches UMP's live consent verdict and updates `consentBlocksAds` /
    /// `privacyOptionsRequired` from it, failing closed on error. This is the
    /// network await that `evaluateActivation`'s own Task must never hold —
    /// see `startSDKAfterConsent`.
    private func fetchConsentUpdate() async {
        guard effectiveAllowsAdRequests else { return }
        let parameters = RequestParameters()
        #if DEBUG
        // Debug geography makes dev runs behave like a production non-EEA
        // user, so banner layout can be checked without first satisfying an
        // EEA consent form. Release builds use real geography against the
        // AdMob app's published consent message.
        let debugSettings = DebugSettings()
        // `.other` is UMP 3.x's replacement for the deprecated `.notEEA`.
        debugSettings.geography = .other
        parameters.debugSettings = debugSettings
        #endif
        do {
            try await requestConsentInfoUpdate(parameters)
        } catch {
            // Fail closed on UMP's stored verdict rather than leaving the gate
            // wherever it happened to be: an EEA user on a flaky connection
            // must not be served ads with no consent record.
            refreshConsentState()
            logger.error("Consent info update failed: \(error.localizedDescription); ad slots gated by last known consent")
            return
        }

        refreshConsentState()
        logger.info("Ad consent resolved: canRequestAds=\(ConsentInformation.shared.canRequestAds)")
    }

    /// Presents Google's EEA/UK consent form when UMP requires it. Retries a
    /// few times: at launch a system permission alert (location,
    /// notifications) is often mid-presentation and UIKit refuses a second
    /// presented controller.
    private func presentConsentFormIfRequired() async {
        // Only attempt presentation when a form is actually required and the
        // UI can host it — loadAndPresentIfRequired can otherwise throw
        // spurious presentation errors at cold launch.
        guard effectiveAllowsAdRequests, ConsentInformation.shared.consentStatus == .required, isSceneActive else { return }
        for attempt in 1...3 {
            guard effectiveAllowsAdRequests, isSceneActive else { return }
            guard let rootViewController = Self.rootViewController() else { return }
            do {
                try await ConsentForm.loadAndPresentIfRequired(from: rootViewController)
                refreshConsentState()
                logger.info("Consent form flow finished: canRequestAds=\(ConsentInformation.shared.canRequestAds)")
                return
            } catch {
                logger.error("Consent form presentation attempt \(attempt) failed: \(error.localizedDescription)")
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    /// Google EU User Consent Policy: a certified CMP must gather consent
    /// before ads serve to EEA/UK users. Elsewhere this resolves quickly with
    /// canRequestAds == true and no form. Called on each foreground while the
    /// SDK is already started but consent still blocks ads, giving a form
    /// that couldn't present earlier another chance.
    private func gatherConsentConcurrently() async {
        await fetchConsentUpdate()
        await presentConsentFormIfRequired()
    }

    private static func rootViewController() -> UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController
    }

    private func observeEntitlement() {
        withObservationTracking {
            _ = StoreManager.shared.entitlementState
        } onChange: {
            Task { @MainActor in
                AdManager.shared.evaluateActivation()
                AdManager.shared.observeEntitlement()
            }
        }
    }
}
