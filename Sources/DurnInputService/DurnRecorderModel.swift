import Foundation

/// 一条录音笔记。音频与转写文本都只落在本机 `~/Library/Application Support/Durn/recorder/`，
/// 不上传、不随同步外发。
public struct DurnRecorderNote: Codable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var createdAt: TimeInterval
    public var duration: TimeInterval
    /// 相对 `recorder/` 目录的音频文件名；写音频失败时为空串（只保存文本）。
    public var audioFileName: String
    public var transcript: String
    /// onDevice / unavailable / manual / partial
    public var asrStatus: String
    /// 来源设备 ID；本地新建为 nil，跨设备同步落地时由桥接写入记录的 deviceID，
    /// 用于在录音笔窗口标注「来自他端」。可选字段缺失时解码为 nil，向后兼容。
    public var sourceDeviceID: String?

    public init(
        id: String = UUID().uuidString,
        title: String = "录音笔记",
        createdAt: TimeInterval = Date().timeIntervalSince1970,
        duration: TimeInterval = 0,
        audioFileName: String = "",
        transcript: String = "",
        asrStatus: String = "manual",
        sourceDeviceID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.duration = duration
        self.audioFileName = audioFileName
        self.transcript = transcript
        self.asrStatus = asrStatus
        self.sourceDeviceID = sourceDeviceID
    }

    /// 列表副标题：只展示长度与状态，不把转写内容塞进窄边栏。
    public var subtitle: String {
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        let clock = String(format: "%02d:%02d", minutes, seconds)
        let base: String
        switch asrStatus {
        case "onDevice": base = "本机转写 · \(clock)"
        case "partial": base = "转写中断 · \(clock)"
        case "unavailable": base = "仅音频 · \(clock)"
        default: base = "手动记录 · \(clock)"
        }
        if let sourceDeviceID, !sourceDeviceID.isEmpty {
            return "来自他端 · \(base)"
        }
        return base
    }
}

/// 笔记存储：可注入 rootURL，便于单测在临时目录里做真实读写回归。
public struct DurnRecorderStore {
    public let rootURL: URL

    public static var defaultRootURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn/recorder", isDirectory: true)
    }

    public init(rootURL: URL = DurnRecorderStore.defaultRootURL) {
        self.rootURL = rootURL
    }

    public var notesURL: URL {
        rootURL.appendingPathComponent("notes.json", isDirectory: false)
    }

    public func audioURL(fileName: String) -> URL {
        rootURL.appendingPathComponent(fileName, isDirectory: false)
    }

    public func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    public func canWrite() -> Bool {
        guard (try? ensureDirectory()) != nil else { return false }
        return FileManager.default.isWritableFile(atPath: rootURL.path)
    }

    public func load() -> [DurnRecorderNote] {
        guard let data = try? Data(contentsOf: notesURL),
              let notes = try? JSONDecoder().decode([DurnRecorderNote].self, from: data) else { return [] }
        return notes.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public func save(_ notes: [DurnRecorderNote]) -> Bool {
        guard let data = try? JSONEncoder().encode(notes) else { return false }
        do {
            try ensureDirectory()
            try data.write(to: notesURL, options: .atomic)
            return true
        } catch { return false }
    }

    @discardableResult
    public func insert(_ note: DurnRecorderNote) -> [DurnRecorderNote] {
        var notes = load()
        notes.insert(note, at: 0)
        _ = save(notes)
        return notes
    }

    @discardableResult
    public func setTranscript(id: String, text: String) -> [DurnRecorderNote] {
        var notes = load()
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return notes }
        notes[index].transcript = text
        if !text.isEmpty, notes[index].asrStatus == "unavailable" {
            notes[index].asrStatus = "manual"
        }
        _ = save(notes)
        return notes
    }

    @discardableResult
    public func clearTranscript(id: String) -> [DurnRecorderNote] {
        setTranscript(id: id, text: "")
    }

    /// 供诊断 / 回归读取的纯文本聚合，不含音频二进制。
    public static func summary(_ notes: [DurnRecorderNote]) -> String {
        notes.map { "\($0.title)|\($0.subtitle)|\($0.transcript.count)" }.joined(separator: ";")
    }
}

/// 录音笔发文本到宿主应用的通知名。发送动作只传文本，不自动执行任何 Prompt / Agent。
public enum DurnRecorderActions {
    public static let sendTextNotification = Notification.Name("com.durn.recorder.sendText")
    public static let textKey = "text"
}
