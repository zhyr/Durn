import Foundation

// MARK: - 上下文预测模型（Runtime A / 完全本地）
//
// 设计边界（见 docs/预测输入引擎架构审查与实施方案.md）：
// 1. 只消费用户**显式上屏**的片段和上屏顺序，不读取键盘原始事件、不联网；
// 2. 全部计算是纯本地统计（unigram + 上一词 / 上两词转移），毫秒级、可单测；
// 3. 预测只作为「扩展层候选」参与展示，绝不自动插入文本；采纳 / 否认走显式反馈；
// 4. LLM 异步增强（Runtime B）只能把通过治理的候选写进同一份模型，
//    不能绕过这里的置信度与排序。

/// 可调参数。随模型一起持久化到本机 JSON，后续版本可直接调整数值而无需迁移旧文件。
public struct ContextPredictionParameters: Codable, Equatable {
    /// 使用频率的半衰期：越久没用的词 / 转移权重越低。
    public var halfLifeDays: Double
    /// 词表容量上限，超出后按衰减后的词频淘汰。
    public var maxWords: Int
    /// 上下文（上一词 / 上两词）键容量上限。
    public var maxContextKeys: Int
    /// 单个上下文最多保留的后续词条数。
    public var maxTransitionsPerContext: Int
    /// 触发预测所需的最短输入前缀长度。
    public var minPrefixLength: Int
    /// 预测词的最大字符数。
    public var maxSuggestionLength: Int
    /// 上一个词与上两个词各自在转移概率中的权重。
    public var lastWordWeight: Double
    public var previousWordWeight: Double
    /// 采纳 / 否认对置信度的增益与惩罚上限。
    public var acceptBonus: Double
    public var rejectPenalty: Double
    /// 低于该置信度的预测不进入候选列表。
    public var minConfidence: Double

    public init(
        halfLifeDays: Double = 14,
        maxWords: Int = 6000,
        maxContextKeys: Int = 4000,
        maxTransitionsPerContext: Int = 24,
        minPrefixLength: Int = 2,
        maxSuggestionLength: Int = 24,
        lastWordWeight: Double = 1.0,
        previousWordWeight: Double = 0.6,
        acceptBonus: Double = 0.08,
        rejectPenalty: Double = 0.14,
        minConfidence: Double = 0.24
    ) {
        self.halfLifeDays = halfLifeDays
        self.maxWords = maxWords
        self.maxContextKeys = maxContextKeys
        self.maxTransitionsPerContext = maxTransitionsPerContext
        self.minPrefixLength = minPrefixLength
        self.maxSuggestionLength = maxSuggestionLength
        self.lastWordWeight = lastWordWeight
        self.previousWordWeight = previousWordWeight
        self.acceptBonus = acceptBonus
        self.rejectPenalty = rejectPenalty
        self.minConfidence = minConfidence
    }

    private enum Keys: String, CodingKey {
        case halfLifeDays, maxWords, maxContextKeys, maxTransitionsPerContext
        case minPrefixLength, maxSuggestionLength
        case lastWordWeight, previousWordWeight
        case acceptBonus, rejectPenalty, minConfidence
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let base = ContextPredictionParameters()
        func value<T: Decodable>(_ key: Keys, _ fallback: T) -> T {
            guard let present = try? c.decodeIfPresent(T.self, forKey: key) else { return fallback }
            return present
        }
        self.init(
            halfLifeDays: value(.halfLifeDays, base.halfLifeDays),
            maxWords: value(.maxWords, base.maxWords),
            maxContextKeys: value(.maxContextKeys, base.maxContextKeys),
            maxTransitionsPerContext: value(.maxTransitionsPerContext, base.maxTransitionsPerContext),
            minPrefixLength: value(.minPrefixLength, base.minPrefixLength),
            maxSuggestionLength: value(.maxSuggestionLength, base.maxSuggestionLength),
            lastWordWeight: value(.lastWordWeight, base.lastWordWeight),
            previousWordWeight: value(.previousWordWeight, base.previousWordWeight),
            acceptBonus: value(.acceptBonus, base.acceptBonus),
            rejectPenalty: value(.rejectPenalty, base.rejectPenalty),
            minConfidence: value(.minConfidence, base.minConfidence)
        )
    }
}

public enum ContextPredictionLanguage: String, Codable {
    case chinese
    case english
}

/// 一个本地观测到的词：上屏次数、最近使用时间、预测采纳 / 否认计数。
public struct ContextWordStat: Codable, Equatable {
    public var word: String
    public var reading: String
    public var count: Int
    public var lastUsed: TimeInterval
    public var accepted: Int
    public var rejected: Int
    /// 旧模型没有该键，解码默认中文；英文实验数据不会进入中文召回。
    public var language: ContextPredictionLanguage

    public init(
        word: String, reading: String, count: Int = 0,
        lastUsed: TimeInterval = 0, accepted: Int = 0, rejected: Int = 0,
        language: ContextPredictionLanguage = .chinese
    ) {
        self.word = word
        self.reading = reading
        self.count = count
        self.lastUsed = lastUsed
        self.accepted = accepted
        self.rejected = rejected
        self.language = language
    }

    private enum Keys: String, CodingKey {
        case word, reading, count, lastUsed, accepted, rejected, language
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(
            word: try c.decode(String.self, forKey: .word),
            reading: try c.decode(String.self, forKey: .reading),
            count: (try? c.decodeIfPresent(Int.self, forKey: .count)) ?? 0,
            lastUsed: (try? c.decodeIfPresent(TimeInterval.self, forKey: .lastUsed)) ?? 0,
            accepted: (try? c.decodeIfPresent(Int.self, forKey: .accepted)) ?? 0,
            rejected: (try? c.decodeIfPresent(Int.self, forKey: .rejected)) ?? 0,
            language: (try? c.decodeIfPresent(ContextPredictionLanguage.self, forKey: .language)) ?? .chinese
        )
    }
}

/// 某个上下文之后实际出现过的词（bigram / trigram 共用结构）。
public struct ContextTransitionStat: Codable, Equatable {
    public var next: String
    public var reading: String
    public var count: Int
    public var lastUsed: TimeInterval

    public init(next: String, reading: String, count: Int = 0, lastUsed: TimeInterval = 0) {
        self.next = next
        self.reading = reading
        self.count = count
        self.lastUsed = lastUsed
    }
}

/// 内容无关的反馈聚合：只保存次数，不保存候选文本、输入串或上文。
public struct ContextPredictionObservability: Codable, Equatable {
    public var shown: Int
    public var modified: Int
    public var skipped: Int
    public var suppressed: Int

    public init(shown: Int = 0, modified: Int = 0, skipped: Int = 0, suppressed: Int = 0) {
        self.shown = shown
        self.modified = modified
        self.skipped = skipped
        self.suppressed = suppressed
    }

    private enum Keys: String, CodingKey {
        case shown, modified, skipped, suppressed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(
            shown: (try? c.decodeIfPresent(Int.self, forKey: .shown)) ?? 0,
            modified: (try? c.decodeIfPresent(Int.self, forKey: .modified)) ?? 0,
            skipped: (try? c.decodeIfPresent(Int.self, forKey: .skipped)) ?? 0,
            suppressed: (try? c.decodeIfPresent(Int.self, forKey: .suppressed)) ?? 0
        )
    }
}

/// 设置页与诊断共用的只读摘要；采纳 / 拒绝由词级反馈求和，抑制状态实时计算。
public struct ContextPredictionObservabilitySummary: Equatable {
    public var shown: Int
    public var accepted: Int
    public var rejected: Int
    public var modified: Int
    public var skipped: Int
    public var suppressed: Int
    public var currentlySuppressed: Int

    public var displayText: String {
        "展示 \(shown) · 采纳 \(accepted) · 显式拒绝 \(rejected)\n"
            + "修改 \(modified) · 跳过 \(skipped) · 未选择不计负反馈\n"
            + "抑制触发 \(suppressed) 次 · 当前抑制 \(currentlySuppressed) 个词条"
    }
}

public struct ContextSuggestion: Equatable {
    public var word: String
    public var reading: String
    public var confidence: Double
    /// 是否由上文转移贡献过分数（区别于纯词频 + 前缀匹配）。
    public var isContextConditioned: Bool
    public var transitionCount: Int

    public init(
        word: String, reading: String, confidence: Double,
        isContextConditioned: Bool, transitionCount: Int
    ) {
        self.word = word
        self.reading = reading
        self.confidence = confidence
        self.isContextConditioned = isContextConditioned
        self.transitionCount = transitionCount
    }
}

/// 本地上屏行为之上的轻量预测模型：unigram 词表 + 上一词 / 上两词转移。
/// 只做「前缀匹配 + 转移概率 + 时间衰减 + 采纳反馈」的可解释加权，不引入模型推理。
public struct ContextPredictionModel: Codable, Equatable {
    public var parameters: ContextPredictionParameters
    /// 词 → 统计。
    public var words: [String: ContextWordStat]
    /// 上下文键 → 后续词列表。上下文键由 `contextKey(for:)` 生成。
    public var transitions: [String: [ContextTransitionStat]]
    /// 仅聚合计数；文本仍只存在于既有词级模型中，观测面板不读取它。
    public var observability: ContextPredictionObservability

    public init(
        parameters: ContextPredictionParameters = ContextPredictionParameters(),
        words: [String: ContextWordStat] = [:],
        transitions: [String: [ContextTransitionStat]] = [:],
        observability: ContextPredictionObservability = ContextPredictionObservability()
    ) {
        self.parameters = parameters
        self.words = words
        self.transitions = transitions
        self.observability = observability
    }

    private enum Keys: String, CodingKey {
        case parameters, words, transitions, observability
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func value<T: Decodable>(_ key: Keys, _ fallback: T) -> T {
            guard let present = try? c.decodeIfPresent(T.self, forKey: key) else { return fallback }
            return present
        }
        self.init(
            parameters: value(.parameters, ContextPredictionParameters()),
            words: value(.words, [:]),
            transitions: value(.transitions, [:]),
            observability: value(.observability, ContextPredictionObservability())
        )
    }

    // MARK: 记录

    /// 一次显式上屏。`previousWords` 是本次上屏前的上文（最近的在末尾，最多取两个）。
    /// 只有纯 ASCII 拼音读音、且包含汉字的上屏片段才进入模型——标点、纯英文、
    /// 原样兜底都不会污染中文预测。
    public mutating func recordCommit(
        word: String,
        reading: String,
        previousWords: [String],
        now: Date = Date()
    ) {
        let cleaned = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isPredictableWord(cleaned, limit: parameters.maxSuggestionLength),
              let normalizedReading = Self.normalizedReading(reading) else { return }
        let stamp = now.timeIntervalSinceReferenceDate

        var stat = words[cleaned] ?? ContextWordStat(word: cleaned, reading: normalizedReading)
        stat.reading = normalizedReading
        stat.language = .chinese
        stat.count = min(9_999, stat.count + 1)
        stat.lastUsed = stamp
        words[cleaned] = stat

        let recent = Array(previousWords.suffix(2))
        if let last = recent.last, !last.isEmpty {
            recordTransition(context: Self.contextKey(for: [last]), next: cleaned,
                             reading: normalizedReading, now: stamp)
        }
        if recent.count == 2 {
            recordTransition(context: Self.contextKey(for: recent), next: cleaned,
                             reading: normalizedReading, now: stamp)
        }
        pruneIfNeeded(now: stamp)
    }

    /// 英文 / 中文模式里的 ASCII 英文片段。只有字面上屏词与读音一致才学习，
    /// 避免把中文翻译、网址或混合兜底文本写进英文预测。
    public mutating func recordEnglishCommit(
        word: String,
        reading: String,
        previousWords: [String],
        now: Date = Date()
    ) {
        let cleaned = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let normalizedReading = Self.normalizedReading(reading),
              cleaned.lowercased() == normalizedReading,
              Self.isPredictableEnglishWord(cleaned, limit: parameters.maxSuggestionLength)
        else { return }
        let stamp = now.timeIntervalSinceReferenceDate
        var stat = words[normalizedReading] ?? ContextWordStat(
            word: normalizedReading, reading: normalizedReading, language: .english)
        stat.word = normalizedReading
        stat.reading = normalizedReading
        stat.language = .english
        stat.count = min(9_999, stat.count + 1)
        stat.lastUsed = stamp
        words[normalizedReading] = stat

        let recent = Array(previousWords.suffix(2)).map { $0.lowercased() }
        if let last = recent.last, !last.isEmpty {
            recordTransition(context: Self.contextKey(for: [last]), next: normalizedReading,
                             reading: normalizedReading, now: stamp)
        }
        if recent.count == 2 {
            recordTransition(context: Self.contextKey(for: recent), next: normalizedReading,
                             reading: normalizedReading, now: stamp)
        }
        pruneIfNeeded(now: stamp)
    }

    /// 用户确认了某条预测（上屏）：提升该词后续的置信度，但只作用于已观测词。
    public mutating func recordPredictionAccepted(word: String, now: Date = Date()) {
        guard var stat = words[word] else { return }
        stat.accepted = min(999, stat.accepted + 1)
        stat.lastUsed = max(stat.lastUsed, now.timeIntervalSinceReferenceDate)
        words[word] = stat
    }

    /// 整词撤回 / 同串改选才是显式拒绝；普通未选择不会调用这里。
    public mutating func recordPredictionRejected(word: String) {
        guard var stat = words[word] else { return }
        // 拒绝来自刚上屏预测的撤回 / 改选，抵消同一交互刚记录的采纳；
        // 否则 accepted 与 rejected 同步增长，连续错误预测永远无法触发抑制。
        stat.accepted = max(0, stat.accepted - 1)
        stat.rejected = min(999, stat.rejected + 1)
        words[word] = stat
    }

    public mutating func recordEnglishPredictionAccepted(word: String, now: Date = Date()) {
        let key = word.lowercased()
        guard var stat = words[key], stat.language == .english else { return }
        stat.accepted = min(999, stat.accepted + 1)
        stat.lastUsed = max(stat.lastUsed, now.timeIntervalSinceReferenceDate)
        words[key] = stat
    }

    public mutating func recordEnglishPredictionRejected(word: String) {
        let key = word.lowercased()
        guard var stat = words[key], stat.language == .english else { return }
        stat.accepted = max(0, stat.accepted - 1)
        stat.rejected = min(999, stat.rejected + 1)
        words[key] = stat
    }

    public mutating func recordPredictionShown(word: String) {
        guard words[word] != nil else { return }
        observability.shown = min(999_999_999, observability.shown + 1)
    }

    public mutating func recordEnglishPredictionShown(word: String) {
        guard words[word.lowercased()]?.language == .english else { return }
        observability.shown = min(999_999_999, observability.shown + 1)
    }

    /// 预测仍可见时发生首次退格改写；同一组合不重复计数。
    public mutating func recordPredictionModified(words visibleWords: Set<String>) {
        let count = visibleWords.reduce(0) { $0 + (words[$1] == nil ? 0 : 1) }
        observability.modified = min(999_999_999, observability.modified + count)
    }

    public mutating func recordPredictionSkipped(word: String) {
        guard words[word] != nil else { return }
        observability.skipped = min(999_999_999, observability.skipped + 1)
    }

    public var observabilitySummary: ContextPredictionObservabilitySummary {
        ContextPredictionObservabilitySummary(
            shown: observability.shown,
            accepted: words.values.reduce(0) { $0 + $1.accepted },
            rejected: words.values.reduce(0) { $0 + $1.rejected },
            modified: observability.modified,
            skipped: observability.skipped,
            suppressed: observability.suppressed,
            currentlySuppressed: words.values.reduce(0) {
                $0 + ($1.rejected > $1.accepted + 1 ? 1 : 0)
            }
        )
    }

    // MARK: 召回

    /// 以当前输入前缀 + 上文生成后续词候选。被拒绝达到抑制条件的词不再返回。
    public func suggestions(
        prefix: String,
        after contextWords: [String],
        limit: Int = 3,
        now: Date = Date()
    ) -> [ContextSuggestion] {
        guard limit > 0 else { return [] }
        return rankedSuggestions(prefix: prefix, after: contextWords, now: now, language: .chinese)
            .filter { !isRejected($0.word) }
            .prefix(limit).map { $0 }
    }

    /// 真实会话召回入口：与纯查询共用同一排序，只额外记录被抑制条数。
    public mutating func observableSuggestions(
        prefix: String,
        after contextWords: [String],
        limit: Int = 3,
        now: Date = Date()
    ) -> [ContextSuggestion] {
        guard limit > 0 else { return [] }
        let ranked = rankedSuggestions(prefix: prefix, after: contextWords, now: now, language: .chinese)
        let suppressed = ranked.prefix(limit).reduce(0) { $0 + (isRejected($1.word) ? 1 : 0) }
        observability.suppressed = min(999_999_999, observability.suppressed + suppressed)
        return ranked.filter { !isRejected($0.word) }.prefix(limit).map { $0 }
    }

    public func englishSuggestions(
        prefix: String,
        after contextWords: [String],
        limit: Int = 3,
        now: Date = Date()
    ) -> [ContextSuggestion] {
        guard limit > 0 else { return [] }
        return rankedSuggestions(prefix: prefix, after: contextWords, now: now, language: .english)
            .filter { !isRejected($0.word) }
            .prefix(limit).map { $0 }
    }

    public mutating func observableEnglishSuggestions(
        prefix: String,
        after contextWords: [String],
        limit: Int = 3,
        now: Date = Date()
    ) -> [ContextSuggestion] {
        guard limit > 0 else { return [] }
        let ranked = rankedSuggestions(prefix: prefix, after: contextWords, now: now, language: .english)
        let suppressed = ranked.prefix(limit).reduce(0) { $0 + (isRejected($1.word) ? 1 : 0) }
        observability.suppressed = min(999_999_999, observability.suppressed + suppressed)
        return ranked.filter { !isRejected($0.word) }.prefix(limit).map { $0 }
    }

    private func rankedSuggestions(
        prefix: String,
        after contextWords: [String],
        now: Date,
        language: ContextPredictionLanguage
    ) -> [ContextSuggestion] {
        let text = prefix.lowercased()
        guard text.count >= max(1, parameters.minPrefixLength) else { return [] }
        let stamp = now.timeIntervalSinceReferenceDate

        // 上下文画像只算一次：每个上下文的总转移次数 + 各后续词次数。
        var profiles: [(weight: Double, total: Int, counts: [String: Int])] = []
        let recent = Array(contextWords.suffix(2))
        if let last = recent.last, !last.isEmpty,
           let list = transitions[Self.contextKey(for: [last])], !list.isEmpty {
            let total = list.reduce(0) { $0 + $1.count }
            var counts: [String: Int] = [:]
            for item in list { counts[item.next, default: 0] += item.count }
            profiles.append((parameters.lastWordWeight, total, counts))
        }
        if recent.count == 2,
           let list = transitions[Self.contextKey(for: recent)], !list.isEmpty {
            let total = list.reduce(0) { $0 + $1.count }
            var counts: [String: Int] = [:]
            for item in list { counts[item.next, default: 0] += item.count }
            profiles.append((parameters.previousWordWeight, total, counts))
        }

        let halfLife = max(0.5, parameters.halfLifeDays)
        var scored: [(ContextSuggestion, Double)] = []
        for stat in words.values {
            guard stat.language == language,
                  stat.reading.hasPrefix(text),
                  stat.reading.count >= text.count,
                  stat.reading.count <= text.count + parameters.maxSuggestionLength else { continue }

            // 转移概率：取各上下文加权后的最大值；完全没有转移时退回纯词频 + 前缀。
            var transition = 0.0
            var transitionCount = 0
            for profile in profiles {
                guard let count = profile.counts[stat.word], profile.total > 0 else { continue }
                transition = max(transition, Double(count) / Double(profile.total) * profile.weight)
                transitionCount = max(transitionCount, count)
            }

            let elapsedDays = max(0, (stamp - stat.lastUsed) / 86_400)
            let decay = pow(0.5, elapsedDays / halfLife)
            let frequency = min(1.0, log2(1.0 + Double(stat.count)) / 5.0)
            let prefixFit = stat.reading == text ? 1.0 : 0.85
            let feedback = Double(stat.accepted) - Double(stat.rejected)
            let feedbackScale = feedback / 2.0

            var confidence = (0.28 * frequency + 0.52 * transition + 0.20 * prefixFit)
                * (0.60 + 0.40 * decay)
            confidence += parameters.acceptBonus * max(-1.0, feedbackScale)
            confidence -= parameters.rejectPenalty * min(2.0, Double(stat.rejected)) / 2.0
            confidence = min(1.0, max(0.0, confidence))
            guard confidence >= parameters.minConfidence else { continue }

            scored.append((ContextSuggestion(
                word: stat.word,
                reading: stat.reading,
                confidence: confidence,
                isContextConditioned: transition > 0,
                transitionCount: transitionCount
            ), confidence))
        }

        return scored.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.word < rhs.0.word
        }.map { $0.0 }
    }

    /// 某条预测目前是否已被用户明确否认（用于抑制短期重复推荐）。
    public func isRejected(_ word: String) -> Bool {
        guard let stat = words[word] else { return false }
        return stat.rejected > stat.accepted + 1
    }

    // MARK: 内部

    /// 上下文键：单词直接用词本身；上两词用不可见分隔符，避免与真实词冲突。
    public static func contextKey(for words: [String]) -> String {
        words.joined(separator: "\u{1F}")
    }

    private mutating func recordTransition(
        context: String, next: String, reading: String, now stamp: TimeInterval
    ) {
        var list = transitions[context] ?? []
        if let index = list.firstIndex(where: { $0.next == next }) {
            var item = list[index]
            item.count = min(9_999, item.count + 1)
            item.lastUsed = stamp
            item.reading = reading
            list[index] = item
        } else {
            list.append(ContextTransitionStat(next: next, reading: reading, count: 1, lastUsed: stamp))
        }
        list.sort { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            if lhs.lastUsed != rhs.lastUsed { return lhs.lastUsed > rhs.lastUsed }
            return lhs.next < rhs.next
        }
        if list.count > parameters.maxTransitionsPerContext {
            list.removeLast(list.count - parameters.maxTransitionsPerContext)
        }
        transitions[context] = list
    }

    private mutating func pruneIfNeeded(now stamp: TimeInterval) {
        if words.count > parameters.maxWords {
            let halfLife = max(0.5, parameters.halfLifeDays)
            let ranked = words.values.sorted { lhs, rhs in
                let left = Self.decayedCount(lhs, stamp: stamp, halfLife: halfLife)
                let right = Self.decayedCount(rhs, stamp: stamp, halfLife: halfLife)
                if left != right { return left > right }
                return lhs.word < rhs.word
            }
            let keep = Set(ranked.prefix(max(1, parameters.maxWords)).map(\.word))
            words = words.filter { keep.contains($0.key) }
        }
        if transitions.count > parameters.maxContextKeys {
            let ranked = transitions.sorted { lhs, rhs in
                let left = lhs.value.map(\.lastUsed).max() ?? 0
                let right = rhs.value.map(\.lastUsed).max() ?? 0
                if left != right { return left > right }
                return lhs.key < rhs.key
            }
            let keep = Set(ranked.prefix(max(1, parameters.maxContextKeys)).map(\.key))
            transitions = transitions.filter { keep.contains($0.key) }
        }
    }

    private static func decayedCount(
        _ stat: ContextWordStat, stamp: TimeInterval, halfLife: Double
    ) -> Double {
        let elapsedDays = max(0, (stamp - stat.lastUsed) / 86_400)
        return log2(1.0 + Double(stat.count)) * pow(0.5, elapsedDays / halfLife)
    }

    /// 纯 ASCII 小写拼音；中文组合串在会话层已小写，这里只做防御性归一。
    public static func normalizedReading(_ reading: String) -> String? {
        let lower = reading.lowercased()
        guard !lower.isEmpty, lower.count <= 128,
              lower.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 }) else {
            return nil
        }
        return lower
    }

    /// 英文实验只学习普通 ASCII 单词；网址、路径、数字与混输片段仍不进入模型。
    public static func isPredictableEnglishWord(_ text: String, limit: Int) -> Bool {
        guard !text.isEmpty, text.count <= max(2, limit) else { return false }
        return text.unicodeScalars.allSatisfy {
            (65...90) ~= $0.value || (97...122) ~= $0.value
        }
    }

    /// 只接受中文词 / 短语：含汉字、无 ASCII 字母、长度受限。
    /// 原样英文、网址、邮箱这类上屏片段不进预测模型。
    static func isPredictableWord(_ text: String, limit: Int) -> Bool {
        guard !text.isEmpty, text.count <= max(2, limit) else { return false }
        var hasCJK = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if 0x4E00...0x9FFF ~= value || 0x3400...0x4DBF ~= value || 0x20000...0x2FA1F ~= value {
                hasCJK = true
            } else if (65...90) ~= value || (97...122) ~= value {
                return false
            } else if value < 0x3000 {
                return false
            }
        }
        return hasCJK
    }
}

// MARK: - Local-first 持久化

/// 预测模型只写本机 `~/Library/Application Support/Durn/context-prediction.json`。
/// 与 `ContinuousInputStore` 同策略：进程内快照 + 后台合并写盘 + 失活同步 flush。
/// 写入前把上一版复制到 `.bak`，`rollback()` 可恢复，满足「可回滚」约束。
public enum ContextPredictionStore {
    private static let lock = NSLock()
    private static var cached: ContextPredictionModel?
    private static var pending: ContextPredictionModel?
    private static var scheduled: DispatchWorkItem?
    private static let writeQueue = DispatchQueue(
        label: "durn.context-prediction.persist", qos: .utility)

    public static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn/context-prediction.json", isDirectory: false)
    }

    public static var backupURL: URL {
        fileURL.appendingPathExtension("bak")
    }

    public static func load() -> ContextPredictionModel {
        lock.lock()
        if let cached = cached {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let loaded: ContextPredictionModel
        if let data = try? Data(contentsOf: fileURL),
           let model = try? JSONDecoder().decode(ContextPredictionModel.self, from: data) {
            loaded = model
        } else {
            loaded = ContextPredictionModel()
        }
        lock.lock()
        cached = loaded
        lock.unlock()
        return loaded
    }

    public static func save(_ model: ContextPredictionModel) {
        lock.lock()
        cached = model
        pending = model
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

    /// 回滚到上一版快照。没有备份时返回当前模型（不伪造成功）。
    @discardableResult
    public static func rollback() -> ContextPredictionModel {
        flush()
        guard let data = try? Data(contentsOf: backupURL),
              let model = try? JSONDecoder().decode(ContextPredictionModel.self, from: data) else {
            return load()
        }
        lock.lock()
        cached = model
        pending = nil
        lock.unlock()
        return model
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
        guard let model = pending else {
            lock.unlock()
            return
        }
        pending = nil
        lock.unlock()
        guard let data = try? JSONEncoder().encode(model) else { return }
        let url = fileURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            let backup = backupURL
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: url, to: backup)
        }
        try? data.write(to: url, options: .atomic)
    }
}
