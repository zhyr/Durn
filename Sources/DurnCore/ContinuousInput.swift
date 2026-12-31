import Foundation

// MARK: - 连续输入粘接 / 离线习惯模型

/// 可调参数。全部随模型一起持久化到本机 JSON，用户或后续版本可直接改数值，
/// 不需要重新编译；语义见 `reports/BEHAVIOR_LEARNING.md`。
public struct ContinuousInputParameters: Codable, Equatable {
    /// 组合串 / 音节切分 / 拼音纠错 / 模糊音 / 混输 / 习惯召回共用的**唯一**长度上限。
    /// 与 C++ `kMaxCompositionLength`、C ABI `DURN_MAX_READING` 同源。
    /// 旧实现里 Swift 侧散落 16 / 64 / 96 三档硬编码，长串输入时 typo 纠错、
    /// 音节级模糊音会静默失效，与「连续输入长度扩大」不自洽（K-025）。
    public static let sharedMaxInputLength = 128

    /// 样本不足时使用的默认断句阈值（毫秒）。
    public var defaultBoundaryMs: Double
    public var minBoundaryMs: Double
    public var maxBoundaryMs: Double
    /// 断句阈值 = median(片段间隔) × 该系数。用户打字越快，阈值自动越短。
    public var boundaryFactor: Double
    /// 触发自动组词所需的「连续单字上屏」片段数。
    public var minSingleCharacterSegments: Int
    /// 第几次确认后把新词注入个人词库（首次只做弱展示，防误造词）。
    public var minConfirmationsForDictionary: Int
    /// 保留在滑动窗口里的片段数上限。
    public var maxSegmentsInWindow: Int
    /// 一次自动组词允许的最大汉字数（与会话组合串上限联动）。
    public var maxBondCharacters: Int
    /// 组词时允许拼接的最大片段数（尾部窗口长度 2…N）。
    public var maxBondSegments: Int
    /// 会话层组合串允许的最大字符数；拼音纠错、音节切分、混输检测共用同一口径。
    public var maxCompositionLength: Int
    /// 习惯词前缀召回允许的最大输入长度。
    public var maxSuggestionInputLength: Int
    /// 自动组词读音拼接的最大长度。
    public var maxBondReadingLength: Int
    public var halfLifeDays: Double
    /// 删除后重输入被视为一次更强的确认。
    public var reinputConfidenceBonus: Double

    public init(
        defaultBoundaryMs: Double = 1200,
        minBoundaryMs: Double = 450,
        maxBoundaryMs: Double = 2400,
        boundaryFactor: Double = 2.5,
        minSingleCharacterSegments: Int = 2,
        minConfirmationsForDictionary: Int = 2,
        maxSegmentsInWindow: Int = 32,
        maxBondCharacters: Int = 24,
        maxBondSegments: Int = 10,
        maxCompositionLength: Int = ContinuousInputParameters.sharedMaxInputLength,
        maxSuggestionInputLength: Int = ContinuousInputParameters.sharedMaxInputLength,
        maxBondReadingLength: Int = 128,
        halfLifeDays: Double = 30,
        reinputConfidenceBonus: Double = 0.12
    ) {
        self.defaultBoundaryMs = defaultBoundaryMs
        self.minBoundaryMs = minBoundaryMs
        self.maxBoundaryMs = maxBoundaryMs
        self.boundaryFactor = boundaryFactor
        self.minSingleCharacterSegments = minSingleCharacterSegments
        self.minConfirmationsForDictionary = minConfirmationsForDictionary
        self.maxSegmentsInWindow = maxSegmentsInWindow
        self.maxBondCharacters = maxBondCharacters
        self.maxBondSegments = maxBondSegments
        self.maxCompositionLength = maxCompositionLength
        self.maxSuggestionInputLength = maxSuggestionInputLength
        self.maxBondReadingLength = maxBondReadingLength
        self.halfLifeDays = halfLifeDays
        self.reinputConfidenceBonus = reinputConfidenceBonus
    }

    private enum Keys: String, CodingKey {
        case defaultBoundaryMs, minBoundaryMs, maxBoundaryMs, boundaryFactor
        case minSingleCharacterSegments, minConfirmationsForDictionary
        case maxSegmentsInWindow, maxBondCharacters, maxBondSegments
        case maxCompositionLength, maxSuggestionInputLength, maxBondReadingLength
        case halfLifeDays, reinputConfidenceBonus
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let base = ContinuousInputParameters()
        func value<T: Decodable>(_ key: Keys, _ fallback: T) -> T {
            guard let present = try? c.decodeIfPresent(T.self, forKey: key) else { return fallback }
            return present
        }
        self.init(
            defaultBoundaryMs: value(.defaultBoundaryMs, base.defaultBoundaryMs),
            minBoundaryMs: value(.minBoundaryMs, base.minBoundaryMs),
            maxBoundaryMs: value(.maxBoundaryMs, base.maxBoundaryMs),
            boundaryFactor: value(.boundaryFactor, base.boundaryFactor),
            minSingleCharacterSegments: value(.minSingleCharacterSegments, base.minSingleCharacterSegments),
            minConfirmationsForDictionary: value(.minConfirmationsForDictionary, base.minConfirmationsForDictionary),
            maxSegmentsInWindow: value(.maxSegmentsInWindow, base.maxSegmentsInWindow),
            maxBondCharacters: value(.maxBondCharacters, base.maxBondCharacters),
            maxBondSegments: value(.maxBondSegments, base.maxBondSegments),
            maxCompositionLength: value(.maxCompositionLength, base.maxCompositionLength),
            maxSuggestionInputLength: value(.maxSuggestionInputLength, base.maxSuggestionInputLength),
            maxBondReadingLength: value(.maxBondReadingLength, base.maxBondReadingLength),
            halfLifeDays: value(.halfLifeDays, base.halfLifeDays),
            reinputConfidenceBonus: value(.reinputConfidenceBonus, base.reinputConfidenceBonus)
        )
    }
}

/// 一次上屏形成的片段。`gapMs` 是与上一片段之间的时间偏移（offset）。
public struct CommittedSegment: Codable, Equatable {
    public var word: String
    public var reading: String
    public var timestamp: TimeInterval
    public var characterCount: Int
    public var editedBeforeCommit: Bool
    public var gapMs: Double?

    public init(word: String, reading: String, timestamp: TimeInterval,
                 characterCount: Int, editedBeforeCommit: Bool, gapMs: Double?) {
        self.word = word
        self.reading = reading
        self.timestamp = timestamp
        self.characterCount = characterCount
        self.editedBeforeCommit = editedBeforeCommit
        self.gapMs = gapMs
    }
}

public struct BondRecord: Codable, Equatable {
    public var word: String
    public var reading: String
    public var confirmations: Int
    public var score: Double
    public var lastUpdated: TimeInterval
    public var reinputCount: Int
    /// 是否已注入过个人词库；避免每次输入重复重建 C++ 索引。
    public var injected: Bool

    public init(word: String, reading: String, confirmations: Int = 0, score: Double = 0,
                lastUpdated: TimeInterval = 0, reinputCount: Int = 0, injected: Bool = false) {
        self.word = word
        self.reading = reading
        self.confirmations = confirmations
        self.score = score
        self.lastUpdated = lastUpdated
        self.reinputCount = reinputCount
        self.injected = injected
    }
}

public struct BondProposal: Codable, Equatable {
    public var word: String
    public var reading: String
    public var confirmations: Int
    public var confidence: Double
    public var reason: String
}

public struct BondInjection: Codable, Equatable {
    public var word: String
    public var reading: String
    public var frequency: UInt32
}

public struct HabitSuggestion: Codable, Equatable {
    public var word: String
    public var reading: String
    public var confirmations: Int
    public var score: Double
}

/// 「offsite / offset」两层计算的可读输出：按键时间偏移 + 片段间隔 + 自适应断句阈值。
public struct OffsetStatistics: Codable, Equatable {
    public var medianKeyOffsetMs: Double
    public var p75KeyOffsetMs: Double
    public var medianSegmentGapMs: Double
    public var boundaryThresholdMs: Double
    public var keySamples: Int
    public var segmentSamples: Int
}

public struct CorrectionLearning: Codable, Equatable {
    public var raw: String
    public var corrected: String

    public init(raw: String, corrected: String) {
        self.raw = raw
        self.corrected = corrected
    }
}

/// 跨轮次的上屏记忆：把「连续选单字」粘成用户新词，并按本机习惯决定展示顺序。
///
/// 三条硬约束：
/// 1. 只在用户**显式上屏**时记录，组合串里的字母、未选中的候选都不进模型；
/// 2. 标点 / 空格 / 中英切换 / 长时间停顿会断开粘接链，不会把两句话拼成词；
/// 3. 全部计算与持久化都在本机，不联网、不上传，也不写输入内容到事件日志。
public struct ContinuousInputModel: Codable, Equatable {
    public var parameters: ContinuousInputParameters
    public var segments: [CommittedSegment]
    public var bonds: [String: BondRecord]
    public var segmentGapSamplesMs: [Double]
    public var keyOffsetSamplesMs: [Double]
    /// 相邻上屏词的共现次数，用于习惯权重。
    public var bigrams: [String: Int]

    public init(
        parameters: ContinuousInputParameters = ContinuousInputParameters(),
        segments: [CommittedSegment] = [],
        bonds: [String: BondRecord] = [:],
        segmentGapSamplesMs: [Double] = [],
        keyOffsetSamplesMs: [Double] = [],
        bigrams: [String: Int] = [:]
    ) {
        self.parameters = parameters
        self.segments = segments
        self.bonds = bonds
        self.segmentGapSamplesMs = segmentGapSamplesMs
        self.keyOffsetSamplesMs = keyOffsetSamplesMs
        self.bigrams = bigrams
    }

    private enum Keys: String, CodingKey {
        case parameters, segments, bonds, segmentGapSamplesMs, keyOffsetSamplesMs, bigrams
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func value<T: Decodable>(_ key: Keys, _ fallback: T) -> T {
            guard let present = try? c.decodeIfPresent(T.self, forKey: key) else { return fallback }
            return present
        }
        self.init(
            parameters: value(.parameters, ContinuousInputParameters()),
            segments: value(.segments, []),
            bonds: value(.bonds, [:]),
            segmentGapSamplesMs: value(.segmentGapSamplesMs, []),
            keyOffsetSamplesMs: value(.keyOffsetSamplesMs, []),
            bigrams: value(.bigrams, [:])
        )
    }

    /// 断句阈值：样本不足时用默认值；够 6 个样本后按用户自己的节奏自适应。
    public var boundaryThresholdMs: Double {
        guard segmentGapSamplesMs.count >= 6 else { return parameters.defaultBoundaryMs }
        let sorted = segmentGapSamplesMs.sorted()
        let median = sorted[sorted.count / 2]
        let adaptive = median * max(1.0, parameters.boundaryFactor)
        return min(max(adaptive, parameters.minBoundaryMs), parameters.maxBoundaryMs)
    }

    public var offsetStatistics: OffsetStatistics {
        func percentile(_ samples: [Double], _ fraction: Double) -> Double {
            guard !samples.isEmpty else { return 0 }
            let sorted = samples.sorted()
            let index = min(sorted.count - 1, Int(Double(sorted.count) * fraction))
            return sorted[index]
        }
        return OffsetStatistics(
            medianKeyOffsetMs: percentile(keyOffsetSamplesMs, 0.5),
            p75KeyOffsetMs: percentile(keyOffsetSamplesMs, 0.75),
            medianSegmentGapMs: percentile(segmentGapSamplesMs, 0.5),
            boundaryThresholdMs: boundaryThresholdMs,
            keySamples: keyOffsetSamplesMs.count,
            segmentSamples: segmentGapSamplesMs.count
        )
    }

    public static func bondKey(reading: String, word: String) -> String {
        "\(reading)|\(word)"
    }

    private static func bigramKey(_ left: String, _ right: String) -> String {
        "\(left)→\(right)"
    }

    private static func isChineseWord(_ text: String, limit: Int = 24) -> Bool {
        // 上限由调用方传入 maxBondCharacters，与组词长度使用同一个参数口径。
        guard !text.isEmpty, text.count <= limit else { return false }
        var hasCJK = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if 0x4E00...0x9FFF ~= value { hasCJK = true }
            else if (65...90) ~= value || (97...122) ~= value { return false }
            else if value < 0x3000 { return false }
        }
        return hasCJK
    }

    /// 主动断开当前粘接链（标点、中英切换、会话 reset）。
    public mutating func markBoundary() {
        segments.removeAll()
    }

    /// 记录一次上屏，并返回本轮自动组合出的新词提案（已写入 bonds）。
    /// - `keyOffsetMs`: 本轮组合串内相邻按键的平均时间偏移；
    /// - `boundary`: 标点 / 空格等强制断句。
    public mutating func recordCommit(
        word: String,
        reading: String,
        editedBeforeCommit: Bool,
        keyOffsetMs: Double?,
        now: Date = Date(),
        boundary: Bool = false
    ) -> [BondProposal] {
        let stamp = now.timeIntervalSinceReferenceDate
        let cleaned = word.trimmingCharacters(in: .whitespacesAndNewlines)
        if let offset = keyOffsetMs, offset > 0, offset < 3_000 {
            keyOffsetSamplesMs.append(offset)
            if keyOffsetSamplesMs.count > 240 { keyOffsetSamplesMs.removeFirst(keyOffsetSamplesMs.count - 240) }
        }

        guard ContinuousInputModel.isChineseWord(cleaned, limit: parameters.maxBondCharacters),
              !reading.isEmpty else {
            if boundary { markBoundary() }
            return []
        }

        var gapMs: Double? = nil
        if !boundary, let last = segments.last {
            let gap = (stamp - last.timestamp) * 1_000
            if gap > boundaryThresholdMs {
                segments.removeAll()
            } else if gap >= 0, gap < 10_000 {
                gapMs = gap
                segmentGapSamplesMs.append(gap)
                if segmentGapSamplesMs.count > 240 {
                    segmentGapSamplesMs.removeFirst(segmentGapSamplesMs.count - 240)
                }
            }
        } else if boundary {
            // 标点会结束当前段，但下一个片段仍可与刚上屏的词断开：清空链。
            segments.removeAll()
        }

        if let previous = segments.last {
            let key = ContinuousInputModel.bigramKey(previous.word, cleaned)
            bigrams[key] = min(999, (bigrams[key] ?? 0) + 1)
        }
        segments.append(CommittedSegment(
            word: cleaned, reading: reading, timestamp: stamp,
            characterCount: cleaned.count, editedBeforeCommit: editedBeforeCommit,
            gapMs: gapMs
        ))
        if segments.count > max(1, parameters.maxSegmentsInWindow) {
            segments.removeFirst(segments.count - max(1, parameters.maxSegmentsInWindow))
        }
        // 重复上屏同一个已学新词本身就是一次确认：否则「训练三次」只有第一次
        // 会命中组词窗口，后面两次整词上屏既不加确认数，也永远到不了个人词库
        // 注入门槛（P 组四词训练后只有一个词生效的根因）。
        var proposals = confirmCommittedWord(
            cleaned, reading: reading, edited: editedBeforeCommit, now: now)
        proposals.append(contentsOf: propose(edited: editedBeforeCommit, now: now))
        return proposals
    }

    /// 本次上屏的词如果已经是学过的连续性新词，直接累加该词的确认次数。
    /// 只强化已有记录，不给每个普通上屏词都造习惯词条。
    private mutating func confirmCommittedWord(
        _ word: String, reading: String, edited: Bool, now: Date
    ) -> [BondProposal] {
        let key = ContinuousInputModel.bondKey(reading: reading, word: word)
        guard var record = bonds[key] else { return [] }
        record.confirmations += 1
        if edited { record.reinputCount += 1 }
        record.score = min(1.0, 0.32
            + 0.22 * Double(record.confirmations)
            + parameters.reinputConfidenceBonus * Double(record.reinputCount))
        record.lastUpdated = now.timeIntervalSinceReferenceDate
        bonds[key] = record
        return [BondProposal(
            word: word, reading: reading, confirmations: record.confirmations,
            confidence: record.score, reason: "重复上屏同一新词确认"
        )]
    }

    /// 取尾部连续片段生成新词提案：① 连续单字窗口；② 含多字词的词级窗口。
    private mutating func propose(edited: Bool, now: Date) -> [BondProposal] {
        var groups: [[CommittedSegment]] = []

        // ① 连续单字尾窗：点 / 击 / 调 / 权 → 点击调权。
        var singles: [CommittedSegment] = []
        for segment in segments.reversed() {
            guard segment.characterCount == 1,
                  ContinuousInputModel.isChineseWord(segment.word, limit: parameters.maxBondCharacters)
            else { break }
            singles.append(segment)
        }
        singles.reverse()
        if singles.count >= max(2, parameters.minSingleCharacterSegments) {
            // 遍历所有长度 2…maxBondSegments 的尾部窗口：用户重复输入同一组单字时
            // （调/权 → 调/权）必须能对同一个新词做第二次确认，而不是把
            // 四个单字拼成「调权调权」这种无意义的重复词。
            // 长度上限随参数扩大，与 maxBondCharacters / maxCompositionLength 同步。
            let maxWindow = min(max(2, parameters.maxBondSegments), singles.count)
            if maxWindow >= 2 {
                for length in 2...maxWindow {
                    let window = Array(singles.suffix(length))
                    groups.append(window)
                    let start = segments.count - singles.count + (singles.count - length)
                    let beforeStart = start - 1
                    if beforeStart >= 0 {
                        let previous = segments[beforeStart]
                        let gap = window.first?.gapMs ?? 0
                        if previous.characterCount > 1, gap <= boundaryThresholdMs {
                            groups.append([previous] + window)
                        }
                    }
                }
            }
        }

        // ② 词级尾窗：窗口里只要有多字片段就允许组配，覆盖「词 + 词」的连续上屏。
        //    例：阅粒(yueli) + 读伴(duban) → 阅粒读伴(yueliduban)。
        //    纯单字窗口仍只走 ①；与 ① 重叠的窗口按 bondKey 去重，不会重复确认。
        //    重复序列（阅粒读伴阅粒读伴）被下面的「片段不重复」规则天然排除。
        let maxSegmentWindow = min(max(2, parameters.maxBondSegments), segments.count)
        if maxSegmentWindow >= 2 {
            for length in 2...maxSegmentWindow {
                let window = Array(segments.suffix(length))
                guard window.contains(where: { $0.characterCount > 1 }) else { continue }
                groups.append(window)
            }
        }

        var proposals: [BondProposal] = []
        var confirmedKeys = Set<String>()
        for parts in groups {
            let word = parts.map { $0.word }.joined()
            let reading = parts.map { $0.reading }.joined()
            guard (2...max(2, parameters.maxBondCharacters)).contains(word.count),
                  reading.count >= 4, reading.count <= max(8, parameters.maxBondReadingLength),
                  Set(parts.map { $0.word }).count == parts.count else { continue }
            let key = ContinuousInputModel.bondKey(reading: reading, word: word)
            // 同一次上屏内同一新词只确认一次（① 与 ② 可能产生同一个窗口）。
            guard confirmedKeys.insert(key).inserted else { continue }
            var record = bonds[key] ?? BondRecord(word: word, reading: reading)
            record.confirmations += 1
            if edited { record.reinputCount += 1 }
            record.score = min(1.0, 0.32
                + 0.22 * Double(record.confirmations)
                + parameters.reinputConfidenceBonus * Double(record.reinputCount))
            record.lastUpdated = now.timeIntervalSinceReferenceDate
            bonds[key] = record
            proposals.append(BondProposal(
                word: word, reading: reading, confirmations: record.confirmations,
                confidence: record.score,
                reason: edited ? "删除后重输入确认" : "连续单字选择自动组词"
            ))
        }
        return proposals
    }

    /// 按用户习惯展示：当前输入是某个已学新词读音的前缀时，优先给出该词。
    /// 权重 = 新词置信度 + 确认次数 + 与前一词共现习惯，按半衰期衰减。
    public func suggestions(for input: String, limit: Int = 3, now: Date = Date()) -> [HabitSuggestion] {
        guard limit > 0, input.count >= 3,
              input.count <= max(8, parameters.maxSuggestionInputLength),
              input.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 }) else { return [] }
        let lastWord = segments.last?.word
        let elapsedDays = { (stamp: TimeInterval) -> Double in
            max(0, (now.timeIntervalSinceReferenceDate - stamp) / 86_400)
        }
        var scored: [(suggestion: HabitSuggestion, score: Double, exact: Bool)] = []
        for record in bonds.values {
            guard record.word.count >= 2, record.reading.hasPrefix(input) else { continue }
            let decay = pow(0.5, elapsedDays(record.lastUpdated) / max(0.1, parameters.halfLifeDays))
            let confirmation = min(1.0, log2(1.0 + Double(record.confirmations)) / 3.0)
            var habit = 0.0
            if let lastWord = lastWord {
                let count = bigrams[ContinuousInputModel.bigramKey(lastWord, record.word)] ?? 0
                habit = min(0.12, 0.03 * Double(count))
            }
            let score = (0.55 * record.score + 0.30 * confirmation + habit) * decay
            guard score > 0.05 else { continue }
            scored.append((HabitSuggestion(
                word: record.word, reading: record.reading,
                confirmations: record.confirmations, score: score
            ), score, record.reading == input))
        }
        // 读音与当前输入完全相等的习惯词必须先于「只是把输入当前缀」的扩展词：
        // 否则训练时跨句子粘接出来的长串（星桥工作台北舟测试计划…）会占满召回
        // 名额，把真正要召回的整词挤出去（P01–P03 新建控制器首选不生效的根因）。
        return scored.sorted { lhs, rhs in
            if lhs.exact != rhs.exact { return lhs.exact }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.suggestion.word < rhs.suggestion.word
        }.prefix(limit).map { $0.suggestion }
    }

    /// 达到确认门槛的新词，取出后标记为已注入；控制器把它们写进个人词库。
    /// 逐键热路径调用：单次遍历、不重复查字典、无命中时不分配任何数组。
    public mutating func takePendingInjections() -> [BondInjection] {
        let threshold = max(1, parameters.minConfirmationsForDictionary)
        var pendingKeys: [String] = []
        for (key, record) in bonds
        where record.confirmations >= threshold && !record.injected {
            pendingKeys.append(key)
        }
        guard !pendingKeys.isEmpty else { return [] }
        pendingKeys.sort()
        var result: [BondInjection] = []
        result.reserveCapacity(pendingKeys.count)
        for key in pendingKeys {
            guard var record = bonds[key] else { continue }
            record.injected = true
            bonds[key] = record
            result.append(BondInjection(
                word: record.word, reading: record.reading,
                frequency: UInt32(min(100_000, 500 + record.confirmations * 200))
            ))
        }
        return result
    }
}

// MARK: - Local-first 持久化

/// 习惯模型只写本机 `~/Library/Application Support/Durn/continuous-input.json`。
/// 这是用户自己的新词库，不参与网络同步、不随 pkg 分发。
///
/// 性能契约（2026-12-03 实测）：模型已增长到 1.1MB，一次 encode + 原子写盘约 22ms。
/// 旧实现每次上屏都在 IMK 主线程同步写盘，直接把「上屏」推迟 20ms 以上；
/// 新实现做两件事：
/// 1. `load()` 命中进程内快照——每个客户端新建控制器不再重复读 1.1MB；
/// 2. `save()` 只更新快照并把「最新值」交给后台串行队列合并写盘，主线程零阻塞；
///    失活 / 关闭时调用 `flush()` 同步落盘，保证退出前不丢最后一次学习结果。
public enum ContinuousInputStore {
    private static let lock = NSLock()
    private static var cached: ContinuousInputModel?
    private static var pending: ContinuousInputModel?
    private static var scheduled: DispatchWorkItem?
    private static let writeQueue = DispatchQueue(
        label: "durn.continuous-input.persist", qos: .utility)

    public static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn/continuous-input.json", isDirectory: false)
    }

    public static func load() -> ContinuousInputModel {
        lock.lock()
        if let cached = cached {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let loaded: ContinuousInputModel
        if let data = try? Data(contentsOf: fileURL),
           let model = try? JSONDecoder().decode(ContinuousInputModel.self, from: data) {
            loaded = model
        } else {
            loaded = ContinuousInputModel()
        }
        lock.lock()
        cached = loaded
        lock.unlock()
        return loaded
    }

    public static func save(_ model: ContinuousInputModel) {
        lock.lock()
        cached = model
        pending = model
        let alreadyScheduled = scheduled != nil
        lock.unlock()
        // 250ms 内的连续上屏只写一次盘：编码 1.1MB 的开销留在后台，且不会每个词都触发。
        guard !alreadyScheduled else { return }
        scheduleWrite()
    }

    /// 同步写盘：失活 / 关闭 / 诊断退出前调用，避免后台队列里的最后一次写入丢失。
    public static func flush() {
        lock.lock()
        let item = scheduled
        scheduled = nil
        lock.unlock()
        item?.cancel()
        writeQueue.sync { flushPending() }
    }

    /// 进程启动时在后台预热快照，避免第一个客户端控制器同步承担 1.1MB 解码。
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
        guard let model = pending else {
            lock.unlock()
            return
        }
        pending = nil
        lock.unlock()
        guard let data = try? JSONEncoder().encode(model) else { return }
        let url = fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                  withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
