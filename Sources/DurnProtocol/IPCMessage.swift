import Foundation

public enum IPCMessageType: String, Codable, CaseIterable {
    case sessionStart = "session.start"
    case sessionEnd = "session.end"
    case candidateQuery = "candidate.query"
    case candidateResult = "candidate.result"
    case candidateExpand = "candidate.expand"
    case candidateCommit = "candidate.commit"
    case actionValidate = "action.validate"
    case actionExecute = "action.execute"
    case configChanged = "config.changed"
    case serviceHealth = "service.health"
    case error = "error"
}

/// 带版本号的统一 IPC 消息信封。
public struct IPCMessage: Codable, Equatable {
    public static let currentProtocolVersion = "1.0"

    public var protocolVersion: String
    public var requestID: String
    public var sessionID: String
    public var type: IPCMessageType
    public var timestamp: String
    public var payload: JSONValue

    public init(
        protocolVersion: String = IPCMessage.currentProtocolVersion,
        requestID: String = "req_" + UUID().uuidString,
        sessionID: String = "session_unknown",
        type: IPCMessageType,
        timestamp: String = ISO8601DateFormatter.durnTimestamp(),
        payload: JSONValue = .object([:])
    ) {
        self.protocolVersion = protocolVersion
        self.requestID = requestID
        self.sessionID = sessionID
        self.type = type
        self.timestamp = timestamp
        self.payload = payload
    }

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case requestID = "request_id"
        case sessionID = "session_id"
        case type, timestamp, payload
    }
}

public struct CandidateQueryPayload: Codable, Equatable {
    public var input: String
    public var language: String
    public var mode: InputMode
    public var outputScript: DurnOutputScript

    public init(input: String, language: String? = nil, mode: InputMode = .chinese,
                outputScript: DurnOutputScript = .simplified) {
        self.input = input
        self.language = language ?? (mode == .chinese ? "zh-CN" : "en-US")
        self.mode = mode
        self.outputScript = outputScript
    }
}

public struct CandidateResultPayload: Codable, Equatable {
    public var candidates: [Candidate]
    public var elapsedMs: Double
    public var degraded: Bool

    public init(candidates: [Candidate], elapsedMs: Double = 0, degraded: Bool = false) {
        self.candidates = candidates
        self.elapsedMs = elapsedMs
        self.degraded = degraded
    }

    enum CodingKeys: String, CodingKey {
        case candidates
        case elapsedMs = "elapsed_ms"
        case degraded
    }
}

public struct CommitPayload: Codable, Equatable {
    public var candidateID: String
    public var text: String

    public init(candidateID: String, text: String) {
        self.candidateID = candidateID
        self.text = text
    }

    enum CodingKeys: String, CodingKey {
        case candidateID = "candidate_id"
        case text
    }
}

public struct HealthPayload: Codable, Equatable {
    public var status: String
    public var databaseReady: Bool
    public var version: String

    public init(status: String = "ok", databaseReady: Bool, version: String = "0.1.0") {
        self.status = status
        self.databaseReady = databaseReady
        self.version = version
    }

    enum CodingKeys: String, CodingKey {
        case status
        case databaseReady = "database_ready"
        case version
    }
}

public enum IPCErrorPayload {
    public static func make(code: String, message: String) -> JSONValue {
        .object(["code": .string(code), "message": .string(message)])
    }
}

extension IPCMessage {
    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    public static let decoder = JSONDecoder()

    public func encoded() throws -> Data {
        try IPCMessage.encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> IPCMessage {
        try decoder.decode(IPCMessage.self, from: data)
    }

    public func payloadDecoded<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try IPCMessage.encoder.encode(payload)
        return try IPCMessage.decoder.decode(T.self, from: data)
    }

    public static func payload<T: Encodable>(from value: T) throws -> JSONValue {
        let data = try IPCMessage.encoder.encode(value)
        return try IPCMessage.decoder.decode(JSONValue.self, from: data)
    }
}

extension ISO8601DateFormatter {
    public static func durnTimestamp(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
