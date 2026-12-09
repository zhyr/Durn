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
    private var sequence = 0

    public init(words: [String] = EnglishEngine.defaultWords,
                lexicon: [String: String] = [:],
                frequency: [String: Int] = [:]) {
        self.words = words
        self.lexicon = lexicon
        self.frequency = frequency
    }

    /// 纠错 / 模糊音的候选源：随包释义词表 ∪ Google 词频表，实例内只合并一次。
    private lazy var allKeys: [String] = Array(Set(lexicon.keys).union(frequency.keys))

    /// 真实词条（内置词 / 释义词表），用于「完整单词优先」判定。
    /// 词频表里存在 hel 这类非词 token，不能仅凭词频表把它当成完整单词置顶。
    private lazy var dictionaryWords: Set<String> = Set(words.map { $0.lowercased() })

    private func isDictionaryWord(_ input: String) -> Bool {
        dictionaryWords.contains(input) || lexicon[input] != nil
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

        init(words: [String], frequency: [String: Int]) {
            self.words = words
            self.frequency = frequency
            var buckets: [Character: [String]] = [:]
            for word in words {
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
            self.singleLetterTops = tops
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
        let input = request.input.lowercased()
        guard !input.isEmpty else { return [] }
        // 含符号 / 数字的串不做英文补全：词表里没有可前缀匹配的条目，
        // 继续跑纠错会遍历 10 万+ 词条做编辑距离，表现就是「英文+符号后空格上屏很卡」。
        // 这类串由会话原样上屏（email / URL / 版本号），不需要词表候选。
        guard input.allSatisfy({ $0.isASCII && $0.isLetter }) else { return [] }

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
            // 输入本身是完整单词时，完整单词必须排第一；拓展词（hel→help/hello）
            // 不能因为词频更高就把整词挤到后面。
            let ordered: [String]
            if isDictionaryWord(input), let position = matches.firstIndex(of: input) {
                var adjusted = matches
                adjusted.remove(at: position)
                adjusted.insert(input, at: 0)
                ordered = adjusted
            } else {
                ordered = matches
            }
            for word in ordered {
                guard results.count < limit else { break }
                guard seen.insert(word).inserted else { continue }
                results.append(makeCandidate(
                    word, request: request, meaning: lexicon[word],
                    exact: word == input && isDictionaryWord(word), strategy: nil))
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

            if let exact = exactWord, isDictionaryWord(exact),
               let position = prefixed.firstIndex(of: exact) {
                prefixed.remove(at: position)
                prefixed.insert(exact, at: 0)
            }

            for word in prefixed {
                guard results.count < limit else { break }
                guard seen.insert(word).inserted else { continue }
                results.append(makeCandidate(
                    word, request: request, meaning: lexicon[word],
                    exact: word == exactWord && isDictionaryWord(word), strategy: nil))
            }
        }

        // ② 主动纠错 + 模糊音：输入 ≥4 个字母且前缀候选不足时启用。
        //    先编辑距离 ≤2（conectivity → connectivity），不足再按发音骨架
        //    匹配（kerrage → courage），候选都标记 fuzzy，词频高的在前。
        if input.count >= 4, results.count < 3 {
            var scored: [(String, Int)] = []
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
                    key, request: request, meaning: lexicon[key],
                    exact: false, strategy: .fuzzy))
            }
        }
        return results
    }

    /// 简化发音骨架：同音拼写归一（ph→f / kn→n / qu→k 等）、c 按后接元音分 s/k、
    /// 元音折叠、重复辅音折叠、去词尾元音。courage 与 kerrage 因此同骨架。
    static func phoneticKey(_ word: String) -> String {
        var text = word.lowercased()
        for (from, to) in [("ph", "f"), ("kn", "n"), ("wr", "r"), ("ck", "k"),
                           ("qu", "k"), ("tch", "ch"), ("gh", "g")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        let chars = Array(text)
        var out = ""
        var previousVowel = false
        for (index, char) in chars.enumerated() {
            if char == "c" {
                let next = index + 1 < chars.count ? chars[index + 1] : " "
                out += (next == "e" || next == "i" || next == "y") ? "s" : "k"
                previousVowel = false
                continue
            }
            if "aeiou".contains(char) {
                if !previousVowel { out += "a" }
                previousVowel = true
                continue
            }
            previousVowel = false
            if out.last == char { continue }
            out += String(char)
        }
        while out.last == "a" { out.removeLast() }
        return out
    }

    private func makeCandidate(
        _ word: String, request: MatchRequest, meaning: String?,
        exact: Bool, strategy: MatchStrategy?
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
                languages: ["en-US"]
            ),
            match: CandidateMatch(
                strategy: resolvedStrategy,
                trigger: request.input,
                score: exact ? 1.0 : (resolvedStrategy == .fuzzy ? 0.55 : 0.8),
                confidence: exact ? "high" : "medium"
            ),
            ranking: CandidateRanking(
                priority: exact ? 70 : 50, personalWeight: 0.1, usageWeight: usageWeight)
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
