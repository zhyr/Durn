import Foundation
import DurnProtocol

/// 五笔简码版本。
///
/// 产品约定：不新增「五笔输入方案 / 五笔模式」，只作为输入习惯纠错类插件，
/// 在现有输入里补一个单键简码候选。86 与 98 冲突时一律以 98 为准。
public enum DurnWubiScheme: String, Codable, CaseIterable, Equatable {
    case wubi98
    case wubi86

    public var displayName: String {
        switch self {
        case .wubi98: return "五笔 98"
        case .wubi86: return "五笔 86"
        }
    }
}

/// 五笔一级简码：一个字母键对应一个常用字。
///
/// 说明：一级简码在 86 与 98 两套方案里基本一致（差异集中在字根与二三级简码），
/// 这里仍保留两张表，解析顺序固定 98 → 86，满足「冲突以 98 为准」。
/// 只收录确定的一级简码，不臆造 86/98 的差异字，避免把错误字根表带进候选。
public enum DurnWubiSingleKeyTable {
    public static let wubi98: [String: String] = [
        "g": "一", "f": "地", "d": "在", "s": "要", "a": "工",
        "h": "上", "j": "是", "k": "中", "l": "国", "m": "同",
        "t": "和", "r": "的", "e": "有", "w": "人", "q": "我",
        "y": "主", "u": "产", "i": "不", "o": "为", "p": "这",
        "n": "民", "b": "了", "v": "发", "c": "以", "x": "经"
    ]

    public static let wubi86: [String: String] = [
        "g": "一", "f": "地", "d": "在", "s": "要", "a": "工",
        "h": "上", "j": "是", "k": "中", "l": "国", "m": "同",
        "t": "和", "r": "的", "e": "有", "w": "人", "q": "我",
        "y": "主", "u": "产", "i": "不", "o": "为", "p": "这",
        "n": "民", "b": "了", "v": "发", "c": "以", "x": "经"
    ]

    /// 解析顺序固定 98 → 86，两表都有该键时 98 覆盖 86。
    public static func resolve(_ key: String) -> (character: String, scheme: DurnWubiScheme)? {
        let normalized = key.lowercased()
        guard normalized.count == 1 else { return nil }
        if let character = wubi98[normalized] { return (character, .wubi98) }
        if let character = wubi86[normalized] { return (character, .wubi86) }
        return nil
    }
}

/// 单键简码召回：输入单个字母时给出一级简码候选。
///
/// 不做单键强制上屏（那会把拼音输入变成五笔），用户用空格或数字键确认。
/// 优先级低于拼音候选，只在候选里补一条，冲突时取 98 的字。
public final class DurnWubiSingleKeyProvider: CandidateProvider {
    public let identifier = DurnWubiProviderIDs.singleKey

    public init() {}

    public func match(_ request: MatchRequest) -> [Candidate] {
        let input = request.input.lowercased()
        // 只处理单个 a-z 键；双拼/全拼的多字母串不进入本插件。
        guard input.count == 1,
              input.allSatisfy({ $0.isASCII && $0.isLowercase }),
              let resolved = DurnWubiSingleKeyTable.resolve(input) else {
            return []
        }
        let source = resolved.scheme == .wubi98 ? "wubi.98" : "wubi.86"
        return [
            Candidate(
                candidateID: "cand_wubi_\(resolved.scheme.rawValue)_\(input)",
                sessionID: request.sessionID,
                type: .word,
                content: CandidateContent(primary: resolved.character,
                                          secondary: input.uppercased()),
                metadata: CandidateMetadata(source: source, languages: ["zh-CN"]),
                match: CandidateMatch(strategy: .exact, trigger: input, score: 0.55),
                ranking: CandidateRanking(priority: 20)
            )
        ]
    }
}
