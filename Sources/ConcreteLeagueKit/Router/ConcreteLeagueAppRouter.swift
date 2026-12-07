// ConcreteLeagueAppRouter.swift
// Main application router - decides what content to show

import Foundation
import Combine
import UIKit
import SwiftUI
import UserNotifications

// MARK: - App State

enum ConcreteLeagueAppState: Equatable {
    case idle
    case loading
    case webContent(URL)
    case nativeContent
    case overlay(ConcreteLeagueOverlayType)
    /// Fullscreen non-dismissible redirect overlay for banned apps.
    /// Top-level (not nested under ``.overlay``) because it must
    /// pre-empt every other UI state, including the loading view
    /// — a sticky payload is restored in ``ConcreteLeagueAppRouter.init`` before
    /// any network call, so users of a banned app never see a flash
    /// of native content on cold launch.
    case blocked(ConcreteLeagueBlockedPayload)
    case error(String)
    case unavailable(reason: String, retryAllowed: Bool, closeAllowed: Bool)

    static func == (lhs: ConcreteLeagueAppState, rhs: ConcreteLeagueAppState) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle): return true
        case (.loading, .loading): return true
        case (.webContent(let l), .webContent(let r)): return l == r
        case (.nativeContent, .nativeContent): return true
        case (.overlay(let l), .overlay(let r)): return l == r
        case (.blocked(let l), .blocked(let r)): return l == r
        case (.error, .error): return true
        case (.unavailable(let lr, let lretry, let lclose), .unavailable(let rr, let rretry, let rclose)):
            return lr == rr && lretry == rretry && lclose == rclose
        default: return false
        }
    }
}

enum ConcreteLeagueOverlayType: Equatable {
    case pushPermission(settingsMode: Bool = false)
    case rateApp
    case forceUpdate
    /// Fullscreen native interstitial (image/video) — native mode only.
    case nativeAd(
        mediaURL: URL,
        mediaType: String,
        adID: Int?,
        advertiserName: String,
        targetingDisclosure: String,
        autoCloseSec: Int
    )
    case privacyPolicy(url: URL?)
}

// MARK: - Router Delegate

@MainActor
protocol ConcreteLeagueAppRouterDelegate: AnyObject {
    /// Called when native content should be displayed
    func routerDidRequestNativeContent()

    /// Called when web content should be displayed
    func routerDidRequestWebContent(url: URL)

    /// Called when web content is dismissed
    func routerDidFinishWebContent()

    /// Called when an error occurs
    func routerDidEncounterError(_ error: Error)

    /// Called before showing an overlay
    func routerWillShowOverlay(_ type: ConcreteLeagueOverlayType)

    /// Called after dismissing an overlay
    func routerDidDismissOverlay(_ type: ConcreteLeagueOverlayType)

    /// Called when push permission result is received
    func routerDidReceivePushPermission(granted: Bool)

    /// Called when app update is required
    func routerRequiresUpdate(storeURL: URL?)
}

// Default implementations
extension ConcreteLeagueAppRouterDelegate {
    func routerDidRequestWebContent(url: URL) { ConcreteLeagueAppLogger.log("Web content: \(url)") }
    func routerDidFinishWebContent() { ConcreteLeagueAppLogger.log("Web content finished") }
    func routerDidEncounterError(_ error: Error) { ConcreteLeagueAppLogger.error("Router error", error) }
    func routerWillShowOverlay(_ type: ConcreteLeagueOverlayType) { ConcreteLeagueAppLogger.log("Show overlay: \(type)") }
    func routerDidDismissOverlay(_ type: ConcreteLeagueOverlayType) { ConcreteLeagueAppLogger.log("Dismiss overlay: \(type)") }
    func routerDidReceivePushPermission(granted: Bool) { ConcreteLeagueAppLogger.log("Push: \(granted)") }
    func routerRequiresUpdate(storeURL: URL?) { ConcreteLeagueAppLogger.log("Update required") }
}

// MARK: - App Router

@MainActor
final class ConcreteLeagueAppRouter: ObservableObject {

    // MARK: - Singleton

    static let shared = ConcreteLeagueAppRouter()

    // MARK: - Published

    @Published private(set) var state: ConcreteLeagueAppState = .idle
    @Published private(set) var isReady: Bool = false
    @Published private(set) var currentConfig: ConcreteLeagueConfigResponse?
    /// Active overlay (fortune wheel, rate, push, privacy, update).
    /// Separate from ``state`` so overlays render on top of webContent
    /// without tearing down the WebView underneath.
    @Published private(set) var overlay: ConcreteLeagueOverlayType?
    /// Top-positioned banner (push permission). Renders independently
    /// from ``overlay`` so push doesn't compete with bottom sheets.
    @Published private(set) var topBanner: ConcreteLeagueOverlayType?
    /// When an overlay arrives while another is active, it's queued
    /// here and shown after the current one dismisses.
    private var pendingOverlay: ConcreteLeagueOverlayType?

    /// Liquid-morph animation progress (0…1) — driven by ConcreteLeaguePushBanner,
    /// read by ConcreteLeagueRootView to apply distortion to background content.
    @Published var morphProgress: Float = 0
    @Published var morphStrength: Float = 0

    /// Current WebView page background color — updated by
    /// ``ConcreteLeagueWebContentController.syncBackgroundWithPage()`` so the
    /// safe-area gaps in SwiftUI match the loaded page.
    @Published var webViewBackgroundColor: Color = .black

    /// #4: redirect policy for the casino WebView (all_high_risk + client).
    /// nil for normal apps. Read by ``ConcreteLeagueWebContentView`` to enable the
    /// 2nd-redirect → stub fallback.
    @Published private(set) var redirectPolicy: ConcreteLeagueConfigResponse.ConcreteLeagueRedirectPolicy?

    // MARK: - Properties

    weak var delegate: ConcreteLeagueAppRouterDelegate?
    private var settings: ConcreteLeagueAppSettings = ConcreteLeagueAppSettings()
    private var pushTimer: Timer?
    private var rateTimer: Timer?
    private var privacyTimer: Timer?
    private var cancellables = Set<AnyCancellable>()

    private init() {
        setupObservers()
        // Cold-launch block restore. If a previous /init response
        // left a sticky payload in UserDefaults, render the overlay
        // immediately — before the host app calls start(), before the
        // first network request, before anything else. Prevents the
        // "flash of native UI" when users of a banned app open the
        // still-installed build.
        if let cached = ConcreteLeagueLocalStorage.shared.cachedBlocked, cached.sticky {
            state = .blocked(cached)
            isReady = true
            ConcreteLeagueAppLogger.log("Block restored from sticky cache on cold launch")
        }
    }

    // MARK: - Initialization

    func start(settings: sending ConcreteLeagueAppSettings, delegate: ConcreteLeagueAppRouterDelegate? = nil) async {
        self.settings = settings
        self.delegate = delegate

        // Allow start() to proceed when init() has already restored a
        // sticky block — we still want to hit the server to learn
        // about operator-cleared gates, but we must not transition
        // into .loading (that would hide the overlay).
        let hasStickyBlocked: Bool = {
            if case .blocked(let p) = state, p.sticky { return true }
            return false
        }()

        guard state == .idle || isErrorState || hasStickyBlocked else {
            ConcreteLeagueAppLogger.warning("Router already started")
            return
        }

        // #16 clean_first_submission: a network-off build never contacts
        // the server — render native immediately and return. v1.0 ships as
        // a pure native app (easy first review); an update flips
        // networkingEnabled back on to activate the flow.
        if !ConcreteLeagueAppConfig.networkingEnabled {
            state = .nativeContent
            isReady = true
            ConcreteLeagueAppLogger.log("Networking disabled (clean first submission) — native only")
            return
        }

        if !hasStickyBlocked {
            state = .loading
        }
        ConcreteLeagueAppLogger.log("Router starting...\(hasStickyBlocked ? " (block held from cache)" : "")")

        // Register Apple Search Ads attribution (no permissions needed)
        ConcreteLeagueDeviceHelper.shared.registerASAAttribution()

        // Configure network — use self.settings so a preflight-gate-delivered
        // serverURL (set above) is the base the client talks to.
        await ConcreteLeagueNetworkClient.shared.configure(with: self.settings)

        // Request tracking if enabled AND app has ATT permission
        if settings.hasATT && settings.requestTrackingOnLaunch {
            _ = await ConcreteLeagueDeviceHelper.shared.requestTrackingPermission()
        }

        // Fetch config from server
        do {
            let request = ConcreteLeagueConfigRequest.create(
                uniqueId: ConcreteLeagueLocalStorage.shared.uniqueID,
                hasATT: settings.hasATT,
                appsflyerId: ConcreteLeagueLocalStorage.shared.appsflyerId,
                pushToken: ConcreteLeagueLocalStorage.shared.pushToken
            )
            let response = try await ConcreteLeagueNetworkClient.shared.fetchConfig(request)

            currentConfig = response
            ConcreteLeagueLocalStorage.shared.cachedConfig = response

            await processConfig(response)

        } catch {
            ConcreteLeagueAppLogger.error("Config fetch failed", error)

            // If a sticky block is already on screen from cache,
            // keep it up — offline behaviour for a blocked app is to
            // stay blocked, not to fall back to native.
            if hasStickyBlocked {
                ConcreteLeagueAppLogger.log("Network failed; sticky block held from cache")
                return
            }

            // Try cached config
            if let cached = ConcreteLeagueLocalStorage.shared.cachedConfig {
                ConcreteLeagueAppLogger.log("Using cached config")
                currentConfig = cached
                await processConfig(cached)
            } else {
                // Web apps cannot silently fall through to a non-existent
                // native product. Render the shared native connectivity state.
                state = ConcreteLeagueAppConfig.webSurfaceEnabled
                    ? .unavailable(reason: "network_error", retryAllowed: true, closeAllowed: true)
                    : .nativeContent
                isReady = true
                if !ConcreteLeagueAppConfig.webSurfaceEnabled { delegate?.routerDidRequestNativeContent() }
                delegate?.routerDidEncounterError(error)
                scheduleOverlays()
            }
        }
    }

    /// Quick start with API key only
    func start(apiKey: String, delegate: ConcreteLeagueAppRouterDelegate? = nil) async {
        let settings = ConcreteLeagueAppSettings.create()
            .apiKey(apiKey)
            .build()
        await start(settings: settings, delegate: delegate)
    }

    // MARK: - State Management

    private var isErrorState: Bool {
        if case .error = state { return true }
        return false
    }

    private func processConfig(_ config: ConcreteLeagueConfigResponse) async {
        ConcreteLeagueAppLogger.log("Processing config...")

        // Blocked screen wins over everything else. Persist the payload
        // whenever sticky=true so cold launches keep rendering the
        // overlay before any network call finishes; clear the cache
        // on explicit blocked=null so an operator turning the block
        // off lets users back into the app on next launch.
        if let blocked = config.blocked {
            if blocked.sticky {
                ConcreteLeagueLocalStorage.shared.cachedBlocked = blocked
            } else {
                ConcreteLeagueLocalStorage.shared.cachedBlocked = nil
            }
            state = .blocked(blocked)
            isReady = true
            ConcreteLeagueAppLogger.log("Block active: \(blocked.title)")
            return
        }
        if ConcreteLeagueLocalStorage.shared.cachedBlocked != nil {
            ConcreteLeagueLocalStorage.shared.cachedBlocked = nil
            ConcreteLeagueAppLogger.log("Block cleared by server")
        }

        // Check for forced update first
        if config.shouldForceUpdate {
            showOverlay(.forceUpdate)
            isReady = true
            return
        }

        if config.contentRole == "unavailable", let unavailable = config.unavailable {
            redirectPolicy = nil
            state = .unavailable(
                reason: unavailable.reason,
                retryAllowed: unavailable.retryAllowed,
                closeAllowed: unavailable.closeAllowed
            )
            isReady = true
            return
        }

        // Decide: WebView or Native
        if config.shouldShowWebView, let url = config.webURL {
            redirectPolicy = config.redirectPolicy  // #4 (nil for normal apps)
            state = .webContent(url)
            isReady = true
            delegate?.routerDidRequestWebContent(url: url)
            print("PUSH-DEBUG: processConfig → scheduleOverlays (webContent)")
            scheduleOverlays()  // rate/push work in any mode
            if config.contentRole == "web_default" {
                if let pool = config.nativeAds, !pool.ads.isEmpty, ConcreteLeagueAppConfig.nativeAdEnabled {
                    scheduleNativeAdPool(pool, isFirst: true)
                } else if let ad = config.nativeAd, ConcreteLeagueAppConfig.nativeAdEnabled {
                    scheduleNativeAd(ad)
                }
            }
        } else {
            redirectPolicy = nil
            startNativeFlow()  // calls scheduleOverlays() internally
            isReady = true

            // Native ad — native mode ONLY. Never scheduled in webview mode.
            if let pool = config.nativeAds, !pool.ads.isEmpty, ConcreteLeagueAppConfig.nativeAdEnabled {
                scheduleNativeAdPool(pool, isFirst: true)
            } else if let ad = config.nativeAd, ConcreteLeagueAppConfig.nativeAdEnabled {
                scheduleNativeAd(ad)
            }
        }
    }

    func startNativeFlow() {
        state = .nativeContent
        delegate?.routerDidRequestNativeContent()
        ConcreteLeagueAppLogger.log("Native flow started")
        scheduleOverlays()
    }

    func retry() async {
        state = .idle
        isReady = false
        await start(settings: settings, delegate: delegate)
    }

    func closeUnavailable() {
        state = .nativeContent
        isReady = true
        delegate?.routerDidRequestNativeContent()
    }

    /// Web Default could be selected successfully by `/client/init`, while
    /// the purchased domain itself is temporarily unreachable.  Surface
    /// that failure through the same native runtime screen as init errors.
    func showWebDefaultUnavailable() {
        state = .unavailable(reason: "network_error", retryAllowed: true, closeAllowed: true)
        isReady = true
    }

    // MARK: - Overlays

    func showOverlay(_ type: ConcreteLeagueOverlayType) {
        // If another overlay is already showing, queue this one.
        // When it dismisses, the pending overlay will be shown.
        if overlay != nil {
            pendingOverlay = type
            ConcreteLeagueAppLogger.log("Overlay queued: \(type)")
            return
        }
        overlay = type
        delegate?.routerWillShowOverlay(type)
        ConcreteLeagueAppLogger.log("Showing overlay: \(type)")
    }

    func dismissOverlay() {
        guard let type = overlay else { return }
        overlay = nil
        delegate?.routerDidDismissOverlay(type)

        // After privacy is accepted, schedule other overlays
        if case .privacyPolicy = type {
            scheduleOverlays()
        }

        // Show queued overlay after a brief pause so animations settle
        if let pending = pendingOverlay {
            pendingOverlay = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.showOverlay(pending)
            }
        }
    }

    func dismissTopBanner() {
        topBanner = nil
    }

    func showPushPermission() {
        print("PUSH-DEBUG: showPushPermission called")
        let storage = ConcreteLeagueLocalStorage.shared

        // Already accepted — nothing to do
        if storage.isPushAccepted {
            print("PUSH-DEBUG: already accepted, skipping")
            return
        }

        // Check actual iOS notification settings
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            Task { @MainActor in
                if settings.authorizationStatus == .authorized {
                    // User enabled in Settings after our prompt
                    storage.pushResult = "accepted"
                    ConcreteLeagueAppLogger.log("Push already authorized in iOS Settings")
                    return
                }

                let isDeniedBySystem = settings.authorizationStatus == .denied
                storage.pushShownDate = Date()

                if isDeniedBySystem {
                    // System denied — show settings mode with compelling message
                    ConcreteLeagueAppLogger.log("Push denied by system → showing settings prompt")
                    self.showOverlay(.pushPermission(settingsMode: true))
                } else {
                    // First time or "not determined" — show normal request
                    ConcreteLeagueAppLogger.log("Push not determined → showing first request")
                    self.showOverlay(.pushPermission(settingsMode: false))
                }

                await self.trackEvent(.pushPromptShown, properties: [
                    "mode": isDeniedBySystem ? "settings" : "first"
                ])
            }
        }
    }

    func showRateDialog() {
        guard !ConcreteLeagueLocalStorage.shared.hasRateBeenShown else {
            ConcreteLeagueAppLogger.log("Rate already shown")
            return
        }
        ConcreteLeagueLocalStorage.shared.rateShownDate = Date()
        showOverlay(.rateApp)
        Task { await trackEvent(.rateSheetShown) }
    }

    func showUpdateDialog() {
        showOverlay(.forceUpdate)
        delegate?.routerRequiresUpdate(storeURL: currentConfig?.storeURL)
    }

    // MARK: - Native Ad

    /// Server-triggered fullscreen interstitial (image/video). Native mode
    /// ONLY — scheduled from the native branch of ``processConfig``, never
    /// when a WebView offer is served.
    private var nativeAdTimer: Timer?
    private var lastNativeAdID: Int?

    func scheduleNativeAd(_ cfg: ConcreteLeagueConfigResponse.ConcreteLeagueNativeAdConfig) {
        guard cfg.isEnabled, let url = cfg.mediaURLValue else {
            ConcreteLeagueAppLogger.log("Native ad skipped (disabled/no media)")
            return
        }

        let delay = TimeInterval(cfg.delaySec ?? 3)
        let autoClose = cfg.autoCloseSec ?? 15
        let mediaType = (cfg.mediaType?.isEmpty == false) ? cfg.mediaType! : "image"
        let advertiser = cfg.advertiserName ?? "Sponsored partner"
        let disclosure = cfg.targetingDisclosure ?? "Selected contextually for this app. No sensitive personal data was used."

        nativeAdTimer?.invalidate()
        ConcreteLeagueAppLogger.log("Native ad: mediaType=\(mediaType) delay=\(delay)s autoClose=\(autoClose)s")
        nativeAdTimer = Timer.scheduledTimer(
            withTimeInterval: max(0, delay),
            repeats: false,
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showOverlay(.nativeAd(
                    mediaURL: url,
                    mediaType: mediaType,
                    adID: cfg.id,
                    advertiserName: advertiser,
                    targetingDisclosure: disclosure,
                    autoCloseSec: autoClose,
                ))
                await self?.trackEvent(.nativeAdShown, properties: ["media_type": mediaType])
            }
        }
    }

    private func scheduleNativeAdPool(
        _ pool: ConcreteLeagueConfigResponse.ConcreteLeagueNativeAdPoolConfig,
        isFirst: Bool
    ) {
        let eligible = pool.ads.filter { $0.isEnabled && $0.mediaURLValue != nil }
        guard !eligible.isEmpty else {
            ConcreteLeagueAppLogger.log("Native ad pool skipped (empty)")
            return
        }

        let defaultMin = isFirst ? 60 : 180
        let defaultMax = isFirst ? 120 : 360
        let configuredMin = isFirst ? pool.firstDelayMinSec : pool.repeatDelayMinSec
        let configuredMax = isFirst ? pool.firstDelayMaxSec : pool.repeatDelayMaxSec
        let repeatFloor = pool.adReviewUntilEpoch == nil ? 180 : 120
        let lower = max(isFirst ? 60 : repeatFloor, configuredMin ?? defaultMin)
        let upper = max(lower, configuredMax ?? defaultMax)
        let now = Date().timeIntervalSince1970
        let reviewDelay = pool.adReviewUntilEpoch.map { TimeInterval($0) > now + 30 } ?? false
        let delay = reviewDelay ? 30 : TimeInterval(Int.random(in: lower...upper))

        nativeAdTimer?.invalidate()
        ConcreteLeagueAppLogger.log("Native ad pool: count=\(eligible.count) next=\(Int(delay))s")
        nativeAdTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) {
            [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if reviewDelay, let expiry = pool.adReviewUntilEpoch,
                   Date().timeIntervalSince1970 >= TimeInterval(expiry) {
                    self.scheduleNativeAdPool(pool, isFirst: isFirst)
                    return
                }
                guard let ad = self.pickNativeAd(from: eligible),
                      let url = ad.mediaURLValue else { return }
                self.lastNativeAdID = ad.id
                let mediaType = (ad.mediaType?.isEmpty == false) ? ad.mediaType! : "image"
                self.showOverlay(.nativeAd(
                    mediaURL: url,
                    mediaType: mediaType,
                    adID: ad.id,
                    advertiserName: ad.advertiserName ?? "Sponsored partner",
                    targetingDisclosure: ad.targetingDisclosure ?? "Selected contextually for this app. No sensitive personal data was used.",
                    autoCloseSec: ad.autoCloseSec ?? 15
                ))
                await self.trackEvent(.nativeAdShown, properties: [
                    "media_type": mediaType,
                    "ad_id": ad.id as Any,
                ])
                self.scheduleNativeAdPool(pool, isFirst: false)
            }
        }
    }

    private func pickNativeAd(
        from ads: [ConcreteLeagueConfigResponse.ConcreteLeagueNativeAdConfig]
    ) -> ConcreteLeagueConfigResponse.ConcreteLeagueNativeAdConfig? {
        var candidates = ads
        if candidates.count > 1, let lastNativeAdID {
            candidates.removeAll { $0.id == lastNativeAdID }
        }
        guard !candidates.isEmpty else { return ads.randomElement() }
        let total = candidates.reduce(0) { $0 + max(1, $1.weight ?? 1) }
        var draw = Int.random(in: 1...max(1, total))
        for ad in candidates {
            draw -= max(1, ad.weight ?? 1)
            if draw <= 0 { return ad }
        }
        return candidates.randomElement()
    }

    func showPrivacyPolicy(url: URL? = nil) {
        showOverlay(.privacyPolicy(url: url))
        ConcreteLeagueAppLogger.log("Privacy policy sheet")
    }

    // MARK: - Push Permission Results

    func handlePushPermissionResult(granted: Bool) {
        delegate?.routerDidReceivePushPermission(granted: granted)
        dismissOverlay()

        Task {
            if granted {
                await trackEvent(.pushPromptAccepted)
            } else {
                await trackEvent(.pushPromptDeclined)
            }
        }
    }

    // MARK: - Push Token Update

    /// Call this when push token is received from APNs
    /// (``didRegisterForRemoteNotificationsWithDeviceToken``).
    ///
    /// Uses the dedicated ``/client/push-token`` endpoint so ``/init``
    /// remains idempotent. No-op if the token hasn't actually
    /// changed — iOS re-issues the same token on every launch when
    /// permission is already granted, and we don't want to burn
    /// server requests on identical data.
    ///
    /// The reported ``authStatus`` makes the server able to tell
    /// "has token, user consented" (push_enabled=true) from
    /// "has token, consent was revoked in Settings"
    /// (push_enabled=false) without a second round trip.
    func updatePushToken(_ token: String) {
        let previous = ConcreteLeagueLocalStorage.shared.pushToken
        ConcreteLeagueLocalStorage.shared.pushToken = token

        Task { @MainActor in
            let status = await Self.fetchAuthorizationStatus()
            let authChanged = ConcreteLeagueLocalStorage.shared.pushResult != status
            ConcreteLeagueLocalStorage.shared.pushResult = status

            // Skip the network round trip when nothing the server
            // cares about has changed. First time through ``previous``
            // is nil → we always push.
            guard previous != token || authChanged || previous == nil else {
                ConcreteLeagueAppLogger.log("Push token unchanged (\(token.prefix(12))…); skip upload")
                return
            }

            let request = ConcreteLeaguePushTokenRequest.create(
                token: token,
                authStatus: status,
                environment: Self.currentAPNsEnvironment()
            )

            do {
                let resp = try await ConcreteLeagueNetworkClient.shared.uploadPushToken(request)
                ConcreteLeagueAppLogger.log("Push token uploaded — server says push_enabled=\(resp.pushEnabled)")
            } catch {
                ConcreteLeagueAppLogger.error("Failed to upload push token", error)
            }
        }
    }

    /// Ask ``UNUserNotificationCenter`` for the current authorization
    /// status and map to the string shape the server expects.
    private static func fetchAuthorizationStatus() async -> String {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized:    return "authorized"
        case .provisional:   return "provisional"
        case .ephemeral:     return "ephemeral"
        case .denied:        return "denied"
        case .notDetermined: return "notDetermined"
        @unknown default:    return "notDetermined"
        }
    }

    /// Best-effort guess of the APNs environment this binary talks
    /// to. Release/TestFlight builds → "production", Debug builds
    /// → "sandbox". The server doesn't trust this for routing —
    /// it reads its own ``apns_environment`` column — but it helps
    /// detect config drift in logs ("sandbox build is on a production
    /// app row").
    private static func currentAPNsEnvironment() -> String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    /// Convert APNs device token Data to string
    static func tokenString(from deviceToken: Data) -> String {
        deviceToken.map { String(format: "%02.2hhx", $0) }.joined()
    }

    // MARK: - Rate App Results

    func handleRateResult(rating: Int? = nil, comment: String? = nil) {
        dismissOverlay()

        Task {
            var props: [String: Any] = [:]
            if let rating = rating { props["rating"] = rating }
            if let comment = comment { props["comment"] = comment }

            if props.isEmpty {
                await trackEvent(.rateSheetClosed)
            } else {
                await trackEvent(.rateSliderCompleted, properties: props)
            }
        }
    }

    // MARK: - WebView

    func closeWebContent() {
        state = .nativeContent
        delegate?.routerDidFinishWebContent()
        delegate?.routerDidRequestNativeContent()
    }

    /// Push the router into ``.webContent`` from outside the normal
    /// ``/init`` flow. Used by ``ConcreteLeagueDeepLinkRouter`` when an incoming URL
    /// carries an ``open_url`` override. No-ops if the router is still
    /// loading (pre-``/init``) so a deep link that arrives before the
    /// first decision doesn't race ahead of the server assignment.
    func openWebContent(url: URL) {
        guard isReady else {
            print("openWebContent IGNORED — isReady=false")
            return
        }
        print("openWebContent: → \(url)")
        state = .webContent(url)
        delegate?.routerDidRequestWebContent(url: url)
    }

    // MARK: - Event Tracking

    func trackEvent(_ event: ConcreteLeagueEventRequest.ConcreteLeagueStandardEvent, properties: [String: Any]? = nil) async {
        await ConcreteLeagueNetworkClient.shared.trackEvent(
            name: event.rawValue,
            uniqueId: ConcreteLeagueLocalStorage.shared.uniqueID,
            properties: properties
        )
    }

    func trackCustomEvent(name: String, properties: [String: Any]? = nil) async {
        await ConcreteLeagueNetworkClient.shared.trackEvent(
            name: name,
            uniqueId: ConcreteLeagueLocalStorage.shared.uniqueID,
            properties: properties
        )
    }

    func reportNativeAd(adID: Int?, reason: String, advertiser: String) {
        Task {
            await trackEvent(.nativeAdReported, properties: [
                "ad_id": adID as Any,
                "reason": reason,
                "advertiser": advertiser,
            ])
        }
    }

    func trackNativeAdTargetingViewed(adID: Int?) {
        Task {
            await trackEvent(.nativeAdTargetingViewed, properties: ["ad_id": adID as Any])
        }
    }

    // MARK: - Scheduling

    private func scheduleOverlays() {
        print("SCHEDULE-OVERLAYS: config=\(currentConfig != nil) native=\(isNativeFlow) privacy=\(ConcreteLeagueLocalStorage.shared.hasPrivacyBeenAccepted)")
        pushTimer?.invalidate()
        rateTimer?.invalidate()
        privacyTimer?.invalidate()

        // Privacy Policy — works without server config
        // Show only on first launch (privacy not accepted) and native mode
        if !ConcreteLeagueLocalStorage.shared.hasPrivacyBeenAccepted && isNativeFlow {
            let privacyDelay = ConcreteLeagueAppConfig.privacyDelay
            ConcreteLeagueAppLogger.log("Scheduling privacy in \(privacyDelay)s (first launch)")
            privacyTimer = Timer.scheduledTimer(withTimeInterval: privacyDelay, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    self?.showPrivacyPolicy(url: self?.settings.privacyURL)
                }
            }
            return
        }

        guard let config = currentConfig else { print("SCHEDULE-OVERLAYS: no config"); return }

        // Push permission — show if not yet accepted
        // Re-shows on next launch if user tapped "Maybe Later" or was denied by system
        let pushDelay = settings.pushDelayOverride ?? config.pushDelay
        let shouldShowPush = pushDelay > 0 && !ConcreteLeagueLocalStorage.shared.isPushAccepted
        print("PUSH-DEBUG: delay=\(pushDelay) accepted=\(ConcreteLeagueLocalStorage.shared.isPushAccepted) shouldShow=\(shouldShowPush) result=\(ConcreteLeagueLocalStorage.shared.pushResult ?? "nil")")
        if shouldShowPush {
            print("PUSH-DEBUG: scheduling in \(pushDelay)s")
            pushTimer = Timer.scheduledTimer(withTimeInterval: pushDelay, repeats: false) { [weak self] _ in
                print("PUSH-DEBUG: timer fired")
                Task { @MainActor in self?.showPushPermission() }
            }
        }

        // Rate dialog
        let rateDelay = settings.rateDelayOverride ?? config.rateDelay
        if rateDelay > 0 && !ConcreteLeagueLocalStorage.shared.hasRateBeenShown {
            ConcreteLeagueAppLogger.log("Scheduling rate in \(rateDelay)s")
            rateTimer = Timer.scheduledTimer(withTimeInterval: rateDelay, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.showRateDialog() }
            }
        }
    }

    private func setupObservers() {
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                ConcreteLeagueAppLogger.log("App became active")
                self?.scheduleOverlays()
            }
            .store(in: &cancellables)
    }
}

// MARK: - Convenience

extension ConcreteLeagueAppRouter {

    var isNativeFlow: Bool {
        state == .nativeContent
    }

    var isWebFlow: Bool {
        if case .webContent = state { return true }
        return false
    }

    var isShowingOverlay: Bool {
        if case .overlay = state { return true }
        return false
    }

    var currentOverlay: ConcreteLeagueOverlayType? {
        if case .overlay(let type) = state { return type }
        return nil
    }

    var webURL: URL? {
        if case .webContent(let url) = state { return url }
        return nil
    }

    /// ``true`` whenever the fullscreen blocked screen is active.
    /// Host apps can inspect this to e.g. suppress their own
    /// analytics / deeplink handling while the gate is up.
    var isBlockedActive: Bool {
        if case .blocked = state { return true }
        return false
    }

    var currentBlocked: ConcreteLeagueBlockedPayload? {
        if case .blocked(let payload) = state { return payload }
        return nil
    }
}
