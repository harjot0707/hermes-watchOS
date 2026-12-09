// PhoneRelay.swift
//
// Receives prompts from the watch over WatchConnectivity and forwards them to the
// Mac. On the LAN that is the Mac's LAN address (in the gitignored
// ConfigSecrets); anywhere else it is the Mac's tailnet address, which the phone
// can reach because Tailscale runs here.

import Foundation
import WatchConnectivity
import Combine

@MainActor
final class PhoneRelay: NSObject, ObservableObject {
    @Published private(set) var watchReachable = false
    @Published private(set) var lastEndpoint: String?
    @Published private(set) var relayedCount = 0
    @Published private(set) var lastError: String?

    /// LAN first, then the Mac's tailnet address.
    private let candidates = ConfigSecrets.lanAPIBaseURLs + [ConfigSecrets.tailnetAPIURL]

    private var resolvedBase: String?

    func activate() {
        guard WCSession.isSupported() else {
            lastError = "This iPhone doesn't support WatchConnectivity."
            return
        }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    // MARK: - Mac

    func checkMac() async {
        do {
            resolvedBase = try await resolve()
            lastEndpoint = resolvedBase
            lastError = nil
            print("[PhoneRelay] Mac reachable at \(resolvedBase ?? "?")")
        } catch {
            lastEndpoint = nil
            lastError = "Can't reach the Mac: \(error.localizedDescription)"
        }
    }

    private func resolve() async throws -> String {
        if let resolvedBase { return resolvedBase }
        var lastFailure = "no candidates"

        for base in candidates {
            guard let url = URL(string: base + "/v1/models") else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 6
            request.setValue("Bearer \(Config.apiKey)", forHTTPHeaderField: "Authorization")
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                if (200...299).contains(status) || status == 401 || status == 403 {
                    resolvedBase = base
                    return base
                }
                lastFailure = "HTTP \(status) from \(base)"
            } catch {
                lastFailure = "\(error.localizedDescription) (\(base))"
            }
        }
        throw NSError(domain: "PhoneRelay", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: lastFailure])
    }

    /// One non-streaming completion. Simple on purpose: the phone is a pipe, not a
    /// second client, and the watch already speaks its own protocol on the LAN.
    func ask(_ prompt: String, history: [[String: String]]) async throws -> String {
        let base = try await resolve()
        guard let url = URL(string: base + "/v1/chat/completions") else {
            throw NSError(domain: "PhoneRelay", code: 2)
        }

        var messages = history
        messages.append(["role": "user", "content": prompt])

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("Bearer \(Config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": Config.apiModel,
            "stream": false,
            "messages": messages,
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let detail = String(data: data, encoding: .utf8) ?? ""
            throw NSError(domain: "PhoneRelay", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Hermes \(((response as? HTTPURLResponse)?.statusCode ?? -1)): \(detail.prefix(120))"
            ])
        }

        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choices = decoded?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        guard let text = message?["content"] as? String, !text.isEmpty else {
            throw NSError(domain: "PhoneRelay", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Empty reply from Hermes"
            ])
        }
        return text
    }
}

// MARK: - WatchConnectivity

extension PhoneRelay: WCSessionDelegate {
    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in
            self.watchReachable = session.isReachable
            if let error { self.lastError = error.localizedDescription }
            print("[PhoneRelay] activation \(activationState.rawValue) reachable=\(session.isReachable)")
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        WCSession.default.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.watchReachable = session.isReachable }
    }

    /// The watch asks; we answer through the reply handler.
    nonisolated func session(_ session: WCSession,
                             didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        guard let prompt = message["ask"] as? String else {
            replyHandler(["error": "no prompt"])
            return
        }
        let history = message["history"] as? [[String: String]] ?? []

        Task {
            do {
                let reply = try await ask(prompt, history: history)
                await MainActor.run { self.relayedCount += 1 }
                replyHandler(["reply": reply])
            } catch {
                replyHandler(["error": error.localizedDescription])
            }
        }
    }
}
