import Foundation
import DurnProtocol

public protocol CandidateProvider: AnyObject {
    var identifier: String { get }
    func match(_ request: MatchRequest) -> [Candidate]
}

/// 个人词库查询边界。由 DurnStorage 实现，Core 不依赖 SQLite。
public protocol DictionaryLookup {
    func lookupDictionary(input: String, limit: Int) -> [DictionaryRecord]
}

public struct DictionaryRecord: Equatable {
    public var id: String
    public var word: String
    public var reading: String
    public var abbreviation: String?
    public var frequency: Int
    public var weight: Double

    public init(id: String, word: String, reading: String, abbreviation: String? = nil, frequency: Int = 0, weight: Double = 1.0) {
        self.id = id
        self.word = word
        self.reading = reading
        self.abbreviation = abbreviation
        self.frequency = frequency
        self.weight = weight
    }
}

public struct PhraseRecord: Equatable {
    public var id: String
    public var title: String
    public var content: String
    public var triggerCode: String?
    public var tags: [String]
    public var usageCount: Int

    public init(id: String, title: String, content: String, triggerCode: String? = nil, tags: [String] = [], usageCount: Int = 0) {
        self.id = id
        self.title = title
        self.content = content
        self.triggerCode = triggerCode
        self.tags = tags
        self.usageCount = usageCount
    }
}

public protocol PhraseLookup {
    func lookupPhrases(input: String, limit: Int) -> [PhraseRecord]
}

public struct PromptRecord: Equatable {
    public var id: String
    public var name: String
    public var promptDescription: String
    public var triggerTerms: [String]
    public var template: String
    public var enabled: Bool

    public init(id: String, name: String, promptDescription: String = "", triggerTerms: [String], template: String, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.promptDescription = promptDescription
        self.triggerTerms = triggerTerms
        self.template = template
        self.enabled = enabled
    }
}

public protocol PromptLookup {
    func lookupPrompts(input: String, limit: Int) -> [PromptRecord]
}
