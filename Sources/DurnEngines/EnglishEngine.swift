import Foundation
import DurnProtocol

/// 离线英文补全引擎。V1.0 不做网络词典、不做自动替换，只提供确定性前缀补全。
public final class EnglishEngine: InputEngine {
    public let identifier = "english.offline"
    public var isAvailable: Bool { true }
    public var statusMessage: String { "离线英文词表 · \(words.count) 条" }

    private var words: [String]
    private var sequence = 0

    public init(words: [String] = EnglishEngine.defaultWords) {
        self.words = words
    }

    public func candidates(for request: MatchRequest, limit: Int = 10) -> [Candidate] {
        let input = request.input.lowercased()
        guard !input.isEmpty else { return [] }

        var matches: [String] = []
        for word in words {
            let lower = word.lowercased()
            if lower == input {
                matches.insert(word, at: 0)
            } else if lower.hasPrefix(input) {
                matches.append(word)
            }
        }

        var seen = Set<String>()
        var results: [Candidate] = []
        for word in matches {
            guard !seen.contains(word.lowercased()), results.count < limit else { continue }
            seen.insert(word.lowercased())
            sequence += 1
            let exact = word.lowercased() == input
            results.append(Candidate(
                candidateID: "cand_english_\(sequence)",
                sessionID: request.sessionID,
                type: .word,
                content: CandidateContent(primary: word, raw: request.input),
                metadata: CandidateMetadata(source: "english.offline", languages: ["en-US"]),
                match: CandidateMatch(
                    strategy: exact ? .exact : .prefix,
                    trigger: request.input,
                    score: exact ? 1.0 : 0.8,
                    confidence: exact ? "high" : "medium"
                ),
                ranking: CandidateRanking(priority: exact ? 70 : 50, personalWeight: 0.1)
            ))
        }
        return results
    }

    public static let defaultWords: [String] = [
        "hello", "help", "here", "the", "that", "this", "there", "then", "thank", "thanks",
        "input", "intent", "interaction", "interface", "index", "information",
        "candidate", "commit", "composition", "context", "core", "dictionary",
        "prompt", "phrase", "personal", "local", "engine", "english", "chinese",
        "design", "developer", "deploy", "database", "agent", "assistant",
        "mac", "macos", "method",
        "architecture", "artificial", "intelligence", "system", "service"
    ]
}
