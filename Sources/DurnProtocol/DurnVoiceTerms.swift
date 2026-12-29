import Foundation

// MARK: - 语音术语词典
//
// 语音识别的责任边界必须说清楚：
//   · 识别层（系统听写 / 本地模型）负责「听到什么」；
//   · 这里只做「已知术语的正规化」——用户或领域已经明确给出标准写法时，
//     把大小写 / 连字符 / 空格恢复成标准形态，绝不猜测未知标识符的大小写。
//
// 因此匹配必须是「整词、忽略大小写、完全相等」；不做模糊匹配、不做近音替换、
// 不做翻译、不做扩写。未知的 camelCase / snake_case 一律保留原文，
// 由用户用键盘补充或修正。

public struct DurnVoiceTerm: Equatable, Codable, Sendable {
    /// 标准写法，例如 `MCP` / `GraphRAG` / `main.ts` / `Codex Agent`。
    public var canonical: String
    /// 其它可接受的写法（大小写之外的别名，或用户提供的同音词）。
    public var aliases: [String]

    public init(canonical: String, aliases: [String] = []) {
        self.canonical = canonical
        self.aliases = aliases
    }

    /// 参与匹配的全部写法（标准写法 + 别名），已去重。
    public var patterns: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for value in [canonical] + aliases {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(trimmed)
        }
        return result
    }
}

public struct DurnVoiceTermReplacement: Equatable, Sendable {
    public var from: String
    public var to: String
    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

public struct DurnVoiceTermNormalizeResult: Equatable, Sendable {
    public var text: String
    public var replacements: [DurnVoiceTermReplacement]
    public init(text: String, replacements: [DurnVoiceTermReplacement]) {
        self.text = text
        self.replacements = replacements
    }
}

public struct DurnVoiceTermLexicon: Equatable, Sendable {
    public var terms: [DurnVoiceTerm]

    public init(terms: [DurnVoiceTerm]) {
        self.terms = terms
    }

    /// 开发者日常会说到、且大小写有唯一标准写法的术语。
    /// 只收「写成别的样子就是错的」词；普通英文单词交给识别结果原样保留。
    public static let builtinTerms: [DurnVoiceTerm] = [
        DurnVoiceTerm(canonical: "Anthropic"),
        DurnVoiceTerm(canonical: "OpenAI"),
        DurnVoiceTerm(canonical: "Claude"),
        DurnVoiceTerm(canonical: "ChatGPT", aliases: ["Chat GPT"]),
        DurnVoiceTerm(canonical: "GPT"),
        DurnVoiceTerm(canonical: "Gemini"),
        DurnVoiceTerm(canonical: "Cursor"),
        DurnVoiceTerm(canonical: "MCP", aliases: ["M C P"]),
        DurnVoiceTerm(canonical: "RAG", aliases: ["R A G"]),
        DurnVoiceTerm(canonical: "GraphRAG", aliases: ["Graph RAG", "graph rag"]),
        DurnVoiceTerm(canonical: "LLM", aliases: ["L L M"]),
        DurnVoiceTerm(canonical: "API", aliases: ["A P I"]),
        DurnVoiceTerm(canonical: "SDK", aliases: ["S D K"]),
        DurnVoiceTerm(canonical: "JSON"),
        DurnVoiceTerm(canonical: "HTTP"),
        DurnVoiceTerm(canonical: "HTTPS"),
        DurnVoiceTerm(canonical: "SQL"),
        DurnVoiceTerm(canonical: "CLI"),
        DurnVoiceTerm(canonical: "macOS"),
        DurnVoiceTerm(canonical: "iOS"),
        DurnVoiceTerm(canonical: "GitHub"),
        DurnVoiceTerm(canonical: "GitHub Actions", aliases: ["GitHub Action"]),
        DurnVoiceTerm(canonical: "GitLab"),
        DurnVoiceTerm(canonical: "Claude Code"),
        DurnVoiceTerm(canonical: "Codex"),
        DurnVoiceTerm(canonical: "Codex Agent"),
        DurnVoiceTerm(canonical: "Antigravity"),
        DurnVoiceTerm(canonical: "VS Code", aliases: ["VSCode", "VS code"]),
        DurnVoiceTerm(canonical: "Xcode"),
        DurnVoiceTerm(canonical: "SwiftUI"),
        DurnVoiceTerm(canonical: "Swift"),
        DurnVoiceTerm(canonical: "Python"),
        DurnVoiceTerm(canonical: "TypeScript"),
        DurnVoiceTerm(canonical: "JavaScript"),
        DurnVoiceTerm(canonical: "Node.js", aliases: ["NodeJS", "Node JS"]),
        DurnVoiceTerm(canonical: "npm"),
        DurnVoiceTerm(canonical: "README.md", aliases: ["readme.md"]),
        DurnVoiceTerm(canonical: "main.ts"),
        DurnVoiceTerm(canonical: "pull request", aliases: ["PR"])
    ]

    public static let `default` = DurnVoiceTermLexicon(terms: builtinTerms)

    public func merging(_ extra: [DurnVoiceTerm]) -> DurnVoiceTermLexicon {
        var merged = terms
        var index: [String: Int] = [:]
        for (position, term) in merged.enumerated() { index[term.canonical.lowercased()] = position }
        for term in extra {
            let key = term.canonical.lowercased()
            if let position = index[key] {
                let aliases = merged[position].aliases + term.aliases
                merged[position].aliases = aliases
            } else {
                index[key] = merged.count
                merged.append(term)
            }
        }
        return DurnVoiceTermLexicon(terms: merged)
    }

    /// 传给系统识别器的上下文热词（`contextualStrings`）。
    /// 只给标准写法：识别器据此提高这些词的召回，不做任何后处理。
    public func contextualStrings(limit: Int = 80) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for term in terms {
            let value = term.canonical
            guard !value.isEmpty, !seen.contains(value.lowercased()) else { continue }
            // 识别器只接受「词」级别提示；带路径分隔符的项没有意义，跳过。
            guard !value.contains("/"), !value.contains("\\") else { continue }
            seen.insert(value.lowercased())
            result.append(value)
            if result.count >= limit { break }
        }
        return result
    }

    /// 正规化：整词、忽略大小写、完全相等才算命中。
    /// 命中后替换成标准写法；中文别名允许作为字面串命中（用户自己声明过的写法）。
    public func normalize(_ text: String) -> DurnVoiceTermNormalizeResult {
        guard !text.isEmpty, !terms.isEmpty else {
            return DurnVoiceTermNormalizeResult(text: text, replacements: [])
        }
        var working = text
        var replacements: [DurnVoiceTermReplacement] = []
        // 长词优先：「GitHub Actions」必须先于「GitHub」匹配，
        // 否则会把标准写法再拆开一次。
        let ordered = terms.sorted { lhs, rhs in
            let left = lhs.patterns.map(\.count).max() ?? 0
            let right = rhs.patterns.map(\.count).max() ?? 0
            return left > right
        }
        for term in ordered {
            for pattern in term.patterns {
                let updated = replaceWholeTerm(pattern, with: term.canonical, in: working)
                if updated.text != working {
                    replacements.append(DurnVoiceTermReplacement(from: pattern, to: term.canonical))
                    working = updated.text
                }
            }
        }
        return DurnVoiceTermNormalizeResult(text: working, replacements: replacements)
    }

    private func replaceWholeTerm(_ pattern: String, with canonical: String, in text: String) -> (text: String, count: Int) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (text, 0) }
        if containsCJK(trimmed) {
            // 用户显式声明过的中文写法：字面命中即可，不猜同音字。
            guard text.contains(trimmed) else { return (text, 0) }
            let replaced = text.replacingOccurrences(of: trimmed, with: canonical)
            return (replaced, 1)
        }
        // 拉丁词：按空白切分后可跨一个或多个空格匹配（ASR 常在词间插空格）。
        let body = trimmed
            .split(separator: " ")
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: "\\s+")
        // 边界：前后不能紧邻标识符字符，避免 main.ts 命中 main.tsx、
        // 也避免 Swift 命中 main.swift 这种文件名的后半截。
        let identifierClass = "A-Za-z0-9_.\\-/\\$"
        let pattern = "(?<![\(identifierClass)])\(body)(?![\(identifierClass)])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return (text, 0)
        }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.numberOfMatches(in: text, options: [], range: range)
        guard matches > 0 else { return (text, 0) }
        let replaced = regex.stringByReplacingMatches(
            in: text, options: [], range: range, withTemplate: NSRegularExpression.escapedTemplate(for: canonical))
        return (replaced, matches)
    }

    private func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }
}

// MARK: - 用户热词

/// 用户自定义语音热词。文件是纯文本，一行一条：
///   `MCP`                标准写法（同时也是匹配模式，大小写不敏感）
///   `MCP=>麦恩点`         标准写法 => 用户声明过的同音 / 口误写法
///   `GraphRAG=>Graph RAG|graph rag`  多个别名用 `|` 分隔
/// 只在本机读取，不上传、不同步。
public enum DurnVoiceHotwordParser {
    public static func parse(_ raw: String) -> [DurnVoiceTerm] {
        raw.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
            if let arrow = trimmed.range(of: "=>") {
                let right = String(trimmed[arrow.upperBound...])
                    .split(separator: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                let left = String(trimmed[..<arrow.lowerBound]).trimmingCharacters(in: .whitespaces)
                guard !left.isEmpty else { return nil }
                // 格式固定为「标准写法=>别名」，与文件注释一致。
                return DurnVoiceTerm(canonical: left, aliases: right)
            }
            return DurnVoiceTerm(canonical: trimmed)
        }
    }

    public static func encode(_ terms: [DurnVoiceTerm]) -> String {
        terms.map { term in
            term.aliases.isEmpty ? term.canonical : "\(term.canonical)=>\(term.aliases.joined(separator: "|"))"
        }.joined(separator: "\n")
    }
}
