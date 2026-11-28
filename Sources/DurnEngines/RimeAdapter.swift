import Foundation
import DurnProtocol
import DurnRimeC

/// 与 librime 私有结构解耦的中性候选记录。
/// Adapter 只允许把这种记录转换成 Durn Candidate，业务层不接触 Rime 内部类型。
public struct RimeCandidateRecord: Equatable {
    public var text: String
    public var comment: String?
    public var score: Double

    public init(text: String, comment: String? = nil, score: Double = 0.9) {
        self.text = text
        self.comment = comment
        self.score = score
    }
}

public struct RimeRuntimeStatus: Codable, Equatable {
    public var libraryFound: Bool
    public var libraryPath: String?
    public var libraryVersion: String?
    public var apiSymbolFound: Bool
    public var dataDirectory: String?
    public var sharedDataDirectory: String?
    public var sessionUsable: Bool
    public var message: String
}

/// 动态探测本机 librime 与 Rime 数据目录。
///
/// 这里只做文件与 ABI 入口层面的探测，不代表会话一定可用：
/// 会话是否真正可用由 `RimeInputEngine` 实际打开并校验版本后决定。
public enum RimeRuntimeProbe {
    public static let candidateLibraryPaths: [String] = [
        "/opt/homebrew/opt/librime/lib/librime.dylib",
        "/usr/local/opt/librime/lib/librime.dylib",
        "/opt/homebrew/lib/librime.dylib",
        "/usr/local/lib/librime.dylib",
        "/Library/Input Methods/Squirrel.app/Contents/Frameworks/librime.1.dylib"
    ]

    public static let candidateSharedDataDirectories: [String] = [
        "/Library/Input Methods/Squirrel.app/Contents/SharedSupport",
        "/opt/homebrew/share/rime-data",
        "/usr/local/share/rime-data"
    ]

    public static func probe(environment: [String: String] = ProcessInfo.processInfo.environment) -> RimeRuntimeStatus {
        let defaultDataDirectory = ("~/Library/Rime" as NSString).expandingTildeInPath
        let dataDirectory = environment["DURN_RIME_DATA"]
            ?? (FileManager.default.fileExists(atPath: defaultDataDirectory) ? defaultDataDirectory : nil)
        let sharedDirectory = environment["DURN_RIME_SHARED_DATA"]
            ?? candidateSharedDataDirectories.first { FileManager.default.fileExists(atPath: $0) }
        let explicitPath = environment["DURN_LIBRIME_PATH"]
        let candidates = [explicitPath].compactMap { $0 } + candidateLibraryPaths

        for path in candidates where FileManager.default.fileExists(atPath: path) {
            guard let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else {
                continue
            }
            let symbol = dlsym(handle, "rime_get_api")
            dlclose(handle)
            if symbol != nil {
                let version = RimeLibraryInspector.currentVersion(path: path)
                let versionNote = version.map { " · librime \($0)" } ?? ""
                let dataNote = dataDirectory.map { "；Rime 用户数据：\($0)" } ?? "；未发现 Rime 用户数据"
                let sharedNote = sharedDirectory.map { "；共享数据：\($0)" } ?? "；未发现 Rime 共享数据"
                return RimeRuntimeStatus(
                    libraryFound: true,
                    libraryPath: path,
                    libraryVersion: version,
                    apiSymbolFound: true,
                    dataDirectory: dataDirectory,
                    sharedDataDirectory: sharedDirectory,
                    sessionUsable: false,
                    message: "已发现 librime 运行时\(versionNote)\(dataNote)\(sharedNote)；会话可用性由 RimeInputEngine 实际打开后判定"
                )
            }
        }

        return RimeRuntimeStatus(
            libraryFound: false,
            libraryPath: nil,
            libraryVersion: nil,
            apiSymbolFound: false,
            dataDirectory: dataDirectory,
            sharedDataDirectory: sharedDirectory,
            sessionUsable: false,
            message: "未发现可用 librime；使用内置全拼引擎兜底"
        )
    }
}

/// 读取 Mach-O 动态库 LC_ID_DYLIB 中的 current_version。
/// 用于在 dlopen 前拒绝与内置 rime_api.h 不匹配的 librime，避免 ABI 不兼容导致崩溃。
public enum RimeLibraryInspector {
    public static func currentVersion(path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let bytes = [UInt8](data)

        func read(_ offset: Int, bigEndian: Bool) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            let b0 = UInt32(bytes[offset])
            let b1 = UInt32(bytes[offset + 1])
            let b2 = UInt32(bytes[offset + 2])
            let b3 = UInt32(bytes[offset + 3])
            return bigEndian ? (b0 << 24 | b1 << 16 | b2 << 8 | b3) : (b3 << 24 | b2 << 16 | b1 << 8 | b0)
        }

        var machOffset = 0
        if let fatMagic = read(0, bigEndian: true), fatMagic == 0xCAFE_BABE || fatMagic == 0xCAFE_BABF {
            let entrySize = fatMagic == 0xCAFE_BABF ? 32 : 20
            guard let count = read(4, bigEndian: true), count > 0, count < 32 else { return nil }
            var preferred: Int?
            var first: Int?
            for index in 0..<Int(count) {
                let base = 8 + index * entrySize
                guard let cpu = read(base, bigEndian: true), let offset = read(base + 8, bigEndian: true) else {
                    return nil
                }
                if cpu == 0x0100_0007, preferred == nil {
                    preferred = Int(offset)
                }
                if first == nil {
                    first = Int(offset)
                }
            }
            guard let offset = preferred ?? first else { return nil }
            machOffset = offset
        }

        guard let magic = read(machOffset, bigEndian: false),
              magic == 0xFEED_FACF || magic == 0xFEED_FACE else {
            return nil
        }
        let is64 = magic == 0xFEED_FACF
        guard let commandCount = read(machOffset + 16, bigEndian: false), commandCount > 0 else {
            return nil
        }

        var cursor = machOffset + (is64 ? 32 : 28)
        for _ in 0..<Int(commandCount) {
            guard let command = read(cursor, bigEndian: false),
                  let commandSize = read(cursor + 4, bigEndian: false),
                  commandSize >= 8 else {
                return nil
            }
            if command == 0xD, let encoded = read(cursor + 16, bigEndian: false) {
                return "\(encoded >> 16).\((encoded >> 8) & 0xff).\(encoded & 0xff)"
            }
            cursor += Int(commandSize)
        }
        return nil
    }
}

/// Rime 候选 → Durn Candidate 的转换器。
/// 该转换逻辑可独立测试，是后续接入真实 librime 会话时的稳定边界。
public enum RimeCandidateTranslator {
    public static func translate(
        records: [RimeCandidateRecord],
        sessionID: String,
        trigger: String,
        startingIndex: Int = 0
    ) -> [Candidate] {
        records.enumerated().compactMap { offset, record in
            let text = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return Candidate(
                candidateID: "cand_rime_\(startingIndex + offset)",
                sessionID: sessionID,
                type: text.count > 1 ? .phrase : .text,
                content: CandidateContent(primary: text, secondary: record.comment),
                metadata: CandidateMetadata(
                    description: record.comment,
                    source: "rime",
                    languages: ["zh-CN"]
                ),
                match: CandidateMatch(
                    strategy: .engine,
                    trigger: trigger,
                    score: min(max(record.score, 0), 1),
                    confidence: record.score >= 0.9 ? "high" : "medium"
                ),
                ranking: CandidateRanking(priority: 75, personalWeight: 0.3)
            )
        }
    }
}

/// 真实 librime 输入引擎。
///
/// - 通过内置的官方 rime_api.h（1.8.5）编译 C 边界，运行时 dlopen 本机 librime；
/// - 打开前读取 LC_ID_DYLIB 版本，按 1.x ABI 基线做兼容性判断；
/// - 会话内增量喂键：新输入是上一次的前缀时只补打新增字符；
/// - 高级引擎故障时返回兜底引擎结果，不阻塞基础输入。
public final class RimeInputEngine: InputEngine {
    public static let supportedAPIVersion = "1.8.5"

    /// librime 1.x 内 ABI 向后兼容：运行时库版本只要不低于内置 rime_api.h
    /// 的基线版本、且主版本号同为 1，就可以安全 dlopen。
    /// 旧实现用字符串相等，在自带 librime 1.16.0 的 Squirrel 上会直接拒绝
    /// 兼容路径（K-025 回归实测），把「可选兼容引擎」变成永远不可用。
    public static func isCompatibleVersion(_ version: String) -> Bool {
        func components(_ text: String) -> [Int] {
            text.split(separator: ".").compactMap { Int($0) }
        }
        let runtime = components(version)
        let baseline = components(supportedAPIVersion)
        guard runtime.count >= 2, baseline.count >= 2,
              runtime[0] == baseline[0] else { return false }
        if runtime[1] != baseline[1] { return runtime[1] > baseline[1] }
        let runtimePatch = runtime.count > 2 ? runtime[2] : 0
        let baselinePatch = baseline.count > 2 ? baseline[2] : 0
        return runtimePatch >= baselinePatch
    }

    public static let defaultSharedDataDirectory = "/Library/Input Methods/Squirrel.app/Contents/SharedSupport"
    public static let defaultSchema = "rime_ice"

    public let identifier = "rime"
    public private(set) var isAvailable = false
    public private(set) var statusMessage = "未初始化"
    public private(set) var libraryPath: String?
    public private(set) var libraryVersion: String?
    public private(set) var schemaID: String
    public private(set) var schemaSelected = false

    private var sessionID: UInt64 = 0
    private var lastInput = ""
    private var sequence = 0
    private let fallback: InputEngine?

    public init(
        libraryPath: String? = nil,
        sharedDataDirectory: String? = nil,
        userDataDirectory: String? = nil,
        schemaID: String = RimeInputEngine.defaultSchema,
        fallback: InputEngine? = nil
    ) {
        self.fallback = fallback
        self.schemaID = schemaID
        let environment = ProcessInfo.processInfo.environment

        let library = libraryPath
            ?? environment["DURN_LIBRIME_PATH"]
            ?? RimeRuntimeProbe.candidateLibraryPaths.first { FileManager.default.fileExists(atPath: $0) }
        let shared = sharedDataDirectory
            ?? environment["DURN_RIME_SHARED_DATA"]
            ?? RimeRuntimeProbe.candidateSharedDataDirectories.first { FileManager.default.fileExists(atPath: $0) }
        let user = userDataDirectory
            ?? environment["DURN_RIME_DATA"]
            ?? ("~/Library/Rime" as NSString).expandingTildeInPath

        guard let library = library, FileManager.default.fileExists(atPath: library) else {
            statusMessage = "未发现 librime 动态库，使用兜底引擎"
            return
        }
        guard let shared = shared, FileManager.default.fileExists(atPath: shared) else {
            statusMessage = "未发现 Rime 共享数据目录，使用兜底引擎"
            return
        }
        guard FileManager.default.fileExists(atPath: user) else {
            statusMessage = "未发现 Rime 用户数据目录 \(user)，使用兜底引擎"
            return
        }
        guard let version = RimeLibraryInspector.currentVersion(path: library) else {
            statusMessage = "无法读取 \(library) 的库版本，拒绝建立会话"
            return
        }
        guard RimeInputEngine.isCompatibleVersion(version) else {
            statusMessage = "librime \(version) 低于内置 rime_api.h \(RimeInputEngine.supportedAPIVersion) ABI 基线，拒绝建立会话"
            return
        }

        let result = durn_rime_open(library, shared, user, "rime.durn")
        guard result == 0 else {
            statusMessage = "打开 librime 失败，错误码 \(result)：\(String(cString: durn_rime_last_error()))"
            return
        }

        self.libraryPath = library
        self.libraryVersion = version
        openSession()
    }

    // MARK: - Lifecycle

    public func activate() throws {
        if sessionID == 0 {
            openSession()
        }
        guard isAvailable else {
            throw EngineError.unavailable(statusMessage)
        }
    }

    public func deactivate() {
        if sessionID != 0 {
            durn_rime_destroy_session(sessionID)
        }
        sessionID = 0
        lastInput = ""
    }

    public func reset() {
        lastInput = ""
        if sessionID != 0 {
            durn_rime_clear_composition(sessionID)
        }
    }

    deinit {
        if sessionID != 0 {
            durn_rime_destroy_session(sessionID)
        }
    }

    // MARK: - Query

    public func candidates(for request: MatchRequest, limit: Int = 20) -> [Candidate] {
        guard isAvailable, sessionID != 0 else {
            return fallback?.candidates(for: request, limit: limit) ?? []
        }
        let input = request.input.lowercased()
        guard !input.isEmpty,
              input.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return []
        }

        synchronize(to: input)

        var composition = [CChar](repeating: 0, count: 512)
        var items = [durn_rime_candidate_t](repeating: durn_rime_candidate_t(), count: max(1, min(limit, 10)))
        var pageNumber: Int32 = 0
        var highlighted: Int32 = 0
        var candidateCount: Int32 = 0

        let status: Int32 = composition.withUnsafeMutableBufferPointer { compositionBuffer in
            items.withUnsafeMutableBufferPointer { itemBuffer in
                durn_rime_get_context(
                    sessionID,
                    compositionBuffer.baseAddress,
                    compositionBuffer.count,
                    itemBuffer.baseAddress,
                    Int32(itemBuffer.count),
                    &pageNumber,
                    &highlighted,
                    &candidateCount
                )
            }
        }

        guard status >= 0 else {
            statusMessage = "Rime 上下文读取失败，返回兜底结果"
            return fallback?.candidates(for: request, limit: limit) ?? []
        }

        var records: [RimeCandidateRecord] = []
        for index in 0..<Int(candidateCount) {
            var item = items[index]
            let text = withUnsafePointer(to: &item.text) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: 192) { String(cString: $0) }
            }
            let comment = withUnsafePointer(to: &item.comment) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: 192) { String(cString: $0) }
            }
            guard !text.isEmpty else { continue }
            records.append(RimeCandidateRecord(
                text: text,
                comment: comment.isEmpty ? nil : comment,
                score: max(0.9, 0.99 - Double(index) * 0.01)
            ))
        }

        sequence += records.count
        var candidates = RimeCandidateTranslator.translate(
            records: records,
            sessionID: request.sessionID,
            trigger: input,
            startingIndex: max(0, sequence - records.count)
        )

        if let fallback = fallback {
            let existing = Set(candidates.map { $0.content.primary })
            let extra = fallback.candidates(for: request, limit: limit)
                .filter { !existing.contains($0.content.primary) }
            candidates.append(contentsOf: extra)
        }

        return Array(candidates.prefix(limit))
    }

    // MARK: - Session

    private func openSession() {
        if sessionID != 0 {
            durn_rime_destroy_session(sessionID)
        }
        sessionID = durn_rime_create_session()
        lastInput = ""
        guard sessionID != 0 else {
            isAvailable = false
            statusMessage = "librime 会话创建失败：\(String(cString: durn_rime_last_error()))"
            return
        }
        schemaSelected = durn_rime_select_schema(sessionID, schemaID) > 0
        isAvailable = true
        if schemaSelected {
            statusMessage = "librime \(libraryVersion ?? "unknown") · 方案 \(schemaID)"
        } else {
            statusMessage = "librime \(libraryVersion ?? "unknown") 会话已建立，但方案 \(schemaID) 未选中"
        }
    }

    private func synchronize(to input: String) {
        if input.hasPrefix(lastInput) {
            for character in input.dropFirst(lastInput.count) {
                feed(String(character))
            }
        } else {
            openSession()
            for character in input {
                feed(String(character))
            }
        }
        lastInput = input
    }

    private func feed(_ key: String) {
        guard sessionID != 0 else { return }
        if durn_rime_process_key(sessionID, key, 0) < 0 {
            statusMessage = "Rime 处理按键 \(key) 失败"
        }
    }
}
