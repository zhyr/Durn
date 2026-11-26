import Foundation
import DurnProtocol

// MARK: - 中英文混输自动识别

/// 中文输入状态下直接输入英文词 / 中英混合词（U盘、prompt、report.md…）。
///
/// 判定完全在本地、按字符串形态做，不联网、不调用任何模型：
/// 1. 组合串里出现大写字母（`Shift+U` 之后继续敲 `pan`）→ 用户明显在写英文或混合词；
/// 2. 全小写但**不是合法拼音音节序列**（`prompt`、`www`、`https`）→ 英文词 / 缩写；
/// 3. 其余（`nihao`、`yiyi`）交给原生中文引擎，不制造额外的 ASCII 候选。
///
/// 命中时给一个「原样 ASCII 上屏位」，与词库里的 `U盘` / `prompt` 共存，
/// 由用户按数字或空格选择；不会自动替换掉中文候选。
public enum MixedInputDetector {
    public static func containsUppercase(_ text: String) -> Bool {
        text.unicodeScalars.contains { 65...90 ~= $0.value }
    }

    public static func shouldOfferRawCandidate(raw: String, query: String) -> Bool {
        guard !raw.isEmpty, !query.isEmpty else { return false }
        if containsUppercase(raw) { return true }
        // 只有 ASCII 字母时才做「不是拼音就是英文」的判断；
        // 数字 / 标点由会话层的数字选词与标点分段策略处理。
        guard query.unicodeScalars.allSatisfy({ 97...122 ~= $0.value }) else { return false }
        return !PinyinSyllables.isValidSequence(query)
    }

    /// 原样上屏候选。primary 保留用户真实敲出的大小写，
    /// secondary / raw 保存小写查询串，供引擎、纠错与选词反馈共用。
    public static func candidate(raw: String, query: String, sessionID: String) -> Candidate {
        Candidate(
            candidateID: "cand_mixed_\(query)_\(raw)",
            sessionID: sessionID,
            type: .word,
            content: CandidateContent(primary: raw, secondary: query, raw: query),
            metadata: CandidateMetadata(
                title: raw,
                description: "中英混输 · 原样上屏",
                source: "durn.mixed",
                tags: ["mixed-input"],
                languages: ["en", "zh-CN"]
            ),
            match: CandidateMatch(
                strategy: .engine,
                trigger: query,
                score: 0.86,
                confidence: "medium",
                matchedTerms: [raw]
            ),
            ranking: CandidateRanking(priority: 84, personalWeight: 0.4, usageWeight: 0)
        )
    }
}
