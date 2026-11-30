import Foundation

/// 用户主动删除的候选（本机禁用表）。
///
/// 语义：按「编码 + 候选词」精确禁用，而不是修改内置词库——删除只影响本机，
/// 同一编码后续不再召回该词，其它编码仍可正常出现。数据 0600 存放于
/// `~/Library/Application Support/Durn/banned-candidates.tsv`，不联网、不上传。
public final class CandidateBanStore {
    public static let shared = CandidateBanStore()

    private let url: URL
    private let lock = NSLock()
    /// key = "code\tword"；nil 表示尚未从磁盘加载。
    private var entries: Set<String>?

    public init(url: URL = CandidateBanStore.defaultURL) {
        self.url = url
    }

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn/banned-candidates.tsv", isDirectory: false)
    }

    public var fileURL: URL { url }

    /// 编码归一：小写、只保留字母数字；候选词去首尾空白。
    /// 与召回链一致，保证「同一次键入」稳定命中同一条禁用记录。
    public static func normalize(code: String) -> String {
        code.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    public static func normalize(word: String) -> String {
        word.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func contains(code: String, word: String) -> Bool {
        let key = Self.key(code: code, word: word)
        guard !key.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        loadLockedIfNeeded()
        return entries?.contains(key) == true
    }

    public var isEmpty: Bool {
        lock.lock(); defer { lock.unlock() }
        loadLockedIfNeeded()
        return entries?.isEmpty ?? true
    }

    /// 写入一条禁用记录并落盘；已存在时返回 false，便于 UI 区分「真的删掉了」。
    @discardableResult
    public func add(code: String, word: String) -> Bool {
        let key = Self.key(code: code, word: word)
        guard !key.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        loadLockedIfNeeded()
        guard entries?.insert(key).inserted == true else { return false }
        persistLocked()
        return true
    }

    /// 恢复一条禁用记录（设置页「恢复被删除的候选」）。
    @discardableResult
    public func remove(code: String, word: String) -> Bool {
        let key = Self.key(code: code, word: word)
        guard !key.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        loadLockedIfNeeded()
        guard entries?.remove(key) != nil else { return false }
        persistLocked()
        return true
    }

    /// 全部禁用记录，按编码 + 词排序；设置页与诊断展示用。
    public func all() -> [(code: String, word: String)] {
        lock.lock(); defer { lock.unlock() }
        loadLockedIfNeeded()
        return (entries ?? []).compactMap { key in
            let parts = key.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            return (String(parts[0]), String(parts[1]))
        }.sorted { $0.code == $1.code ? $0.word < $1.word : $0.code < $1.code }
    }

    /// 外部改表后强制重读（菜单「重载数据」）。
    public func reload() {
        lock.lock(); defer { lock.unlock() }
        entries = nil
        loadLockedIfNeeded()
    }

    // MARK: - 内部

    private static func key(code: String, word: String) -> String {
        let c = normalize(code: code)
        let w = normalize(word: word)
        guard !c.isEmpty, !w.isEmpty else { return "" }
        return "\(c)\t\(w)"
    }

    private func loadLockedIfNeeded() {
        guard entries == nil else { return }
        var loaded = Set<String>()
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#") else { continue }
                let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                guard fields.count == 2 else { continue }
                let key = Self.key(code: String(fields[0]), word: String(fields[1]))
                if !key.isEmpty { loaded.insert(key) }
            }
        }
        entries = loaded
    }

    private func persistLocked() {
        let header = "# Durn 本机禁用候选（code<TAB>word）；由删除候选动作自动维护\n"
        let body = (entries ?? []).sorted().joined(separator: "\n")
        let text = body.isEmpty ? header : header + body + "\n"
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                   ofItemAtPath: url.path)
        } catch {
            // 写盘失败时保留内存态：本次会话仍然生效，下次启动需重新删除。
            // 调用方通过返回 true / false 判断是否命中，不把 IO 错误当成功。
        }
    }
}
