import Foundation
import DurnProtocol

/// Intent 匹配骨架：精确触发词 → 前缀 → 关键词 → 轻量模糊。
/// 语义召回（Phase 2）不在本层实现，接口保留在 `SemanticRetrievalAdapter`。
public final class IntentMatcher {
    private let lookup: PromptLookup

    public init(lookup: PromptLookup) {
        self.lookup = lookup
    }

    public func match(request: MatchRequest, limit: Int = 5) -> [Candidate] {
        let input = request.input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return [] }
        let lowered = input.lowercased()
        let records = lookup.lookupPrompts(input: lowered, limit: 50).filter { $0.enabled }

        var matched: [(record: PromptRecord, strategy: MatchStrategy, score: Double, terms: [String])] = []

        for record in records {
            var best: (MatchStrategy, Double, [String])?
            // K-033：标题 / 名称本身也是召回键。此前只匹配 triggerTerms，
            // 用户在管理窗口里给指令起了名字，输入这个名字却召不回来。
            // 与 triggerTerms 取最高分，不改既有 exact/prefix/fuzzy 的相对次序。
            let name = record.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !name.isEmpty {
                if name == lowered {
                    best = (.exact, 1.0, [record.name])
                } else if name.hasPrefix(lowered) || lowered.hasPrefix(name) {
                    let score = 0.85 + 0.1 * (Double(min(name.count, lowered.count)) / Double(max(name.count, lowered.count)))
                    best = (.prefix, score, [record.name])
                } else if lowered.count >= 2, name.contains(lowered) {
                    best = (.keyword, 0.75, [record.name])
                }
            }
            for rawTerm in record.triggerTerms {
                let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !term.isEmpty else { continue }
                if term == lowered {
                    best = (.exact, 1.0, [rawTerm])
                    break
                }
                if term.hasPrefix(lowered) || lowered.hasPrefix(term) {
                    let score = 0.85 + 0.1 * (Double(min(term.count, lowered.count)) / Double(max(term.count, lowered.count)))
                    if (best?.1 ?? 0) < score { best = (.prefix, score, [rawTerm]) }
                    continue
                }
                if term.count >= 2, lowered.contains(term) {
                    let score = 0.75
                    if (best?.1 ?? 0) < score { best = (.keyword, score, [rawTerm]) }
                    continue
                }
                if isFuzzyMatch(lowered, term) {
                    let score = 0.6
                    if (best?.1 ?? 0) < score { best = (.fuzzy, score, [rawTerm]) }
                }
            }
            if let best = best {
                matched.append((record, best.0, best.1, best.2))
            }
        }

        matched.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.record.name < rhs.record.name
        }

        return matched.prefix(limit).map { item in
            Candidate(
                candidateID: "cand_prompt_\(item.record.id)",
                sessionID: request.sessionID,
                type: .prompt,
                subtype: "task_template",
                content: CandidateContent(
                    primary: item.record.name,
                    secondary: item.record.promptDescription.isEmpty ? nil : item.record.promptDescription,
                    raw: item.record.template
                ),
                metadata: CandidateMetadata(
                    title: item.record.name,
                    description: item.record.promptDescription,
                    source: "personal_prompt_library",
                    languages: ["zh-CN", "en-US"]
                ),
                match: CandidateMatch(
                    strategy: item.strategy,
                    trigger: input,
                    score: item.score,
                    confidence: item.strategy == .exact ? "high" : "medium",
                    matchedTerms: item.terms
                ),
                context: CandidateContext(template: item.record.template, variables: [:]),
                actions: [
                    CandidateAction(actionID: "insert", label: "上屏", kind: .commitText),
                    CandidateAction(actionID: "preview", label: "预览", kind: .preview)
                ],
                permissions: CandidatePermissions(networkRequired: false, requiresUserConfirmation: false),
                ranking: CandidateRanking(priority: 70, personalWeight: 0.8)
            )
        }
    }

    private func isFuzzyMatch(_ input: String, _ term: String) -> Bool {
        guard input.count >= 2, term.count >= 2 else { return false }
        if term.contains(input) || input.contains(term) { return true }
        let inputIsASCII = input.unicodeScalars.allSatisfy { $0.isASCII }
        let termIsASCII = term.unicodeScalars.allSatisfy { $0.isASCII }
        if inputIsASCII && termIsASCII {
            return editDistance(input, term, maxDistance: 1) <= 1
        }
        return false
    }

    private func editDistance(_ lhs: String, _ rhs: String, maxDistance: Int) -> Int {
        let a = Array(lhs), b = Array(rhs)
        if abs(a.count - b.count) > maxDistance { return maxDistance + 1 }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            var rowMin = current[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                rowMin = min(rowMin, current[j])
            }
            if rowMin > maxDistance { return maxDistance + 1 }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}

/// Phase 2 语义召回入口，当前只定义协议，不接入模型。
public protocol SemanticRetrievalAdapter {
    func retrieve(request: MatchRequest, limit: Int) async throws -> [Candidate]
}
