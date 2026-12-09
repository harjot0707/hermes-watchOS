// PhoneRelayClient.swift
//
// The watch half of the relay. When the Mac is unreachable directly (away from
// the home Wi-Fi), the request goes to the iPhone instead, which holds the
// tailnet connection and forwards it. WatchConnectivity is Bluetooth/Wi-Fi
// peer-to-peer and is allowed on watchOS — unlike sockets or WebSockets.

import Foundation
import WatchConnectivity
import Combine

@MainActor
final class PhoneRelayClient: NSObject, ObservableObject {
    static let shared = PhoneRelayClient()

    @Published private(set) var reachable = false
    @Published private(set) var lastError: String?

    private var session: WCSession?

    enum RelayError: LocalizedError {
        case unavailable
        case rejected(String)

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "The iPhone isn't reachable right now"
            case .rejected(let detail):
                return "Phone relay: \(detail)"
            }
        }
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        self.session = session
    }

    /// Ask Hermes through the phone. `history` is the same replay the LAN path uses.
    ///
    /// Deliberately does NOT gate on `isReachable` first: on watchOS that flag is
    /// false whenever the iPhone app is not actively running, which made the relay
    /// silently never fire ("0 requests" on the phone). We try the send and report
    /// the real error instead.
    func ask(_ prompt: String, history: [[String: String]], timeout: TimeInterval = 200) async throws -> String {
        guard let session else { throw RelayError.unavailable }
        guard session.activationState == .activated else {
            throw RelayError.rejected("session not activated yet — open the app once more")
        }

        let payload: [String: Any] = ["ask": prompt, "history": history]

        do {
            return try await sendMessage(payload, session: session, timeout: timeout)
        } catch {
            lastError = error.localizedDescription
            print("[PhoneRelay] send failed: \(error) — reachable=\(session.isReachable)")
            throw error
        }
    }

    private func sendMessage(_ payload: [String: Any], session: WCSession, timeout: TimeInterval) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                    session.sendMessage(payload, replyHandler: { reply in
                        if let text = reply["reply"] as? String, !text.isEmpty {
                            continuation.resume(returning: text)
                        } else {
                            continuation.resume(throwing: RelayError.rejected(
                                (reply["error"] as? String) ?? "no reply"
                            ))
                        }
                    }, errorHandler: { error in
                        continuation.resume(throwing: error)
                    })
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw RelayError.rejected("timed out after \(Int(timeout))s")
            }
            let result = try await group.next() ?? ""
            group.cancelAll()
            return result
        }
    }
}

extension PhoneRelayClient: WCSessionDelegate {
    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in
            self.reachable = session.isReachable
            if let error { self.lastError = error.localizedDescription }
            print("[PhoneRelay] activation \(activationState.rawValue) reachable=\(session.isReachable)")
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.reachable = session.isReachable
            print("[PhoneRelay] watch reachability \(session.isReachable)")
        }
    }
}
