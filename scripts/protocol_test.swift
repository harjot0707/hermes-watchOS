// Protocol smoke test for hermes-watchOS.
// Compiles the real model layer (HermesModels.swift + Config.swift) against the
// README's JSON examples and checks decode/encode behaviour.

import Foundation

var failures = 0

func check(_ condition: Bool, _ label: String, detail: String = "") {
    if condition {
        print("  PASS  \(label)")
    } else {
        failures += 1
        print("  FAIL  \(label)\(detail.isEmpty ? "" : " — \(detail)")")
    }
}

let decoder = HermesJSON.decoder()

// --- gateway -> watch -------------------------------------------------------
let taskNew = """
{"type":"task:new","id":"t1","title":"Deploy the thing","description":"Run the deploy","status":"pending","priority":"high","created_at":"2026-11-17T10:00:00Z"}
"""
if let data = taskNew.data(using: .utf8),
   let event = try? decoder.decode(HermesWebSocketEvent.self, from: data),
   case .taskNew(let task) = event {
    check(task.id == "t1", "task:new decodes id")
    check(task.title == "Deploy the thing", "task:new decodes title")
    check(task.status == .pending, "task:new decodes status")
    check(task.priority == .high, "task:new decodes priority")
    check(abs(task.createdAt.timeIntervalSince1970 - 1_794_909_600) < 1, "task:new decodes ISO8601 created_at", detail: "\(task.createdAt.timeIntervalSince1970)")
    check(!task.timeAgo.isEmpty, "task.timeAgo computes")
} else {
    check(false, "task:new decodes")
}

let taskNewFractional = """
{"type":"task:new","id":"t2","title":"Fractional","status":"in_progress","priority":"normal","created_at":"2026-11-17T10:00:00.123Z"}
"""
if let data = taskNewFractional.data(using: .utf8),
   let event = try? decoder.decode(HermesWebSocketEvent.self, from: data),
   case .taskNew(let task) = event {
    check(task.description.isEmpty, "missing description defaults to empty")
    check(task.status == .inProgress, "in_progress status decodes")
} else {
    check(false, "fractional-second timestamp decodes")
}

let completed = #"{"type":"task:completed","payload":"t1"}"#
if let data = completed.data(using: .utf8),
   let event = try? decoder.decode(HermesWebSocketEvent.self, from: data),
   case .taskCompleted(let id) = event {
    check(id == "t1", "task:completed decodes payload id")
} else {
    check(false, "task:completed decodes")
}

let statusJSON = """
{"type":"hermes:status","tasks_pending":2,"tasks_completed":9,"tasks_failed":1,"connected_devices":3,"uptime":4242.5,"version":"0.20.6"}
"""
if let data = statusJSON.data(using: .utf8),
   let event = try? decoder.decode(HermesWebSocketEvent.self, from: data),
   case .hermesStatus(let status) = event {
    check(status.tasksPending == 2 && status.tasksCompleted == 9 && status.tasksFailed == 1, "hermes:status counters decode")
    check(status.connectedDevices == 3, "hermes:status connected_devices decodes")
    check(status.version == "0.20.6", "hermes:status version decodes")
} else {
    check(false, "hermes:status decodes")
}

let unknown = #"{"type":"something:else"}"#
check((try? decoder.decode(HermesWebSocketEvent.self, from: Data(unknown.utf8))) == nil, "unknown event type is rejected, not crashed on")

// --- watch -> gateway -------------------------------------------------------
func encodedObject(_ message: HermesWatchMessage) -> [String: String] {
    let data = (try? JSONEncoder().encode(message)) ?? Data()
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: String] ?? [:]
}

check(encodedObject(.taskApprove("t1")) == ["type": "task:approve", "payload": "t1"], "encodes task:approve", detail: "\(encodedObject(.taskApprove("t1")))")
check(encodedObject(.taskDeny("t1", "nope")) == ["type": "task:deny", "payload": "t1", "reason": "nope"], "encodes task:deny with reason", detail: "\(encodedObject(.taskDeny("t1", "nope")))")
check(encodedObject(.heartbeat) == ["type": "hermes:heartbeat"], "encodes heartbeat with no payload", detail: "\(encodedObject(.heartbeat))")
check(encodedObject(.voiceCommand("status please"))["payload"] == "status please", "encodes voice:command")
check(encodedObject(.profileActivate("default")) == ["type": "profile:activate", "payload": "default"], "encodes profile:activate")

// --- config ---------------------------------------------------------------
check(!Config.apiBaseURLs.isEmpty, "at least one endpoint configured", detail: "\(Config.apiBaseURLs.count)")
check(Config.apiBaseURLs.allSatisfy { $0.hasPrefix("http") }, "endpoints are http(s) URLs")
check(Config.chatCompletionsURL.absoluteString.hasSuffix("/v1/chat/completions"), "chat endpoint path", detail: Config.chatCompletionsURL.absoluteString)
check(Config.runApprovalURL("r1").absoluteString.hasSuffix("/v1/runs/r1/approval"), "approval endpoint path")
check(!Config.primaryBaseURL.contains("localhost") && !Config.primaryBaseURL.contains("127.0.0.1"), "primary endpoint is not loopback (a watch cannot reach the Mac at localhost)", detail: Config.primaryBaseURL)
check(Config.watchSocketURL.absoluteString.hasSuffix("/ws/hermes/watch"), "legacy socket URL still well-formed", detail: Config.watchSocketURL.absoluteString)

print(failures == 0 ? "\nALL PROTOCOL CHECKS PASSED" : "\n\(failures) CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
