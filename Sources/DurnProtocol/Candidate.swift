import Foundation

/// Durn Candidate Object V1.0
///
/// 所有输入引擎、词库、Prompt、语义召回与 Agent 模块都必须产出统一 Candidate，
/// 业务逻辑与 UI 不得依赖底层引擎（Rime 等）的私有数据结构。
public struct Candidate: Codable, Equatable, Identifiable {
    public static let currentSchemaVersion = "1.0"

    public var schemaVersion: String
    public var candidateID: String
    public var sessionID: String
    public var type: CandidateType
    public var subtype: String?
    public var content: CandidateContent
    public var metadata: CandidateMetadata
    public var match: CandidateMatch
    public var context: CandidateContext?
    public var actions: [CandidateAction]
    public var permissions: CandidatePermissions
    public var ranking: CandidateRanking

    public var id: String { candidateID }

    public init(
        schemaVersion: String = Candidate.currentSchemaVersion,
        candidateID: String = "cand_" + UUID().uuidString,
        sessionID: String,
        type: CandidateType,
        subtype: String? = nil,
        content: CandidateContent,
        metadata: CandidateMetadata,
        match: CandidateMatch,
        context: CandidateContext? = nil,
        actions: [CandidateAction] = [.insertTextDefault],
        permissions: CandidatePermissions = CandidatePermissions(),
        ranking: CandidateRanking = CandidateRanking()
    ) {
        self.schemaVersion = schemaVersion
        self.candidateID = candidateID
        self.sessionID = sessionID
        self.type = type
        self.subtype = subtype
        self.content = content
        self.metadata = metadata
        self.match = match
        self.context = context
        self.actions = actions
        self.permissions = permissions
        self.ranking = ranking
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case candidateID = "candidate_id"
        case sessionID = "session_id"
        case type, subtype, content, metadata, match, context, actions, permissions, ranking
    }
}

public enum CandidateType: String, Codable, CaseIterable {
    case text, word, phrase, sentence, translation, prompt, context, structured, command, agent, knowledge, voice

    public var displayName: String {
        switch self {
        case .text: return "文字"
        case .word: return "单词"
        case .phrase: return "短语"
        case .sentence: return "句子"
        case .translation: return "翻译"
        case .prompt: return "Prompt"
        case .context: return "上下文"
        case .structured: return "结构化"
        case .command: return "命令"
        case .agent: return "Agent"
        case .knowledge: return "知识"
        case .voice: return "语音"
        }
    }
}

public struct CandidateContent: Codable, Equatable {
    public var primary: String
    public var secondary: String?
    public var raw: String?
    public var format: String

    public init(primary: String, secondary: String? = nil, raw: String? = nil, format: String = "text") {
        self.primary = primary
        self.secondary = secondary
        self.raw = raw
        self.format = format
    }
}

public struct CandidateMetadata: Codable, Equatable {
    public var title: String?
    public var description: String?
    public var source: String
    public var tags: [String]
    public var languages: [String]
    public var updatedAt: String?

    public init(
        title: String? = nil,
        description: String? = nil,
        source: String,
        tags: [String] = [],
        languages: [String] = [],
        updatedAt: String? = nil
    ) {
        self.title = title
        self.description = description
        self.source = source
        self.tags = tags
        self.languages = languages
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case title, description, source, tags
        case languages = "language"
        case updatedAt = "updated_at"
    }
}

public enum MatchStrategy: String, Codable {
    case exact, prefix, abbreviation, keyword, fuzzy, semantic, engine
}

public struct CandidateMatch: Codable, Equatable {
    public var strategy: MatchStrategy
    public var trigger: String
    public var score: Double
    public var confidence: String
    public var matchedTerms: [String]

    public init(
        strategy: MatchStrategy,
        trigger: String,
        score: Double,
        confidence: String = "high",
        matchedTerms: [String] = []
    ) {
        self.strategy = strategy
        self.trigger = trigger
        self.score = score
        self.confidence = confidence
        self.matchedTerms = matchedTerms
    }

    enum CodingKeys: String, CodingKey {
        case strategy, trigger, score, confidence
        case matchedTerms = "matched_terms"
    }
}

public struct CandidateContext: Codable, Equatable {
    public var template: String
    public var variables: [String: CandidateVariable]

    public init(template: String, variables: [String: CandidateVariable] = [:]) {
        self.template = template
        self.variables = variables
    }
}

public struct CandidateVariable: Codable, Equatable {
    public var type: String
    public var required: Bool
    public var defaultValue: String?

    public init(type: String = "string", required: Bool = false, defaultValue: String? = nil) {
        self.type = type
        self.required = required
        self.defaultValue = defaultValue
    }

    enum CodingKeys: String, CodingKey {
        case type, required
        case defaultValue = "default"
    }
}

public enum CandidateActionKind: String, Codable {
    case commitText = "commit_text"
    case copyText = "copy_text"
    case preview
    case edit
    case translate
    case insertTemplate = "insert_template"
    case callLLM = "call_llm"
    case invokeAgent = "invoke_agent"
    case transferContent = "transfer_content"
}

public struct CandidateAction: Codable, Equatable {
    public var actionID: String
    public var label: String
    public var kind: CandidateActionKind
    public var requiresConfirmation: Bool

    public init(actionID: String, label: String, kind: CandidateActionKind, requiresConfirmation: Bool = false) {
        self.actionID = actionID
        self.label = label
        self.kind = kind
        self.requiresConfirmation = requiresConfirmation
    }

    public static let insertTextDefault = CandidateAction(
        actionID: "insert",
        label: "上屏",
        kind: .commitText,
        requiresConfirmation: false
    )

    enum CodingKeys: String, CodingKey {
        case actionID = "action_id"
        case label, kind
        case requiresConfirmation = "requires_confirmation"
    }
}

public struct CandidatePermissions: Codable, Equatable {
    public var readContext: [String]
    public var networkRequired: Bool
    public var requiresUserConfirmation: Bool

    public init(readContext: [String] = [], networkRequired: Bool = false, requiresUserConfirmation: Bool = false) {
        self.readContext = readContext
        self.networkRequired = networkRequired
        self.requiresUserConfirmation = requiresUserConfirmation
    }

    enum CodingKeys: String, CodingKey {
        case readContext = "read_context"
        case networkRequired = "network_required"
        case requiresUserConfirmation = "requires_user_confirmation"
    }
}

public struct CandidateRanking: Codable, Equatable {
    public var priority: Int
    public var personalWeight: Double
    public var usageWeight: Double
    /// 词典静态词频（原生中文引擎原始 freq）。用于「静态词频主导」校验：
    /// 词频相差一个量级时，学习/点击/补全不得翻转先后。0 表示未知/不适用。
    /// 设为可选是因为它属于新增协议字段，旧 JSON 没有该键时必须能正常解码。
    public var staticFrequency: UInt32?
    /// 引擎给出的原始候选次序（0 = 引擎首选）。英文引擎已经按「完整词 > 前缀 >
    /// 屈折 / 纠错」排好语义顺序，会话层必须按该次序稳定输出，否则 apply 会被
    /// reply、marry 会被 early 顶掉。nil 表示该候选没有引擎次序（其他来源）。
    public var engineRank: Int?
    /// 近键修正层内的稳定次序（越小越靠前）。由变体生成顺序（末位优先）
    /// 与变体内部的引擎次序合成，只在 `.nearKey` 层参与比较；其他候选为 nil，
    /// 不改变正常拼音、个人词典与快捷码的排序。
    public var nearKeyOrder: Int?

    public init(
        priority: Int = 50,
        personalWeight: Double = 0.5,
        usageWeight: Double = 0.0,
        staticFrequency: UInt32? = nil,
        engineRank: Int? = nil,
        nearKeyOrder: Int? = nil
    ) {
        self.priority = priority
        self.personalWeight = personalWeight
        self.usageWeight = usageWeight
        self.staticFrequency = staticFrequency
        self.engineRank = engineRank
        self.nearKeyOrder = nearKeyOrder
    }

    enum CodingKeys: String, CodingKey {
        case priority
        case personalWeight = "personal_weight"
        case usageWeight = "usage_weight"
        case staticFrequency = "static_frequency"
        case engineRank = "engine_rank"
        case nearKeyOrder = "near_key_order"
    }
}
