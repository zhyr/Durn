import Foundation
import DurnProtocol

/// 「边写边译」插件：把本轮最前面的中文候选映射成英文候选。
///
/// 真源是随包 CC-CEDICT 中文→英文词表（`EnglishGlossary`），完全本机、零网络。
/// 只对确实查到的中文词生成候选；未收录时什么也不加，绝不编造英文。
/// 候选以低优先级追加在正常候选之后，不改变原有排序与选词习惯。
public enum DurnInlineTranslation {
    public static let providerID = "translation.inline"

    /// 最多为前 `maxSources` 条中文候选各生成一条英文候选。
    public static func candidates(
        for results: [Candidate],
        sessionID: String,
        glossary: EnglishGlossary,
        maxSources: Int = 3,
        maxOutputs: Int = 2
    ) -> [Candidate] {
        var emitted = Set<String>()
        var output: [Candidate] = []
        for candidate in results {
            let text = candidate.content.primary
            guard text.containsChineseCharacter else { continue }
            guard let gloss = glossary.gloss(for: text) else { continue }
            let english = gloss.primary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !english.isEmpty, english != text, !emitted.contains(english) else { continue }
            emitted.insert(english)
            let meaning = gloss.meaning?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            output.append(Candidate(
                candidateID: "cand_tr_\(candidate.candidateID)",
                sessionID: sessionID,
                type: .translation,
                content: CandidateContent(
                    primary: english,
                    secondary: text,
                    raw: text
                ),
                metadata: CandidateMetadata(
                    title: text,
                    description: meaning.isEmpty ? "本机词表翻译" : meaning,
                    source: providerID,
                    tags: ["translation", "inline"],
                    languages: ["en"]
                ),
                match: CandidateMatch(
                    strategy: .semantic,
                    trigger: text,
                    score: 0.4,
                    confidence: "medium",
                    matchedTerms: [text, english]
                ),
                actions: [
                    CandidateAction(actionID: "insert", label: "上屏英文", kind: .commitText),
                    CandidateAction(actionID: "preview", label: "预览", kind: .preview)
                ],
                ranking: CandidateRanking(priority: 5, personalWeight: 0.2, usageWeight: 0)
            ))
            if output.count >= maxOutputs { break }
            if output.count >= maxSources { break }
        }
        return output
    }
}

extension String {
    /// 是否包含 CJK 统一表意文字（用于判断「这是中文候选」）。
    public var containsChineseCharacter: Bool {
        unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
        }
    }
}
