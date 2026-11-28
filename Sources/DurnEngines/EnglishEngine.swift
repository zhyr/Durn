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

    public func candidates(for request: MatchRequest, limit: Int = 10) -> [Candidate] {
        let input = request.input.lowercased()
        guard !input.isEmpty else { return [] }

        var seen = Set<String>()
        var results: [Candidate] = []
        var exactWord: String?
        var prefixed: [String] = []

        // ① 前缀补全：内置高频词 + 随包释义词表 + Google 词频表。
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
            // 词频降序：help（6.1 亿）排在 hello（0.33 亿）前，常见词优先。
            prefixed.sort {
                let lhs = frequency[$0] ?? 0, rhs = frequency[$1] ?? 0
                if lhs != rhs { return lhs > rhs }
                if $0.count != $1.count { return $0.count < $1.count }
                return $0 < $1
            }
        }
        if let exact = exactWord { prefixed.insert(exact, at: 0) }

        for word in prefixed {
            guard results.count < limit else { break }
            guard seen.insert(word).inserted else { continue }
            results.append(makeCandidate(
                word, request: request, meaning: lexicon[word],
                exact: word == exactWord, strategy: nil))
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
            ranking: CandidateRanking(priority: exact ? 70 : 50, personalWeight: 0.1)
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
