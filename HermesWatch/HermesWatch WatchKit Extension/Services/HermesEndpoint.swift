// HermesEndpoint.swift
//
// Picks which base URL of the Hermes API server to use.
//
// A watch is often on the home LAN and sometimes on cellular hundreds of
// kilometres away, and the two need different addresses (LAN IP vs a public
// TLS tunnel). Rather than making the wearer choose, the app probes
// /v1/models on each candidate in order and remembers the first that answers.
//
// The probe reports *why* every candidate failed, so the UI can say
// "timed out" / "could not connect" instead of a shrug.

import Foundation

enum HermesEndpoint {
    struct ProbeResult {
        var url: String?
        var index: Int?
        /// Human-readable reason the last candidate failed (URLError text).
        var failure: String?

        var label: String { HermesEndpoint.label(for: index) }
    }

    /// Probes with its own ephemeral session. `waitsForConnectivity` must be OFF
    /// here: with it on, a dead candidate parks the request instead of failing
    /// fast so the next candidate can be tried.
    ///
    /// A successful result is cached for `Config.endpointCacheLifetime` so a cold
    /// start doesn't pay a round trip before the first message — the single
    /// biggest source of "it feels slow to answer".
    static func resolve(
        candidates: [String],
        apiKey: String,
        timeout: TimeInterval = Config.endpointProbeTimeout
    ) async -> ProbeResult {
        if let cached = cachedResult(candidates: candidates) {
            print("[HermesProbe] using cached \(cached.url ?? "none")")
            return cached
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        let probeSession = URLSession(configuration: configuration)

        var failure: String?

        for (index, base) in candidates.enumerated() {
            guard var components = URLComponents(string: base) else { continue }
            components.path = "/v1/models"
            guard let url = components.url else { continue }

            var request = URLRequest(url: url)
            request.timeoutInterval = timeout
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

            do {
                let (_, response) = try await probeSession.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                // 2xx = reachable and authorised. 401/403 = reachable but the key
                // is wrong, which is a real answer and must surface as such
                // instead of "can't reach Hermes".
                if (200...299).contains(status) || status == 401 || status == 403 {
                    store(url: base, index: index)
                    return ProbeResult(url: base, index: index, failure: nil)
                }
                failure = "HTTP \(status) from \(base)"
            } catch {
                failure = describe(error, base: base)
                // Visible in the device console (devicectl --console) — the app has
                // no other way to explain itself on a 45 mm screen.
                print("[HermesProbe] \(base) failed: \(failure ?? "")")
                continue
            }
        }
        return ProbeResult(url: nil, index: nil, failure: failure)
    }

    /// Watch-friendly explanation of a URLError.
    static func describe(_ error: Error, base: String) -> String {
        guard let urlError = error as? URLError else {
            return "\(error.localizedDescription) (\(base))"
        }
        let reason: String
        switch urlError.code {
        case .timedOut: reason = "timed out — Mac asleep, wrong Wi-Fi, or a firewall"
        case .cannotFindHost: reason = "host not found — check the address"
        case .cannotConnectToHost: reason = "connection refused — is the API server running on 8642?"
        case .networkConnectionLost: reason = "connection dropped"
        case .notConnectedToInternet: reason = "no internet / not on Wi-Fi"
        case .appTransportSecurityRequiresSecureConnection: reason = "blocked by App Transport Security"
        case .secureConnectionFailed: reason = "TLS handshake failed"
        default: reason = "\(urlError.localizedDescription) (code \(urlError.code.rawValue))"
        }
        return "\(reason) — \(base)"
    }

    // MARK: - Probe cache

    private static let cacheURLKey = "hermes.endpoint.url"
    private static let cacheIndexKey = "hermes.endpoint.index"
    private static let cacheTimeKey = "hermes.endpoint.at"

    private static func store(url: String, index: Int) {
        let defaults = UserDefaults.standard
        defaults.set(url, forKey: cacheURLKey)
        defaults.set(index, forKey: cacheIndexKey)
        defaults.set(Date().timeIntervalSince1970, forKey: cacheTimeKey)
    }

    /// Forget where the server was, so the next resolve probes afresh.
    static func invalidateCache() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: cacheURLKey)
        defaults.removeObject(forKey: cacheIndexKey)
        defaults.removeObject(forKey: cacheTimeKey)
    }

    /// A remembered endpoint is reused for a short window, so the first message
    /// after launch doesn't wait for a probe. Anything older is re-checked.
    private static func cachedResult(candidates: [String]) -> ProbeResult? {
        let defaults = UserDefaults.standard
        guard let url = defaults.string(forKey: cacheURLKey), candidates.contains(url) else {
            return nil
        }

        let stamped = defaults.double(forKey: cacheTimeKey)
        let age = Date().timeIntervalSince1970 - stamped
        guard stamped > 0, age >= 0, age < Config.endpointCacheLifetime else { return nil }

        return ProbeResult(url: url, index: defaults.integer(forKey: cacheIndexKey), failure: nil)
    }

    /// Label for the mode indicator: 0 = home, 1 = away, nil = offline.
    static func label(for index: Int?) -> String {
        switch index {
        case .some(0): return "Home"
        case .some(let other): return "Away \(other)"
        case .none: return "Offline"
        }
    }
}
