// HermesModels.swift
//
// Core data models for Hermes WatchOS integration.

import Foundation

// MARK: - Shared decoding

enum HermesJSON {
    /// Decoder tolerant of both "2026-11-17T12:00:00Z" and
    /// "2026-11-17T12:00:00.123Z" — the gateway emits both forms depending on
    /// which component produced the timestamp.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = fractional.date(from: raw) ?? plain.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unrecognised ISO8601 date: \(raw)"
            )
        }
        return decoder
    }
}

// MARK: - Session

struct HermesSession: Identifiable, Codable, Hashable {
    let id: String
    var name: String
    var status: SessionStatus
    var profile: String?
    var startedAt: Date?
    var completedAt: Date?
}

enum SessionStatus: String, Codable, Hashable {
    case idle
    case working
    case needsApproval = "needs_approval"
    case done
}

// MARK: - Task

struct HermesTask: Identifiable, Codable, Hashable {
    let id: String
    var title: String
    var description: String
    var status: TaskStatus
    var priority: TaskPriority
    var createdAt: Date
    var updatedAt: Date?
    var metadata: [String: String]?

    enum CodingKeys: String, CodingKey {
        case id, title, description, status, priority
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case metadata
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.status = try container.decodeIfPresent(TaskStatus.self, forKey: .status) ?? .pending
        self.priority = try container.decodeIfPresent(TaskPriority.self, forKey: .priority) ?? .normal
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        self.metadata = try container.decodeIfPresent([String: String].self, forKey: .metadata)
    }

    init(id: String, title: String, description: String, status: TaskStatus, priority: TaskPriority, createdAt: Date, updatedAt: Date? = nil, metadata: [String: String]? = nil) {
        self.id = id
        self.title = title
        self.description = description
        self.status = status
        self.priority = priority
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.metadata = metadata
    }

    var shortTitle: String {
        let maxChars = 30
        if title.count > maxChars {
            return String(title.prefix(maxChars)) + "…"
        }
        return title
    }

    /// Compact "3m" / "2h" style age, used by the task cards.
    var timeAgo: String {
        let interval = Date().timeIntervalSince(createdAt)
        if interval < 60 { return "now" }
        if interval < 3600 { return "\(Int(interval / 60))m" }
        if interval < 86400 { return "\(Int(interval / 3600))h" }
        return "\(Int(interval / 86400))d"
    }
}

enum TaskStatus: String, Codable, Hashable {
    case pending = "pending"
    case approved = "approved"
    case denied = "denied"
    case inProgress = "in_progress"
    case completed = "completed"
}

enum TaskPriority: String, Codable, Hashable {
    case low = "low"
    case normal = "normal"
    case high = "high"
    case critical = "critical"
}

// MARK: - Profile

struct HermesProfile: Identifiable, Codable, Hashable {
    let id: String
    var name: String
    var description: String
    var isActive: Bool
    var settings: [String: String]?

    enum CodingKeys: String, CodingKey {
        case id, name, description, settings
        case isActive = "is_active"
    }

    init(id: String, name: String, description: String = "", isActive: Bool = false, settings: [String: String]? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.isActive = isActive
        self.settings = settings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        self.settings = try container.decodeIfPresent([String: String].self, forKey: .settings)
    }
}

// MARK: - WebSocket events (gateway -> watch)
//
// Decoded only. The watch never encodes these, so the type is Decodable rather
// than Codable — that keeps the conformance honest instead of half-implemented.

enum HermesWebSocketEvent: Decodable {
    case taskNew(HermesTask)
    case taskUpdated(HermesTask)
    case taskCompleted(String)
    case hermesHeartbeat(HeartbeatResponse)
    case hermesStatus(StatusResponse)

    enum EventType: String, Codable {
        case taskNew = "task:new"
        case taskUpdated = "task:updated"
        case taskCompleted = "task:completed"
        case hermesHeartbeat = "hermes:heartbeat"
        case hermesStatus = "hermes:status"
    }

    enum CodingKeys: String, CodingKey {
        case type
        case payload
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(EventType.self, forKey: .type)

        switch type {
        case .taskNew:
            self = try .taskNew(HermesTask(from: decoder))
        case .taskUpdated:
            self = try .taskUpdated(HermesTask(from: decoder))
        case .taskCompleted:
            self = .taskCompleted(try container.decodeIfPresent(String.self, forKey: .payload) ?? "")
        case .hermesHeartbeat:
            self = try .hermesHeartbeat(HeartbeatResponse(from: decoder))
        case .hermesStatus:
            self = try .hermesStatus(StatusResponse(from: decoder))
        }
    }
}

struct HeartbeatResponse: Decodable {
    var status: String
    var uptime: TimeInterval
    var connectedDevices: Int

    enum CodingKeys: String, CodingKey {
        case status, uptime
        case connectedDevices = "connected_devices"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.status = try container.decodeIfPresent(String.self, forKey: .status) ?? "ok"
        self.uptime = try container.decodeIfPresent(TimeInterval.self, forKey: .uptime) ?? 0
        self.connectedDevices = try container.decodeIfPresent(Int.self, forKey: .connectedDevices) ?? 0
    }
}

struct StatusResponse: Decodable {
    var tasksPending: Int
    var tasksCompleted: Int
    var tasksFailed: Int
    var connectedDevices: Int
    var uptime: TimeInterval
    var version: String

    enum CodingKeys: String, CodingKey {
        case uptime, version
        case tasksPending = "tasks_pending"
        case tasksCompleted = "tasks_completed"
        case tasksFailed = "tasks_failed"
        case connectedDevices = "connected_devices"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.tasksPending = try container.decodeIfPresent(Int.self, forKey: .tasksPending) ?? 0
        self.tasksCompleted = try container.decodeIfPresent(Int.self, forKey: .tasksCompleted) ?? 0
        self.tasksFailed = try container.decodeIfPresent(Int.self, forKey: .tasksFailed) ?? 0
        self.connectedDevices = try container.decodeIfPresent(Int.self, forKey: .connectedDevices) ?? 0
        self.uptime = try container.decodeIfPresent(TimeInterval.self, forKey: .uptime) ?? 0
        self.version = try container.decodeIfPresent(String.self, forKey: .version) ?? "unknown"
    }
}

// MARK: - Watch messages (watch -> gateway)
//
// Encoded only; the watch never decodes these.

enum HermesWatchMessage: Encodable {
    case taskApprove(String)
    case taskDeny(String, String)
    case heartbeat
    case profileActivate(String)
    case voiceCommand(String)

    enum MessageType: String, Codable {
        case taskApprove = "task:approve"
        case taskDeny = "task:deny"
        case heartbeat = "hermes:heartbeat"
        case profileActivate = "profile:activate"
        case voiceCommand = "voice:command"
    }

    var type: MessageType {
        switch self {
        case .taskApprove: return .taskApprove
        case .taskDeny: return .taskDeny
        case .heartbeat: return .heartbeat
        case .profileActivate: return .profileActivate
        case .voiceCommand: return .voiceCommand
        }
    }

    var payload: String? {
        switch self {
        case .taskApprove(let id): return id
        case .taskDeny(let id, _): return id
        case .profileActivate(let id): return id
        case .voiceCommand(let cmd): return cmd
        case .heartbeat: return nil
        }
    }

    var reason: String? {
        switch self {
        case .taskDeny(_, let reason): return reason
        default: return nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case type
        case payload
        case reason
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        if let payload = payload {
            try container.encode(payload, forKey: .payload)
        }
        if let reason = reason {
            try container.encode(reason, forKey: .reason)
        }
    }
}
