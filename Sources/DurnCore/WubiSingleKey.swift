import Foundation
import DurnProtocol

/// 五笔简码版本。
///
/// 产品约定：不新增「五笔输入方案 / 五笔模式」，只作为输入习惯纠错类插件，
/// 在现有输入里补单键简码候选。86 与 98 冲突时一律以 98 为准。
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

/// 单键简码词条：一个字母键下按方案与码表顺序排列的候选字。
public struct WubiSingleKeyEntry: Equatable {
    public var word: String
    public var scheme: DurnWubiScheme
    /// 同一 code 内在码表中的出现顺序，越小越靠前。
    public var order: Int

    public init(word: String, scheme: DurnWubiScheme, order: Int) {
        self.word = word
        self.scheme = scheme
        self.order = order
    }
}

/// 五笔一级简码：一个字母键对应一个常用字。
///
/// 说明：一级简码在 86 与 98 两套方案里基本一致（差异集中在字根与二三级简码），
/// 这里保留内置兜底表；运行时优先读取随包的 Rime 码表
/// `assets/wubi/wubi86-single.tsv` / `wubi98-single.tsv`，码表缺失时才退化到这里。
/// 解析顺序固定 98 → 86，满足「冲突以 98 为准」。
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

    /// 懒加载：首次单键输入时才解析几十行的 TSV，不阻塞进程启动。
    private static let index: [String: [WubiSingleKeyEntry]] = buildIndex()

    /// 某键下的全部简码候选（98 在前，同字去重，码表顺序靠前）。
    public static func resolveAll(_ key: String) -> [WubiSingleKeyEntry] {
        index[key.lowercased()] ?? []
    }

    /// 兼容旧调用：返回优先级最高的那一条（98 → 86）。
    public static func resolve(_ key: String) -> (character: String, scheme: DurnWubiScheme)? {
        guard let first = resolveAll(key).first else { return nil }
        return (first.word, first.scheme)
    }

    // MARK: - 码表加载

    private static func buildIndex() -> [String: [WubiSingleKeyEntry]] {
        var merged: [String: [WubiSingleKeyEntry]] = [:]
        var seen: [String: Set<String>] = [:]
        for scheme in [DurnWubiScheme.wubi98, .wubi86] {
            for entry in load(scheme) {
                let code = entry.0
                let word = entry.1
                if seen[code, default: []].insert(word).inserted {
                    merged[code, default: []].append(
                        WubiSingleKeyEntry(word: word, scheme: scheme, order: entry.2))
                }
            }
        }
        return merged
    }

    /// 读取 `wubi86-single.tsv` / `wubi98-single.tsv`；缺失时退回内置一级简码。
    private static func load(_ scheme: DurnWubiScheme) -> [(String, String, Int)] {
        let name = "\(scheme.rawValue)-single"
        if let url = resourceURL(name: name, ext: "tsv"),
           let text = try? String(contentsOf: url, encoding: .utf8),
           !text.isEmpty {
            let parsed = parse(text)
            if !parsed.isEmpty { return parsed }
        }
        let fallback = scheme == .wubi98 ? wubi98 : wubi86
        return fallback.map { ($0.key, $0.value, 0) }
    }

    private static func parse(_ text: String) -> [(String, String, Int)] {
        var result: [(String, String, Int)] = []
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let fields = trimmed.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 3 else { continue }
            let code = fields[0].lowercased()
            guard code.count == 1, code >= "a", code <= "z" else { continue }
            let word = String(fields[1]).trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty else { continue }
            let order = Int(fields[2].trimmingCharacters(in: .whitespaces)) ?? result.count
            result.append((code, word, order))
        }
        return result.sorted { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            return lhs.2 < rhs.2
        }
    }

    /// 资源定位：安装包内走 Bundle.main；命令行回放 / 单元测试退化到
    /// `DURN_ASSETS_DIR` 或仓库 `assets/wubi/`。
    private static func resourceURL(name: String, ext: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext) { return url }
        var candidates: [URL] = []
        if let dir = ProcessInfo.processInfo.environment["DURN_ASSETS_DIR"] {
            candidates.append(URL(fileURLWithPath: dir)
                .appendingPathComponent("wubi/\(name).\(ext)"))
        }
        let root = ProcessInfo.processInfo.environment["DURN_PROJECT_ROOT"]
            .map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(root.appendingPathComponent("assets/wubi/\(name).\(ext)"))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// 单键简码召回：输入单个字母时给出该键下的全部一级简码 / 字根候选。
///
/// 不做单键强制上屏（那会把拼音输入变成五笔），用户用空格或数字键确认。
/// 优先级低于拼音候选，只在候选里补若干条，冲突时取 98 的字。
/// 候选 ID 含方案、编码与字，点击 / 上屏后由 SelectionRankingPolicy 按
/// `输入|词` 调权，下一轮同键输入即可把常用字提到前面。
public final class DurnWubiSingleKeyProvider: CandidateProvider {
    public let identifier = DurnWubiProviderIDs.singleKey
    /// 单键下最多展示的候选数；两套方案去重后通常只有 1~2 个。
    private static let maxCandidates = 6

    public init() {}

    public func match(_ request: MatchRequest) -> [Candidate] {
        let input = request.input.lowercased()
        // 只处理单个 a-z 键；双拼/全拼的多字母串不进入本插件。
        guard input.count == 1,
              input.allSatisfy({ $0.isASCII && $0.isLowercase }) else {
            return []
        }
        return DurnWubiSingleKeyTable.resolveAll(input)
            .prefix(Self.maxCandidates)
            .enumerated()
            .map { index, entry in
                let source = entry.scheme == .wubi98 ? "wubi.98" : "wubi.86"
                return Candidate(
                    candidateID: "cand_wubi_\(entry.scheme.rawValue)_\(input)_\(entry.word)",
                    sessionID: request.sessionID,
                    type: .word,
                    content: CandidateContent(primary: entry.word,
                                              secondary: input.uppercased()),
                    metadata: CandidateMetadata(
                        title: entry.word,
                        description: "\(entry.scheme.displayName) 简码 \(input.uppercased())",
                        source: source,
                        languages: ["zh-CN"]),
                    match: CandidateMatch(strategy: .exact, trigger: input,
                                          score: max(0.45, 0.60 - 0.02 * Double(index))),
                    ranking: CandidateRanking(priority: 20)
                )
            }
    }
}
