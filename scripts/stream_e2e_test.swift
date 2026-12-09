// End-to-end harness: drives the real clients against mock Hermes API servers
// over real HTTP + real SSE bytes.
//
//   1. endpoint fallback  — dead first candidate, live second → resolves live
//   2. streaming chat     — deltas assembled into a final reply
//   3. auth failure       — a 401 surfaces as a readable error
//   4. approval flow      — create run → waiting_for_approval → approve → finished
//   5. bad choice         — server rejects an invalid approval choice
//   6. coordinator        — runs path: pending approval → approve → run output
//   7. coordinator        — chat fallback when the server has no runs API
//
// Env: HERMES_TEST_PORT (runs enabled), HERMES_TEST_PORT_NORUNS (runs 404).

import Foundation

@main
struct Harness {
    static func trace(_ message: String) {
        FileHandle.standardError.write(("  · " + message + "\n").data(using: .utf8)!)
    }

    static func main() async {
        trace("start")
        let port = ProcessInfo.processInfo.environment["HERMES_TEST_PORT"] ?? "8902"
        let noRunsPort = ProcessInfo.processInfo.environment["HERMES_TEST_PORT_NORUNS"] ?? "8903"
        let live = "http://127.0.0.1:\(port)"
        let noRuns = "http://127.0.0.1:\(noRunsPort)"
        let dead = "http://127.0.0.1:9"   // discard port: refuses instantly

        var failures = 0
        func check(_ ok: Bool, _ label: String, _ detail: String = "") {
            print("  \(ok ? "PASS" : "FAIL")  \(label)\(detail.isEmpty ? "" : " — \(detail)")")
            if !ok { failures += 1 }
        }

        // MARK: 1+2 — endpoint resolution, then chat through it

        let client = await MainActor.run {
            HermesAPIClient(candidates: [dead, live], apiKey: "test-key",
                            model: "hermes-agent", sessionKey: "harness")
        }

        trace("probing endpoints")
        let label: String = await withCheckedContinuation { continuation in
            Task { @MainActor in
                await client.resolveEndpoint()
                continuation.resume(returning: client.endpointLabel)
            }
        }
        check(label.contains("Away"), "probe skips the dead endpoint and picks the live one", "label=\(label)")

        trace("chat: sending")
        let reply: String = await withCheckedContinuation { continuation in
            Task { @MainActor in
                client.send("hello jarvis", onDone: { reply in
                    continuation.resume(returning: reply)
                })
            }
        }
        let streamed = await MainActor.run { client.streamingText }
        check(reply == "Hello, sir. The watch is talking to Hermes.", "chat streams a full reply", reply)
        check(reply == streamed, "partial text matches final reply")

        // MARK: 3 — auth failure

        let badClient = await MainActor.run {
            HermesAPIClient(candidates: [live], apiKey: "wrong-key",
                            model: "hermes-agent", sessionKey: "harness")
        }
        let badError: String = await withCheckedContinuation { continuation in
            Task { @MainActor in
                badClient.send("hello", onDone: { _ in })
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3))
                    continuation.resume(returning: badClient.lastError ?? "none")
                }
            }
        }
        check(badError.contains("401"), "wrong key surfaces a 401", badError)

        // MARK: 4 — run + approval over HTTP

        let runs = await MainActor.run {
            HermesRunClient(candidates: [dead, live], apiKey: "test-key", sessionKey: "harness")
        }

        let runID: String = await withCheckedContinuation { continuation in
            Task { @MainActor in
                continuation.resume(returning: await runs.createRun(input: "deploy the thing") ?? "")
            }
        }
        check(!runID.isEmpty, "createRun returned an id", runID)

        let snapshot: RunSnapshot? = await withCheckedContinuation { continuation in
            Task { @MainActor in continuation.resume(returning: await runs.status(runID: runID)) }
        }
        check(snapshot?.isWaitingForApproval == true, "run reports waiting_for_approval",
              snapshot?.status ?? "nil")

        let approved: Bool = await withCheckedContinuation { continuation in
            Task { @MainActor in continuation.resume(returning: await runs.respond(runID: runID, choice: .once)) }
        }
        check(approved, "approval POST accepted choice=once")

        let after: RunSnapshot? = await withCheckedContinuation { continuation in
            Task { @MainActor in continuation.resume(returning: await runs.status(runID: runID)) }
        }
        check(after?.isFinished == true, "run finishes after approval", after?.status ?? "nil")

        // MARK: 5 — invalid choice is rejected by the server

        let runID2: String = await withCheckedContinuation { continuation in
            Task { @MainActor in
                continuation.resume(returning: await runs.createRun(input: "second") ?? "")
            }
        }
        var request = URLRequest(url: URL(string: "\(live)/v1/runs/\(runID2)/approval")!)
        request.httpMethod = "POST"
        request.setValue("Bearer test-key", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["choice": "maybe"])
        let (_, raw) = (try? await URLSession.shared.data(for: request)) ?? (Data(), URLResponse())
        let status = (raw as? HTTPURLResponse)?.statusCode ?? -1
        check(status == 400, "invalid approval choice rejected with 400", "status=\(status)")

        // MARK: 6 — coordinator: runs path, approval, output

        let conversation = await MainActor.run {
            HermesConversation(
                runs: HermesRunClient(candidates: [live], apiKey: "test-key", sessionKey: "harness"),
                api: HermesAPIClient(candidates: [live], apiKey: "test-key",
                                     model: "hermes-agent", sessionKey: "harness"),
                pollInterval: 0.2
            )
        }

        trace("conversation: sending (runs path)")
        await MainActor.run { conversation.send("deploy the thing") }
        let pending = await until({ conversation.hasPendingApproval }, timeout: 6)
        check(pending, "conversation reports a pending approval", await modeName(conversation))

        await MainActor.run { conversation.approve() }
        let finished = await until({ conversation.mode == .finished }, timeout: 8)
        check(finished, "conversation finishes after approve", await modeName(conversation))
        let runReply = await MainActor.run { conversation.replyText }
        check(runReply.contains("Deployed"), "run output surfaced as the reply", runReply)

        // MARK: 7 — coordinator: chat fallback when the server has no runs API

        let fallback = await MainActor.run {
            HermesConversation(
                runs: HermesRunClient(candidates: [noRuns], apiKey: "test-key", sessionKey: "harness"),
                api: HermesAPIClient(candidates: [noRuns], apiKey: "test-key",
                                     model: "hermes-agent", sessionKey: "harness"),
                pollInterval: 0.2
            )
        }

        trace("conversation: sending (fallback path)")
        await MainActor.run { fallback.send("hello jarvis") }
        let fell = await until({ fallback.mode == .finished }, timeout: 10)
        check(fell, "chat fallback completes when runs are unavailable", await modeName(fallback))
        let fallbackReply = await MainActor.run { fallback.replyText }
        check(fallbackReply.hasPrefix("Hello, sir"), "fallback used streaming chat", fallbackReply)

        print(failures == 0 ? "\nE2E OK" : "\nE2E FAILED (\(failures))")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - Helpers

    /// Poll a main-actor predicate from non-isolated async code.
    static func until(_ predicate: @escaping @MainActor @Sendable () -> Bool, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await MainActor.run(body: predicate) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return await MainActor.run(body: predicate)
    }

    static func modeName(_ conversation: HermesConversation) async -> String {
        await MainActor.run { "mode=\(conversation.mode)" }
    }
}
