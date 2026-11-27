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

    /// 原样上屏候选：定位是**兜底位**，绝不抢占词库候选。
    /// 早期版本给 priority 84 / score 0.86，实测在 RankingEngine 下算出 0.76 分，
    /// 把 `hel` 压过 `hello`、`abc` 插到固定引擎候选前面，连带破坏选词反馈、
    /// 跳过首选词的负反馈、精确缩写自动上屏与英文补全（K-025）。
    /// 现在分数低于所有真实词库候选，只在列表尾部提供「原样上屏」出口。
    public static func candidate(raw: String, query: String, sessionID: String) -> Candidate {
        Candidate(
            candidateID: "cand_mixed_\(query)_\(raw)",
            sessionID: sessionID,
            type: .word,
            content: CandidateContent(primary: raw, secondary: query, raw: query),
            metadata: CandidateMetadata(
                title: raw,
                description: "中英混输 · 原样上屏（兜底位）",
                source: "durn.mixed",
                tags: ["mixed-input", "raw-fallback"],
                languages: ["en", "zh-CN"]
            ),
            match: CandidateMatch(
                strategy: .engine,
                trigger: query,
                score: 0.35,
                confidence: "low",
                matchedTerms: [raw]
            ),
            ranking: CandidateRanking(priority: 20, personalWeight: 0, usageWeight: 0)
        )
    }
}
