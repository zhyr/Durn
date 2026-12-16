import Foundation
import DurnProtocol

/// 离线英文补全引擎：前缀补全 + 拼写纠错 + 中文释义，不发起网络请求。
/// 词源 = 内置高频词 + 随包 CC-CEDICT 英文词表（`EnglishGlossary.sharedEnglishLexicon`，
/// 由控制器以 `word → 中文释义` 纯数据注入，避免 DurnEngines 反向依赖 DurnCore）。
public final class EnglishEngine: InputEngine {
    public let identifier = "english.offline"
    public var isAvailable: Bool { true }
    public var statusMessage: String { "离线英文词表 · \(words.count + lexicon.count) 条" }

    private var words: [String]
    /// 英文词（小写）→ 中文释义；释义随候选进入详情区，支撑「英文学习」。
    private let lexicon: [String: String]
    /// Google 词频表（word → count）。非空时前缀候选按词频降序。
    private let frequency: [String: Int]
    /// 小写检索键 → 展示 / 上屏的规范拼写（OpenAI / NASA / I've）。
    /// 匹配与排序仍用全小写键，只有候选展示和上屏使用规范拼写。
    private let canonical: [String: String]
    /// 输入词在 Google 词频里达到该量级时，视为「用户确实想输入这个词」，
    /// 不再让撇号还原候选顶到它前面（its / were / ill 不该被 it's / we're / I'll 挤掉）。
    /// 词频表是 n-gram token 统计，不是词典：里面既有 no / too / seem 这样的真实词，
    /// 也有 hel（52 万）这类片段。完整输入只在词频达到门槛时才按真实词处理，
    /// 门槛按词长区分（见 realWordFrequencyFloor）。
    private var sequence = 0

    public init(words: [String] = EnglishEngine.defaultWords,
                lexicon: [String: String] = [:],
                frequency: [String: Int] = [:],
                canonical: [String: String] = [:]) {
        self.words = words
        self.lexicon = lexicon
        self.frequency = frequency
        self.canonical = canonical
    }

    /// 纠错 / 模糊音的候选源：随包释义词表 ∪ Google 词频表，实例内只合并一次。
    private lazy var allKeys: [String] = Array(Set(lexicon.keys).union(frequency.keys))

    /// 真实词条（内置词 / 释义词表），用于「完整单词优先」判定。
    /// 词频表里存在 hel 这类非词 token，不能仅凭词频表把它当成完整单词置顶。
    private lazy var dictionaryWords: Set<String> = Set(words.map { $0.lowercased() })

    private func isDictionaryWord(_ input: String) -> Bool {
        dictionaryWords.contains(input) || lexicon[input] != nil
    }

    /// 缺撇号缩写会命中的词干（dont / cant / were / ill …）。
    /// 词表里的缩写 key（don't / can't / we're）去掉撇号就是词干；只有词典里
    /// 独立成词的形式（its / were / ill / wed 由随包补充词库收录）才算真实词。
    /// 三份表都要扫：canonical 只保存大小写有变化的那几条（I've / I'm），
    /// 缩写也可能只出现在 lexicon（补充词库的 gloss）或 frequency（只会出现在
    /// 补充词库注入的那部分）。
    private lazy var contractionStems: Set<String> = {
        var stems = Set<String>()
        for key in lexicon.keys where key.contains("'") {
            stems.insert(key.replacingOccurrences(of: "'", with: ""))
        }
        for key in canonical.keys where key.contains("'") {
            stems.insert(key.replacingOccurrences(of: "'", with: ""))
        }
        for key in frequency.keys where key.contains("'") {
            stems.insert(key.replacingOccurrences(of: "'", with: ""))
        }
        return stems
    }()

    /// 完整输入按真实词处理所需的词频门槛。词频表里的短串最容易是打字中途的
    /// 前缀片段（hel 52 万 / th），门槛必须高；4 个字母以上完整敲完基本就是词
    /// （amaze 79 万、fascinate 15 万），门槛放到 10 万。
    private static func realWordFrequencyFloor(forLength length: Int) -> Int {
        length >= 4 ? 100_000 : 1_000_000
    }

    /// 完整输入是否「真实单词」。词频表里的 key 不等于单词：hel、dont 这类片段
    /// 一旦被当成完整词置顶，用户敲前缀（hel → hello）或漏打撇号（dont → don't）
    /// 就会被打断。因此词频词还要通过词频门槛、最小长度、缺撇号缩写三道判定；
    /// no / too / seem / open 这类真实词则直接升为完全匹配。
    private func isRealWord(_ input: String) -> Bool {
        if isDictionaryWord(input) { return true }
        // 两字母真实词（a / an / be / no / to …）都已在补充词库里，词频表里的
        // 其余两字母 token（re / th / ca）是缩写或片段，不置顶。
        guard input.count >= 3 else { return false }
        guard !contractionStems.contains(input) else { return false }
        return (frequency[input] ?? 0) >= Self.realWordFrequencyFloor(forLength: input.count)
    }

    /// 撇号规范化：弯引号 / 全角重音统一成 ASCII 撇号。
    /// macOS 的智能引号会把 don't 变成 don’t，用户也可能是从网页粘贴的弯引号；
    /// 词表里只存 ASCII 撇号，所以查询前必须归一。
    static func normalizedInput(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text.lowercased() {
            switch character {
            case "\u{2019}", "\u{2018}", "\u{02BC}", "\u{00B4}", "`":
                result.append("'")
            default:
                result.append(character)
            }
        }
        return result
    }

    /// 英文补全只接受字母与撇号。数字 / 空格 / @ . : / 等符号仍直接返回空，
    /// 由会话原样上屏（email、URL、版本号、密码）。
    static func isQueryableEnglish(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 97 && scalar.value <= 122) || scalar.value == 39
        }
    }

    /// 展示 / 上屏用的规范拼写；匹配与排序仍使用全小写键。
    private func displayWord(_ key: String) -> String {
        canonical[key] ?? key
    }

    /// 撇号还原：dont → don't / its → it's / im → i'm / were → we're。
    /// 只对「无撇号输入」尝试在每个字母边界插入一个撇号，并只保留词表里
    /// 真实存在的词。位置数 = 词长 - 1，单键最多做 20 多次哈希查找，
    /// 不触发全词表扫描。
    private func contractionRestorations(for input: String) -> [String] {
        guard input.count >= 2, !input.contains("'") else { return [] }
        let characters = Array(input)
        var restored: [String] = []
        for position in 1..<characters.count {
            var candidate = String(characters[..<position])
            candidate.append("'")
            candidate.append(contentsOf: characters[position...])
            guard candidate != input, containsWord(candidate) else { continue }
            if !restored.contains(candidate) { restored.append(candidate) }
        }
        return restored
    }

    /// 词表包含判定：真实词条（内置词 / 释义）或词频表条目。
    private func containsWord(_ word: String) -> Bool {
        isDictionaryWord(word) || frequency[word] != nil
    }

    /// 生产词表索引：构建一次后，按键只做二分定位 + top-K，不再全量扫描。
    /// 小词表（单元测试 / 用户注入）返回 nil，走原来的确定性排序路径。
    private lazy var vocabularyIndex: VocabularyIndex? = Self.productionVocabulary(
        words: words, lexicon: lexicon, frequency: frequency)

    private struct VocabularyIndex {
        /// 单字母查询的预计算上限：覆盖菜单常用页大小，超出则回退二分 top-K。
        static let singleLetterCapacity = 64

        let words: [String]
        let frequency: [String: Int]
        /// 首字母 → 按词频排序的前 N 个词，单字母按键直接取用，避免扫描整个前缀区间。
        let singleLetterTops: [Character: [String]]
        /// 每个词的 a–z 字母位掩码，与 `words` 同下标。
        /// 编辑距离 ≤2 的必要条件是「两侧字符集合的对称差 ≤4」（一次编辑最多
        /// 改变两个字母的归属），用它先做 O(1) 预筛，避免对 20 万词条逐个跑 DP。
        let letterMasks: [UInt32]
        /// 按词长分组的词下标。编辑距离 ≤2 只可能出现在长度 ±2 的桶里，
        /// 查询因此不必遍历整份词表。
        let indexBucketsByLength: [[Int32]]
        /// 预构建的发音骨架索引（按骨架哈希排序）。模糊音查询只做一次二分定位，
        /// 不再逐键对 17.5 万词条重算骨架（旧实现单键可达数秒）。
        /// 只存哈希不存骨架字符串：构建时不需要为每个词分配新字符串。
        let phoneticEntries: [(hash: UInt64, word: String)]

        init(words: [String], frequency: [String: Int]) {
            self.words = words
            self.frequency = frequency
            var buckets: [Character: [String]] = [:]
            var masks: [UInt32] = []
            var phonetics: [(hash: UInt64, word: String)] = []
            var byLength: [Int: [Int32]] = [:]
            masks.reserveCapacity(words.count)
            phonetics.reserveCapacity(words.count)
            for (index, word) in words.enumerated() {
                masks.append(EnglishEngine.letterMask(word))
                phonetics.append((EnglishEngine.phoneticHash(word), word))
                byLength[word.count, default: []].append(Int32(index))
                guard let first = word.first else { continue }
                buckets[first, default: []].append(word)
            }
            var tops: [Character: [String]] = [:]
            tops.reserveCapacity(buckets.count)
            for (letter, bucket) in buckets {
                let ordered = bucket.sorted {
                    Self.ordered(word: $0, score: frequency[$0] ?? 0,
                                 before: $1, score: frequency[$1] ?? 0)
                }
                tops[letter] = Array(ordered.prefix(Self.singleLetterCapacity))
            }
            let maxLength = byLength.keys.max() ?? 0
            var grouped = Array(repeating: [Int32](), count: maxLength + 1)
            for (length, indices) in byLength { grouped[length] = indices }
            self.singleLetterTops = tops
            self.letterMasks = masks
            self.indexBucketsByLength = grouped
            self.phoneticEntries = phonetics.sorted { $0.hash < $1.hash }
        }

        /// 编辑距离 ≤2 的候选词。先按词长桶与字母集合做必要条件的廉价预筛，
        /// 只有真正可能命中的词条才进入 DP；`cap` 是收集上限，达到后立即停止扫描
        /// （纠错只用于「前缀零命中」的兜底，不需要枚举整份词表的命中）。
        func editDistanceWords(for input: String, cap: Int) -> [(word: String, distance: Int)] {
            let inputMask = EnglishEngine.letterMask(input)
            let length = input.count
            guard !indexBucketsByLength.isEmpty else { return [] }
            // 同长度最可能是正确词，其次 ±1、±2：按这个顺序取桶，命中上限后
            // 提前结束也不会漏掉「等长的正确拼写」。
            let candidateLengths = [length, length - 1, length + 1, length - 2, length + 2]
                .filter { $0 >= 0 && $0 < indexBucketsByLength.count }
            let collectionCap = max(cap, 16)
            // 编辑距离 DP 的次数上限：纠错只是「零前缀命中」的兜底，
            // 不能让它在一份 20 万词表上无界展开（拼音串会大量通过字母集合预筛）。
            let evaluationBudget = 4096
            var evaluations = 0
            var scored: [(word: String, distance: Int)] = []
            scored.reserveCapacity(collectionCap)
            words.withUnsafeBufferPointer { wordBuffer in
                letterMasks.withUnsafeBufferPointer { maskBuffer in
                    scan: for bucketLength in candidateLengths {
                        for rawIndex in indexBucketsByLength[bucketLength] {
                            let index = Int(rawIndex)
                            if (maskBuffer[index] ^ inputMask).nonzeroBitCount > 4 { continue }
                            evaluations += 1
                            if evaluations > evaluationBudget { break scan }
                            let word = wordBuffer[index]
                            let distance = EnglishEngine.editDistance(input, word, limit: 2)
                            guard distance <= 2 else { continue }
                            scored.append((word, distance))
                            if scored.count >= collectionCap { break scan }
                        }
                    }
                }
            }
            return scored
        }

        /// 与输入同发音骨架的词。索引按骨架哈希排序，二分定位后逐个校验骨架，
        /// 哈希冲突不会变成候选。
        func phoneticWords(for input: String) -> [String] {
            let target = EnglishEngine.phoneticKey(input)
            guard target.count >= 3 else { return [] }
            let targetHash = EnglishEngine.phoneticKeyHash(target)
            var low = 0
            var high = phoneticEntries.count
            while low < high {
                let mid = (low + high) / 2
                if phoneticEntries[mid].hash < targetHash { low = mid + 1 } else { high = mid }
            }
            var matches: [String] = []
            var index = low
            while index < phoneticEntries.count, phoneticEntries[index].hash == targetHash {
                let word = phoneticEntries[index].word
                if EnglishEngine.phoneticKey(word) == target { matches.append(word) }
                index += 1
            }
            return matches
        }

        /// 单字母快路径；limit 超出预计算容量时返回 nil 走通用路径。
        func singleLetterMatches(_ letter: Character, limit: Int) -> [String]? {
            guard limit > 0, limit <= Self.singleLetterCapacity else { return nil }
            guard let bucket = singleLetterTops[letter] else { return [] }
            return Array(bucket.prefix(limit))
        }

        /// 返回按词频排序的前 `limit` 个前缀命中。
        func prefixMatches(_ prefix: String, limit: Int) -> [String] {
            guard limit > 0 else { return [] }
            var low = 0
            var high = words.count
            while low < high {
                let mid = (low + high) / 2
                if words[mid] < prefix { low = mid + 1 } else { high = mid }
            }
            var best: [(word: String, score: Int)] = []
            best.reserveCapacity(min(limit, 32))
            var index = low
            while index < words.count {
                let word = words[index]
                guard word.hasPrefix(prefix) else { break }
                let score = frequency[word] ?? 0
                // 保持 (词频降序, 词长升序, 字母序)，最多保留 limit 条。
                var begin = 0
                var end = best.count
                while begin < end {
                    let mid = (begin + end) / 2
                    if Self.ordered(word: word, score: score,
                                    before: best[mid].word, score: best[mid].score) {
                        end = mid
                    } else {
                        begin = mid + 1
                    }
                }
                if begin < limit {
                    best.insert((word, score), at: begin)
                    if best.count > limit { best.removeLast() }
                }
                index += 1
            }
            return best.map(\.word)
        }

        private static func ordered(
            word: String, score: Int, before other: String, score otherScore: Int
        ) -> Bool {
            if score != otherScore { return score > otherScore }
            if word.count != other.count { return word.count < other.count }
            return word < other
        }
    }

    private static let vocabularyLock = NSLock()
    private static var cachedVocabulary: VocabularyIndex?
    private static var cachedVocabularyKey: String?
    private static var vocabularyPreloadScheduled = false

    /// 只对生产量级词表建索引；构建一次后全进程共享。
    private static func productionVocabulary(
        words: [String], lexicon: [String: String], frequency: [String: Int]
    ) -> VocabularyIndex? {
        guard lexicon.count > 1000 || frequency.count > 1000 else { return nil }
        let key = "\(words.count)-\(lexicon.count)-\(frequency.count)"
        vocabularyLock.lock()
        if cachedVocabularyKey == key, let cached = cachedVocabulary {
            vocabularyLock.unlock()
            return cached
        }
        vocabularyLock.unlock()

        var vocabulary = Set<String>()
        vocabulary.reserveCapacity(words.count + lexicon.count + frequency.count)
        for word in words { vocabulary.insert(word.lowercased()) }
        for word in lexicon.keys { vocabulary.insert(word.lowercased()) }
        for word in frequency.keys { vocabulary.insert(word.lowercased()) }
        let built = VocabularyIndex(words: vocabulary.sorted(), frequency: frequency)

        vocabularyLock.lock()
        cachedVocabulary = built
        cachedVocabularyKey = key
        vocabularyLock.unlock()
        return built
    }

    /// 进程启动后后台预构建索引，避免第一次英文按键承担构建成本。
    public static func preloadVocabulary(
        lexicon: [String: String],
        frequency: [String: Int],
        words: [String] = EnglishEngine.defaultWords
    ) {
        guard lexicon.count > 1000 || frequency.count > 1000 else { return }
        vocabularyLock.lock()
        if vocabularyPreloadScheduled {
            vocabularyLock.unlock()
            return
        }
        vocabularyPreloadScheduled = true
        vocabularyLock.unlock()
        DispatchQueue.global(qos: .utility).async {
            _ = productionVocabulary(words: words, lexicon: lexicon, frequency: frequency)
        }
    }

    /// 同步预热（回放 / 测试在计时开始前调用），保证基准只测查询成本。
    public static func warmUpVocabulary(
        lexicon: [String: String],
        frequency: [String: Int],
        words: [String] = EnglishEngine.defaultWords
    ) {
        _ = productionVocabulary(words: words, lexicon: lexicon, frequency: frequency)
    }

    public func candidates(for request: MatchRequest, limit: Int = 10) -> [Candidate] {
        let input = Self.normalizedInput(request.input)
        guard !input.isEmpty else { return [] }
        // 含符号 / 数字的串不做英文补全：词表里没有可前缀匹配的条目，
        // 继续跑纠错会遍历 10 万+ 词条做编辑距离，表现就是「英文+符号后空格上屏很卡」。
        // 这类串由会话原样上屏（email / URL / 版本号），不需要词表候选。
        // 撇号是英文单词的一部分（don't / it's / we're / I've），必须放行。
        guard Self.isQueryableEnglish(input) else { return [] }

        // 少打撇号时的还原候选：dont → don't / its → it's / im → i'm。
        // 位置数只与词长有关（≤ maxCompositionLength），不做全词表扫描。
        let restored = contractionRestorations(for: input)
        let restoredSet = Set(restored)
        // 完整输入本身就是真实词时（no / too / seem / apply / its），它必须进完全匹配层
        // 并占据第一位；被词频更高的屈折形式顶掉（no → not）、或直接掉出前缀 top-K
        // （elect → electronics）都是这个判定缺失造成的。
        let inputIsRealWord = isRealWord(input)
        // 输入本身是真实词时，用户敲出的原词保留第一位：
        // its / were / ill 不能被 it's / we're / I'll 顶掉。
        // dont / cant / theyre 这类缺撇号缩写不是真实词，还原候选仍然置顶。
        let restorationIndex = inputIsRealWord ? 1 : 0

        var seen = Set<String>()
        var results: [Candidate] = []

        if let index = vocabularyIndex {
            // 生产词表路径：单字母走预计算 top 列表；其余二分定位前缀区间 + 词频 top-K。
            // 旧实现每次按键都扫描 21 万词条并全量排序，单字母前缀 p50 42ms，
            // 是英文输入卡顿的直接原因。
            let matches: [String]
            if input.count == 1, let letter = input.first,
               let fast = index.singleLetterMatches(letter, limit: limit) {
                matches = fast
            } else {
                matches = index.prefixMatches(input, limit: limit)
            }
            // 完整输入是真实词时无条件置顶：它可能被词频更高的屈折形式压住
            // （no → not、too → tools），也可能被挤出前缀 top-K（elect → electronics、
            // ban → bank），只在“已在前 K 名里”时才提前是救不回来的。
            var ordered = matches
            if inputIsRealWord {
                ordered.removeAll { $0 == input }
                ordered.insert(input, at: 0)
            }
            if !restored.isEmpty {
                ordered.removeAll { restoredSet.contains($0) }
                // 完整单词（its / were）仍然第一位，缩写紧随其后；
                // 拼写缺撇号且不是真实词（dont / cant / theyre）时，还原候选置顶。
                ordered.insert(contentsOf: restored, at: min(restorationIndex, ordered.count))
            }
            for word in ordered {
                guard results.count < limit else { break }
                guard seen.insert(word).inserted else { continue }
                results.append(makeCandidate(
                    displayWord(word), request: request, meaning: lexicon[word],
                    exact: word == input && inputIsRealWord,
                    strategy: restoredSet.contains(word) ? .fuzzy : nil,
                    tags: restoredSet.contains(word) ? ["apostrophe-restored"] : [],
                    engineRank: results.count))
            }
        } else {
            // 小型 / 自定义词表保持原有确定性排序（单元测试、用户注入词表）。
            var exactWord: String?
            var prefixed: [String] = []

            for word in words {
                let lower = word.lowercased()
                if lower == input { exactWord = word }
                else if lower.hasPrefix(input) { prefixed.append(lower) }
            }
            for key in lexicon.keys where key.hasPrefix(input) {
                if key == input { exactWord = exactWord ?? key } else { prefixed.append(key) }
            }
            for key in frequency.keys where key.hasPrefix(input) {
                if key == input { exactWord = exactWord ?? key } else { prefixed.append(key) }
            }
            prefixed = Array(Set(prefixed))
            // 完整单词参与词频排序后再显式置顶；词频表里的非词 token（hel）不置顶。
            if let exact = exactWord { prefixed.append(exact) }
            if frequency.isEmpty {
                // 无词频表时保持既有确定性：内置词原顺序在前，其余按词长 / 字母序。
                let order = Dictionary(uniqueKeysWithValues: words.enumerated().map { ($1.lowercased(), $0) })
                prefixed.sort {
                    switch (order[$0], order[$1]) {
                    case let (a?, b?): return a < b
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default:
                        if $0.count != $1.count { return $0.count < $1.count }
                        return $0 < $1
                    }
                }
            } else {
                // 词频降序：常见词优先。
                prefixed.sort {
                    let lhs = frequency[$0] ?? 0, rhs = frequency[$1] ?? 0
                    if lhs != rhs { return lhs > rhs }
                    if $0.count != $1.count { return $0.count < $1.count }
                    return $0 < $1
                }
            }

            // 完整输入是真实词时显式置顶；词频表里的非词 token（hel）不置顶。
            if inputIsRealWord {
                prefixed.removeAll { $0 == input }
                prefixed.insert(input, at: 0)
            }
            if !restored.isEmpty {
                prefixed.removeAll { restoredSet.contains($0) }
                prefixed.insert(contentsOf: restored, at: min(restorationIndex, prefixed.count))
            }

            for word in prefixed {
                guard results.count < limit else { break }
                guard seen.insert(word).inserted else { continue }
                results.append(makeCandidate(
                    displayWord(word), request: request, meaning: lexicon[word],
                    exact: word == input && inputIsRealWord,
                    strategy: restoredSet.contains(word) ? .fuzzy : nil,
                    tags: restoredSet.contains(word) ? ["apostrophe-restored"] : [],
                    engineRank: results.count))
            }
        }

        // ② 主动纠错 + 模糊音：输入 ≥4 个字母且前缀候选不足时启用。
        //    先编辑距离 ≤2（conectivity → connectivity），不足再按发音骨架
        //    匹配（kerrage → courage），候选都标记 fuzzy，词频高的在前。
        //    撇号输入已经命中缩写时跳过这一轮：they're / we're 的前缀命中通常
        //    只有 1 条，会白跑一次有界编辑距离扫描（实测单键 14～34ms）。
        let apostropheHit = input.contains("'") && !results.isEmpty
        if input.count >= 4, results.count < 3, !apostropheHit {
            var scored: [(String, Int)] = []
            if let index = vocabularyIndex {
                // 生产词表不允许逐键对 20 万词条跑编辑距离 / 重算发音骨架：
                // 拼音串在英文态（zho / zhon / zhong…）没有英文前缀命中，
                // 旧实现每个按键都要全词表 DP + 全词表 phoneticKey，单键实测约 4 秒。
                scored = index.editDistanceWords(for: input, cap: max(limit * 4, 16))
                    .filter { !seen.contains($0.0) }
                if scored.count < 3 {
                    for word in index.phoneticWords(for: input)
                    where !seen.contains(word) && !scored.contains(where: { $0.0 == word }) {
                        scored.append((word, 3))
                    }
                }
            } else {
                for key in allKeys {
                    guard !seen.contains(key), abs(key.count - input.count) <= 2 else { continue }
                    let distance = Self.editDistance(input, key, limit: 2)
                    if distance <= 2 { scored.append((key, distance)) }
                }
                if scored.count < 3 {
                    let target = Self.phoneticKey(input)
                    if target.count >= 3 {
                        for key in allKeys where !seen.contains(key) && !scored.contains(where: { $0.0 == key }) {
                            if Self.phoneticKey(key) == target { scored.append((key, 3)) }
                        }
                    }
                }
            }
            scored.sort {
                if $0.1 != $1.1 { return $0.1 < $1.1 }
                let lhs = frequency[$0.0] ?? 0, rhs = frequency[$1.0] ?? 0
                if lhs != rhs { return lhs > rhs }
                if $0.0.count != $1.0.count { return $0.0.count < $1.0.count }
                return $0.0 < $1.0
            }
            for (key, _) in scored {
                guard results.count < limit else { break }
                guard seen.insert(key).inserted else { continue }
                results.append(makeCandidate(
                    displayWord(key), request: request, meaning: lexicon[key],
                    exact: false, strategy: .fuzzy, engineRank: results.count))
            }
        }
        return results
    }

    /// a–z 字母位掩码；非字母字符忽略。用于编辑距离的廉价必要条件预筛。
    static func letterMask(_ word: String) -> UInt32 {
        var mask: UInt32 = 0
        for scalar in word.unicodeScalars {
            let value = scalar.value
            let normalized: UInt32
            if value >= 97, value <= 122 {
                normalized = value - 97
            } else if value >= 65, value <= 90 {
                normalized = value - 65
            } else {
                continue
            }
            mask |= 1 << normalized
        }
        return mask
    }

    /// 简化发音骨架：同音拼写归一（ph→f / kn→n / qu→k 等）、c 按后接元音分 s/k、
    /// 元音折叠、重复辅音折叠、去词尾元音。courage 与 kerrage 因此同骨架。
    static func phoneticKey(_ word: String) -> String {
        String(decoding: phoneticSkeleton(word), as: UTF8.self)
    }

    /// 发音骨架的 64 位哈希（FNV-1a）。构建 17.5 万词条的索引时不必为每个词分配字符串。
    static func phoneticHash(_ word: String) -> UInt64 {
        fnv1a(phoneticSkeleton(word))
    }

    /// 骨架字符串（已折叠）的哈希，供查询侧使用。
    static func phoneticKeyHash(_ key: String) -> UInt64 {
        fnv1a(Array(key.utf8))
    }

    private static func fnv1a(_ bytes: [UInt8]) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    /// 单趟扫描：先按位置做同音归一，再做元音/辅音折叠，直接产出发音骨架字节。
    /// 全程只有一次 `Array(word.utf8)` 分配，构建索引时不会反复构造临时字符串。
    private static func phoneticSkeleton(_ word: String) -> [UInt8] {
        let bytes = Array(word.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = 0
        var queued: Int = -1
        var queuedNext: Int = -1
        var pendingVowel = false
        var lastEmitted: UInt8 = 0
        var started = false

        while true {
            var byte: UInt8
            if queued >= 0 {
                byte = UInt8(queued)
                queued = queuedNext
                queuedNext = -1
            } else if index < bytes.count {
                let first = lowercaseByte(bytes[index])
                let second = index + 1 < bytes.count ? lowercaseByte(bytes[index + 1]) : 0
                if first == 112, second == 104 { // ph → f
                    byte = 102; index += 2
                } else if first == 107, second == 110 { // kn → n
                    byte = 110; index += 2
                } else if first == 119, second == 114 { // wr → r
                    byte = 114; index += 2
                } else if first == 99, second == 107 { // ck → k
                    byte = 107; index += 2
                } else if first == 113, second == 117 { // qu → k
                    byte = 107; index += 2
                } else if first == 116, index + 2 < bytes.count,
                          lowercaseByte(bytes[index + 1]) == 99,
                          lowercaseByte(bytes[index + 2]) == 104 { // tch → ch
                    byte = 99; queued = 104; index += 3
                } else if first == 103, second == 104 { // gh → g
                    byte = 103; index += 2
                } else {
                    byte = first; index += 1
                }
            } else {
                break
            }

            // 撇号不参与发音骨架：dont 与 don't 必须命中同一个骨架。
            if byte == 39 { continue }

            if byte == 99 { // c → s / k，取决于后接 e/i/y
                let next: UInt8
                if queued >= 0 {
                    next = UInt8(queued)
                } else if index < bytes.count {
                    next = lowercaseByte(bytes[index])
                } else {
                    next = 32
                }
                let folded: UInt8 = (next == 101 || next == 105 || next == 121) ? 115 : 107
                if pendingVowel {
                    out.append(97)
                    pendingVowel = false
                }
                out.append(folded)
                lastEmitted = folded
                started = true
                continue
            }
            if byte == 97 || byte == 101 || byte == 105 || byte == 111 || byte == 117 { // a e i o u
                pendingVowel = true
                continue
            }
            if pendingVowel {
                out.append(97)
                lastEmitted = 97
                pendingVowel = false
            }
            if started, lastEmitted == byte { continue }
            out.append(byte)
            lastEmitted = byte
            started = true
        }
        // 词尾元音（pendingVowel）按惯例不输出。
        return out
    }

    private static func lowercaseByte(_ byte: UInt8) -> UInt8 {
        (byte >= 65 && byte <= 90) ? byte + 32 : byte
    }

    private func makeCandidate(
        _ word: String, request: MatchRequest, meaning: String?,
        exact: Bool, strategy: MatchStrategy?, tags: [String] = [],
        engineRank: Int
    ) -> Candidate {
        sequence += 1
        let resolvedStrategy = strategy ?? (exact ? .exact : .prefix)
        let description = (meaning?.isEmpty == false) ? meaning : nil
        // 同分兜底需要可比较的静态词频：把 Google 词频显式写进 usageWeight，
        // 否则 ha/hel 这类同层同分候选会被稳定 key 排成字母序（had/has 挤掉 have/home）。
        // 分母取 50 亿：Google 表最高频词也不会全部饱和成 1.0，常见词之间仍能分出先后。
        let usageWeight = min(1.0, Double(frequency[word.lowercased()] ?? 0) / 5_000_000_000.0)
        return Candidate(
            candidateID: "cand_english_\(sequence)",
            sessionID: request.sessionID,
            type: .word,
            content: CandidateContent(primary: word, secondary: word, raw: request.input),
            metadata: CandidateMetadata(
                title: word,
                description: description,
                source: "english.offline",
                tags: tags,
                languages: ["en-US"]
            ),
            match: CandidateMatch(
                strategy: resolvedStrategy,
                trigger: request.input,
                score: exact ? 1.0 : (resolvedStrategy == .fuzzy ? 0.55 : 0.8),
                confidence: exact ? "high" : "medium"
            ),
            ranking: CandidateRanking(
                priority: exact ? 70 : 50, personalWeight: 0.1, usageWeight: usageWeight,
                engineRank: exact ? nil : engineRank)
        )
    }

    /// 带阈值的 Damerau-Levenshtein：替换 / 增删 / 相邻换位，超过 limit 提前退出。
    private static func editDistance(_ lhs: String, _ rhs: String, limit: Int) -> Int {
        let a = Array(lhs), b = Array(rhs)
        let n = a.count, m = b.count
        if abs(n - m) > limit { return limit + 1 }
        var previous = Array(0...m)
        var current = [Int](repeating: 0, count: m + 1)
        var beforePrevious = [Int](repeating: 0, count: m + 1)
        for i in 1...n {
            current[0] = i
            var rowMin = i
            for j in 1...m {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var value = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    value = min(value, beforePrevious[j - 2] + 1)
                }
                current[j] = value
                rowMin = min(rowMin, value)
            }
            if rowMin > limit { return limit + 1 }
            beforePrevious = previous
            previous = current
        }
        return previous[m]
    }

    public static let defaultWords: [String] = [
        "hello", "help", "here", "the", "that", "this", "there", "then", "thank", "thanks",
        "input", "intent", "interaction", "interface", "index", "information",
        "candidate", "commit", "composition", "context", "core", "dictionary",
        "prompt", "phrase", "personal", "local", "engine", "english", "chinese",
        "design", "developer", "deploy", "database", "agent", "assistant",
        "mac", "macos", "method",
        "architecture", "artificial", "intelligence", "system", "service"
    ]
}
