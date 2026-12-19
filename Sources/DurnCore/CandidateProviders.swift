import Foundation
import DurnProtocol

public final class DictionaryCandidateProvider: CandidateProvider {
    public let identifier = "dictionary.personal"
    private let lookup: DictionaryLookup

    public init(lookup: DictionaryLookup) {
        self.lookup = lookup
    }

    public func match(_ request: MatchRequest) -> [Candidate] {
        guard request.mode == .chinese, !request.input.isEmpty else { return [] }
        return lookup.lookupDictionary(input: request.input.lowercased(), limit: 10).map { record in
            let exactReading = record.reading.lowercased() == request.input.lowercased()
            let exactAbbreviation = record.abbreviation?.lowercased() == request.input.lowercased()
            return Candidate(
                candidateID: "cand_dict_\(record.id)",
                sessionID: request.sessionID,
                type: .text,
                // 读音必须随候选走：部分上屏（阅粒 → 残余 duban 继续组词）依赖它。
                content: CandidateContent(primary: record.word,
                                          secondary: record.reading.isEmpty ? nil : record.reading,
                                          raw: request.input),
                metadata: CandidateMetadata(title: record.word, source: "personal_dictionary", languages: ["zh-CN"]),
                match: CandidateMatch(
                    strategy: exactAbbreviation ? .abbreviation : (exactReading ? .exact : .prefix),
                    trigger: request.input,
                    score: exactReading || exactAbbreviation ? 1.0 : 0.85,
                    confidence: "high",
                    matchedTerms: [record.reading]
                ),
                ranking: CandidateRanking(priority: 95, personalWeight: min(record.weight, 1.0), usageWeight: min(Double(record.frequency) / 100.0, 1.0))
            )
        }
    }
}

public final class PhraseCandidateProvider: CandidateProvider {
    public let identifier = "phrase.personal"
    private let lookup: PhraseLookup

    public init(lookup: PhraseLookup) {
        self.lookup = lookup
    }

    public func match(_ request: MatchRequest) -> [Candidate] {
        guard !request.input.isEmpty else { return [] }
        let text = request.input.lowercased()
        return lookup.lookupPhrases(input: request.input, limit: 10).map { record in
            let trigger = record.triggerCode ?? request.input
            let triggerText = trigger.lowercased()
            let exactCode = triggerText == text
            let exactTitle = record.title.lowercased() == text
            // 只有编码精确 / 前缀，或完整标题才是「完整触发」。标题片段
            // （例如 Local-first 里的 l、ca）属于弱匹配：保留召回，但不能
            // 借 phrase_library 的个人层抢默认位。
            let completeTrigger = exactCode
                || (!triggerText.isEmpty && triggerText.hasPrefix(text))
                || exactTitle
            var tags = record.tags
            if !completeTrigger { tags.append("phrase-title-fragment") }
            return Candidate(
                candidateID: "cand_phrase_\(record.id)",
                sessionID: request.sessionID,
                type: record.content.count > 20 ? .sentence : .phrase,
                content: CandidateContent(primary: record.content, secondary: record.title, raw: record.content),
                metadata: CandidateMetadata(title: record.title, description: "快捷码 \(trigger)", source: "phrase_library", tags: tags),
                match: CandidateMatch(
                    strategy: exactCode || exactTitle ? .exact : .prefix,
                    trigger: request.input,
                    score: exactCode || exactTitle ? 1.0 : 0.8,
                    confidence: "high"
                ),
                actions: [
                    CandidateAction(actionID: "insert", label: "上屏", kind: .commitText),
                    CandidateAction(actionID: "preview", label: "预览", kind: .preview)
                ],
                ranking: CandidateRanking(priority: 90, personalWeight: 0.9, usageWeight: min(Double(record.usageCount) / 100.0, 1.0))
            )
        }
    }
}

public final class PromptCandidateProvider: CandidateProvider {
    public let identifier = "prompt.library"
    private let matcher: IntentMatcher

    public init(matcher: IntentMatcher) {
        self.matcher = matcher
    }

    public func match(_ request: MatchRequest) -> [Candidate] {
        matcher.match(request: request, limit: 5)
    }
}
