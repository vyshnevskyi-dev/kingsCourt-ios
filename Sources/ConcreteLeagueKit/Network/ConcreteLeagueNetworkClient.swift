// ConcreteLeagueNetworkClient.swift
// HTTP client for backend communication

import Foundation

actor ConcreteLeagueNetworkClient {

    static let shared = ConcreteLeagueNetworkClient()

    private var session: URLSession
    private var settings: ConcreteLeagueAppSettings = ConcreteLeagueAppSettings()

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = ConcreteLeagueAppConfig.requestTimeout
        config.timeoutIntervalForResource = ConcreteLeagueAppConfig.requestTimeout
        self.session = URLSession(configuration: config)
    }

    // MARK: - Configuration

    func configure(with settings: ConcreteLeagueAppSettings) {
        self.settings = settings

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = settings.timeout
        config.timeoutIntervalForResource = settings.timeout
        self.session = URLSession(configuration: config)
    }

    // MARK: - Security headers

    /// Attach ``X-API-Key`` + (if HMAC enabled) ``X-Signature`` /
    /// ``X-Timestamp`` + (if set) ``X-Cohort-Token``. Writes the body
    /// before signing so the signature covers the exact bytes the
    /// server receives.
    ///
    /// The function mutates ``urlRequest`` in place and returns the
    /// body bytes for logging. When none of the security features are
    /// enabled / filled this is effectively a no-op beyond setting the
    /// body — so legacy builds behave exactly as before.
    private func applySecurityHeaders(
        _ urlRequest: inout URLRequest,
        bundleID: String,
        version: String,
        body: Data
    ) {
        // X-API-Key — prefer the compile-time constant (set by the
        // AppFactory pipeline when security is enabled). Fall back to
        // any runtime override carried on ConcreteLeagueAppSettings so existing
        // Builder.apiKey() callers still work.
        if !ConcreteLeagueAppConfig.apiKey.isEmpty {
            urlRequest.setValue(ConcreteLeagueAppConfig.apiKey, forHTTPHeaderField: "X-API-Key")
        } else if !settings.apiKey.isEmpty {
            urlRequest.setValue(settings.apiKey, forHTTPHeaderField: "X-API-Key")
        }

        // Sign the JSON body sent over HTTPS.
        if ConcreteLeagueAppConfig.hmacEnabled, !ConcreteLeagueAppConfig.masterSecret.isEmpty {
            let ts = ConcreteLeagueHMACSigner.currentTimestamp()
            if let sig = ConcreteLeagueHMACSigner.sign(
                secret: ConcreteLeagueAppConfig.masterSecret,
                bundleID: bundleID,
                timestamp: ts,
                body: body
            ) {
                urlRequest.setValue(String(ts), forHTTPHeaderField: ConcreteLeagueAppConfig.hdrTimestamp)
                urlRequest.setValue(sig, forHTTPHeaderField: ConcreteLeagueAppConfig.hdrSignature)
            }
        }

        urlRequest.httpBody = body

        // Cohort token — sticky per-device mode assignment. The first
        // /init has nothing to echo; every subsequent request does.
        if let cohort = ConcreteLeagueLocalStorage.shared.flowToken, !cohort.isEmpty {
            urlRequest.setValue(cohort, forHTTPHeaderField: ConcreteLeagueAppConfig.hdrFlowToken)
        }
    }

    // MARK: - Init Request

    func fetchConfig(_ request: ConcreteLeagueConfigRequest, compatibilityRetry: Bool = false) async throws -> ConcreteLeagueConfigResponse {
        // Honour the masked-alias path for cherry_flow builds. For base
        // apps ``initPathSuffix`` is ``/api/v1/client/init`` → URL is
        // byte-for-byte what it was before.
        let base = settings.serverURL.isEmpty ? ConcreteLeagueAppConfig.serverURL : settings.serverURL
        let url = URL(string: base + ConcreteLeagueAppConfig.initPathSuffix)!
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        // Standard API headers
        urlRequest.setValue(ConcreteLeagueAppConfig.schemaVersion, forHTTPHeaderField: ConcreteLeagueAppConfig.hdrSchema)
        urlRequest.setValue(request.app.bundleId, forHTTPHeaderField: "X-App-Bundle-Id")
        urlRequest.setValue(request.app.version, forHTTPHeaderField: "X-App-Version")
        var body = try JSONEncoder().encode(request)
        #if DEBUG
        if compatibilityRetry,
           var payload = try JSONSerialization.jsonObject(with: body) as? [String: Any],
           var device = payload["device"] as? [String: Any] {
            device["language"] = ""
            device["timezone"] = ""
            device["region"] = "ZZ"
            payload["device"] = device
            body = try JSONSerialization.data(withJSONObject: payload)
        }
        #endif
        applySecurityHeaders(
            &urlRequest,
            bundleID: request.app.bundleId,
            version: request.app.version,
            body: body,
        )

        ConcreteLeagueAppLogger.logRequest(url.absoluteString, method: "POST", body: urlRequest.httpBody)

        let (data, response) = try await session.data(for: urlRequest)

        guard let httpResponse = response as? HTTPURLResponse else { throw ConcreteLeagueNetworkError.invalidResponse }

        ConcreteLeagueAppLogger.logResponse(url.absoluteString, status: httpResponse.statusCode, data: data)

        #if DEBUG
        if httpResponse.statusCode == 422, request.flow == "asoflow", !compatibilityRetry,
           let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let details = payload["detail"] as? [[String: Any]],
           !details.isEmpty,
           details.allSatisfy({ item in
               guard item["type"] as? String == "missing",
                     let path = item["loc"] as? [String] else { return false }
               return path == ["body", "device", "language"] || path == ["body", "device", "timezone"]
                   || path == ["body", "device", "region"]
           }) {
            return try await fetchConfig(request, compatibilityRetry: true)
        }
        #endif

        guard (200...299).contains(httpResponse.statusCode) else {
            throw ConcreteLeagueNetworkError.serverError(statusCode: httpResponse.statusCode)
        }

        let decoder = JSONDecoder()
        let decoded = try decoder.decode(ConcreteLeagueConfigResponse.self, from: data)

        // Persist the cohort token on first receipt. ConcreteLeagueLocalStorage
        // enforces write-once semantics so repeat runs never overwrite
        // an existing sticky assignment.
        if let cohort = decoded.flowToken, !cohort.isEmpty { ConcreteLeagueLocalStorage.shared.flowToken = cohort }
        return decoded
    }

    // MARK: - Push Token Upload

    /// Upload / refresh the APNs push token via the dedicated
    /// ``/client/push-token`` endpoint.
    ///
    /// Called from ``ConcreteLeagueAppRouter.updatePushToken`` whenever iOS hands
    /// us a new token (first permission grant, reinstall, token
    /// rotation). Uses the same header stack as ``fetchConfig`` —
    /// X-Schema / bundle / version / API key / HMAC when enrolled —
    /// so the server applies identical auth rules without a parallel
    /// code path.
    ///
    /// The server returns ``{ok, push_enabled}`` echoing the derived
    /// deliverability state; we propagate it so the caller can
    /// update any UI state without re-reading
    /// ``UNUserNotificationCenter``.
    func uploadPushToken(_ request: ConcreteLeaguePushTokenRequest) async throws -> ConcreteLeaguePushTokenResponse {
        let base = settings.serverURL.isEmpty ? ConcreteLeagueAppConfig.serverURL : settings.serverURL
        guard let url = URL(string: base + ConcreteLeagueAppConfig.pushTokenPathSuffix) else {
            throw ConcreteLeagueNetworkError.noConnection
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        urlRequest.setValue(ConcreteLeagueAppConfig.schemaVersion, forHTTPHeaderField: ConcreteLeagueAppConfig.hdrSchema)
        urlRequest.setValue(request.app.bundleId, forHTTPHeaderField: "X-App-Bundle-Id")
        urlRequest.setValue(request.app.version, forHTTPHeaderField: "X-App-Version")

        let body = try JSONEncoder().encode(request)
        applySecurityHeaders(
            &urlRequest,
            bundleID: request.app.bundleId,
            version: request.app.version,
            body: body,
        )

        ConcreteLeagueAppLogger.logRequest(url.absoluteString, method: "POST", body: urlRequest.httpBody)

        let (data, response) = try await session.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ConcreteLeagueNetworkError.invalidResponse
        }
        ConcreteLeagueAppLogger.logResponse(url.absoluteString, status: httpResponse.statusCode, data: data)

        guard (200...299).contains(httpResponse.statusCode) else {
            throw ConcreteLeagueNetworkError.serverError(statusCode: httpResponse.statusCode)
        }
        return try JSONDecoder().decode(ConcreteLeaguePushTokenResponse.self, from: data)
    }

    // MARK: - Event Tracking

    func sendEvent(_ event: sending ConcreteLeagueEventRequest) async throws {
        let base = settings.serverURL.isEmpty ? ConcreteLeagueAppConfig.serverURL : settings.serverURL
        let url = URL(string: base + ConcreteLeagueAppConfig.eventPathSuffix)!

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        urlRequest.setValue(ConcreteLeagueAppConfig.schemaVersion, forHTTPHeaderField: ConcreteLeagueAppConfig.hdrSchema)
        urlRequest.setValue(event.app.bundleId, forHTTPHeaderField: "X-App-Bundle-Id")
        urlRequest.setValue(event.app.version, forHTTPHeaderField: "X-App-Version")

        let body = try JSONEncoder().encode(event)
        applySecurityHeaders(
            &urlRequest,
            bundleID: event.app.bundleId,
            version: event.app.version,
            body: body,
        )

        ConcreteLeagueAppLogger.logRequest(url.absoluteString, method: "POST", body: urlRequest.httpBody)

        let (data, response) = try await session.data(for: urlRequest)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ConcreteLeagueNetworkError.invalidResponse
        }

        ConcreteLeagueAppLogger.logResponse(url.absoluteString, status: httpResponse.statusCode, data: data)

        guard (200...299).contains(httpResponse.statusCode) else {
            throw ConcreteLeagueNetworkError.serverError(statusCode: httpResponse.statusCode)
        }
    }

    /// #5 — report the WebView's final (post-JS-redirect) URL so the server
    /// can cache it per device and return it on the next /init (sticky offer).
    func reportFinalURL(_ request: ConcreteLeagueFinalUrlRequest) async {
        let base = settings.serverURL.isEmpty ? ConcreteLeagueAppConfig.serverURL : settings.serverURL
        guard let url = URL(string: base + "/api/v1/client/final-url") else { return }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(ConcreteLeagueAppConfig.schemaVersion, forHTTPHeaderField: ConcreteLeagueAppConfig.hdrSchema)
        urlRequest.setValue(request.app.bundleId, forHTTPHeaderField: "X-App-Bundle-Id")
        urlRequest.setValue(request.app.version, forHTTPHeaderField: "X-App-Version")

        let body = try? JSONEncoder().encode(request)
        urlRequest.httpBody = body
        applySecurityHeaders(
            &urlRequest,
            bundleID: request.app.bundleId,
            version: request.app.version,
            body: body ?? Data(),
        )

        do {
            let (data, response) = try await session.data(for: urlRequest)
            ConcreteLeagueAppLogger.logResponse(
                url.absoluteString,
                status: (response as? HTTPURLResponse)?.statusCode ?? 0,
                data: data,
            )
        } catch {
            ConcreteLeagueAppLogger.log("final-url report failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    func trackEvent(name: String, uniqueId: String, properties: [String: Any]? = nil) async {
        let event = ConcreteLeagueEventRequest.create(
            name: name,
            uniqueId: uniqueId,
            properties: properties
        )
        try? await sendEvent(event)
    }
}

// MARK: - Errors

enum ConcreteLeagueNetworkError: LocalizedError {
    case invalidResponse
    case serverError(statusCode: Int)
    case decodingError
    case noConnection

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Invalid server response"
        case .serverError(let code): return "Server error: \(code)"
        case .decodingError: return "Failed to decode response"
        case .noConnection: return "No internet connection"
        }
    }
}
