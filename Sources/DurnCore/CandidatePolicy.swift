import Foundation
import DurnProtocol

/// 候选默认位的统一策略（2026-12-02 用户口径）。
///
/// 从高到低：
///   0. 用户自定义词典 / 个人 pattern / 个人短语 / 个人提示词（个人数据）
///   1. 点击调权（一次上屏或多次显式选择后的完整读音候选）
///   2. 完全匹配（中文读音 == 输入；英文输入本身是词典词）
///      以及正字法等价读音：celue ≡ celve、jv ≡ ju、liou ≡ liu。
///   3. 最大子串匹配（读音是输入的前缀，用于连续部分上屏）
///   4. 模糊音纠错（平翘舌、前后鼻音等，用户已确认「模糊纠错 > 扩展词」）
///   5. 组合句（DP 拼接，独立弱层：不冒充完全匹配，也不参与回退链取词）
///   6. 扩展词汇（读音比输入更长、短语、AI / 翻译扩展）
///   7. 五笔扩展
///   8. 原样输入兜底
///
/// 屏蔽 / 删除的候选在进入本策略前已由 CandidateBanStore 过滤。
public enum CandidateTier: Int, CaseIterable {
    case personal = 0
    case clicked = 1
    case exact = 2
    case substring = 3
    case fuzzy = 4
    /// DP 组合句：读音由引擎强行写成整串输入，但它是拼接产物，不是词典真词。
    case composition = 5
    case extended = 6
    case wubi = 7
    /// 原样输入 / 拼音原样兜底：不是词，永远排在纠错之后。
    case rawFallback = 8
}

/// 同分兜底来源诊断：先观察同分是被哪一级打破的，再决定是否调整全局先验系数。
public struct TieBreakDiagnostics: Equatable {
    /// 由「最近一次正向确认时间」打破。
    public var recency = 0
    /// 由静态词频 / 使用权重打破。
    public var frequency = 0
    /// 由稳定 key（来源 + 类型 + 显示词 + 读音）打破。
    public var stableKey = 0
    /// 完全等价，只能按原始顺序（理论上同一批候选不应出现）。
    public var offset = 0

    public init() {}
}

public enum CandidatePolicy {
    /// 个人数据来源；个人词典和连续输入习惯只有完整触发时才进入个人层，
    /// 避免 weide 这类前缀扩展词在输入 wei 时压住完全匹配。
    public static func isPersonal(_ candidate: Candidate, input: String) -> Bool {
        let source = candidate.metadata.source
        if source == "personal_dictionary" {
            return normalizedReading(candidate) == input.lowercased()
                || candidate.match.strategy == .abbreviation
        }
        if source == "phrase_library" { return true }
        // Prompt 只有精确 trigger / trigger 前缀命中才算个人置顶；
        // keyword 子串与 fuzzy 属于「名称里恰好包含这几个字母」的弱匹配，
        // 不能借 personal 层压住真正的词（产品口径 2026-12）。
        if source == "personal_prompt_library" {
            return candidate.match.strategy == .exact
                || candidate.match.strategy == .prefix
                || candidate.match.strategy == .abbreviation
        }
        if source == "durn.habit" {
            return normalizedReading(candidate) == input.lowercased()
        }
        return false
    }

    /// DP 组合句：原生引擎给 COMPOSITION 打上显式标签，不依赖 strategy 猜测。
    public static func isComposition(_ candidate: Candidate) -> Bool {
        candidate.metadata.tags.contains("dp-composition")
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
        for candidate: Candidate, input: String, selectionBoost: Double = 0,
        promoted: Bool = false
    ) -> CandidateTier {
        let text = input.lowercased()
        // AI 生成候选固定落在扩展层：即便读音恰好等于当前输入，也不得借「完全匹配」
        // 进入 exact / clicked 抢首位；命中上浮只在扩展层内有界调权（AC-3 / AC-4）。
        if candidate.metadata.source == "ai.corpus" { return .extended }
        if isPersonal(candidate, input: text) { return .personal }
        // 组合句是 DP 拼接产物：独立弱层，永远不冒充完全匹配，也不因单击跨层。
        if isComposition(candidate) { return .composition }
        // Prompt 的 keyword / fuzzy 等弱匹配统一落到扩展层，绝不置顶。
        if candidate.metadata.source == "personal_prompt_library" { return .extended }
        // 只有覆盖当前完整输入、且已被 commit / 多次显式选择确认的候选才能进入点击层。
        // 单击预览只让候选在本层内有界移动（reorder），不跨层提升。
        if promoted, selectionBoost > 0, normalizedReading(candidate) == text { return .clicked }
        if isRawFallback(candidate, input: text) { return .rawFallback }
        // 正字法等价读音与精确缩写都不是「猜测式纠错」，与完全匹配同层。
        // 缩写已在引擎/Provider 中确认 trigger == input，不能因完整读音较长而降级。
        if candidate.metadata.tags.contains("pinyin-equivalent")
            || candidate.match.strategy == .abbreviation { return .exact }
        if isWubi(candidate) { return .wubi }
        if isFuzzy(candidate) { return .fuzzy }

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
    /// `recencies` 用于点击层内的同权平局；其余层级的同分兜底依次为
    /// 最近正面确认、静态词频、稳定 key，保证同一批候选多次排序结果一致。
    public static func order(
        _ candidates: [Candidate],
        input: String,
        boosts: [String: Double] = [:],
        recencies: [String: TimeInterval] = [:],
        promotedIDs: Set<String> = []
    ) -> [Candidate] {
        var diagnostics = TieBreakDiagnostics()
        return order(
            candidates, input: input, boosts: boosts, recencies: recencies,
            promotedIDs: promotedIDs, diagnostics: &diagnostics
        )
    }

    /// 带同分来源诊断的排序入口，供灰度观测使用，不改变排序结果。
    public static func order(
        _ candidates: [Candidate],
        input: String,
        boosts: [String: Double] = [:],
        recencies: [String: TimeInterval] = [:],
        promotedIDs: Set<String> = [],
        diagnostics: inout TieBreakDiagnostics
    ) -> [Candidate] {
        guard candidates.count > 1 else { return candidates }
        let ranking = RankingEngine()
        let text = input.lowercased()
        let details = candidates.map { candidate -> (
            tier: Int, boost: Double, recency: TimeInterval, coverage: Int,
            score: Double, usage: Double
        ) in
            let boost = boosts[candidate.candidateID] ?? 0
            let tier = tier(
                for: candidate, input: input, selectionBoost: boost,
                promoted: !promotedIDs.isEmpty
                    && promotedIDs.contains(candidate.candidateID)
            )
            let coverage = substringCoverage(candidate, input: text)
            let recency = recencies.isEmpty ? 0 : (recencies[candidate.candidateID] ?? 0)
            return (tier.rawValue, boost, recency,
                    coverage, ranking.score(candidate), candidate.ranking.usageWeight)
        }
        return candidates.enumerated().sorted { lhs, rhs in
            let a = details[lhs.offset], b = details[rhs.offset]
            if a.tier != b.tier { return a.tier < b.tier }
            if a.tier == CandidateTier.clicked.rawValue {
                if a.boost != b.boost { return a.boost > b.boost }
                if a.recency != b.recency { return a.recency > b.recency }
            }
            if a.tier == CandidateTier.substring.rawValue, a.coverage != b.coverage {
                return a.coverage > b.coverage
            }
            // 回退链的原样前缀位同分时，必须继续按「覆盖更长的前缀优先」排列；
            // 稳定 key 只用于真正无法区分先后时的最后兜底。
            if a.tier == CandidateTier.rawFallback.rawValue, a.coverage != b.coverage {
                return a.coverage > b.coverage
            }
            if a.score != b.score { return a.score > b.score }
            if a.recency != b.recency {
                diagnostics.recency += 1
                return a.recency > b.recency
            }
            if a.usage != b.usage {
                diagnostics.frequency += 1
                return a.usage > b.usage
            }
            // 稳定 key 只在真正同分时才比较：直接比字段，避免为每个候选拼字符串。
            let comparison = stableKeyCompare(candidates[lhs.offset], candidates[rhs.offset])
            if comparison != 0 {
                diagnostics.stableKey += 1
                return comparison < 0
            }
            diagnostics.offset += 1
            return lhs.offset < rhs.offset
        }.map { $0.element }
    }

    /// 稳定 key 不包含运行时 candidateID，保证同词同读音在不同批次的兜底顺序一致。
    /// 字段逐一比较并短路，正常查询不会分配临时字符串。
    private static func stableKeyCompare(_ lhs: Candidate, _ rhs: Candidate) -> Int {
        if lhs.metadata.source != rhs.metadata.source {
            return lhs.metadata.source < rhs.metadata.source ? -1 : 1
        }
        if lhs.type.rawValue != rhs.type.rawValue {
            return lhs.type.rawValue < rhs.type.rawValue ? -1 : 1
        }
        if lhs.content.primary != rhs.content.primary {
            return lhs.content.primary < rhs.content.primary ? -1 : 1
        }
        let left = lhs.content.secondary ?? ""
        let right = rhs.content.secondary ?? ""
        if left != right { return left < right ? -1 : 1 }
        return 0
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
