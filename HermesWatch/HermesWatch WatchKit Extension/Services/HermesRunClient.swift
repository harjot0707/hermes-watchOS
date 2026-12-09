// HermesRunClient.swift
//
// Approvals over plain HTTP — the only way they can work on a watch.
//
// watchOS blocks WebSockets (TN3135), so Hermes' gateway JSON-RPC socket is not
// an option. The API server exposes a run-based flow over HTTP instead:
//
//   POST /v1/runs                     {"input": "..."}          → run id
//   GET  /v1/runs/{id}                                        → status snapshot
//   POST /v1/runs/{id}/approval      {"choice": "once"}        → resolve
//
// Valid choices: once, session, always, deny (approve/allow are aliases of once).

import Foundation
import Combine

struct RunSnapshot: Decodable, Equatable {
    var runID: String
    var status: String
    var lastEvent: String?
    var output: String?

    var isWaitingForApproval: Bool { status == "waiting_for_approval" }
    var isFinished: Bool {
        ["completed", "failed", "cancelled", "interrupted"].contains(status)
    }

    enum CodingKeys: String, CodingKey {
        case status, output
        case runID = "run_id"
        case lastEvent = "last_event"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.runID = try container.decodeIfPresent(String.self, forKey: .runID) ?? ""
        self.status = try container.decodeIfPresent(String.self, forKey: .status) ?? "unknown"
        self.lastEvent = try container.decodeIfPresent(String.self, forKey: .lastEvent)
        self.output = try container.decodeIfPresent(String.self, forKey: .output)
    }
}

enum ApprovalChoice: String {
    case once, session, always, deny
}

@MainActor
final class HermesRunClient: ObservableObject {
    @Published private(set) var lastError: String?

    private let candidates: [String]
    private let apiKey: String
    private let sessionKey: String
    private let session: URLSession
    private var base: String?

    init(
        candidates: [String] = Config.apiBaseURLs,
        apiKey: String = Config.apiKey,
        sessionKey: String = Config.sessionKey
    ) {
        self.candidates = candidates
        self.apiKey = apiKey
        self.sessionKey = sessionKey
        self.session = URLSession(configuration: .default)
    }

    private func ensureBase() async -> String? {
        if let base { return base }
        let probe = await HermesEndpoint.resolve(candidates: candidates, apiKey: apiKey)
        base = probe.url
        return base
    }

    /// Start a run that can ask for approval mid-flight.
    func createRun(input: String, history: [HermesExchange] = []) async -> String? {
        guard let base = await ensureBase(),
              let url = URL(string: base + "/v1/runs") else { return nil }

        var request = makeRequest(url: url, method: "POST")

        let model = AppSettings.requestedModel.isEmpty ? Config.apiModel : AppSettings.requestedModel
        var body: [String: Any] = [
            "model": model,
            "input": input,
        ]
        if !AppSettings.requestedModel.isEmpty {
            body["provider"] = "ollama-launch"
        }
        if !history.isEmpty {
            var messages: [[String: String]] = []
            for exchange in history.suffix(6) {
                messages.append(["role": "user", "content": exchange.prompt])
                messages.append(["role": "assistant", "content": exchange.reply])
            }
            body["conversation_history"] = messages
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            // 202 Accepted is what Hermes returns when it starts a run. Requiring
            // exactly 200 here made every run look like a failure, so the app fell
            // back to chat — which has no approval channel, so approvals were
            // invisible on the watch.
            guard (200...299).contains(status) else {
                lastError = "createRun failed: HTTP \(status)"
                return nil
            }
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return (json?["id"] as? String) ?? (json?["run_id"] as? String)
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func status(runID: String) async -> RunSnapshot? {
        guard let base = await ensureBase(),
              let url = URL(string: base + "/v1/runs/" + runID) else { return nil }
        do {
            let (data, _) = try await session.data(for: makeRequest(url: url, method: "GET"))
            return try JSONDecoder().decode(RunSnapshot.self, from: data)
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    /// Answer a pending approval. Returns true when the server accepted it.
    @discardableResult
    func respond(runID: String, choice: ApprovalChoice) async -> Bool {
        guard let base = await ensureBase(),
              let url = URL(string: base + "/v1/runs/" + runID + "/approval") else { return false }

        var request = makeRequest(url: url, method: "POST")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["choice": choice.rawValue])

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            if http.statusCode != 200 {
                let body = String(data: data, encoding: .utf8) ?? ""
                lastError = "approval failed: HTTP \(http.statusCode) \(body.prefix(120))"
                return false
            }
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Poll until the run leaves waiting_for_approval, or `timeout` elapses.
    func waitForChange(runID: String, timeout: TimeInterval = 30) async -> RunSnapshot? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled { return nil }
            if let snapshot = await status(runID: runID), !snapshot.isWaitingForApproval {
                return snapshot
            }
            try? await Task.sleep(for: .seconds(Config.approvalPollInterval))
        }
        return nil
    }

    private func makeRequest(url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(sessionKey, forHTTPHeaderField: "X-Hermes-Session-Key")
        return request
    }
}
