import Foundation
import DurnProtocol

/// 候选默认位的统一策略（2026-12-02 用户口径）。
///
/// 从高到低：
///   0. 用户自定义词典 / 个人 pattern / 个人短语 / 个人提示词（个人数据）
///   1. 点击调权（一次上屏或多次显式选择后的完整读音候选）
///   2. 完全匹配（中文读音 == 输入；英文输入本身是真实单词）
///      以及正字法等价读音：celue ≡ celve、jv ≡ ju、liou ≡ liu。
///   3. 英文引擎前缀 / 缩写还原（英文候选保持引擎语义顺序）
///   4. 经过校验的近键修正（整串非法 + 变体整串命中词库）：它是「明确的
///      误击恢复」，不是猜测式前缀分段，必须排在 substring / partial 之前，
///      否则 zhonggup 这类输入的空格默认上屏仍会落到「中古」。
///   5. 整串组合（DP 组句覆盖完整输入，且至少一个词段来自用户自己的词条）：
///      用户训练过的术语参与整句切分时，它覆盖的是整串输入，必须排在
///      「只覆盖前缀的单字 / 前导词」之前；普通 DP 组句仍留在弱层。
///   6. 最大子串匹配（读音是输入的前缀，用于连续部分上屏）
///   7. 模糊音纠错（平翘舌、前后鼻音等，用户已确认「模糊纠错 > 扩展词」）
///   8. 组合句（DP 拼接，独立弱层：不冒充完全匹配，也不参与回退链取词）
///   9. 扩展词汇（读音比输入更长、短语、AI / 翻译扩展）
///   10. 五笔扩展
///   11. 原样输入兜底
///
/// 屏蔽 / 删除的候选在进入本策略前已由 CandidateBanStore 过滤。
public enum CandidateTier: Int, CaseIterable {
    case personal = 0
    case clicked = 1
    case exact = 2
    /// 英文离线引擎的非完全匹配候选：顺序由引擎语义决定（完整词 → 前缀 →
    /// 屈折 / 缩写还原 / 纠错），会话层不得按词频重排。
    /// 旧实现把它们全部丢进 extended 再按 usageWeight 排序，apply 被 reply、
    /// marry 被 early 顶掉（NGSL 2212 里 51 个原本正确的 top1 被翻转）。
    case englishPrefix = 3
    /// 近键修正：原串非法，变体整串命中；只在非法串下出现，不参与学习跨层。
    case nearKey = 4
    /// 个人词段参与的整串 DP 组合：覆盖完整输入，排在部分前缀词之前。
    case fullComposition = 5
    case substring = 6
    case fuzzy = 7
    /// DP 组合句：读音由引擎强行写成整串输入，但它是拼接产物，不是词典真词。
    case composition = 8
    case extended = 9
    case wubi = 10
    /// 原样输入 / 拼音原样兜底：不是词，永远排在纠错之后。
    case rawFallback = 11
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
    /// 静态词频主导阈值：两个完整匹配候选的静态词频相差达到该倍率时，
    /// 学习 / 点击 / 补全等运行时加成不得翻转它们的先后。与 C++ 内核
    /// `kStaticFrequencyDominancePercent = 140` 同口径（1.4 倍）。
    public static let staticFrequencyDominanceRatio = 1.4

    /// 候选的词典静态词频（仅原生中文引擎提供；0/nil 表示不参与主导校验）。
    public static func staticFrequency(of candidate: Candidate) -> UInt32? {
        guard let value = candidate.ranking.staticFrequency, value > 0 else { return nil }
        return value
    }

    /// a 的静态词频是否明显高于 b（≥ 1.4 倍）。只对多字词生效：
    /// 单字同音（wei→为/未、shi→是/事）本质是个人偏好，仍由学习/点击决定。
    public static func staticFrequencyDominates(_ a: Candidate, _ b: Candidate) -> Bool {
        guard a.content.primary.count >= 2, b.content.primary.count >= 2 else { return false }
        guard let fa = staticFrequency(of: a), let fb = staticFrequency(of: b), fb > 0 else {
            return false
        }
        return Double(fa) >= Double(fb) * staticFrequencyDominanceRatio
    }

    /// 本输入串最高频、非低置信的完全匹配词频。每次候选刷新只算一次，
    /// 供提升门禁复用，避免每个候选都重新扫一遍候选列表（O(n²)）。
    public static func bestExactStaticFrequency(
        among candidates: [Candidate], input: String
    ) -> UInt32 {
        let text = input.lowercased()
        var best: UInt32 = 0
        for candidate in candidates {
            guard !candidate.metadata.tags.contains("low-confidence"),
                  normalizedReading(candidate) == text,
                  let frequency = staticFrequency(of: candidate) else { continue }
            best = max(best, frequency)
        }
        return best
    }

    /// 是否允许把候选提升到点击层。低置信异体 / 繁体变体永不提升；
    /// 多字候选必须与本输入串最高频的完全匹配词处于同一词频量级，
    /// 避免「点两次就把 筦键 / 转圜 顶到 关键 / 转换 之上」。
    public static func isPromotionEligible(
        _ candidate: Candidate, bestExactFrequency: UInt32
    ) -> Bool {
        if candidate.metadata.tags.contains("low-confidence") { return false }
        // 单字同音保留完整的个人偏好提升能力（wei→为/未）。
        guard candidate.content.primary.count >= 2 else { return true }
        guard let own = staticFrequency(of: candidate), bestExactFrequency > 0 else {
            return true
        }
        return Double(own) * staticFrequencyDominanceRatio >= Double(bestExactFrequency)
    }

    /// 个人数据来源；个人词典和连续输入习惯只有完整触发时才进入个人层，
    /// 避免 weide 这类前缀扩展词在输入 wei 时压住完全匹配。
    public static func isPersonal(_ candidate: Candidate, input: String) -> Bool {
        // 个人习惯词被明确否定后必须让出 personal 层，否则一次错误上屏会
        // 永久压在正确词前面；用户自定义词典 / 短语 / 快捷码不受影响。
        if candidate.metadata.tags.contains("personal-demoted") { return false }
        let source = candidate.metadata.source
        if source == "personal_dictionary" {
            return normalizedReading(candidate) == input.lowercased()
                || candidate.match.strategy == .abbreviation
        }
        if source == "phrase_library" {
            // 标题片段（非编码精确/前缀、非完整标题）只是弱匹配：
            // 例如 Local-first 里的 l / ca，保留召回但不进个人层抢默认位。
            return !candidate.metadata.tags.contains("phrase-title-fragment")
        }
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

    /// 个人词段参与的整串组合：引擎在 DP 切分里用到了用户词条时打这个标签。
    public static func isPersonalComposition(_ candidate: Candidate) -> Bool {
        candidate.metadata.tags.contains("personal-composition")
    }

    public static func isWubi(_ candidate: Candidate) -> Bool {
        candidate.metadata.source.hasPrefix("wubi.")
    }

    public static func isFuzzy(_ candidate: Candidate) -> Bool {
        candidate.match.strategy == .fuzzy
            || candidate.metadata.tags.contains("pinyin-correction")
            || candidate.metadata.tags.contains("fuzzy")
    }

    /// 经过合法性校验的近键修正（原串非法 + 变体整串命中词库）。
    /// 与普通拼音纠错分开：只有这一类允许排到前缀分段候选之前。
    public static func isNearKeyCorrection(_ candidate: Candidate) -> Bool {
        candidate.metadata.tags.contains("near-key-correction")
    }

    /// 用户显式维护的简称 / 快捷码。它们代表用户已经确认过的完整编码，
    /// 近键通道不得越过；引擎自动生成的普通简拼（score 0.80）不算。
    public static func isExplicitShorthand(_ candidate: Candidate) -> Bool {
        if candidate.metadata.tags.contains("user-supplied") { return true }
        switch candidate.metadata.source {
        case "personal_dictionary", "personal_prompt_library", "phrase_library":
            return true
        default:
            break
        }
        // 内核给 Durn 自有自定义缩写 / Prompt 快捷码的分数是 0.90，
        // 普通简拼是 0.80；普通简拼叠加学习加成最高约 0.86，
        // 阈值取 0.88 既保护内置快捷码，也不把 hsha 这类自动简拼当显式编码。
        return candidate.match.strategy == .abbreviation
            && candidate.match.score >= 0.88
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

    public static func isContextPrediction(_ candidate: Candidate) -> Bool {
        candidate.metadata.source == "durn.predict"
            || candidate.metadata.source == "durn.predict.english"
    }

    public static func tier(
        for candidate: Candidate, input: String, selectionBoost: Double = 0,
        promoted: Bool = false, illegalInput: Bool? = nil
    ) -> CandidateTier {
        let text = input.lowercased()
        // AI 生成候选固定落在扩展层：即便读音恰好等于当前输入，也不得借「完全匹配」
        // 进入 exact / clicked 抢首位；命中上浮只在扩展层内有界调权（AC-3 / AC-4）。
        if candidate.metadata.source == "ai.corpus" { return .extended }
        // 上下文预测候选：读音以当前输入为前缀（后续词 / 后续短语），
        // 永远不冒充「完全匹配」，也不因用户点选跨层进入点击层——
        // 预测只在扩展层内有界排序，高置信度也需要用户显式确认才上屏。
        if isContextPrediction(candidate) { return .extended }
        // 异步 LLM 知识同样只是扩展召回：observed / inferred 都不能跨层抢默认位。
        if candidate.metadata.source == "durn.knowledge" { return .extended }
        if isPersonal(candidate, input: text) { return .personal }
        // 组合句是 DP 拼接产物：独立弱层，永远不冒充完全匹配，也不因单击跨层。
        // 唯一例外是「个人词段参与的整串组合」：它覆盖完整输入，按用户自己的
        // 术语切分出来，排在只覆盖前缀的单字 / 前导词之前。
        if isComposition(candidate) {
            if isPersonalComposition(candidate), normalizedReading(candidate) == text {
                return .fullComposition
            }
            return .composition
        }
        // Prompt 的 keyword / fuzzy 等弱匹配统一落到扩展层，绝不置顶。
        if candidate.metadata.source == "personal_prompt_library" { return .extended }
        // 无真实词频的词典词条（冷僻异体 / 繁体变体）：只保留召回，不占
        // 完全匹配层。必须放在点击层提升之前——否则用户误点两次「筦键」
        // 就能借 clicked 层绕过这条降级，重新压住「关键」。
        if candidate.metadata.tags.contains("low-confidence"),
           candidate.match.strategy == .exact {
            return .extended
        }
        // 原样拼音兜底不是词：必须先于 clicked 判定，避免用户选择一次
        // 拼音原样上屏后，它长期以点击层压住中文词。
        if isRawFallback(candidate, input: text) { return .rawFallback }
        // 只有覆盖当前完整输入、且已被 commit / 多次显式选择确认的候选才能进入点击层。
        // 单击预览只让候选在本层内有界移动（reorder），不跨层提升。
        if promoted, selectionBoost > 0, normalizedReading(candidate) == text { return .clicked }
        // 正字法等价读音与精确缩写都不是「猜测式纠错」，与完全匹配同层。
        // 但「输入只是缩写的前缀」属于扩展匹配，不能拿 exact 待遇。
        if candidate.metadata.tags.contains("abbreviation-prefix") { return .extended }
        if candidate.metadata.tags.contains("pinyin-equivalent") { return .exact }
        if candidate.match.strategy == .abbreviation {
            // 用户显式简称 / 快捷码继续占完全匹配层，近键不得越过。
            if isExplicitShorthand(candidate) { return .exact }
            // 引擎自动生成的普通简拼只是「首字母碰巧命中」：合法拼音仍按
            // exact 处理；非法整串下让它与近键修正同层，由静态词频决定，
            // 避免 hsha → 忽闪忽暗 这类低质简称把 haha → 哈哈 整串挡掉。
            let illegal = illegalInput ?? (PinyinSyllables.segmentation(input) == nil)
            return illegal ? .nearKey : .exact
        }
        // 非法整串下「整串命中」的近键修正：排在 exact / abbreviation 之后，
        // 但必须早于 substring（前导音节词 / 部分上屏）与模糊纠错。
        if isNearKeyCorrection(candidate) { return .nearKey }
        if isWubi(candidate) { return .wubi }
        // 英文离线引擎：完整词进完全匹配层，其余（前缀补全 / 屈折 / 缩写还原 /
        // 编辑距离纠错）统一进 englishPrefix 层，按引擎给出的原始次序稳定输出。
        // 必须早于 isFuzzy：引擎的编辑距离纠错候选（apply → reply / happy）也是
        // .fuzzy strategy，落进模糊音层就会压住引擎首选的完整词。
        if candidate.metadata.source == "english.offline" {
            return candidate.match.strategy == .exact ? .exact : .englishPrefix
        }
        if isFuzzy(candidate) { return .fuzzy }
        // 整串已有完整命中时，只覆盖前缀的辅助回退位（会话层打上
        // auxiliary-prefix）不再占用「最大子串匹配」层：否则回退链 / 首音节
        // 单字池会排在整串纠错（适可而止、绿林好汉）之前，把正确长词埋掉。
        if candidate.metadata.tags.contains("auxiliary-prefix") { return .extended }

        let reading = normalizedReading(candidate)

        // Rime 兼容引擎不暴露拼音读音，候选顺序由引擎负责，保持其相对次序。
        if candidate.metadata.source == "rime" { return .extended }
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
        promotedIDs: Set<String> = [],
        illegalInput: Bool? = nil
    ) -> [Candidate] {
        var diagnostics = TieBreakDiagnostics()
        return order(
            candidates, input: input, boosts: boosts, recencies: recencies,
            promotedIDs: promotedIDs, illegalInput: illegalInput,
            diagnostics: &diagnostics
        )
    }

    /// 带同分来源诊断的排序入口，供灰度观测使用，不改变排序结果。
    public static func order(
        _ candidates: [Candidate],
        input: String,
        boosts: [String: Double] = [:],
        recencies: [String: TimeInterval] = [:],
        promotedIDs: Set<String> = [],
        illegalInput: Bool? = nil,
        diagnostics: inout TieBreakDiagnostics
    ) -> [Candidate] {
        guard candidates.count > 1 else { return candidates }
        let ranking = RankingEngine()
        let text = input.lowercased()
        // 缩写候选的合法性门控只算一次：非法串下普通简拼要与近键层竞争，
        // 合法串下保持 exact。避免每个缩写候选重复切分同一输入。
        let resolvedIllegalInput: Bool? = illegalInput
            ?? (candidates.contains { $0.match.strategy == .abbreviation }
                ? (PinyinSyllables.segmentation(input) == nil) : nil)
        let details = candidates.map { candidate -> (
            tier: Int, boost: Double, recency: TimeInterval, coverage: Int,
            score: Double, usage: Double
        ) in
            let boost = boosts[candidate.candidateID] ?? 0
            let tier = tier(
                for: candidate, input: input, selectionBoost: boost,
                promoted: !promotedIDs.isEmpty
                    && promotedIDs.contains(candidate.candidateID),
                illegalInput: resolvedIllegalInput
            )
            let coverage = substringCoverage(candidate, input: text)
            let recency = recencies.isEmpty ? 0 : (recencies[candidate.candidateID] ?? 0)
            return (tier.rawValue, boost, recency,
                    coverage, ranking.score(candidate), candidate.ranking.usageWeight)
        }
        return candidates.enumerated().sorted { lhs, rhs in
            let a = details[lhs.offset], b = details[rhs.offset]
            if a.tier != b.tier { return a.tier < b.tier }
            // 静态词频主导：完全匹配 / 点击层里，词频差达到 1.4 倍时，
            // 点击加成、最近确认、引擎分数都不得翻转先后。只有同一词频
            // 量级的词才允许被个人偏好微调。
            if a.tier == CandidateTier.clicked.rawValue || a.tier == CandidateTier.exact.rawValue {
                if staticFrequencyDominates(candidates[lhs.offset], candidates[rhs.offset]) {
                    return true
                }
                if staticFrequencyDominates(candidates[rhs.offset], candidates[lhs.offset]) {
                    return false
                }
            }
            if a.tier == CandidateTier.clicked.rawValue {
                if a.boost != b.boost { return a.boost > b.boost }
                if a.recency != b.recency { return a.recency > b.recency }
            }
            if a.tier == CandidateTier.substring.rawValue, a.coverage != b.coverage {
                return a.coverage > b.coverage
            }
            // 英文候选保持引擎语义顺序：按引擎原始次序（engineRank）稳定输出，
            // 不再用 usageWeight / 稳定 key 重排（apply 不该被 reply 压住）。
            if a.tier == CandidateTier.englishPrefix.rawValue {
                let left = candidates[lhs.offset].ranking.engineRank ?? Int.max
                let right = candidates[rhs.offset].ranking.engineRank ?? Int.max
                if left != right { return left < right }
                return lhs.offset < rhs.offset
            }
            // 回退链的原样前缀位同分时，必须继续按「覆盖更长的前缀优先」排列；
            // 稳定 key 只用于真正无法区分先后时的最后兜底。
            if a.tier == CandidateTier.rawFallback.rawValue, a.coverage != b.coverage {
                return a.coverage > b.coverage
            }
            // 近键层单独排序：先静态词频（跨变体也按同一个词频比较），
            // 再按变体生成顺序 / 引擎原始次序。不能落到通用 score + 稳定 key，
            // 否则同分后 Unicode 会把人名、短语排到高频词前面。
            if a.tier == CandidateTier.nearKey.rawValue {
                let left = candidates[lhs.offset]
                let right = candidates[rhs.offset]
                let leftFrequency = staticFrequency(of: left) ?? 0
                let rightFrequency = staticFrequency(of: right) ?? 0
                if leftFrequency != rightFrequency {
                    return leftFrequency > rightFrequency
                }
                let leftOrder = left.ranking.nearKeyOrder ?? Int.max
                let rightOrder = right.ranking.nearKeyOrder ?? Int.max
                if leftOrder != rightOrder { return leftOrder < rightOrder }
                let leftEngine = left.ranking.engineRank ?? Int.max
                let rightEngine = right.ranking.engineRank ?? Int.max
                if leftEngine != rightEngine { return leftEngine < rightEngine }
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
