import Foundation
import DurnProtocol
import DurnRuntime
import DurnStorage

/// K-033：「AI 提示词 / 常用语」统一视图模型。
/// 不新增表、不新增数据文件：自定义项就落在已有 `prompts` / `phrases` 两张 SQLite 表里，
/// 因此管理窗口保存后，既有 Provider 立刻能召回，不需要第二段同步逻辑。
public enum DurnSnippetKind: String, Codable, Equatable, CaseIterable {
    case prompt
    case phrase

    public var displayName: String {
        switch self {
        case .prompt: return "AI 提示词"
        case .phrase: return "常用语"
        }
    }
}

public struct DurnSnippetItem: Codable, Equatable, Identifiable {
    public var rowID: String
    public var code: String
    public var title: String
    public var content: String
    public var kind: DurnSnippetKind
    public var builtin: Bool

    public var id: String { rowID }

    public init(rowID: String, code: String, title: String, content: String,
                kind: DurnSnippetKind, builtin: Bool) {
        self.rowID = rowID
        self.code = code
        self.title = title
        self.content = content
        self.kind = kind
        self.builtin = builtin
    }

    public var preview: String {
        let flat = content.replacingOccurrences(of: "\n", with: " ")
        return flat.count > 42 ? String(flat.prefix(42)) + "…" : flat
    }
}

public enum DurnSnippetLibraryError: Error, Equatable, CustomStringConvertible {
    case emptyCode
    case emptyTitle
    case emptyContent
    case invalidCode(String)
    case duplicateCode(String)

    public var description: String {
        switch self {
        case .emptyCode: return "编码不能为空"
        case .emptyTitle: return "名称不能为空"
        case .emptyContent: return "正文不能为空"
        case .invalidCode(let code): return "编码只能用字母、数字、点、下划线和连字符：\(code)"
        case .duplicateCode(let code): return "编码已存在：\(code)"
        }
    }
}

public final class DurnSnippetLibrary {
    /// rowID 里用 `:builtin.` 标记内置项，不需要改 schema / 迁移。
    public static let builtinMarker = ":builtin."
    public static let userMarker = ":user."

    private let runtime: DurnRuntime

    public init(runtime: DurnRuntime) {
        self.runtime = runtime
    }

    public static func rowID(kind: DurnSnippetKind, code: String, builtin: Bool) -> String {
        "\(kind.rawValue)\(builtin ? builtinMarker : userMarker)\(code)"
    }

    public static func isBuiltin(rowID: String) -> Bool {
        rowID.contains(builtinMarker)
    }

    public static func isValidCode(_ code: String) -> Bool {
        guard !code.isEmpty, code.count <= 64 else { return false }
        return code.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)   // 0-9
                || (scalar.value >= 65 && scalar.value <= 90)  // A-Z
                || (scalar.value >= 97 && scalar.value <= 122) // a-z
                || scalar.value == 46 || scalar.value == 95 || scalar.value == 45 // . _ -
        }
    }

    // MARK: - 内置种子

    /// 内置清单由 assets/durn-base.tsv 生成；播种到 SQLite 是为了让「输入标题」也能召回，
    /// 且用户可以在管理窗口里另存为可编辑副本。缩写 / 拼音召回仍由 DDB 负责，
    /// 所以内置项的触发词只用短标题，避免与 DDB 候选重复出现在候选栏。
    @discardableResult
    public func seedBuiltinsIfNeeded() throws -> Int {
        let existing = try Set(allRowIDs())
        var inserted = 0
        for builtin in DurnSnippetBuiltins.all {
            let id = Self.rowID(kind: builtin.kind, code: builtin.code, builtin: true)
            if existing.contains(id) { continue }
            try write(DurnSnippetItem(rowID: id, code: builtin.code, title: builtin.title,
                                      content: builtin.content, kind: builtin.kind, builtin: true))
            inserted += 1
        }
        return inserted
    }

    /// 「恢复内置」：只补回被删掉的内置项，不覆盖用户改过的同名记录。
    @discardableResult
    public func restoreBuiltins() throws -> Int {
        try seedBuiltinsIfNeeded()
    }

    // MARK: - 读取

    public func all() throws -> [DurnSnippetItem] {
        var items: [DurnSnippetItem] = []
        for entry in try runtime.promptRepository.all(limit: 500) {
            guard let parsed = parse(rowID: entry.id) else { continue }
            items.append(DurnSnippetItem(
                rowID: entry.id, code: parsed.code, title: entry.name,
                content: entry.template, kind: .prompt, builtin: parsed.builtin))
        }
        for entry in try runtime.phraseRepository.all(limit: 500) {
            guard let parsed = parse(rowID: entry.id) else { continue }
            items.append(DurnSnippetItem(
                rowID: entry.id, code: parsed.code, title: entry.title,
                content: entry.content, kind: .phrase, builtin: parsed.builtin))
        }
        return items.sorted { lhs, rhs in
            if lhs.builtin != rhs.builtin { return lhs.builtin }
            if lhs.builtin { return lhs.code < rhs.code }
            return lhs.title < rhs.title
        }
    }

    private func allRowIDs() throws -> [String] {
        try runtime.promptRepository.all(limit: 500).map(\.id)
            + runtime.phraseRepository.all(limit: 500).map(\.id)
    }

    /// 输入即搜：编码 / 名称 / 正文都参与，纯本机过滤，与 Perch 剪贴板历史不同（那边走 SQL LIKE）。
    public func search(_ keyword: String) throws -> [DurnSnippetItem] {
        let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !term.isEmpty else { return try all() }
        return try all().filter {
            $0.code.lowercased().contains(term)
                || $0.title.lowercased().contains(term)
                || $0.content.lowercased().contains(term)
        }
    }

    /// 走生产 CandidateManager 链路，验证「输入标题或编码」真的能召回，
    /// 而不是只在管理窗口里过滤列表。诊断与单测都用这个真源。
    public func recall(input: String) -> [Candidate] {
        let request = MatchRequest(sessionID: "snippet_recall", input: input, mode: .chinese)
        return runtime.query(request, limit: 20).candidates
    }

    // MARK: - 写

    /// 新增 / 编辑保存。
    /// - `replacing` 为 nil 表示新增；非 nil 表示编辑，若编码或类型变了则删旧行再写新行。
    /// - 内置项被编辑时自动「另存为自定义」：生成新的用户 rowID，不覆盖内置种子。
    @discardableResult
    public func save(_ draft: DurnSnippetItem, replacing original: DurnSnippetItem? = nil) throws -> DurnSnippetItem {
        let code = draft.code.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { throw DurnSnippetLibraryError.emptyCode }
        guard Self.isValidCode(code) else { throw DurnSnippetLibraryError.invalidCode(code) }
        guard !title.isEmpty else { throw DurnSnippetLibraryError.emptyTitle }
        guard !draft.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DurnSnippetLibraryError.emptyContent
        }

        let editingBuiltin = original?.builtin ?? false
        let builtin = false
        let newID = Self.rowID(kind: draft.kind, code: code, builtin: builtin)

        // 编码全局唯一（两张表合并查）：只要 rowID 变了就必须校验，
        // 否则「把 A 的编码改成 B」会静默覆盖 B，属于真数据丢失。
        let existingIDs = try Set(allRowIDs())
        if original?.rowID != newID, existingIDs.contains(newID) {
            throw DurnSnippetLibraryError.duplicateCode(code)
        }

        var saved = draft
        saved.rowID = newID
        saved.code = code
        saved.title = title
        saved.kind = draft.kind
        saved.builtin = builtin

        if let original, !editingBuiltin, original.rowID != newID {
            try delete(original)
        }
        try write(saved)
        return saved
    }

    /// 「复制为自定义」：把内置条目正文复制成一条可编辑的自定义记录。
    @discardableResult
    public func duplicateAsUser(_ source: DurnSnippetItem, code: String? = nil) throws -> DurnSnippetItem {
        let base = (code ?? source.code).trimmingCharacters(in: .whitespacesAndNewlines)
        var candidateCode = base
        var suffix = 2
        let existing = try Set(allRowIDs())
        while existing.contains(Self.rowID(kind: source.kind, code: candidateCode, builtin: false)) {
            candidateCode = "\(base).\(suffix)"
            suffix += 1
        }
        return try save(DurnSnippetItem(rowID: "", code: candidateCode, title: source.title,
                                        content: source.content, kind: source.kind, builtin: false))
    }

    public func delete(_ item: DurnSnippetItem) throws {
        switch item.kind {
        case .prompt: try runtime.promptRepository.delete(id: item.rowID)
        case .phrase: try runtime.phraseRepository.delete(id: item.rowID)
        }
    }

    // MARK: - 内部映射

    private func parse(rowID: String) -> (code: String, builtin: Bool)? {
        let builtin = Self.isBuiltin(rowID: rowID)
        let marker = builtin ? Self.builtinMarker : Self.userMarker
        guard let range = rowID.range(of: marker) else { return nil }
        let code = String(rowID[range.upperBound...])
        guard !code.isEmpty else { return nil }
        return (code, builtin)
    }

    private func write(_ item: DurnSnippetItem) throws {
        let now = DurnClock.now()
        switch item.kind {
        case .prompt:
            // 内置项只用标题触发：缩写 / 拼音召回交给 DDB，避免候选栏出现两条同义候选。
            let triggers = item.builtin ? [item.title] : [item.code, item.title]
            _ = try runtime.promptRepository.upsert(PromptEntry(
                id: item.rowID, name: item.title,
                promptDescription: item.builtin ? "内置 · \(DurnSnippetBuiltins.sourceFile)" : "自定义指令",
                triggerTerms: triggers, template: item.content,
                enabled: true, version: 1, updatedAt: now))
        case .phrase:
            _ = try runtime.phraseRepository.upsert(PhraseEntry(
                id: item.rowID, title: item.title, content: item.content,
                triggerCode: item.builtin ? "builtin.\(item.code)" : item.code,
                tags: item.builtin ? ["builtin"] : ["snippet"],
                enabled: true, updatedAt: now))
        }
    }
}
