// HermesAPIClient.swift
//
// Streaming chat client for the Hermes API server, over HTTP/SSE only
// (watchOS forbids WebSockets — see TN3135).
//
// Endpoint resolution: candidates in Config.apiBaseURLs are probed with
// /v1/models; the first that answers is used until it stops answering, at
// which point the list is re-probed (walking out of Wi-Fi range mid-session is
// normal for a watch).

import Foundation
import Combine

// MARK: - SSE decoding

/// Incremental parser for `data: {...}` lines. Value type with no networking
/// inside so it can be unit-tested against real Hermes chunks.
struct ChatStreamDecoder {
    enum Outcome: Equatable {
        case delta(String)
        case done
        case ignore
    }

    private var buffer = ""

    mutating func feed(_ chunk: String) -> [ChatStreamDecoder.Outcome] {
        buffer += chunk
        var outcomes: [Outcome] = []

        while let newline = buffer.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            var line = String(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            if line.hasSuffix("\r") { line.removeLast() }
            if let outcome = parse(line: line) {
                outcomes.append(outcome)
            }
        }
        return outcomes
    }

    private func parse(line: String) -> Outcome? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload.isEmpty { return nil }
        if payload == "[DONE]" { return .done }
        guard let data = payload.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(ChatChunk.self, from: data)
        else { return .ignore }
        if let text = chunk.choices.first?.delta?.content, !text.isEmpty {
            return .delta(text)
        }
        return .ignore
    }

    private struct ChatChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable { let content: String? }
            let delta: Delta?
            let finish_reason: String?
        }
        let choices: [Choice]
    }
}

// MARK: - Conversation context

/// One earlier exchange, replayed as messages so Hermes keeps the thread even
/// though each request is otherwise stateless.
struct HermesExchange {
    let prompt: String
    let reply: String
}

// MARK: - Client

@MainActor
final class HermesAPIClient: ObservableObject {
    @Published private(set) var streamingText = ""
    @Published private(set) var isStreaming = false
    @Published private(set) var lastError: String?
    @Published private(set) var endpointLabel = "Unknown"
    /// Why the last endpoint probe failed (URLError text), for the UI.
    @Published private(set) var lastProbeFailure: String?

    private var streamTask: Task<Void, Never>?
    private var resolvedBase: String?
    private let candidates: [String]
    private let apiKey: String
    private let model: String
    private let sessionKey: String
    private let session: URLSession

    init(
        candidates: [String] = Config.apiBaseURLs,
        apiKey: String = Config.apiKey,
        model: String = Config.apiModel,
        sessionKey: String = Config.sessionKey
    ) {
        self.candidates = candidates
        self.apiKey = apiKey
        self.model = model
        self.sessionKey = sessionKey

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = Config.streamIdleTimeout
        configuration.timeoutIntervalForResource = 600
        configuration.waitsForConnectivity = true
        self.session = URLSession(configuration: configuration)
    }

    var isConfigured: Bool { !apiKey.isEmpty }

    /// Drop the remembered base URL (used by "Test connection").
    func forgetEndpoint() {
        resolvedBase = nil
    }

    /// Probe the candidate endpoints; publishes the result as a label.
    @discardableResult
    func resolveEndpoint() async -> String? {
        if let resolvedBase { return resolvedBase }
        let probe = await HermesEndpoint.resolve(candidates: candidates, apiKey: apiKey)
        resolvedBase = probe.url
        endpointLabel = probe.label
        lastProbeFailure = probe.failure
        print("[HermesProbe] resolved=\(probe.url ?? "none") label=\(probe.label) failure=\(probe.failure ?? "-")")
        return resolvedBase
    }

    func send(
        _ prompt: String,
        history: [HermesExchange] = [],
        onDone: ((String) -> Void)? = nil,
        onFailure: ((String) -> Void)? = nil
    ) {
        guard isConfigured else {
            lastError = "No API key — set Config.apiKey to gateway.api_server.key"
            onFailure?(lastError ?? "")
            return
        }
        cancel()

        streamingText = ""
        lastError = nil
        isStreaming = true

        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                let reply = try await self.stream(prompt: prompt, history: history)
                self.isStreaming = false
                onDone?(reply)
            } catch {
                self.lastError = error.localizedDescription
                self.isStreaming = false
                onFailure?(error.localizedDescription)
            }
        }
    }

    func cancel() {
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
    }

    // MARK: - Networking

    private func stream(prompt: String, history: [HermesExchange]) async throws -> String {
        // First attempt, and if the endpoint has gone away (left the house,
        // Wi-Fi dropped) re-probe and try once more on the new route.
        if await resolveEndpoint() == nil {
            throw HermesAPIError.noEndpoint(candidates: candidates, detail: lastProbeFailure)
        }

        do {
            return try await streamOnce(prompt: prompt, history: history)
        } catch is URLError {
            resolvedBase = nil
            guard await resolveEndpoint() != nil else {
                throw HermesAPIError.noEndpoint(candidates: candidates, detail: lastProbeFailure)
            }
            return try await streamOnce(prompt: prompt, history: history)
        }
    }

    private func streamOnce(prompt: String, history: [HermesExchange]) async throws -> String {
        guard let base = resolvedBase, let url = URL(string: base + "/v1/chat/completions") else {
            throw HermesAPIError.noEndpoint(candidates: candidates, detail: lastProbeFailure)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(sessionKey, forHTTPHeaderField: "X-Hermes-Session-Key")

        // Replay the last few exchanges so follow-ups ("what about tomorrow?") work.
        var messages: [[String: String]] = []
        for exchange in history.suffix(6) {
            messages.append(["role": "user", "content": exchange.prompt])
            messages.append(["role": "assistant", "content": exchange.reply])
        }
        messages.append(["role": "user", "content": prompt])

        let requested = AppSettings.requestedModel
        let body: [String: Any] = [
            "model": requested.isEmpty ? Config.apiModel : requested,
            "provider": "ollama-launch",
            "stream": true,
            "messages": messages,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await session.bytes(for: request)

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            var detail = ""
            for try await line in bytes.lines {
                detail += line
                if detail.count > 400 { break }
            }
            throw HermesAPIError.http(status: http.statusCode, body: detail)
        }

        var decoder = ChatStreamDecoder()
        var reply = ""
        var finished = false

        for try await line in bytes.lines {
            if Task.isCancelled { break }
            for outcome in decoder.feed(line + "\n") {
                switch outcome {
                case .delta(let text):
                    reply += text
                    self.streamingText = reply
                case .done:
                    finished = true
                case .ignore:
                    break
                }
            }
            if finished { break }
        }

        return reply.isEmpty ? "…" : reply
    }
}

enum HermesAPIError: LocalizedError {
    case http(status: Int, body: String)
    case noEndpoint(candidates: [String], detail: String?)

    var errorDescription: String? {
        switch self {
        case .http(let status, let body):
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return "Hermes API \(status)\(trimmed.isEmpty ? "" : ": \(trimmed.prefix(160))")"
        case .noEndpoint(let candidates, let detail):
            let count = "\(candidates.count) endpoint\(candidates.count == 1 ? "" : "s")"
            if let detail, !detail.isEmpty {
                return "Can't reach Hermes (\(count) tried): \(detail)"
            }
            return "Can't reach Hermes (tried \(count))"
        }
    }
}
