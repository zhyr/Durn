import AppKit
import Foundation

// K-032：剪贴板采集。逐行对齐 Perch ClipboardMonitor.swift / ClipboardSession.swift /
// ClipboardImage.swift 的行为：0.5s 轮询且必须加 .common 模式、changeCount 判定、
// 3s 自我复制窗口、敏感剪贴板类型过滤、来源应用、图片转 PNG 存档。
//
// Durn 差异（隐私，如实记录）：默认不自动启动。只有用户打开「剪贴板历史」窗口并
// 点「开始记录」后 center 才调用 start()；停止时不再补录期间的变化。

public enum DurnClipboardPendingKind: Equatable {
    case chunk(String)
    case ignored
}

/// 用户从历史列表里点「复制」时，先在 session 里登记 pending。
/// changeCount 变化后 3 秒内且剪贴板文本完全一致 → 判定为自我复制，只回写时间戳。
public final class DurnClipboardSession {
    public static let shared = DurnClipboardSession()

    private let lock = NSLock()
    private var pending: (kind: DurnClipboardPendingKind, content: String, setAtMs: Int64)?
    public var windowMs: Int64 = DurnClipboardConfig.selfCopyWindowMs

    public init() {}

    public func beginCopy(content: String, chunkID: String) {
        lock.lock(); defer { lock.unlock() }
        pending = (.chunk(chunkID), content, DurnClipboardTime.msNow())
    }

    public func beginIgnoredCopy(content: String) {
        lock.lock(); defer { lock.unlock() }
        pending = (.ignored, content, DurnClipboardTime.msNow())
    }

    public func takePending(content: String?) -> DurnClipboardPendingKind? {
        lock.lock(); defer { lock.unlock() }
        guard let pending, let content else { return nil }
        let fresh = DurnClipboardTime.msNow() - pending.setAtMs <= windowMs
        guard fresh && content == pending.content else { return nil }
        self.pending = nil
        return pending.kind
    }

    public func expirePendingIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        guard let pending,
              DurnClipboardTime.msNow() - pending.setAtMs > windowMs else { return }
        self.pending = nil
    }

    public var hasPending: Bool {
        lock.lock(); defer { lock.unlock() }
        return pending != nil
    }

    public func frontmostAppName() -> String {
        NSWorkspace.shared.frontmostApplication?.localizedName ?? "未知应用"
    }
}

public final class DurnClipboardMonitor: NSObject {
    public var onCaptureText: ((String, String) -> Void)?
    public var onCaptureImage: ((Data, Int, Int, String) -> Void)?
    public var onSelfCopy: ((String) -> Void)?
    /// 正在历史窗口的搜索框里编辑时，不把编辑器里的文字变化当外部复制。
    public var shouldIgnoreTextEditing: (() -> Bool)?
    public var autoRecord = true

    public private(set) var isRunning = false
    private var timer: Timer?
    private var initialized = false
    private var lastChangeCount = -1
    private var textEditingActive = false
    private var observers: [NSObjectProtocol] = []
    /// 采集落库不在主线程做：复制一张大图时，PNG 重编码 + SQLite 写入 + 列表刷新
    /// 都是几十到几百毫秒的活，压在输入法主线程上会直接吃掉按键。
    /// 主线程只做「廉价判定」（changeCount / 类型 / 文本），字节解码与入库走这里。
    private let captureQueue = DispatchQueue(label: "com.durn.clipboard.capture", qos: .utility)

    public func start() {
        guard timer == nil else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSText.didBeginEditingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.textEditingActive = true
        })
        observers.append(center.addObserver(
            forName: NSText.didEndEditingNotification, object: nil, queue: .main) { [weak self] _ in
            self?.textEditingActive = false
        })
        let timer = Timer(timeInterval: DurnClipboardConfig.pollInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // 默认模式在打开菜单、拖拽窗口、滚动期间会被挂起；Perch 特意要求 .common。
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        isRunning = true
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        // 抹掉基线，保证停止期间的剪贴板变化不会被恢复后补录。
        initialized = false
        lastChangeCount = -1
        textEditingActive = false
        isRunning = false
    }

    private func tick() {
        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        if !initialized {
            initialized = true
            lastChangeCount = changeCount
            return
        }
        guard changeCount != lastChangeCount else {
            DurnClipboardSession.shared.expirePendingIfNeeded()
            return
        }
        lastChangeCount = changeCount

        if let kind = DurnClipboardSession.shared.takePending(content: pasteboard.string(forType: .string)) {
            if case .chunk(let chunkID) = kind { onSelfCopy?(chunkID) }
            return
        }
        let marker = NSPasteboard.PasteboardType(DurnClipboardConfig.selfCopyMarkerType)
        if let chunkID = pasteboard.string(forType: marker) {
            onSelfCopy?(chunkID)
            return
        }

        if let types = pasteboard.types,
           DurnClipboardSensitiveTypes.isSensitive(types.map(\.rawValue)) {
            return
        }
        guard autoRecord else { return }
        if textEditingActive, shouldIgnoreTextEditing?() == true { return }

        let source = DurnClipboardSession.shared.frontmostAppName()
        // 只看「有没有图片类型」：一次 100MB 以内的字节拷贝也足够阻塞按键。
        let hasImage = DurnClipboardMonitor.hasImageType(pasteboard)
        let text = pasteboard.string(forType: .string)
        switch DurnClipboardCapturePolicy.decide(text: text, hasImage: hasImage) {
        case .text(let captured):
            let deliver = onCaptureText
            captureQueue.async { deliver?(captured, source) }
        case .image:
            let deliver = onCaptureImage
            // 读字节与解码/编码都放到采集队列：粘贴板里的图片上限是 100MB，
            // 在主线程搬这块数据本身就是卡键来源。这里有意把一次粘贴板读取放到后台，
            // 换取按键路径不再承担图片拷贝与 PNG 重编码。
            captureQueue.async {
                guard let imageData = DurnClipboardMonitor.rawImageData(from: pasteboard),
                      let png = DurnClipboardMonitor.decodePNG(imageData) else { return }
                deliver?(png.data, png.width, png.height, source)
            }
        case .ignore:
            break
        }
    }

    /// 剪贴板里有没有可采集的图片类型（不读字节，只读类型，主线程可承受）。
    public static func hasImageType(_ pasteboard: NSPasteboard) -> Bool {
        let wanted: Set<String> = [NSPasteboard.PasteboardType.png.rawValue,
                                   NSPasteboard.PasteboardType.tiff.rawValue,
                                   "public.jpeg"]
        guard let types = pasteboard.types else { return false }
        return types.contains { wanted.contains($0.rawValue) }
    }

    // MARK: - 图片（Perch ClipboardImage）

    public static func rawImageData(from pasteboard: NSPasteboard) -> Data? {
        let types: [NSPasteboard.PasteboardType] = [
            .png, .tiff, NSPasteboard.PasteboardType("public.jpeg")
        ]
        for type in types {
            guard let data = pasteboard.data(forType: type),
                  data.count <= DurnClipboardConfig.maxImageBytes else { continue }
            return data
        }
        return nil
    }

    public static func decodePNG(_ data: Data) -> (data: Data, width: Int, height: Int)? {
        guard let rep = NSBitmapImageRep(data: data),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return (png, rep.pixelsWide, rep.pixelsHigh)
    }

    public static func imageChunkText(width: Int, height: Int, bytes: Int) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return "[图片] \(width)×\(height) · \(size)"
    }
}
