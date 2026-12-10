import Foundation

public enum InputMode: String, Codable, CaseIterable {
    case chinese
    case english

    public var displayName: String {
        switch self {
        case .chinese: return "中文"
        case .english: return "English"
        }
    }
}

public struct MatchRequest: Codable, Equatable {
    public var requestID: String
    public var sessionID: String
    public var input: String
    public var language: String
    public var mode: InputMode
    /// 当前中文输出脚本。引擎据此给相反简繁属性的词典词条降权；
    /// 只影响排序，不影响召回与上屏归一化。
    public var outputScript: DurnOutputScript

    public init(
        requestID: String = "req_" + UUID().uuidString,
        sessionID: String,
        input: String,
        language: String? = nil,
        mode: InputMode = .chinese,
        outputScript: DurnOutputScript = .simplified
    ) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.input = input
        self.language = language ?? (mode == .chinese ? "zh-CN" : "en-US")
        self.mode = mode
        self.outputScript = outputScript
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case sessionID = "session_id"
        case input, language, mode
        case outputScript = "output_script"
    }
}

public struct CandidateResult: Codable, Equatable {
    public var requestID: String
    public var candidates: [Candidate]
    public var elapsedMs: Double
    public var degraded: Bool

    public init(requestID: String, candidates: [Candidate], elapsedMs: Double = 0, degraded: Bool = false) {
        self.requestID = requestID
        self.candidates = candidates
        self.elapsedMs = elapsedMs
        self.degraded = degraded
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case candidates
        case elapsedMs = "elapsed_ms"
        case degraded
    }
}
