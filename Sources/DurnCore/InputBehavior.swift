import Foundation
import DurnProtocol

// MARK: - 输出脚本归一化

/// 简体 / 繁体 / 英文三种输出模式的唯一归一化入口。
///
/// 设计要点：
/// 1. 转换发生在「会话拿到全部候选之后、排序与渲染之前」，因此所有引擎
///    （native / rime / fallback / 个人词库 / Provider）都被同一条硬约束覆盖；
/// 2. 繁体模式不是「过滤掉简体词」，而是把候选文本转成繁体，否则默认词库里
///    几乎全是简体词条，用户选繁体后会没有候选；
/// 3. 英文模式只保留 ASCII 候选，汉字候选根本不进入列表，保证「只输出英文编码」；
/// 4. 主转换用系统 ICU 的 Simplified-Traditional / Traditional-Simplified，
///    本地无网络、无第三方依赖；ICU 不可用时退回内置常用字表，不会让输入中断。
public enum ScriptNormalizer {
    private static let cache = NSCache<NSString, NSString>()

    /// 常用简→繁单字兜底表。ICU 正常时不会用到，只用于系统缺少对应 transform 的机器。
    /// 收字原则：Durn 自有词库与测试语料里高频出现、且一对一可转换的字。
    private static let pairs: [(Character, Character)] = [
        ("启", "啓"), ("椟", "櫝"), ("输", "輸"), ("简", "簡"), ("体", "體"),
        ("测", "測"), ("试", "試"), ("无", "無"), ("轮", "輪"), ("虫", "蟲"),
        ("们", "們"), ("转", "轉"), ("头", "頭"), ("发", "髮"), ("台", "臺"),
        ("湾", "灣"), ("计", "計"), ("机", "機"), ("忧", "憂"), ("郁", "鬱"),
        ("后", "後"), ("里", "裡"), ("面", "麵"), ("条", "條"), ("网", "網"),
        ("缀", "綴"), ("词", "詞"), ("库", "庫"), ("语", "語"),
        ("选", "選"), ("择", "擇"), ("标", "標"), ("点", "點"), ("号", "號"),
        ("编", "編"), ("码", "碼"), ("学", "學"), ("习", "習"), ("优", "優"),
        ("级", "級"), ("会", "會"), ("话", "話"), ("当", "當"), ("关", "關"),
        ("页", "頁"), ("数", "數"), ("键", "鍵"), ("确", "確"), ("认", "認"),
        ("设", "設"), ("个", "個"), ("为", "為"),
        ("这", "這"), ("来", "來"), ("时", "時"), ("说", "說"), ("对", "對")
    ]

    private static let simplifiedToTraditional: [Character: Character] = {
        var result: [Character: Character] = [:]
        for (simplified, traditional) in pairs { result[simplified] = traditional }
        return result
    }()

    private static let traditionalToSimplified: [Character: Character] = {
        var result: [Character: Character] = [:]
        for (simplified, traditional) in simplifiedToTraditional {
            if result[traditional] == nil { result[traditional] = simplified }
        }
        return result
    }()

    /// 简体模式下必须原样保留的字。
    ///
    /// 系统 ICU 的 Traditional-Simplified 是逐字映射、没有词义/读音判断，
    /// 会把这些「本身就是规范简体」的字错误地并到另一个常用字上：
    /// 俱→具（俱乐部→具乐部）、姊→姐（姊妹→姐妹）、跤→交（摔跤→摔交）、
    /// 阪→坂（大阪→大坂）、吒→咤（哪吒→哪咤）、苎→苧（苎麻→苧麻）、
    /// 藉→借（慰藉→慰借）、瞭→了（瞭望→了望）、以及地名/姓氏用字
    /// 垵→埯、氹→凼、氾→泛、薳→䓕。它们只在繁→简时保护，简→繁不受影响。
    private static let simplifiedPreservedCharacters: Set<Character> = [
        "俱", "姊", "跤", "阪", "吒", "苎", "藉", "瞭", "垵", "氹", "氾", "薳"
    ]

    /// 多音字只有部分读音需要保留原字形，其余读音仍按 ICU 正常简化。
    /// 例：著 zhu→著（显著/著名），zhe/zhuo→着；乾 qian→乾（乾坤/乾隆），
    /// gan→干（乾淨→干净）；徵 zhi→徵（宫商角徵羽），zheng→征（徵集→征集）。
    private static let simplifiedPreservedReadings: [Character: Set<String>] = [
        "著": ["zhu"],
        "乾": ["qian"],
        "徵": ["zhi"],
        "於": ["wu"],
        "麽": ["mo"]
    ]

    public static func isASCII(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.value < 0x80 }
    }

    /// 把一段文本归一到目标脚本。纯 ASCII 文本直接返回，不产生 ICU 开销。
    /// - Parameter reading: 候选读音（如 "xianzhu"）。多音字保护依赖它对齐每个
    ///   汉字对应的音节；缺失时只保护 `simplifiedPreservedCharacters`。
    public static func normalizedText(
        _ text: String, script: DurnOutputScript, reading: String? = nil
    ) -> String {
        guard !text.isEmpty, script != .english, !isASCII(text) else { return text }
        let key = "\(script.rawValue)|\(reading ?? "")|\(text)" as NSString
        if let cached = cache.object(forKey: key) { return cached as String }

        let transformID = script == .traditional ? "Simplified-Traditional" : "Traditional-Simplified"
        var converted = (text as NSString).applyingTransform(
            StringTransform(rawValue: transformID), reverse: false
        ) as String? ?? ""
        // ICU 在某些系统上会原样返回（transform 未注册）；此时用内置字表兜底。
        if converted.isEmpty || (converted == text && containsConvertible(text, script: script)) {
            let table = script == .traditional ? simplifiedToTraditional : traditionalToSimplified
            var fallback = ""
            for character in text { fallback.append(table[character] ?? character) }
            if !fallback.isEmpty, fallback != text { converted = fallback }
        }
        var result = converted.isEmpty ? text : converted
        if script == .simplified {
            result = restorePreservedCharacters(original: text, converted: result, reading: reading)
        }
        cache.setObject(result as NSString, forKey: key)
        return result
    }

    /// ICU 转换后，把「被错误简化」的原字按位置还原。
    /// 只在原字确实被转换、且（多音字）读音对得上时才还原，避免把 ICU
    /// 正确简化出来的「姐 / 交 / 干」等字又改回别的字。
    private static func restorePreservedCharacters(
        original: String, converted: String, reading: String?
    ) -> String {
        let originalCharacters = Array(original)
        let convertedCharacters = Array(converted)
        guard originalCharacters.count == convertedCharacters.count else { return converted }
        let syllables: [String]? = {
            guard let reading, !reading.isEmpty else { return nil }
            return PinyinSyllables.segmentation(reading)
        }()
        var restored = convertedCharacters
        var didRestore = false
        for index in originalCharacters.indices {
            let source = originalCharacters[index]
            guard source != convertedCharacters[index] else { continue }
            if simplifiedPreservedCharacters.contains(source) {
                restored[index] = source
                didRestore = true
            } else if let syllables, syllables.count == originalCharacters.count,
                      let allowed = simplifiedPreservedReadings[source],
                      allowed.contains(syllables[index]) {
                restored[index] = source
                didRestore = true
            }
        }
        return didRestore ? String(restored) : converted
    }

    private static func containsConvertible(_ text: String, script: DurnOutputScript) -> Bool {
        let table = script == .traditional ? simplifiedToTraditional : traditionalToSimplified
        return text.contains { table[$0] != nil }
    }

    /// 归一化整批候选：转换文本、过滤英文模式、转换后重新去重、更新语言标记。
    public static func normalize(_ candidates: [Candidate], script: DurnOutputScript) -> [Candidate] {
        var seen: [String: Int] = [:]
        var result: [Candidate] = []
        for candidate in candidates {
            let reading = candidate.content.secondary ?? candidate.match.matchedTerms.first
            let primary = normalizedText(
                candidate.content.primary, script: script, reading: reading)
            if script == .english, !isASCII(primary) { continue }
            if primary.isEmpty { continue }
            let secondary = candidate.content.secondary.map {
                normalizedText($0, script: script, reading: reading)
            }
            // 同一显示词、同一读音不能因 CandidateType 不同而出现两次；
            // 保留读音维度是为了不误伤「重 zhong/chong」这类多音候选。
            let dedupeKey = "\(primary)|\(secondary ?? "")"
            var next = candidate
            next.content.primary = primary
            next.content.secondary = secondary
            if next.metadata.title == candidate.content.primary {
                next.metadata.title = primary
            }
            next.metadata.languages = [script.languageTag]
            if let existing = seen[dedupeKey] {
                // 简繁转换会把「什么 / 什麼」压成同一个显示词。若先到的是
                // 无真实词频的低置信条目，保留后到的正常词条，否则它会被
                // CandidatePolicy 降级，首屏只剩单字兜底。
                let existingLow = result[existing].metadata.tags.contains("low-confidence")
                let incomingLow = next.metadata.tags.contains("low-confidence")
                if existingLow && !incomingLow {
                    result[existing] = next
                }
                continue
            }
            seen[dedupeKey] = result.count
            result.append(next)
        }
        return result
    }
}

// MARK: - 选中重排策略（点击条调序）

/// 用户「选中 / 上屏」反馈驱动的排序修正。
///
/// 与 C++ 内核 `durn_engine_learn(word)` 的分工：C++ 记录的是**全局词频**（同一词在
/// 任何输入串下都加分，容易让生僻词到处乱窜）；本策略记录的是**输入串条件下的偏好**
/// （key = input|word），只修正「这个拼音串下应该排第几」，专门解决初始化排序不准。
///
/// 公式（参数全部集中在 Parameters，便于与产品对齐后微调）：
///   衰减     S ← S · 0.5^(Δt / halfLifeDays)
///   增量     S ← clamp(minScore…maxScore, S + w_signal · (1 + rankInfo · log2(1 + rankBefore)))
///   置信度   confidence = hits ≥ minHitsForPermanentBoost ? 1 : 0.35
///   提权     boost = β · log2(1 + |S|) · confidence
///            正 S 为提权，负 S（Esc / 跳过首选词）为降权；不再叠加历史位置加成
///   终分     final = RankingEngine.score(candidate) + boost
///   护栏     单次最多前移 maxPromotion 位 / 后移 maxDemotion 位；
///            默认不在已渲染列表上原地跳动（immediateReorder = false），
///            修正只在下一次查询（继续输入 / 下次同串输入）时生效。
///
/// 五个对齐项的落地位置：
///   ① 立即重排 → Parameters.immediateReorder（默认关，开启后保留选中项位置）；
///   ② C++ 全局 learn → Parameters.globalLearnEnabled / globalLearnScale（默认降级到 0.382）；
///   ③ 负反馈 → Signal.skip / .abandon + 降位护栏；
///   ④ 三个阈值 → halfLifeDays / minHitsForPermanentBoost / maxPromotion 都在持久化的 JSON 里；
///   ⑤ 同音跨串 → homophoneGeneralization，按 readingKey 归一化后给部分提权。
public struct SelectionRankingPolicy: Codable, Equatable {
    public struct Parameters: Codable, Equatable {
        public var selectWeight: Double
        public var commitWeight: Double
        public var relatedCommitWeight: Double
        /// 用户选中了非首位候选时被跳过的候选：负反馈。
        public var skipWeight: Double
        /// Esc / 放弃本轮组合：更弱的负反馈。
        public var abandonWeight: Double
        /// 上屏后立刻删除 / 改选：隐式负反馈。比 skip 更弱，误判代价低。
        public var retractWeight: Double
        public var maxScore: Double
        public var minScore: Double
        public var halfLifeDays: Double
        public var minHitsForPermanentBoost: Int
        public var boostCoefficient: Double
        public var rankInformationCoefficient: Double
        public var maxPromotion: Int
        public var maxDemotion: Int
        /// 同音跨串泛化：key 不同但读音等价时，给完整提权的这个比例。
        public var homophoneGeneralization: Double
        /// 点击后立即重排（会让列表跳动，默认关闭）。
        public var immediateReorder: Bool
        /// C++ `durn_engine_learn` 全局词频是否启用、以及缩放系数。
        public var globalLearnEnabled: Bool
        public var globalLearnScale: Double

        public init(
            selectWeight: Double = 0.5,
            commitWeight: Double = 2.0,
            relatedCommitWeight: Double = 1.6,
            skipWeight: Double = -0.6,
            abandonWeight: Double = -0.25,
            retractWeight: Double = -0.3,
            maxScore: Double = 8.0,
            minScore: Double = -3.0,
            halfLifeDays: Double = 30.0,
            minHitsForPermanentBoost: Int = 2,
            boostCoefficient: Double = 0.08,
            rankInformationCoefficient: Double = 0.25,
            maxPromotion: Int = 3,
            maxDemotion: Int = 2,
            homophoneGeneralization: Double = 0.30,
            immediateReorder: Bool = false,
            globalLearnEnabled: Bool = true,
            globalLearnScale: Double = 0.382
        ) {
            self.selectWeight = selectWeight
            self.commitWeight = commitWeight
            self.relatedCommitWeight = relatedCommitWeight
            self.skipWeight = skipWeight
            self.abandonWeight = abandonWeight
            self.retractWeight = retractWeight
            self.maxScore = maxScore
            self.minScore = minScore
            self.halfLifeDays = halfLifeDays
            self.minHitsForPermanentBoost = minHitsForPermanentBoost
            self.boostCoefficient = boostCoefficient
            self.rankInformationCoefficient = rankInformationCoefficient
            self.maxPromotion = maxPromotion
            self.maxDemotion = maxDemotion
            self.homophoneGeneralization = homophoneGeneralization
            self.immediateReorder = immediateReorder
            self.globalLearnEnabled = globalLearnEnabled
            self.globalLearnScale = globalLearnScale
        }

        // 旧版本 selection-rank.json 没有新增键，逐键 decodeIfPresent 避免整份学习记录被清空。
        private enum Keys: String, CodingKey {
            case selectWeight, commitWeight, relatedCommitWeight, skipWeight, abandonWeight
            case retractWeight
            case maxScore, minScore, halfLifeDays, minHitsForPermanentBoost
            case boostCoefficient, rankInformationCoefficient, maxPromotion, maxDemotion
            case homophoneGeneralization, immediateReorder, globalLearnEnabled, globalLearnScale
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            let base = Parameters()
            func value<T: Decodable>(_ key: Keys, _ fallback: T) -> T {
                guard let present = try? c.decodeIfPresent(T.self, forKey: key) else { return fallback }
                return present
            }
            self.init(
                selectWeight: value(.selectWeight, base.selectWeight),
                commitWeight: value(.commitWeight, base.commitWeight),
                relatedCommitWeight: value(.relatedCommitWeight, base.relatedCommitWeight),
                skipWeight: value(.skipWeight, base.skipWeight),
                abandonWeight: value(.abandonWeight, base.abandonWeight),
                retractWeight: value(.retractWeight, base.retractWeight),
                maxScore: value(.maxScore, base.maxScore),
                minScore: value(.minScore, base.minScore),
                halfLifeDays: value(.halfLifeDays, base.halfLifeDays),
                minHitsForPermanentBoost: value(.minHitsForPermanentBoost, base.minHitsForPermanentBoost),
                boostCoefficient: value(.boostCoefficient, base.boostCoefficient),
                rankInformationCoefficient: value(.rankInformationCoefficient, base.rankInformationCoefficient),
                maxPromotion: value(.maxPromotion, base.maxPromotion),
                maxDemotion: value(.maxDemotion, base.maxDemotion),
                homophoneGeneralization: value(.homophoneGeneralization, base.homophoneGeneralization),
                immediateReorder: value(.immediateReorder, base.immediateReorder),
                globalLearnEnabled: value(.globalLearnEnabled, base.globalLearnEnabled),
                globalLearnScale: value(.globalLearnScale, base.globalLearnScale)
            )
        }
    }

    public enum Signal: String, Codable, Equatable {
        case select       // 鼠标单击 / 上下键 / 数字键仅选中：弱信号
        case commit       // 空格、回车、数字键、双击上屏：强信号
        case relatedCommit // 右侧相关候选上屏：中强信号
        case skip         // 上屏了非首位候选，排在它前面的候选被跳过
        case abandon      // Esc / 放弃本轮组合
        case retract      // 上屏后短时间删除或改选：隐式负反馈
    }

    public struct Record: Codable, Equatable {
        public var score: Double
        public var hits: Int
        /// 衰减锚点：任何信号（含负反馈）都会刷新它。
        public var lastUpdated: TimeInterval
        public var maxRank: Int
        /// 正向显式确认次数（select / commit / relatedCommit）。
        public var positiveHits: Int
        /// 上屏次数（commit / relatedCommit）：一次上屏即可提升层级。
        public var commitHits: Int
        /// 最近一次正向确认时间。负反馈只刷新 lastUpdated，不刷新它，
        /// 保证「负反馈不刷新最近确认」以及同分时的最近确认排序不被污染。
        public var lastConfirmedAt: TimeInterval

        public init(
            score: Double = 0,
            hits: Int = 0,
            lastUpdated: TimeInterval = 0,
            maxRank: Int = 0,
            positiveHits: Int = 0,
            commitHits: Int = 0,
            lastConfirmedAt: TimeInterval? = nil
        ) {
            self.score = score
            self.hits = hits
            self.lastUpdated = lastUpdated
            self.maxRank = maxRank
            self.positiveHits = positiveHits
            self.commitHits = commitHits
            // 旧记录没有正向确认时间：沿用 lastUpdated，保持既有最近确认语义。
            self.lastConfirmedAt = lastConfirmedAt ?? lastUpdated
        }

        private enum Keys: String, CodingKey {
            case score, hits, lastUpdated, maxRank
            case positiveHits, commitHits, lastConfirmedAt
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            let score = (try? container.decodeIfPresent(Double.self, forKey: .score)) ?? 0
            let hits = (try? container.decodeIfPresent(Int.self, forKey: .hits)) ?? 0
            let lastUpdated = (try? container.decodeIfPresent(TimeInterval.self, forKey: .lastUpdated)) ?? 0
            let maxRank = (try? container.decodeIfPresent(Int.self, forKey: .maxRank)) ?? 0
            let positiveHits = (try? container.decodeIfPresent(Int.self, forKey: .positiveHits)) ?? 0
            let commitHits = (try? container.decodeIfPresent(Int.self, forKey: .commitHits)) ?? 0
            let lastConfirmedAt = (try? container.decodeIfPresent(
                TimeInterval.self, forKey: .lastConfirmedAt)) ?? nil
            self.init(
                score: score, hits: hits, lastUpdated: lastUpdated, maxRank: maxRank,
                positiveHits: positiveHits, commitHits: commitHits,
                lastConfirmedAt: lastConfirmedAt
            )
        }
    }

    public var parameters: Parameters
    /// 任何写入（含 `records[key] = ...` 下标写入）都会让同音泛化的倒排索引失效。
    public var records: [String: Record] {
        didSet { recordsRevision &+= 1 }
    }

    /// 倒排索引：词 → 该词的记录键（`input|word`）。
    ///
    /// 只为同音跨串泛化服务：没有精确 `input|word` 记录的候选，只需要看「自己这个词」
    /// 的历史记录，旧实现却要遍历全部记录（本机真实数据 5477 条 ≈ 3.2ms/键）。
    /// 值类型 + 版本号：结构体被复制后各自失效，不会出现「A 用 B 的索引」。
    private struct WordIndex {
        var keysByWord: [String: [String]]
        /// 同一个输入串下的全部记录键：`hasStrongAlternative` 只关心「这个串
        /// 下还有没有别的词被反复上屏」，按输入串分桶后不必再扫全表。
        var keysByInput: [String: [String]]
    }

    private var wordIndex: WordIndex?
    private var wordIndexRevision: UInt64 = 0
    private var recordsRevision: UInt64 = 0

    /// 只编码业务字段：倒排索引是纯缓存，不落盘、不参与相等性判断。
    private enum CodingKeys: String, CodingKey {
        case parameters, records
    }

    public static func == (lhs: SelectionRankingPolicy, rhs: SelectionRankingPolicy) -> Bool {
        lhs.parameters == rhs.parameters && lhs.records == rhs.records
    }

    public init(parameters: Parameters = Parameters(), records: [String: Record] = [:]) {
        self.parameters = parameters
        self.records = records
    }

    public static func key(input: String, word: String) -> String {
        "\(input.lowercased())|\(word)"
    }

    private func weight(for signal: Signal) -> Double {
        switch signal {
        case .select: return parameters.selectWeight
        case .commit: return parameters.commitWeight
        case .relatedCommit: return parameters.relatedCommitWeight
        case .skip: return parameters.skipWeight
        case .abandon: return parameters.abandonWeight
        case .retract: return parameters.retractWeight
        }
    }

    private func decayedScore(_ record: Record, now: Date) -> Double {
        let days = max(0, (now.timeIntervalSinceReferenceDate - record.lastUpdated) / 86_400)
        let halfLife = max(0.1, parameters.halfLifeDays)
        return record.score * pow(0.5, days / halfLife)
    }

    public mutating func record(
        _ signal: Signal,
        input: String,
        word: String,
        rank: Int,
        now: Date = Date()
    ) {
        guard !input.isEmpty, !word.isEmpty else { return }
        let key = SelectionRankingPolicy.key(input: input, word: word)
        var current = records[key] ?? Record()
        let weightValue = weight(for: signal)
        // 负反馈不放大位次信息：被跳过的首选词本来就在第 0 位，
        // 再乘 rankInfo 只会让重复 Esc 反复加大对同一词的惩罚。
        let rankInfo = weightValue >= 0
            ? 1.0 + parameters.rankInformationCoefficient * log2(1.0 + Double(max(0, rank)))
            : 1.0
        current.score = min(parameters.maxScore,
                            max(parameters.minScore,
                                decayedScore(current, now: now) + weightValue * rankInfo))
        current.hits += 1
        current.maxRank = max(current.maxRank, max(0, rank))
        // 衰减锚点始终刷新；最近确认时间只由正向信号刷新。
        current.lastUpdated = now.timeIntervalSinceReferenceDate
        if weightValue >= 0 {
            current.positiveHits += 1
            current.lastConfirmedAt = now.timeIntervalSinceReferenceDate
            if signal == .commit || signal == .relatedCommit {
                current.commitHits += 1
            }
        }
        // 倒排索引已就绪时增量补一条，避免「每次上屏后下一个键重建全部 5000+ 条」。
        let indexWasCurrent = wordIndex != nil && wordIndexRevision == recordsRevision
        let existed = records[key] != nil
        records[key] = current
        if indexWasCurrent {
            if !existed {
                wordIndex?.keysByWord[word, default: []].append(key)
                wordIndex?.keysByInput[input.lowercased(), default: []].append(key)
            }
            wordIndexRevision = recordsRevision
        }
    }

    private func boostValue(_ record: Record, now: Date) -> Double {
        let score = decayedScore(record, now: now)
        guard score != 0 else { return 0 }
        let confidence: Double = record.hits >= parameters.minHitsForPermanentBoost ? 1.0 : 0.35
        let magnitude = parameters.boostCoefficient * log2(1.0 + min(parameters.maxScore, abs(score))) * confidence
        if score > 0 {
            // 不再使用历史 maxRank 位置加成：一次在列表深处选中某词会永久给它
            // +0.06，导致新词无论被选多少次都追不上（wei 的「未」压住「为」）。
            // 同为高分时由 recency（最近一次确认时间）决定先后，见 CandidatePolicy。
            return magnitude
        }
        return -magnitude
    }

    /// 最近一次确认该词的时间（selection-rank 记录），仅用于同层同分时的稳定排序。
    /// 没有记录返回 0，表示不参与“最近确认优先”的比较。
    public func lastConfirmed(input: String, word: String) -> TimeInterval {
        records[SelectionRankingPolicy.key(input: input, word: word)]?.lastConfirmedAt ?? 0
    }

    /// 是否允许把候选从 exact 提升到 clicked 层。
    ///
    /// 单击预览只改变选中项，不应跨层；层级提升必须来自一次上屏（commit /
    /// relatedCommit）或至少两次显式选择（select）。负反馈把分数压到 0 以下时
    /// 同样不提升，避免「点一下再删掉」反而把候选顶到更高层。
    public func isTierPromoted(input: String, word: String, now: Date = Date()) -> Bool {
        guard !input.isEmpty, !word.isEmpty,
              let record = records[SelectionRankingPolicy.key(input: input, word: word)],
              decayedScore(record, now: now) > 0 else { return false }
        if record.commitHits > 0
            || record.positiveHits >= parameters.minHitsForPermanentBoost {
            return true
        }
        // 兼容旧版本记录：没有正向计数时按历史 hits 判定。
        return record.hits >= parameters.minHitsForPermanentBoost && record.score > 0
    }

    /// 单个候选在当前输入串下的提权 / 降权值。首次命中只给 35% 的会话内弱提权，
    /// 重复确认过才给完整提权，避免一次误点永久改变排序。
    ///
    /// ⑤ 同音跨串泛化：没有 `input|word` 精确记录时，查同词、且读音归一化后
    /// 等价（zh↔z、ng↔n、v↔u）的其他串，按 homophoneGeneralization 部分继承。
    public func boost(input: String, word: String, reading: String? = nil, now: Date = Date()) -> Double {
        guard !input.isEmpty else { return 0 }
        if let record = records[SelectionRankingPolicy.key(input: input, word: word)] {
            return boostValue(record, now: now)
        }
        guard parameters.homophoneGeneralization > 0, input.count >= 3 else { return 0 }
        let target = PinyinHabitCorrector.readingKey(input)
        let targetPrefix = String(target.prefix(min(3, target.count)))
        let readingKey = reading.map { PinyinHabitCorrector.readingKey($0) }
        var best = 0.0
        // 同分时按 lastUpdated 再按 key 兜底，避免 Dictionary 遍历顺序导致
        // 同一候选在不同进程 / 不同次点击下得到不同的隐式调权。
        var bestUpdated = -Double.infinity
        var bestKey = ""
        // 倒排索引已就绪时（同一轮里 `selectionBoosts` 会先建好）只遍历这个词
        // 自己的桶；索引还没建好时退回全表扫描。两条路径看到的记录集合、
        // 过滤条件与平局规则完全相同，结果一致。
        let candidateKeys: [String]
        if wordIndexRevision == recordsRevision, let index = wordIndex {
            // 该词没有任何记录时桶为空（`nil`），不能当成「索引未就绪」——
            // 否则每查一个新词就退回全表扫描，正是习惯词逐键 10ms 的来源。
            candidateKeys = index.keysByWord[word] ?? []
        } else {
            candidateKeys = records.keys.filter { key in
                guard let separator = key.firstIndex(of: "|") else { return false }
                return key[key.index(after: separator)...] == word[word.startIndex...]
            }
        }
        for recordKey in candidateKeys {
            guard let record = records[recordKey] else { continue }
            guard let separator = recordKey.firstIndex(of: "|") else { continue }
            let recordInput = String(recordKey[..<separator])
            guard recordInput != input else { continue }
            // 负反馈只属于产生它的输入串，绝不跨串继承；只有正向确认才泛化。
            let raw = boostValue(record, now: now)
            guard raw > 0 else { continue }
            let normalized = PinyinHabitCorrector.readingKey(recordInput)
            let similarity: Double
            if normalized == target || (readingKey != nil && normalized == readingKey) {
                similarity = 1.0
            } else if normalized.hasPrefix(targetPrefix)
                        || target.hasPrefix(String(normalized.prefix(min(3, normalized.count)))) {
                similarity = 0.5
            } else {
                continue
            }
            let value = raw * parameters.homophoneGeneralization * similarity
            let magnitude = abs(value)
            let bestMagnitude = abs(best)
            if magnitude > bestMagnitude
                || (magnitude == bestMagnitude
                    && (record.lastUpdated > bestUpdated
                        || (record.lastUpdated == bestUpdated && recordKey < bestKey))) {
                best = value
                bestUpdated = record.lastUpdated
                bestKey = recordKey
            }
        }
        return best
    }

    /// 该词在当前输入串下是否已被用户明确否定。个人习惯词（durn.habit）
    /// 命中负反馈时必须让出个人层，否则用户永远无法纠正一次错误上屏。
    public func isDemoted(input: String, word: String, now: Date = Date()) -> Bool {
        guard let record = records[SelectionRankingPolicy.key(input: input, word: word)] else {
            return false
        }
        return boostValue(record, now: now) < 0
    }

    /// 同一输入串下是否存在被强重复上屏（≥3 次 commit）的其他词。
    /// 个人习惯词自己没有正向记录时，让位给用户反复确认的正确词。
    public func hasStrongAlternative(
        input: String, word: String, now: Date = Date()
    ) -> Bool {
        let lowered = input.lowercased()
        // 索引就绪时只看这个输入串自己的桶（通常 1~5 条）；未就绪时退回全表扫描。
        let candidateKeys: [String]
        if wordIndexRevision == recordsRevision, let index = wordIndex {
            candidateKeys = index.keysByInput[lowered] ?? []
        } else {
            let prefix = "\(lowered)|"
            candidateKeys = records.keys.filter { $0.hasPrefix(prefix) }
        }
        for key in candidateKeys {
            guard let record = records[key] else { continue }
            let recordWord = String(key.dropFirst(lowered.count + 1))
            guard !recordWord.isEmpty, recordWord != word,
                  record.commitHits >= 3,
                  decayedScore(record, now: now) > 0 else { continue }
            return true
        }
        return false
    }

    /// 单个候选当前累积的点击/选词调权值；全局排序策略据此判断是否应优先。
    public func selectionBoost(
        for candidate: Candidate, input: String, now: Date = Date()
    ) -> Double {
        boost(input: input, word: candidate.content.primary,
              reading: candidate.content.secondary, now: now)
    }

    /// 懒构建倒排索引：命中版本号即复用；`records` 任何写入都会让版本号前进。
    private mutating func wordIndexIfNeeded() -> WordIndex {
        if let index = wordIndex, wordIndexRevision == recordsRevision { return index }
        var keysByWord: [String: [String]] = [:]
        var keysByInput: [String: [String]] = [:]
        keysByWord.reserveCapacity(records.count / 4)
        keysByInput.reserveCapacity(records.count / 4)
        for key in records.keys {
            guard let separator = key.firstIndex(of: "|") else { continue }
            keysByWord[String(key[key.index(after: separator)...]), default: []].append(key)
            keysByInput[String(key[..<separator]), default: []].append(key)
        }
        let index = WordIndex(keysByWord: keysByWord, keysByInput: keysByInput)
        wordIndex = index
        wordIndexRevision = recordsRevision
        return index
    }

    /// 确保「词 → 记录」倒排索引与当前记录一致。
    ///
    /// 会话在逐键排序前调用一次：之后 `boost` / 批量提权这类非 mutating 查询
    /// 都能命中索引，而不是各自扫一遍全表（本机 5000+ 条 ≈ 1~3ms/次）。
    public mutating func prepareLookupIndex() {
        _ = wordIndexIfNeeded()
    }

    /// 批量提权：语义与「对每个候选调用一次 `selectionBoost`」完全一致。
    ///
    /// 旧实现每次按键都会对每个候选遍历全部历史记录（本机实测 5445 条记录 ×
    /// 约 40 个候选 ≈ 130ms/键）；上一轮改成整轮只遍历一遍记录（≈3.2ms/键）。
    /// 这一步再往前：同音跨串泛化只可能命中「候选词自己的记录」，因此先建一次
    /// `词 → 记录键` 倒排索引，按键时只遍历这些词自己的桶（通常 0~3 条）。
    /// 平局规则（幅值 → `lastUpdated` → recordKey 升序）与原实现逐字一致，
    /// 与记录遍历顺序无关。
    public mutating func selectionBoosts(
        for candidates: [Candidate], input: String, now: Date = Date()
    ) -> [String: Double] {
        guard !input.isEmpty, !candidates.isEmpty else { return [:] }
        var result: [String: Double] = [:]
        result.reserveCapacity(candidates.count)
        // word → 该词出现的候选变体键（同词可能带不同读音）。
        var pendingByWord: [String: [String]] = [:]
        var variantReadings: [String: String] = [:]
        var variantSeen: Set<String> = []
        var variantCandidates: [String: [String]] = [:]
        for candidate in candidates {
            let word = candidate.content.primary
            if let record = records[SelectionRankingPolicy.key(input: input, word: word)] {
                result[candidate.candidateID] = boostValue(record, now: now)
                continue
            }
            guard parameters.homophoneGeneralization > 0, input.count >= 3 else {
                result[candidate.candidateID] = 0
                continue
            }
            let variant = word + "\u{1}" + (candidate.content.secondary ?? "")
            if variantSeen.insert(variant).inserted {
                if let reading = candidate.content.secondary {
                    variantReadings[variant] = PinyinHabitCorrector.readingKey(reading)
                }
                pendingByWord[word, default: []].append(variant)
            }
            variantCandidates[variant, default: []].append(candidate.candidateID)
        }
        guard !pendingByWord.isEmpty else { return result }
        let index = wordIndexIfNeeded()
        let target = PinyinHabitCorrector.readingKey(input)
        let targetPrefix = String(target.prefix(min(3, target.count)))
        // variant → (值, lastUpdated, recordKey)
        var best: [String: (value: Double, updated: Double, key: String)] = [:]
        for (word, variants) in pendingByWord {
            guard let recordKeys = index.keysByWord[word] else { continue }
            for recordKey in recordKeys {
                guard let separator = recordKey.firstIndex(of: "|") else { continue }
                // 先用 Substring 比较，过滤掉不相关的记录再分配 String。
                guard recordKey[..<separator] != input else { continue }
                guard let record = records[recordKey] else { continue }
                let raw = boostValue(record, now: now)
                guard raw > 0 else { continue }
                let normalized = PinyinHabitCorrector.readingKey(String(recordKey[..<separator]))
                let normalizedPrefix = String(normalized.prefix(min(3, normalized.count)))
                let fullMatch = normalized == target
                let prefixMatch = normalized.hasPrefix(targetPrefix) || target.hasPrefix(normalizedPrefix)
                guard fullMatch || prefixMatch else { continue }
                for variant in variants {
                    let readingKey = variantReadings[variant]
                    let similarity: Double
                    if fullMatch || (readingKey != nil && normalized == readingKey!) {
                        similarity = 1.0
                    } else {
                        similarity = 0.5
                    }
                    let value = raw * parameters.homophoneGeneralization * similarity
                    let magnitude = abs(value)
                    let current = best[variant]
                    let currentMagnitude = current.map { abs($0.value) } ?? -Double.infinity
                    if magnitude > currentMagnitude
                        || (magnitude == currentMagnitude
                            && ((current == nil)
                                || record.lastUpdated > current!.updated
                                || (record.lastUpdated == current!.updated
                                    && recordKey < current!.key))) {
                        best[variant] = (value, record.lastUpdated, recordKey)
                    }
                }
            }
        }
        for (variant, candidateIDs) in variantCandidates {
            let value = best[variant]?.value ?? 0
            for candidateID in candidateIDs { result[candidateID] = value }
        }
        return result
    }

    /// 在既有排序结果上应用用户反馈：正向提权最多前移 maxPromotion 位，
    /// 负向反馈最多后移 maxDemotion 位；两侧都不会跨越分数更优的候选。
    public func reorder(
        _ candidates: [Candidate],
        input: String,
        precomputedBoosts: [String: Double]? = nil,
        now: Date = Date()
    ) -> [Candidate] {
        guard !candidates.isEmpty else { return [] }
        let ranking = RankingEngine()
        var finalScores: [String: Double] = [:]
        var boosts: [String: Double] = [:]
        var originalIndex: [String: Int] = [:]
        for (index, candidate) in candidates.enumerated() {
            let value = precomputedBoosts?[candidate.candidateID] ?? boost(
                input: input, word: candidate.content.primary,
                reading: candidate.content.secondary, now: now
            )
            boosts[candidate.candidateID] = value
            finalScores[candidate.candidateID] = ranking.score(candidate) + value
            originalIndex[candidate.candidateID] = index
        }

        var result = candidates
        let ordered = candidates.enumerated().sorted { lhs, rhs in
            let left = finalScores[lhs.element.candidateID] ?? 0
            let right = finalScores[rhs.element.candidateID] ?? 0
            if left != right { return left > right }
            return lhs.offset < rhs.offset
        }
        // 正向提权：从高分到低分逐个前插，位次下限由 maxPromotion 约束。
        for entry in ordered {
            let candidate = entry.element
            guard let value = boosts[candidate.candidateID], value > 0,
                  let current = result.firstIndex(where: { $0.candidateID == candidate.candidateID }),
                  let origin = originalIndex[candidate.candidateID] else { continue }
            let floor = max(0, origin - max(0, parameters.maxPromotion))
            var insertAt = current
            let myScore = finalScores[candidate.candidateID] ?? 0
            while insertAt > floor {
                let previous = result[insertAt - 1]
                // 静态词频主导：不能用点击加成越过一个词频高出 1.4 倍的词。
                if CandidatePolicy.staticFrequencyDominates(previous, candidate) { break }
                if (finalScores[previous.candidateID] ?? 0) >= myScore { break }
                insertAt -= 1
            }
            if insertAt != current {
                result.remove(at: current)
                result.insert(candidate, at: insertAt)
            }
        }
        // 负向反馈：从原始列表末尾往前处理，最多后移 maxDemotion 位。
        for candidate in candidates.reversed() {
            guard let value = boosts[candidate.candidateID], value < 0,
                  let current = result.firstIndex(where: { $0.candidateID == candidate.candidateID }),
                  let origin = originalIndex[candidate.candidateID] else { continue }
            let ceiling = min(result.count - 1, origin + max(0, parameters.maxDemotion))
            var insertAt = current
            let myScore = finalScores[candidate.candidateID] ?? 0
            while insertAt < ceiling {
                let next = result[insertAt + 1]
                // 静态词频主导：不能用负反馈把一个明显更高频的词压到后面。
                if CandidatePolicy.staticFrequencyDominates(candidate, next) { break }
                if (finalScores[next.candidateID] ?? 0) <= myScore { break }
                insertAt += 1
            }
            if insertAt != current {
                result.remove(at: current)
                result.insert(candidate, at: insertAt)
            }
        }
        return result
    }
}

/// 隐式负反馈检测：记录刚上屏的词，配合退格 / 快速改选判断“选错了”。
/// 纯状态机，不直接触碰宿主文本或引擎，便于单测。
///
/// 两条判据都要求“精确匹配刚上屏的文本 / 同一个输入串”：
///   ① 退格删除：光标前的文本必须以尚未删除的上屏文本结尾，删满整词才算一次；
///   ② 快速改选：2 秒内用同一输入、同一读音选中了不同的词。
/// 只删一部分、光标移到别处、超出时间窗都不降权。
public struct ImplicitCorrectionTracker {
    public struct Pending: Equatable {
        public var word: String
        public var input: String
        public var reading: String?
        /// 尚未被退格删掉的后缀；每删一个字符移除末尾一个字符。
        public var remainingText: String
        public var committedAt: TimeInterval
        public var downWeighted: Bool
    }

    public var pending: Pending?
    /// 退格删除窗口：短词通常 1 秒内删完，4 秒覆盖慢速操作。
    public var deletionWindow: TimeInterval = 4.0
    /// 快速改选窗口：同输入同读音、换一个词，视为纠正。
    public var reselectWindow: TimeInterval = 2.0

    public init() {}

    public mutating func recordCommit(
        word: String,
        input: String,
        reading: String?,
        text: String,
        now: TimeInterval
    ) {
        pending = Pending(
            word: word, input: input, reading: reading,
            remainingText: text, committedAt: now, downWeighted: false
        )
    }

    /// 退格前调用；`textBeforeCursor` 是宿主光标前的文本。
    /// 只在刚上屏的文本被完整删除时返回一次待降权的词。
    public mutating func observeBackspace(
        textBeforeCursor: String,
        now: TimeInterval
    ) -> Pending? {
        guard var current = pending else { return nil }
        guard now - current.committedAt <= deletionWindow else {
            pending = nil
            return nil
        }
        guard !current.remainingText.isEmpty else { return nil }
        guard textBeforeCursor.hasSuffix(current.remainingText) else {
            // 光标前不是刚上屏的文本：正常编辑，停止追踪，不惩罚。
            pending = nil
            return nil
        }
        current.remainingText.removeLast()
        if current.remainingText.isEmpty && !current.downWeighted {
            current.downWeighted = true
            pending = current
            return current
        }
        pending = current
        return nil
    }

    /// 新候选上屏前调用；返回需要弱化的上一个词。
    public mutating func observeCommit(
        word: String,
        input: String,
        reading: String?,
        now: TimeInterval
    ) -> Pending? {
        guard let current = pending, !current.downWeighted,
              now - current.committedAt <= reselectWindow,
              !current.input.isEmpty,
              current.input.lowercased() == input.lowercased(),
              current.word != word,
              let oldReading = current.reading?.lowercased(),
              let newReading = reading?.lowercased(),
              oldReading == newReading else { return nil }
        return current
    }

    public mutating func reset() {
        pending = nil
    }
}

/// Local-first 持久化：只写本机 Application Support，不随同步上传、不联网。
///
/// 2026-12-03 实测：选词策略已增长到 202KB，一次 encode + 原子写盘约 5.6ms，
/// 且每次上屏都会记录选词信号——旧实现在主线程同步写，和 1.1MB 连续输入模型
/// 叠加后把上屏推迟近 30ms。这里与 `ContinuousInputStore` 采用同一策略：
/// 进程内快照 + 后台串行队列合并写盘，`flush()` 供失活 / 关闭时同步落盘。
public enum SelectionRankingStore {
    private static let lock = NSLock()
    private static var cached: SelectionRankingPolicy?
    private static var pending: SelectionRankingPolicy?
    private static var scheduled: DispatchWorkItem?
    private static let writeQueue = DispatchQueue(
        label: "durn.selection-rank.persist", qos: .utility)

    public static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn/selection-rank.json", isDirectory: false)
    }

    public static func load() -> SelectionRankingPolicy {
        lock.lock()
        if let cached = cached {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let loaded: SelectionRankingPolicy
        if let data = try? Data(contentsOf: fileURL),
           let policy = try? JSONDecoder().decode(SelectionRankingPolicy.self, from: data) {
            loaded = policy
        } else {
            loaded = SelectionRankingPolicy()
        }
        lock.lock()
        cached = loaded
        lock.unlock()
        return loaded
    }

    public static func save(_ policy: SelectionRankingPolicy) {
        lock.lock()
        cached = policy
        pending = policy
        let alreadyScheduled = scheduled != nil
        lock.unlock()
        guard !alreadyScheduled else { return }
        scheduleWrite()
    }

    /// 同步写盘：失活 / 关闭 / 诊断退出前调用。
    public static func flush() {
        lock.lock()
        let item = scheduled
        scheduled = nil
        lock.unlock()
        item?.cancel()
        writeQueue.sync { flushPending() }
    }

    public static func prewarm() {
        DispatchQueue.global(qos: .utility).async { _ = load() }
    }

    private static func scheduleWrite() {
        let item = DispatchWorkItem { flushPending() }
        lock.lock()
        scheduled = item
        lock.unlock()
        writeQueue.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    private static func flushPending() {
        lock.lock()
        scheduled = nil
        guard let policy = pending else {
            lock.unlock()
            return
        }
        pending = nil
        lock.unlock()
        guard let data = try? JSONEncoder().encode(policy) else { return }
        let url = fileURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - 右侧相关性候选

/// 右侧扩展列表（第二列）：以左侧选中项为锚，从本轮全部候选里选出最相关的 3 条。
///
/// 2026-11-28 用户口径：第二列必须是「同音不同字」的高频短语——
/// `danzi` → 单子 / 掸子 / 胆子 / 担子，`he` → 和 / 何 / 合 / 喝 / 河。
/// 因此排序权重以「读音完全相同」为第一优先；只是把输入串当前缀的
/// 长扩展词（`disan` → 第三百三十）只保留弱权重，作为同音词不足时的补充。
/// 已在第一列当前页显示的候选降权，避免两列看起来重复。
/// 全程不调用网络、不调用模型，纯本地可单测。
public enum RelatedCandidateSelector {
    public static func top(
        _ limit: Int = 3,
        anchor: Candidate,
        from candidates: [Candidate],
        input: String? = nil,
        visible: [Candidate] = []
    ) -> [Candidate] {
        guard limit > 0 else { return [] }
        let anchorText = anchor.content.primary
        let anchorReading = anchor.content.secondary ?? ""
        let query = (input?.isEmpty == false ? input! : anchorReading)
        let visibleIDs = Set(visible.map { $0.candidateID })
        let pool = candidates.filter {
            $0.candidateID != anchor.candidateID && $0.content.primary != anchorText
        }
        return pool.enumerated().map { (index, candidate) in
            var score = relatedness(anchor, candidate, queryReading: query)
            // 第一列当前页已经看到的词在第二列降权；仍有空间时才会补进来。
            if visibleIDs.contains(candidate.candidateID) { score -= 0.10 }
            return (index, candidate, score)
        }
        .filter { isReadingRelated($0.1, query: query) && $0.2 > 0.10 }
        .sorted { lhs, rhs in
            if lhs.2 != rhs.2 { return lhs.2 > rhs.2 }
            return lhs.0 < rhs.0
        }.prefix(limit).map { $0.1 }
    }

    /// 读音相关性闸门：与输入读音不同音、也不共享前缀的候选不进第二列，
    /// 避免「相关候选」退化成毫不相干的随机补位。
    private static func isReadingRelated(_ candidate: Candidate, query: String) -> Bool {
        guard !query.isEmpty, let reading = candidate.content.secondary, !reading.isEmpty else {
            return false
        }
        return reading == query || reading.hasPrefix(query) || query.hasPrefix(reading)
    }

    public static func relatedness(
        _ anchor: Candidate, _ other: Candidate, queryReading: String = ""
    ) -> Double {
        var score = 0.0
        let anchorReading = anchor.content.secondary ?? ""
        let otherReading = other.content.secondary ?? ""
        let query = queryReading.isEmpty ? anchorReading : queryReading
        if !anchorReading.isEmpty, anchorReading == otherReading {
            // 完全同音：同音不同字的第一顺位。
            score += 0.62
        } else if !query.isEmpty, !otherReading.isEmpty {
            if otherReading.hasPrefix(query) { score += 0.22 }
            else if query.hasPrefix(otherReading) { score += 0.15 }
        }

        let anchorCharacters = Set(anchor.content.primary)
        let otherCharacters = Set(other.content.primary)
        if !anchorCharacters.isEmpty, !otherCharacters.isEmpty {
            let union = anchorCharacters.union(otherCharacters)
            let intersection = anchorCharacters.intersection(otherCharacters)
            // 用字重合只作为弱 tiebreak：同音不同字本来就常常共用一个字。
            score += 0.10 * Double(intersection.count) / Double(max(1, union.count))
        }

        if anchor.match.strategy == other.match.strategy { score += 0.04 }
        if anchor.type == other.type { score += 0.03 }
        let lengthDelta = abs(anchor.content.primary.count - other.content.primary.count)
        score += 0.05 / (1.0 + Double(lengthDelta))
        score += 0.10 * min(1.0, max(0.0, other.match.score))
        return score
    }
}
