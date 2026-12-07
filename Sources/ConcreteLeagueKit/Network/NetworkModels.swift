// NetworkModels.swift
// Request and response models for backend communication

import Foundation

// MARK: - Init Request

struct ConcreteLeagueConfigRequest: Codable {

    let schema: Int
    let flow: String?
    let app: ConcreteLeagueAppInfo
    let device: Device
    let privacy: Privacy
    let ids: Identifiers
    let attribution: Attribution?
    let push: ConcreteLeaguePushInfo?
    struct ConcreteLeagueAppInfo: Codable {
        let bundleId: String
        let version: String

        enum CodingKeys: String, CodingKey {
            case bundleId = "bundle_id"
            case version
        }
    }

    struct Device: Codable {
        let language: String?
        let timezone: String?
        let region: String?
    }

    struct Privacy: Codable {
        let att: String
    }

    struct Identifiers: Codable {
        let internalId: String
        let idfa: String?

        enum CodingKeys: String, CodingKey {
            case internalId = "internal_id"
            case idfa
        }
    }

    struct Attribution: Codable {
        let appsflyerId: String?

        enum CodingKeys: String, CodingKey {
            case appsflyerId = "appsflyer_id"
        }
    }

    struct ConcreteLeaguePushInfo: Codable {
        let token: String?
    }

    /// Native fingerprint mirror of the web collector's payload. Field
    /// names match the server schema (CHERRY_FLOW_DESIGN.md §5):
    /// ``model`` (utsname machine), logical ``screen_w``/``screen_h``
    /// in points, ``screen_scale`` (≈ web devicePixelRatio), and
    /// ``os_version`` (major.minor).
    @MainActor
    static func create(
        uniqueId: String,
        hasATT: Bool = true,
        appsflyerId: String? = nil,
        pushToken: String? = nil
    ) -> ConcreteLeagueConfigRequest {
        let device = ConcreteLeagueDeviceHelper.shared
        let isASOFlow = ConcreteLeagueAppConfig.asoFlowEnabled

        // ATT status: if app doesn't have ATT permission, send "unavailable"
        let attStatus = hasATT ? device.trackingStatusString : "unavailable"
        let idfa = hasATT ? device.advertisingID : nil

        return ConcreteLeagueConfigRequest(
            schema: 1,
            flow: isASOFlow ? "asoflow" : nil,
            app: ConcreteLeagueAppInfo(
                bundleId: device.bundleID,
                version: device.appVersion
            ),
            device: Device(
                language: isASOFlow ? nil : "\(device.language)-\(device.region)",
                timezone: isASOFlow ? nil : device.timezone,
                region: isASOFlow ? nil : device.region
            ),
            privacy: Privacy(
                att: attStatus
            ),
            ids: Identifiers(
                internalId: uniqueId,
                idfa: idfa
            ),
            attribution: appsflyerId != nil ? Attribution(appsflyerId: appsflyerId) : nil,
            push: pushToken != nil ? ConcreteLeaguePushInfo(token: pushToken) : nil
        )
    }
}

// MARK: - Blocked Payload

/// Server-triggered fullscreen overlay for blocked apps.
///
/// When ``ConcreteLeagueConfigResponse.blocked`` is non-nil, the SDK renders a
/// non-dismissible screen with a single button opening ``buttonURL``
/// (typically an App Store deep link to a replacement app) and
/// ignores every other response field (``result``, ``update``,
/// ``icon``). ``sticky=true`` tells the client to cache the payload
/// and keep showing the overlay on cold launches even before the
/// next ``/init`` completes.
struct ConcreteLeagueBlockedPayload: Codable, Equatable {
    let title: String
    let message: String
    let buttonText: String
    let buttonURL: String
    let sticky: Bool

    enum CodingKeys: String, CodingKey {
        case title
        case message
        case buttonText = "button_text"
        case buttonURL = "button_url"
        case sticky
    }

    /// Parsed destination URL. Nil on malformed server payload (we
    /// still render the overlay; the button just logs an error on tap
    /// rather than navigating somewhere wrong).
    var url: URL? { URL(string: buttonURL) }
}

// MARK: - Init Response

struct ConcreteLeagueConfigResponse: Codable {

    /// Casino URL if mode is Casino; null for Native mode
    let result: String?

    /// Additive runtime-v2 discriminator. Old servers omit it.
    let contentRole: String?
    let unavailable: ConcreteLeagueUnavailableConfig?

    /// Prompt configuration (required)
    let prompts: ConcreteLeaguePromptsConfig

    /// Update configuration (optional)
    let update: ConcreteLeagueUpdateConfig?

    /// Sticky per-device mode assignment issued by the server on first
    /// ``/client/init``. ``ConcreteLeagueNetworkClient`` persists this via
    /// ``ConcreteLeagueLocalStorage.flowToken`` (write-once) on first receipt.
    /// Absent on old server deploys → decoding just leaves it nil and
    /// the existing legacy flow continues unchanged.
    let flowToken: String?

    /// Server-chosen native interstitial ad (image/video). Rendered
    /// fullscreen by the SDK ONLY in native mode (``result == null``).
    /// Nil on every old-server response (backward compat).
    let nativeAd: ConcreteLeagueNativeAdConfig?

    /// Complete server-filtered pool for repeated randomized impressions.
    /// Preferred over nativeAd when present; nativeAd remains for old servers.
    let nativeAds: ConcreteLeagueNativeAdPoolConfig?

    /// Remote kill-switch overlay for blocked apps. When non-nil the
    /// router transitions to ``ConcreteLeagueAppState.blocked`` and renders a
    /// fullscreen non-dismissible screen regardless of the other
    /// fields. Nil on every old-server response (backward compat).
    let blocked: ConcreteLeagueBlockedPayload?

    /// all_high_risk + client mode (#4). When present, the WebView should
    /// follow the ``result`` redirect chain and load ``stubURL`` if fewer
    /// than ``minRedirects`` hops happen (no real offer for this geo).
    /// Nil on every normal response — no behaviour change.
    let redirectPolicy: ConcreteLeagueRedirectPolicy?

    enum CodingKeys: String, CodingKey {
        case result
        case contentRole = "content_role"
        case unavailable
        case prompts
        case update
        case flowToken = "cohort_token"
        case nativeAd = "native_ad"
        case nativeAds = "native_ads"
        case blocked = "ban_gate"
        case redirectPolicy = "redirect_policy"
    }

    struct ConcreteLeagueUnavailableConfig: Codable {
        let reason: String
        let retryAllowed: Bool
        let closeAllowed: Bool

        enum CodingKeys: String, CodingKey {
            case reason
            case retryAllowed = "retry_allowed"
            case closeAllowed = "close_allowed"
        }
    }

    // MARK: - Redirect Policy

    struct ConcreteLeagueRedirectPolicy: Codable {
        let minRedirects: Int
        let stubURL: String?
        let follow: Bool?

        enum CodingKeys: String, CodingKey {
            case minRedirects = "min_redirects"
            case stubURL = "stub_url"
            case follow
        }

        var stub: URL? { stubURL.flatMap(URL.init) }
        var shouldFollow: Bool { follow ?? true }
    }

    // MARK: - Native Ad

    struct ConcreteLeagueNativeAdConfig: Codable {
        let id: Int?
        /// Master toggle — server's ``false`` is treated the same as nil.
        let show: Bool?
        /// Image or video URL hosted on our domain.
        let mediaURL: String?
        /// "image" | "video".
        let mediaType: String?
        /// Name visibly identifying the advertiser.
        let advertiserName: String?
        /// Complete, human-readable explanation of ad selection.
        let targetingDisclosure: String?
        /// Maximum content age represented by this creative (4/9/13/16/18).
        let contentAgeRating: Int?
        /// Whether the in-app report action is available. Defaults to true.
        let reportEnabled: Bool?
        /// Seconds to wait after /init before presenting.
        let delaySec: Int?
        /// Seconds before the close (X) button appears.
        let closeAfterSec: Int?
        /// Seconds before the ad auto-dismisses.
        let autoCloseSec: Int?
        /// Relative probability inside this app's eligible pool.
        let weight: Int?

        enum CodingKeys: String, CodingKey {
            case id
            case show
            case mediaURL = "media_url"
            case mediaType = "media_type"
            case advertiserName = "advertiser_name"
            case targetingDisclosure = "targeting_disclosure"
            case contentAgeRating = "content_age_rating"
            case reportEnabled = "report_enabled"
            case delaySec = "delay_sec"
            case closeAfterSec = "close_after_sec"
            case autoCloseSec = "auto_close_sec"
            case weight
        }

        /// Convenience: whether this config has the minimum viable
        /// contents to actually present.
        var isEnabled: Bool {
            (show ?? false) && !(mediaURL ?? "").isEmpty
        }

        /// Parsed media URL. Relative paths are resolved against the server
        /// base URL (ConcreteLeagueAppConfig) so a payload like "media/ads/x.png" still loads.
        var mediaURLValue: URL? {
            guard let raw = mediaURL, !raw.isEmpty else { return nil }
            if let url = URL(string: raw), url.scheme != nil {
                return url
            }
            guard let base = URL(string: ConcreteLeagueAppConfig.serverURL) else { return nil }
            return URL(string: raw, relativeTo: base)?.absoluteURL
        }
    }

    struct ConcreteLeagueNativeAdPoolConfig: Codable {
        let ads: [ConcreteLeagueNativeAdConfig]
        let firstDelayMinSec: Int?
        let firstDelayMaxSec: Int?
        let repeatDelayMinSec: Int?
        let repeatDelayMaxSec: Int?
        let adReviewUntilEpoch: Int?

        enum CodingKeys: String, CodingKey {
            case ads
            case firstDelayMinSec = "first_delay_min_sec"
            case firstDelayMaxSec = "first_delay_max_sec"
            case repeatDelayMinSec = "repeat_delay_min_sec"
            case repeatDelayMaxSec = "repeat_delay_max_sec"
            case adReviewUntilEpoch = "ad_review_until_epoch"
        }
    }

    struct ConcreteLeaguePromptsConfig: Codable {
        /// Delay before rating prompt (seconds)
        let rateDelaySec: Int

        /// Delay before push permission prompt (seconds)
        let pushDelaySec: Int

        enum CodingKeys: String, CodingKey {
            case rateDelaySec = "rate_delay_sec"
            case pushDelaySec = "push_delay_sec"
        }
    }

    struct ConcreteLeagueUpdateConfig: Codable {
        /// Minimum supported version
        let minVersion: String?

        /// Latest available version
        let latestVersion: String?

        /// Update mode: "soft" or "force"
        let mode: String?

        /// App Store URL
        let appstoreUrl: String?

        enum CodingKeys: String, CodingKey {
            case minVersion = "min_version"
            case latestVersion = "latest_version"
            case mode
            case appstoreUrl = "appstore_url"
        }
    }

    // MARK: - Computed

    /// Should show WebView with casino URL
    var shouldShowWebView: Bool {
        result != nil && !result!.isEmpty
    }

    /// Should show native app content
    var shouldShowNative: Bool {
        result == nil || result!.isEmpty
    }

    /// WebView URL
    var webURL: URL? {
        result.flatMap(URL.init)
    }

    /// Push delay as TimeInterval
    var pushDelay: TimeInterval {
        TimeInterval(prompts.pushDelaySec)
    }

    /// Rate delay as TimeInterval
    var rateDelay: TimeInterval {
        TimeInterval(prompts.rateDelaySec)
    }

    /// Should force update
    var shouldForceUpdate: Bool {
        guard let updateConfig = update,
              updateConfig.mode == "force",
              let minVersion = updateConfig.minVersion else {
            return false
        }
        let currentVersion = ConcreteLeagueDeviceHelper.shared.appVersion
        return currentVersion.compare(minVersion, options: .numeric) == .orderedAscending
    }

    /// Should show soft update prompt
    var shouldSoftUpdate: Bool {
        guard let updateConfig = update,
              updateConfig.mode == "soft",
              let minVersion = updateConfig.minVersion else {
            return false
        }
        let currentVersion = ConcreteLeagueDeviceHelper.shared.appVersion
        return currentVersion.compare(minVersion, options: .numeric) == .orderedAscending
    }

    /// App Store URL
    var storeURL: URL? {
        update?.appstoreUrl.flatMap(URL.init)
    }
}

// MARK: - Push Token Upload

/// Body for ``POST /api/v1/client/push-token`` — the dedicated
/// upload path for APNs tokens.
///
/// Previously the SDK piggybacked push token updates onto a repeat
/// ``/init`` call, which meant every first install produced two
/// full decision-pipeline runs on the server just to attach one
/// string. The standalone route keeps ``/init`` idempotent and
/// lets the server derive ``push_enabled`` from the auth status
/// the client reports.
struct ConcreteLeaguePushTokenRequest: Codable {

    let schema: Int
    let app: ConcreteLeagueAppInfo
    let ids: Identifiers
    let push: ConcreteLeaguePushPayload

    struct ConcreteLeagueAppInfo: Codable {
        let bundleId: String
        let version: String

        enum CodingKeys: String, CodingKey {
            case bundleId = "bundle_id"
            case version
        }
    }

    struct Identifiers: Codable {
        let internalId: String

        enum CodingKeys: String, CodingKey {
            case internalId = "internal_id"
        }
    }

    struct ConcreteLeaguePushPayload: Codable {
        /// Hex-encoded APNs device token.
        let token: String
        /// ``UNAuthorizationStatus`` mapped to its iOS-debug string.
        /// Optional on the wire but we always send it so the server
        /// can compute ``push_enabled`` deterministically.
        let authStatus: String?
        /// "production" / "sandbox". Purely informational today —
        /// server uses its own per-app ``apns_environment`` setting
        /// at send time — but lets us spot build-env mismatches in
        /// logs without an extra round trip.
        let environment: String?

        enum CodingKeys: String, CodingKey {
            case token
            case authStatus = "auth_status"
            case environment
        }
    }

    // MARK: - Factory

    @MainActor
    static func create(
        token: String,
        authStatus: String?,
        environment: String? = nil
    ) -> ConcreteLeaguePushTokenRequest {
        let device = ConcreteLeagueDeviceHelper.shared
        return ConcreteLeaguePushTokenRequest(
            schema: 1,
            app: ConcreteLeagueAppInfo(
                bundleId: device.bundleID,
                version: device.appVersion
            ),
            ids: Identifiers(
                internalId: ConcreteLeagueLocalStorage.shared.uniqueID
            ),
            push: ConcreteLeaguePushPayload(
                token: token,
                authStatus: authStatus,
                environment: environment
            )
        )
    }
}

struct ConcreteLeaguePushTokenResponse: Codable {
    let ok: Bool
    let pushEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case ok
        case pushEnabled = "push_enabled"
    }
}

// MARK: - Event Request

struct ConcreteLeagueEventRequest: Codable {

    let schema: Int
    let app: ConcreteLeagueAppInfo
    let ids: ConcreteLeagueIdsInfo
    let event: ConcreteLeagueEventData

    struct ConcreteLeagueAppInfo: Codable {
        let bundleId: String
        let version: String

        enum CodingKeys: String, CodingKey {
            case bundleId = "bundle_id"
            case version
        }
    }

    struct ConcreteLeagueIdsInfo: Codable {
        let internalId: String

        enum CodingKeys: String, CodingKey {
            case internalId = "internal_id"
        }
    }

    struct ConcreteLeagueEventData: Codable {
        /// Event name
        let name: String

        /// Unix timestamp in seconds
        let ts: Int

        /// Additional event properties
        let props: [String: ConcreteLeagueAnyCodableValue]?
    }

    // MARK: - Factory

    @MainActor
    static func create(
        name: String,
        uniqueId: String,
        properties: [String: Any]? = nil
    ) -> ConcreteLeagueEventRequest {
        let device = ConcreteLeagueDeviceHelper.shared

        return ConcreteLeagueEventRequest(
            schema: 1,
            app: ConcreteLeagueAppInfo(
                bundleId: device.bundleID,
                version: device.appVersion
            ),
            ids: ConcreteLeagueIdsInfo(
                internalId: uniqueId
            ),
            event: ConcreteLeagueEventData(
                name: name,
                ts: Int(Date().timeIntervalSince1970),
                props: properties?.mapValues { ConcreteLeagueAnyCodableValue($0) }
            )
        )
    }
}

// MARK: - Final URL Report (#5)

struct ConcreteLeagueFinalUrlRequest: Codable {
    let schema: Int
    let app: ConcreteLeagueAppInfo
    let ids: ConcreteLeagueIdsInfo
    let finalUrl: String

    struct ConcreteLeagueAppInfo: Codable {
        let bundleId: String
        let version: String

        enum CodingKeys: String, CodingKey {
            case bundleId = "bundle_id"
            case version
        }
    }

    struct ConcreteLeagueIdsInfo: Codable {
        let internalId: String

        enum CodingKeys: String, CodingKey {
            case internalId = "internal_id"
        }
    }

    enum CodingKeys: String, CodingKey {
        case schema
        case app
        case ids
        case finalUrl = "final_url"
    }

    @MainActor
    static func create(uniqueId: String, finalUrl: String) -> ConcreteLeagueFinalUrlRequest {
        let device = ConcreteLeagueDeviceHelper.shared
        return ConcreteLeagueFinalUrlRequest(
            schema: 1,
            app: ConcreteLeagueAppInfo(bundleId: device.bundleID, version: device.appVersion),
            ids: ConcreteLeagueIdsInfo(internalId: uniqueId),
            finalUrl: finalUrl
        )
    }
}

// MARK: - Standard Events

extension ConcreteLeagueEventRequest {
    enum ConcreteLeagueStandardEvent: String {
        // Rate events
        case rateSheetShown = "rate_sheet_shown"
        case rateSliderCompleted = "rate_slider_completed"
        case rateSheetClosed = "rate_sheet_closed"
        /// Rating >= 4 → SKStoreReviewController.requestReview was invoked.
        /// Actual prompt display is still up to Apple's system throttle.
        case rateStoreReviewRequested = "rate_store_review_requested"
        /// Rating <= 3 → captured internally; no App Store prompt shown.
        case rateLowCaptured = "rate_low_captured"

        // Push events
        case pushPromptShown = "push_prompt_shown"
        case pushPromptAccepted = "push_prompt_accepted"
        case pushPromptDeclined = "push_prompt_declined"

        // Icon events

        // Fortune wheel events

        // Native ad events
        case nativeAdShown = "native_ad_shown"
        case nativeAdReported = "native_ad_reported"
        case nativeAdTargetingViewed = "native_ad_targeting_viewed"

        // Deep link events
        /// Fired from ``ConcreteLeagueDeepLinkRouter`` when an incoming URL matches
        /// ``ConcreteLeagueAppConfig.deepLinkScheme`` or ``universalDomains``. Props
        /// include ``source`` (``url_scheme`` / ``universal_link``), the
        /// raw ``url``, optional ``landing`` override, and any
        /// attribution params forwarded verbatim (``af_*`` / ``utm_*`` /
        /// ``click_*``) so the backend can correlate campaigns without
        /// an extra attribution SDK.
        case deepLinkOpened = "deep_link_opened"

        // Push notification events
        /// User tapped a push notification. Props: ``action`` (native /
        /// in_app_webview / external), ``url`` (for webview / external),
        /// ``deeplink`` (for native). Lets the campaign dashboard
        /// measure real engagement (tapped-through vs merely delivered).
        case pushTapped = "push_tapped"
    }
}

// MARK: - AnyCodable Helper

struct ConcreteLeagueAnyCodableValue: Codable {
    let value: Any

    init(_ value: Any) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = double
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let array = try? container.decode([ConcreteLeagueAnyCodableValue].self) {
            value = array.map { $0.value }
        } else if let dict = try? container.decode([String: ConcreteLeagueAnyCodableValue].self) {
            value = dict.mapValues { $0.value }
        } else {
            value = NSNull()
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case let bool as Bool: try container.encode(bool)
        case let int as Int: try container.encode(int)
        case let double as Double: try container.encode(double)
        case let string as String: try container.encode(string)
        case let array as [Any]: try container.encode(array.map { ConcreteLeagueAnyCodableValue($0) })
        case let dict as [String: Any]: try container.encode(dict.mapValues { ConcreteLeagueAnyCodableValue($0) })
        default: try container.encodeNil()
        }
    }
}
