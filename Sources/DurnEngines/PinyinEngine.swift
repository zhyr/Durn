import Foundation
import DurnProtocol

public struct PinyinLexiconEntry: Codable, Equatable {
    public var word: String
    public var reading: String
    public var weight: Double
    public var abbreviation: String?
    public var type: CandidateType

    public init(word: String, reading: String, weight: Double = 1.0, abbreviation: String? = nil, type: CandidateType = .text) {
        self.word = word
        self.reading = reading.lowercased()
        self.weight = weight
        self.abbreviation = abbreviation
        self.type = type
    }
}

/// 全拼兜底引擎。
///
/// 只在自有内核词库缺失时兜底：覆盖内置词表，用于维持组合文本、候选与上屏链路。
/// 正常路径由 `DurnNativeEngine` 承载；Rime 策略已编译进内核，不再有兼容引擎实例。
public final class PinyinEngine: InputEngine {
    public let identifier = "pinyin.fallback"
    public private(set) var isAvailable = true
    public var statusMessage: String { "内置全拼词表 · \(lexicon.count) 条" }

    private var lexicon: [PinyinLexiconEntry]
    private var sequence = 0

    public init(lexicon: [PinyinLexiconEntry] = PinyinLexicon.defaultEntries) {
        self.lexicon = lexicon
    }

    public func setLexicon(_ entries: [PinyinLexiconEntry]) {
        self.lexicon = entries
    }

    public func candidates(for request: MatchRequest, limit: Int = 20) -> [Candidate] {
        let input = request.input.lowercased()
        guard !input.isEmpty else { return [] }
        guard input.allSatisfy({ $0.isLetter && $0.isASCII }) else { return [] }

        var scored: [(entry: PinyinLexiconEntry, score: Double, strategy: MatchStrategy)] = []

        for entry in lexicon {
            if entry.reading == input {
                scored.append((entry, 1.0, .exact))
            } else if entry.reading.hasPrefix(input) {
                let ratio = Double(input.count) / Double(max(entry.reading.count, 1))
                scored.append((entry, 0.70 + 0.25 * ratio, .prefix))
            } else if let abbreviation = entry.abbreviation?.lowercased(), abbreviation == input {
                scored.append((entry, 0.95, .abbreviation))
            } else if entry.abbreviation?.lowercased().hasPrefix(input) == true {
                scored.append((entry, 0.65, .abbreviation))
            }
        }

        // 精确匹配优先，其次按权重；同分保持词表稳定顺序。
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.entry.weight != rhs.entry.weight { return lhs.entry.weight > rhs.entry.weight }
            return lhs.entry.reading.count < rhs.entry.reading.count
        }

        var seen = Set<String>()
        var results: [Candidate] = []
        for item in scored where results.count < limit {
            if seen.contains(item.entry.word) { continue }
            seen.insert(item.entry.word)
            sequence += 1
            var tags: [String] = []
            if item.strategy == .abbreviation {
                let abbreviation = item.entry.abbreviation?.lowercased() ?? ""
                tags.append(abbreviation == input
                    ? "abbreviation-exact" : "abbreviation-prefix")
            }
            results.append(Candidate(
                candidateID: "cand_pinyin_\(sequence)",
                sessionID: request.sessionID,
                type: item.entry.type,
                content: CandidateContent(primary: item.entry.word,
                                          secondary: item.entry.reading, raw: input),
                metadata: CandidateMetadata(
                    title: item.entry.word,
                    source: "pinyin.fallback",
                    tags: tags,
                    languages: ["zh-CN"]
                ),
                match: CandidateMatch(
                    strategy: item.strategy,
                    trigger: input,
                    score: min(item.score, 1.0),
                    confidence: item.score >= 0.9 ? "high" : "medium"
                ),
                ranking: CandidateRanking(
                    priority: item.score >= 0.9 ? 80 : 60,
                    personalWeight: 0.2,
                    usageWeight: 0
                )
            ))
        }
        return results
    }
}

public enum PinyinLexicon {
    public static let defaultEntries: [PinyinLexiconEntry] = [
        // 单字
        PinyinLexiconEntry(word: "你", reading: "ni", weight: 10),
        PinyinLexiconEntry(word: "好", reading: "hao", weight: 9),
        PinyinLexiconEntry(word: "是", reading: "shi", weight: 9),
        PinyinLexiconEntry(word: "的", reading: "de", weight: 10),
        PinyinLexiconEntry(word: "我", reading: "wo", weight: 9),
        PinyinLexiconEntry(word: "们", reading: "men", weight: 7),
        PinyinLexiconEntry(word: "在", reading: "zai", weight: 8),
        PinyinLexiconEntry(word: "有", reading: "you", weight: 8),
        PinyinLexiconEntry(word: "中", reading: "zhong", weight: 8),
        PinyinLexiconEntry(word: "国", reading: "guo", weight: 8),
        PinyinLexiconEntry(word: "人", reading: "ren", weight: 8),
        PinyinLexiconEntry(word: "工", reading: "gong", weight: 6),
        PinyinLexiconEntry(word: "智", reading: "zhi", weight: 6),
        PinyinLexiconEntry(word: "能", reading: "neng", weight: 7),
        PinyinLexiconEntry(word: "企", reading: "qi", weight: 5),
        PinyinLexiconEntry(word: "业", reading: "ye", weight: 6),
        PinyinLexiconEntry(word: "转", reading: "zhuan", weight: 5),
        PinyinLexiconEntry(word: "型", reading: "xing", weight: 5),
        PinyinLexiconEntry(word: "研", reading: "yan", weight: 5),
        PinyinLexiconEntry(word: "究", reading: "jiu", weight: 5),
        PinyinLexiconEntry(word: "输", reading: "shu", weight: 6),
        PinyinLexiconEntry(word: "入", reading: "ru", weight: 6),
        PinyinLexiconEntry(word: "法", reading: "fa", weight: 7),
        PinyinLexiconEntry(word: "测", reading: "ce", weight: 4),
        PinyinLexiconEntry(word: "试", reading: "shi", weight: 5),
        PinyinLexiconEntry(word: "候", reading: "hou", weight: 4),
        PinyinLexiconEntry(word: "选", reading: "xuan", weight: 4),
        PinyinLexiconEntry(word: "文", reading: "wen", weight: 5),
        PinyinLexiconEntry(word: "字", reading: "zi", weight: 5),
        PinyinLexiconEntry(word: "开", reading: "kai", weight: 4),
        PinyinLexiconEntry(word: "发", reading: "fa", weight: 5),
        PinyinLexiconEntry(word: "者", reading: "zhe", weight: 4),
        // 词语
        PinyinLexiconEntry(word: "你好", reading: "nihao", weight: 12),
        PinyinLexiconEntry(word: "中国", reading: "zhongguo", weight: 12),
        PinyinLexiconEntry(word: "中文", reading: "zhongwen", weight: 11),
        PinyinLexiconEntry(word: "输入", reading: "shuru", weight: 10),
        PinyinLexiconEntry(word: "输入法", reading: "shurufa", weight: 12),
        PinyinLexiconEntry(word: "人工智能", reading: "rengongzhineng", weight: 12),
        PinyinLexiconEntry(word: "企业", reading: "qiye", weight: 10),
        PinyinLexiconEntry(word: "转型", reading: "zhuanxing", weight: 9),
        PinyinLexiconEntry(word: "研究", reading: "yanjiu", weight: 9),
        PinyinLexiconEntry(word: "测试", reading: "ceshi", weight: 8),
        PinyinLexiconEntry(word: "候选", reading: "houxuan", weight: 8),
        PinyinLexiconEntry(word: "候选词", reading: "houxuanci", weight: 8),
        PinyinLexiconEntry(word: "我们", reading: "women", weight: 10),
        PinyinLexiconEntry(word: "开发者", reading: "kaifazhe", weight: 7),
        PinyinLexiconEntry(word: "世界", reading: "shijie", weight: 7),
        PinyinLexiconEntry(word: "方案", reading: "fangan", weight: 7),
        PinyinLexiconEntry(word: "技术", reading: "jishu", weight: 8),
        PinyinLexiconEntry(word: "架构", reading: "jiagou", weight: 7),
        PinyinLexiconEntry(word: "数据", reading: "shuju", weight: 8),
        PinyinLexiconEntry(word: "本地", reading: "bendi", weight: 7),
        PinyinLexiconEntry(word: "优先", reading: "youxian", weight: 6),
        PinyinLexiconEntry(word: "意图", reading: "yitu", weight: 7),
        PinyinLexiconEntry(word: "提示词", reading: "tishici", weight: 7),
        PinyinLexiconEntry(word: "上屏", reading: "shangping", weight: 6),
        PinyinLexiconEntry(word: "组合", reading: "zuhe", weight: 5),
        PinyinLexiconEntry(word: "文本", reading: "wenben", weight: 7),
        // 快捷码示例
        PinyinLexiconEntry(word: "请提供技术架构方案", reading: "jishufangan", weight: 6, abbreviation: "jgf", type: .sentence),
        PinyinLexiconEntry(word: "人工智能转型", reading: "rengongzhinengzhuanxing", weight: 5, abbreviation: "aif", type: .phrase),
        PinyinLexiconEntry(word: "企业 AI 转型研究", reading: "qiyeaizhuanxingyanjiu", weight: 5, abbreviation: "qai", type: .phrase)
    ]
}
