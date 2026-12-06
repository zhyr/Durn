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
        var seen = Set<String>()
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
            guard seen.insert(dedupeKey).inserted else { continue }
            var next = candidate
            next.content.primary = primary
            next.content.secondary = secondary
            if next.metadata.title == candidate.content.primary {
                next.metadata.title = primary
            }
            next.metadata.languages = [script.languageTag]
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
///   提权     boost = β · log2(1 + |S|) · confidence + min(0.06, 0.01 · maxRank) · confidence
///            正 S 为提权，负 S（Esc / 跳过首选词）为降权
///   终分     final = RankingEngine.score(candidate) + boost
///   护栏     单次最多前移 maxPromotion 位 / 后移 maxDemotion 位；
///            默认不在已渲染列表上原地跳动（immediateReorder = false），
///            修正只在下一次查询（继续输入 / 下次同串输入）时生效。
///
/// 五个对齐项的落地位置：
///   ① 立即重排 → Parameters.immediateReorder（默认关，开启后保留选中项位置）；
///   ② C++ 全局 learn → Parameters.globalLearnEnabled / globalLearnScale（默认降级到 0.35）；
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
            globalLearnScale: Double = 0.35
        ) {
            self.selectWeight = selectWeight
            self.commitWeight = commitWeight
            self.relatedCommitWeight = relatedCommitWeight
            self.skipWeight = skipWeight
            self.abandonWeight = abandonWeight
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
    }

    public struct Record: Codable, Equatable {
        public var score: Double
        public var hits: Int
        public var lastUpdated: TimeInterval
        public var maxRank: Int

        public init(score: Double = 0, hits: Int = 0, lastUpdated: TimeInterval = 0, maxRank: Int = 0) {
            self.score = score
            self.hits = hits
            self.lastUpdated = lastUpdated
            self.maxRank = maxRank
        }
    }

    public var parameters: Parameters
    public var records: [String: Record]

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
        current.lastUpdated = now.timeIntervalSinceReferenceDate
        records[key] = current
    }

    private func boostValue(_ record: Record, now: Date) -> Double {
        let score = decayedScore(record, now: now)
        guard score != 0 else { return 0 }
        let confidence: Double = record.hits >= parameters.minHitsForPermanentBoost ? 1.0 : 0.35
        let magnitude = parameters.boostCoefficient * log2(1.0 + min(parameters.maxScore, abs(score))) * confidence
        if score > 0 {
            let positionBonus = min(0.06, 0.01 * Double(record.maxRank)) * confidence
            return magnitude + positionBonus
        }
        return -magnitude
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
        for (recordKey, record) in records {
            guard let separator = recordKey.firstIndex(of: "|") else { continue }
            let recordInput = String(recordKey[..<separator])
            let recordWord = String(recordKey[recordKey.index(after: separator)...])
            guard recordWord == word, recordInput != input else { continue }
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
            let value = boostValue(record, now: now) * parameters.homophoneGeneralization * similarity
            if abs(value) > abs(best) { best = value }
        }
        return best
    }

    /// 单个候选当前累积的点击/选词调权值；全局排序策略据此判断是否应优先。
    public func selectionBoost(
        for candidate: Candidate, input: String, now: Date = Date()
    ) -> Double {
        boost(input: input, word: candidate.content.primary,
              reading: candidate.content.secondary, now: now)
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
