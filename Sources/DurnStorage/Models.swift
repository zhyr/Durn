import Foundation

public struct DictionaryEntry: Codable, Equatable {
    public var id: String
    public var word: String
    public var reading: String
    public var abbreviation: String?
    public var category: String?
    public var frequency: Int
    public var weight: Double
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String = "dict_" + UUID().uuidString,
        word: String,
        reading: String,
        abbreviation: String? = nil,
        category: String? = nil,
        frequency: Int = 0,
        weight: Double = 1.0,
        createdAt: String = DurnClock.now(),
        updatedAt: String = DurnClock.now()
    ) {
        self.id = id
        self.word = word
        self.reading = reading
        self.abbreviation = abbreviation
        self.category = category
        self.frequency = frequency
        self.weight = weight
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct PhraseEntry: Codable, Equatable {
    public var id: String
    public var title: String
    public var content: String
    public var triggerCode: String?
    public var category: String?
    public var tags: [String]
    public var usageCount: Int
    public var enabled: Bool
    public var updatedAt: String

    public init(
        id: String = "phrase_" + UUID().uuidString,
        title: String,
        content: String,
        triggerCode: String? = nil,
        category: String? = nil,
        tags: [String] = [],
        usageCount: Int = 0,
        enabled: Bool = true,
        updatedAt: String = DurnClock.now()
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.triggerCode = triggerCode
        self.category = category
        self.tags = tags
        self.usageCount = usageCount
        self.enabled = enabled
        self.updatedAt = updatedAt
    }
}

public struct PromptEntry: Codable, Equatable {
    public var id: String
    public var name: String
    public var promptDescription: String
    public var triggerTerms: [String]
    public var template: String
    public var variables: [String: String]
    public var outputFormat: String?
    public var modelProvider: String?
    public var enabled: Bool
    public var version: Int
    public var updatedAt: String

    public init(
        id: String = "prompt_" + UUID().uuidString,
        name: String,
        promptDescription: String = "",
        triggerTerms: [String] = [],
        template: String,
        variables: [String: String] = [:],
        outputFormat: String? = nil,
        modelProvider: String? = nil,
        enabled: Bool = true,
        version: Int = 1,
        updatedAt: String = DurnClock.now()
    ) {
        self.id = id
        self.name = name
        self.promptDescription = promptDescription
        self.triggerTerms = triggerTerms
        self.template = template
        self.variables = variables
        self.outputFormat = outputFormat
        self.modelProvider = modelProvider
        self.enabled = enabled
        self.version = version
        self.updatedAt = updatedAt
    }
}

public struct DeploymentVersion: Codable, Equatable {
    public var id: String
    public var kind: String
    public var status: String
    public var recordCount: Int
    public var createdAt: String
    public var activatedAt: String?
    public var note: String?

    public init(
        id: String = "deploy_" + UUID().uuidString,
        kind: String,
        status: String,
        recordCount: Int,
        createdAt: String = DurnClock.now(),
        activatedAt: String? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.status = status
        self.recordCount = recordCount
        self.createdAt = createdAt
        self.activatedAt = activatedAt
        self.note = note
    }
}

public enum DurnClock {
    public static func now() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date())
    }

    public static func fileStamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: date)
    }
}
