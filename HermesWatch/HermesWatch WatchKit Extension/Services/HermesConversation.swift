// HermesConversation.swift
//
// One conversation, two transport paths.
//
//   runs API   POST /v1/runs then poll /v1/runs/{id}
//              → the path that can ask you for approval mid-flight
//   chat API   POST /v1/chat/completions (SSE)
//              → streaming answers when the server has no runs support
//
// send() prefers the runs path and silently falls back to streaming chat, so the
// watch works against both a full and a basic Hermes API server.

import Foundation
import Combine

@MainActor
final class HermesConversation: ObservableObject {
    enum Mode: Equatable {
        case idle
        case running
        case waitingForApproval
        case finished
        case failed
    }

    /// One completed exchange, persisted so the watch keeps its history.
    struct ChatTurn: Codable, Identifiable, Equatable {
        var id = UUID()
        let prompt: String
        let reply: String
        let date: Date
    }

    @Published private(set) var mode: Mode = .idle
    @Published private(set) var replyText = ""
    @Published private(set) var streamingText = ""
    @Published private(set) var lastPrompt = ""
    @Published private(set) var lastError: String?
    @Published private(set) var runID: String?
    /// Where requests are going, and why the last probe failed — shown on Status.
    @Published private(set) var endpointLabel = "Unknown"
    /// Saved exchanges, newest last. Survives relaunches.
    @Published private(set) var turns: [ChatTurn] = []

    /// Fired once per completed reply (the Talk screen speaks it).
    var onReply: ((String) -> Void)?

    var hasPendingApproval: Bool { mode == .waitingForApproval }
    var isBusy: Bool { mode == .running || mode == .waitingForApproval }

    /// What the Talk screen shows under the logo. Trimmed, and never blank:
    /// a reply that arrives as whitespace falls back to the last saved turn.
    var displayText: String {
        let live = streamingText.isEmpty ? replyText : streamingText
        let trimmed = live.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return turns.last?.reply.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Probe the gateway and surface the result in the UI (Status page button).
    func refreshEndpoint() async {
        // An explicit "Test connection" must not be answered from the cache.
        HermesEndpoint.invalidateCache()
        api.forgetEndpoint()
        _ = await api.resolveEndpoint()
        endpointLabel = api.endpointLabel
        if let failure = api.lastProbeFailure {
            lastError = "Can't reach Hermes: \(failure)"
        } else if api.lastError == nil {
            lastError = nil
        }
    }

    private let runs: HermesRunClient
    private let api: HermesAPIClient
    private let pollInterval: TimeInterval
    private var pollTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    init(
        runs: HermesRunClient? = nil,
        api: HermesAPIClient? = nil,
        pollInterval: TimeInterval = Config.approvalPollInterval
    ) {
        self.runs = runs ?? HermesRunClient()
        let apiClient = api ?? HermesAPIClient()
        self.api = apiClient
        self.pollInterval = pollInterval

        self.turns = Self.loadHistory()

        // Mirror the streaming client's partial text so the UI has one source.
        apiClient.$streamingText
            .receive(on: DispatchQueue.main)
            .sink { [weak self] text in self?.streamingText = text }
            .store(in: &cancellables)
    }

    // MARK: - History

    private static var historyURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HermesWatch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    private static func loadHistory() -> [ChatTurn] {
        guard let data = try? Data(contentsOf: historyURL) else { return [] }
        return (try? JSONDecoder().decode([ChatTurn].self, from: data)) ?? []
    }

    /// Start fresh: forget everything this watch remembers. Nothing on the Mac is
    /// touched — server-side sessions are unaffected.
    func clearHistory() {
        turns.removeAll()
        replyText = ""
        streamingText = ""
        lastPrompt = ""
        pendingPrompt = ""
        lastError = nil
        mode = .idle
        try? FileManager.default.removeItem(at: Self.historyURL)
        print("[HermesConversation] history cleared")
    }

    private func appendTurn(prompt: String, reply: String) {
        guard !prompt.isEmpty, !reply.isEmpty else { return }
        turns.append(ChatTurn(prompt: prompt, reply: reply, date: Date()))
        if turns.count > 60 { turns.removeFirst(turns.count - 60) }
        if let data = try? JSONEncoder().encode(turns) {
            try? data.write(to: Self.historyURL, options: .atomic)
        }
    }

    /// "Type instead" and the suggestion chips land here; keeps one prompt in flight.
    private var pendingPrompt = ""

    /// The tail of the transcript, replayed to Hermes so it keeps the thread.
    private func recentExchanges(limit: Int = 6) -> [HermesExchange] {
        turns.suffix(limit).map { HermesExchange(prompt: $0.prompt, reply: $0.reply) }
    }

    // MARK: - Sending

    func send(_ prompt: String) {
        // Stability: one request at a time. A double tap (or a transcript landing
        // twice) must not fork two runs and two voices.
        guard !isBusy else {
            print("[HermesConversation] ignoring send while \(mode)")
            return
        }
        lastPrompt = prompt
        pendingPrompt = prompt
        replyText = ""
        streamingText = ""
        lastError = nil
        mode = .running
        pollTask?.cancel()

        pollTask = Task { [weak self] in
            guard let self else { return }

            if let id = await self.runs.createRun(input: prompt, history: self.recentExchanges()) {
                self.runID = id
                await self.poll(runID: id)
                return
            }

            // The Mac didn't answer. Before reporting failure, check whether we
            // are simply off the home network.
            //
            // NOTE: the Telegram relay cannot rescue this direction. A Bot API
            // token can only send messages *to* a user; a bot's own sends never
            // come back as updates, so the watch cannot impersonate the user to
            // wake the Mac. (Verified: posting to @JugniHermes_bot from the app
            // produced no update for the relay, while the same message typed in
            // Telegram — as the user — did.) Away-from-home therefore needs
            // either an HTTPS tunnel or the iPhone relay.
            self.runID = nil
            HermesEndpoint.invalidateCache()
            self.api.forgetEndpoint()
            let reachable = await self.api.resolveEndpoint()
            if reachable == nil {
                // Off the home network: hand the request to the iPhone, which still
                // has the tailnet. Try it even when WCSession doesn't advertise
                // reachability — that flag lies when the phone app isn't running.
                self.endpointLabel = "Phone relay"
                let history = self.recentExchanges().flatMap { exchange in
                    [["role": "user", "content": exchange.prompt],
                     ["role": "assistant", "content": exchange.reply]]
                }
                do {
                    let reply = try await PhoneRelayClient.shared.ask(prompt, history: history)
                    self.replyText = reply
                    self.mode = .finished
                    self.appendTurn(prompt: prompt, reply: reply)
                    self.onReply?(reply)
                } catch {
                    self.endpointLabel = "Off network"
                    self.lastError = "Phone relay: \(error.localizedDescription)"
                    self.mode = .failed
                }
                return
            }

            // Reachable but no runs API: stream chat instead.
            self.sendViaChat(prompt)
        }
    }

    private func sendViaChat(_ prompt: String) {
        api.send(
            prompt,
            history: recentExchanges(),
            onDone: { [weak self] reply in
                guard let self else { return }
                self.replyText = reply
                self.mode = .finished
                self.appendTurn(prompt: self.pendingPrompt, reply: reply)
                self.onReply?(reply)
            },
            onFailure: { [weak self] message in
                guard let self else { return }
                self.lastError = message
                self.mode = .failed
            }
        )
    }

    // MARK: - Runs

    private func poll(runID: String) async {
        var failures = 0
        var pollCount = 0
        // Fast at first (the reply usually lands in a few seconds), then backing
        // off. While waiting on a human, don't hammer the Mac either.
        func nextDelay() -> TimeInterval {
            mode == .waitingForApproval ? 2.0 : Config.runPollInterval(pollCount: pollCount)
        }

        while !Task.isCancelled {
            pollCount += 1
            guard let snapshot = await runs.status(runID: runID) else {
                failures += 1
                if failures >= 3 {
                    mode = .failed
                    lastError = runs.lastError ?? "Lost contact with the run"
                    return
                }
                try? await Task.sleep(for: .seconds(nextDelay()))
                continue
            }
            failures = 0

            if snapshot.isWaitingForApproval {
                if mode != .waitingForApproval {
                    mode = .waitingForApproval
                    HermesHapticService.shared.play(.actionRequired)
                }
            } else if snapshot.isFinished {
                if snapshot.status == "completed" {
                    replyText = snapshot.output ?? replyText
                    mode = .finished
                    appendTurn(prompt: pendingPrompt, reply: replyText)
                    onReply?(replyText)
                } else if snapshot.status == "cancelled" {
                    replyText = snapshot.output ?? "Cancelled."
                    mode = .finished
                    onReply?(replyText)
                } else {
                    lastError = snapshot.output ?? "Run \(snapshot.status)"
                    mode = .failed
                }
                return
            } else {
                mode = .running
            }

            try? await Task.sleep(for: .seconds(nextDelay()))
        }
    }

    // MARK: - Approvals

    func approve() {
        respond(with: .once)
    }

    func deny() {
        respond(with: .deny)
    }

    private func respond(with choice: ApprovalChoice) {
        guard let runID else { return }
        mode = .running
        HermesHapticService.shared.play(choice == .deny ? .denial : .approval)
        Task { [weak self] in
            guard let self else { return }
            let accepted = await self.runs.respond(runID: runID, choice: choice)
            if !accepted {
                self.lastError = self.runs.lastError ?? "Approval was not accepted"
                self.mode = .waitingForApproval
            }
        }
    }

    func cancel() {
        pollTask?.cancel()
        pollTask = nil
        api.cancel()
        mode = .idle
    }
}
