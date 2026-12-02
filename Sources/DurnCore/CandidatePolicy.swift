import Foundation
import DurnProtocol

/// 候选默认位的统一策略（2026-12-02 用户口径）。
///
/// 从高到低：
///   0. 用户自定义词典 / 个人 pattern / 个人短语 / 个人提示词（个人数据）
///   1. 点击调权（SelectionRankingPolicy 的净正向反馈）
///   2. 完全匹配（中文读音 == 输入；英文输入本身是词典词）
///      以及正字法等价读音：celue ≡ celve、jv ≡ ju、liou ≡ liu。
///   3. 最大子串匹配（读音是输入的前缀，用于连续部分上屏）
///   4. 模糊音纠错（平翘舌、前后鼻音等，用户已确认「模糊纠错 > 扩展词」）
///   5. 扩展词汇（读音比输入更长、短语、组合句、AI / 翻译扩展）
///   6. 五笔扩展
///   7. 原样输入兜底
///
/// 屏蔽 / 删除的候选在进入本策略前已由 CandidateBanStore 过滤。
public enum CandidateTier: Int, CaseIterable {
    case personal = 0
    case clicked = 1
    case exact = 2
    case substring = 3
    case fuzzy = 4
    case extended = 5
    case wubi = 6
    /// 原样输入 / 拼音原样兜底：不是词，永远排在纠错之后。
    case rawFallback = 7
}

public enum CandidatePolicy {
    private static let personalSources: Set<String> = [
        "personal_dictionary",
        "phrase_library",
        "personal_prompt_library"
    ]

    /// 个人数据来源；连续输入习惯只有读音完全匹配时才算个人 pattern，
    /// 避免一次误上屏形成的拓展词长期霸占首位。
    public static func isPersonal(_ candidate: Candidate, input: String) -> Bool {
        let source = candidate.metadata.source
        if personalSources.contains(source) { return true }
        if source == "durn.habit" {
            return normalizedReading(candidate) == input.lowercased()
        }
        return false
    }

    public static func isWubi(_ candidate: Candidate) -> Bool {
        candidate.metadata.source.hasPrefix("wubi.")
    }

    public static func isFuzzy(_ candidate: Candidate) -> Bool {
        candidate.match.strategy == .fuzzy
            || candidate.metadata.tags.contains("pinyin-correction")
            || candidate.metadata.tags.contains("fuzzy")
    }

    /// 原样上屏位：混输兜底、回退链里的纯字母占位、原生引擎的拼音原样位。
    public static func isRawFallback(_ candidate: Candidate, input: String) -> Bool {
        if candidate.metadata.tags.contains("raw-fallback") { return true }
        if candidate.metadata.source == "durn.mixed" { return true }
        if candidate.metadata.tags.contains("prefix-backoff"),
           !candidate.content.primary.containsChineseCharacter {
            return true
        }
        if candidate.metadata.source == "durn.native",
           candidate.type == .text,
           candidate.content.primary.lowercased() == input.lowercased() {
            return true
        }
        return false
    }

    public static func tier(
        for candidate: Candidate, input: String, selectionBoost: Double = 0
    ) -> CandidateTier {
        if isPersonal(candidate, input: input) { return .personal }
        if selectionBoost > 0 { return .clicked }
        if isRawFallback(candidate, input: input) { return .rawFallback }
        // 正字法等价读音不是「纠错」，与完全匹配同层：
        // celue≡celve、jv≡ju、liou≡liu、ve≡yue（由 PinyinOrthography.areEquivalent 严格判定）。
        if candidate.metadata.tags.contains("pinyin-equivalent") { return .exact }
        if isWubi(candidate) { return .wubi }
        if isFuzzy(candidate) { return .fuzzy }

        let text = input.lowercased()
        let reading = normalizedReading(candidate)

        // Rime 兼容引擎不暴露拼音读音，候选顺序由引擎负责，保持其相对次序。
        if candidate.metadata.source == "rime" { return .extended }
        if candidate.metadata.source == "english.offline" {
            return candidate.match.strategy == .exact ? .exact : .extended
        }
        if let reading, !reading.isEmpty {
            if reading == text { return .exact }
            if text.hasPrefix(reading), reading.count < text.count { return .substring }
        }
        if candidate.match.strategy == .exact { return .exact }
        return .extended
    }

    /// 稳定排序：先分层，再按点击权重 / 子串覆盖 / 既有排序分。
    public static func order(
        _ candidates: [Candidate],
        input: String,
        boosts: [String: Double] = [:]
    ) -> [Candidate] {
        guard candidates.count > 1 else { return candidates }
        let ranking = RankingEngine()
        let text = input.lowercased()
        let details = candidates.map { candidate -> (tier: Int, boost: Double, coverage: Int, score: Double) in
            let boost = boosts[candidate.candidateID] ?? 0
            let tier = tier(for: candidate, input: input, selectionBoost: boost)
            let coverage = substringCoverage(candidate, input: text)
            return (tier.rawValue, boost, coverage, ranking.score(candidate))
        }
        return candidates.enumerated().sorted { lhs, rhs in
            let a = details[lhs.offset], b = details[rhs.offset]
            if a.tier != b.tier { return a.tier < b.tier }
            if a.tier == CandidateTier.clicked.rawValue, a.boost != b.boost {
                return a.boost > b.boost
            }
            if a.tier == CandidateTier.substring.rawValue, a.coverage != b.coverage {
                return a.coverage > b.coverage
            }
            if a.score != b.score { return a.score > b.score }
            return lhs.offset < rhs.offset
        }.map { $0.element }
    }

    private static func normalizedReading(_ candidate: Candidate) -> String? {
        let raw = candidate.content.secondary ?? candidate.match.matchedTerms.first
        guard let raw, !raw.isEmpty else { return nil }
        return raw.lowercased()
    }

    private static func substringCoverage(_ candidate: Candidate, input: String) -> Int {
        guard let reading = normalizedReading(candidate),
              input.hasPrefix(reading) else { return 0 }
        return reading.count
    }
}
