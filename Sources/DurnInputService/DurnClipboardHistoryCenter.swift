import AppKit
import Foundation
import DurnSync

// K-032：剪贴板历史的「唯一真源」。
// 窗口只负责渲染与转发动作；列表 / 搜索 / 分页 / 复制 / 发送 / 清空的状态与算法都在这里，
// 因此测试与诊断可以直接驱动它，不需要假装点击 UI 控件。

public struct DurnClipboardCaptureConfig: Codable, Equatable {
    public var captureEnabled: Bool
    /// 用户是否已经显式做过选择。未配置时第一次打开窗口视为一次明确授权。
    public var configured: Bool

    public static let `default` = DurnClipboardCaptureConfig(captureEnabled: false, configured: false)
}

public enum DurnClipboardViewMode: String, Codable, Equatable {
    case history
    case search
}

public struct DurnClipboardRow: Equatable {
    public var id: String
    public var content: String
    public var preview: String
    public var caption: String
    public var isImage: Bool
    public var origin: String
}

public final class DurnClipboardHistoryCenter: NSObject {
    public static let shared = DurnClipboardHistoryCenter(root: DurnClipboardHistoryPaths.root)

    public let store: DurnClipboardHistoryStore
    private let configURL: URL
    private let monitor = DurnClipboardMonitor()
    private var syncCoordinator: LocalSyncCoordinator?
    /// 接收远端文本时置 true：写入本地剪贴板后，monitor 不能把它当成新复制再发回对端（回环）。
    private var isReceivingRemote = false
    private var transferObserver: NSObjectProtocol?

    public weak var historyWindow: NSWindow?
    public var onChange: (() -> Void)?

    public private(set) var captureConfig: DurnClipboardCaptureConfig = .default
    public private(set) var items: [DurnClipboardHistoryItem] = []
    public private(set) var searchResults: [DurnClipboardSearchResult] = []
    public private(set) var pageModel = DurnClipboardPageModel.empty
    public private(set) var cursor = 0
    public private(set) var mode: DurnClipboardViewMode = .history
    public private(set) var totalCount = 0
    public private(set) var listedCount = 0
    public private(set) var searchQuery = ""
    public private(set) var lastActionMessage = ""

    public init(root: URL, syncCoordinator: LocalSyncCoordinator? = nil) {
        self.store = DurnClipboardHistoryStore(root: root)
        self.configURL = DurnClipboardHistoryPaths.captureConfig(root)
        self.syncCoordinator = syncCoordinator
        super.init()
        self.captureConfig = loadConfig()
        wireMonitor()
        refresh()
    }

    public var autoSyncEnabled: Bool {
        syncCoordinator?.syncStore.state().clipboardHistoryAutoSync ?? false
    }

    public func attachSync(_ coordinator: LocalSyncCoordinator) {
        syncCoordinator = coordinator
        wireTransferObserver()
        applyCapture()
    }

    /// 设置页切换「剪贴板历史自动同步」后调用：据此启动/停止剪贴板监听。
    public func reconcileAutoSync() {
        applyCapture()
    }

    public var storageErrorText: String? { store.isAvailable ? nil : store.openError }
    public var monitorIsRunning: Bool { monitor.isRunning }
    public var captureEnabled: Bool { captureConfig.captureEnabled }

    // MARK: - 采集开关（真实持久化 + 真实启动/停止轮询）

    private func loadConfig() -> DurnClipboardCaptureConfig {
        guard let data = try? Data(contentsOf: configURL),
              let value = try? JSONDecoder().decode(DurnClipboardCaptureConfig.self, from: data) else {
            return .default
        }
        return value
    }

    private func saveConfig() {
        guard let data = try? JSONEncoder().encode(captureConfig) else { return }
        try? FileManager.default.createDirectory(
            at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: configURL, options: .atomic)
    }

    public func setCaptureEnabled(_ enabled: Bool) {
        captureConfig = DurnClipboardCaptureConfig(captureEnabled: enabled, configured: true)
        saveConfig()
        applyCapture()
        lastActionMessage = enabled ? "已开始记录剪贴板，每 0.5 秒轮询" : "已暂停记录剪贴板"
        onChange?()
    }

    /// 菜单打开窗口：只有用户从未做过选择时才把这一次显式打开当作授权。
    /// 一旦用户手动暂停过，之后重新打开窗口不会偷偷恢复采集。
    public func authorizeFromMenuOpen() {
        if !captureConfig.configured {
            setCaptureEnabled(true)
        } else {
            applyCapture()
        }
    }

    private func applyCapture() {
        if (captureConfig.captureEnabled || autoSyncEnabled), store.isAvailable {
            monitor.start()
        } else {
            monitor.stop()
        }
    }

    // MARK: - 采集链路

    private func wireMonitor() {
        monitor.shouldIgnoreTextEditing = { [weak self] in
            guard let window = self?.historyWindow else { return false }
            return NSApp.keyWindow === window
        }
        monitor.onCaptureText = { [weak self] text, source in
            self?.recordExternalText(text, source: source)
        }
        monitor.onCaptureImage = { [weak self] data, width, height, source in
            self?.recordExternalImage(data, width: width, height: height, source: source)
        }
        monitor.onSelfCopy = { [weak self] chunkID in
            guard let self else { return }
            _ = try? self.store.performSelfCopy(chunkID: chunkID)
            self.refresh()
            self.lastActionMessage = "自身复制只更新时间戳，未新增历史条目"
            self.onChange?()
        }
    }

    // MARK: - 同步收发（剪贴板自动同步 + 接收落库/落盘）

    private func wireTransferObserver() {
        guard transferObserver == nil else { return }
        transferObserver = NotificationCenter.default.addObserver(
            forName: LocalSyncCoordinator.didAcceptTransferNotification,
            object: nil, queue: .main) { [weak self] note in
                self?.handleTransferAcceptance(note.userInfo ?? [:])
            }
    }

    private func handleTransferAcceptance(_ info: [AnyHashable: Any]) {
        if info["isFile"] as? Bool == true {
            let name = info["fileName"] as? String ?? "文件"
            if let path = info["path"] as? String {
                lastActionMessage = "已保存文件 \(name) 到 \(path)"
            } else if let error = info["error"] as? String {
                lastActionMessage = "文件 \(name) 保存失败：\(error)"
            }
            onChange?()
            return
        }
        if let png = info["imagePNG"] as? Data, !png.isEmpty {
            let from = info["from"] as? String ?? "设备"
            applyReceivedClipboardImage(png, width: info["width"] as? Int ?? 0,
                                        height: info["height"] as? Int ?? 0, from: from)
            return
        }
        guard let text = info["text"] as? String, !text.isEmpty else { return }
        let from = info["from"] as? String ?? "设备"
        applyReceivedClipboard(text: text, from: from)
    }

    /// 接收端确认（或自动同步免确认）后的文本：写剪贴板 + 入历史，并抑制 monitor 回环。
    public func applyReceivedClipboard(text: String, from deviceName: String) {
        DurnClipboardSession.shared.beginIgnoredCopy(content: text)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        isReceivingRemote = true
        _ = recordExternalText(text, source: "来自 \(deviceName)")
        isReceivingRemote = false
    }

    /// 接收到的剪贴板图片：入库 + 写系统剪贴板，并带上自我复制标记抑制回环。
    public func applyReceivedClipboardImage(_ png: Data, width: Int, height: Int, from deviceName: String) {
        guard store.isAvailable else { return }
        do {
            let relative = try store.savePNG(png)
            let caption = DurnClipboardMonitor.imageChunkText(
                width: width, height: height, bytes: png.count)
            let chunkID = try store.insertExternal(content: caption, attachment: relative,
                                                   source: "来自 \(deviceName)")
            // 写剪贴板时同时写入自我复制标记：monitor 会把它当成「自己复制」，
            // 只更新时间戳，不会再把图片当成新复制内容发回对端（回环）。
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            item.setString(chunkID, forType: NSPasteboard.PasteboardType(
                DurnClipboardConfig.selfCopyMarkerType))
            NSPasteboard.general.clearContents()
            _ = NSPasteboard.general.writeObjects([item])
            DurnClipboardSession.shared.beginCopy(content: caption, chunkID: chunkID)
            refresh()
            onChange?()
        } catch {
            lastActionMessage = "接收图片失败：\(error)"
            onChange?()
        }
    }

    /// 只要有已信任的配对设备就交给同步队列；对端暂时不在线时由队列等待重连补发，
    /// 不能因为「这一刻没发现设备」就把刚复制的内容丢掉。
    private var hasPairedDevice: Bool {
        guard let coordinator = syncCoordinator else { return false }
        return coordinator.syncStore.state().pairedDevices.contains {
            $0.trusted && !($0.securityKey ?? "").isEmpty
        }
    }

    private func maybeAutoSync(_ text: String) {
        guard !isReceivingRemote, autoSyncEnabled, hasPairedDevice,
              let coordinator = syncCoordinator else { return }
        coordinator.sendText(text, scope: .clipboard,
                             note: LocalSyncCoordinator.clipboardAutoSyncNote)
    }

    /// 图片复制同样参与自动同步：旧实现只同步文本，复制图片永远「没有反应」。
    private func maybeAutoSyncImage(_ png: Data, width: Int, height: Int) {
        guard !isReceivingRemote, autoSyncEnabled, hasPairedDevice,
              let coordinator = syncCoordinator else { return }
        coordinator.sendClipboardImage(png, width: width, height: height)
    }

    /// 采集落库的重活（PNG 编码 / 写盘 / SQLite）在采集队列执行，状态与 UI 更新回主线程。
    /// 主线程只保留刷新与同步发送，顺序与旧实现一致（先 refresh 再同步）。
    private func deliverOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// Perch handleExternalCopy：先入库，再按「非空白字符 < 5」清理过短复制。
    @discardableResult
    public func recordExternalText(_ text: String, source: String,
                                   atMs: Int64 = DurnClipboardTime.msNow()) -> String? {
        guard store.isAvailable else {
            deliverOnMain { [weak self] in
                self?.lastActionMessage = "存储不可用：\(self?.store.openError ?? "未知原因")"
            }
            return nil
        }
        // 接收远端内容时禁止自动同步：这个判断必须取「采集发生时」的值，
        // 否则回到主线程时 isReceivingRemote 已被复位，会把收到的内容再发回去（回环）。
        let allowAutoSync = !isReceivingRemote
        do {
            let chunkID = try store.insertExternal(content: text, source: source, atMs: atMs)
            if DurnClipboardCaptureFilter.isTooShort(text) {
                _ = try store.deleteChunk(chunkID)
                return nil
            }
            deliverOnMain { [weak self] in
                guard let self else { return }
                self.refresh()
                self.onChange?()
                if allowAutoSync { self.maybeAutoSync(text) }
            }
            return chunkID
        } catch {
            deliverOnMain { [weak self] in self?.lastActionMessage = "保存失败：\(error)" }
            return nil
        }
    }

    @discardableResult
    public func recordExternalImage(_ png: Data, width: Int, height: Int,
                                    source: String,
                                    atMs: Int64 = DurnClipboardTime.msNow()) -> String? {
        guard store.isAvailable else { return nil }
        let allowAutoSync = !isReceivingRemote
        do {
            let relative = try store.savePNG(png, atMs: atMs)
            let text = DurnClipboardMonitor.imageChunkText(
                width: width, height: height, bytes: png.count)
            let chunkID = try store.insertExternal(
                content: text, attachment: relative, source: source, atMs: atMs)
            deliverOnMain { [weak self] in
                guard let self else { return }
                self.refresh()
                self.onChange?()
                if allowAutoSync { self.maybeAutoSyncImage(png, width: width, height: height) }
            }
            return chunkID
        } catch {
            deliverOnMain { [weak self] in self?.lastActionMessage = "图片保存失败：\(error)" }
            return nil
        }
    }

    // MARK: - 列表 / 分页 / 搜索真源

    public var currentUnit: DurnClipboardPageUnit? {
        guard mode == .history, pageModel.units.indices.contains(cursor) else { return nil }
        return pageModel.units[cursor]
    }

    public func refresh(keepingDay: String? = nil, keepingPageNo: Int = 0) {
        let previous = currentUnit
        guard store.isAvailable else {
            items = []
            pageModel = .empty
            totalCount = 0
            listedCount = 0
            cursor = 0
            lastActionMessage = "存储不可用：\(store.openError ?? "未知原因")"
            return
        }
        do {
            let loaded = try store.recentUnique(limit: DurnClipboardConfig.clipboardRecentLimit)
            let total = try store.totalCount()
            items = loaded
            listedCount = loaded.count
            totalCount = total
            pageModel = DurnClipboardPager.build(loaded)
            let day = keepingDay ?? previous?.dayKey
            let page = keepingDay == nil ? (previous?.pageNo ?? 0) : keepingPageNo
            cursor = DurnClipboardPager.resolveCursor(
                pageModel.units, keepDayKey: day, keepingPageNo: page)
        } catch {
            lastActionMessage = "读取失败：\(error)"
        }
    }

    public func performSearch(_ raw: String) {
        searchQuery = raw
        guard DurnClipboardSearchQuery.pattern(raw) != nil else {
            mode = .history
            searchResults = []
            onChange?()
            return
        }
        do {
            searchResults = try store.search(keyword: raw)
            mode = .search
        } catch {
            searchResults = []
            mode = .search
            lastActionMessage = "搜索失败：\(error)"
        }
        onChange?()
    }

    public func clearSearch() {
        searchQuery = ""
        searchResults = []
        mode = .history
        onChange?()
    }

    public func goNewer() {
        guard mode == .history, cursor > 0 else { return }
        cursor -= 1
        onChange?()
    }

    public func goOlder() {
        guard mode == .history, cursor < pageModel.units.count - 1 else { return }
        cursor += 1
        onChange?()
    }

    public func goNewest() {
        guard mode == .history else { return }
        cursor = 0
        onChange?()
    }

    public func jumpToDay(_ dayKey: String) {
        guard mode == .history,
              let index = pageModel.units.firstIndex(where: { $0.dayKey == dayKey }) else { return }
        cursor = index
        onChange?()
    }

    public var visibleRows: [DurnClipboardRow] {
        switch mode {
        case .history:
            guard let unit = currentUnit else { return [] }
            return DurnClipboardPager.pageItems(items, unit: unit).map { item in
                DurnClipboardRow(id: item.id, content: item.content,
                                 preview: item.previewText, caption: item.caption,
                                 isImage: item.isImage, origin: "history")
            }
        case .search:
            return searchResults.map { result in
                DurnClipboardRow(id: result.chunkID, content: result.content,
                                 preview: result.preview, caption: result.caption,
                                 isImage: result.isImage, origin: "search")
            }
        }
    }

    /// Perch ContentView.clipboardHistoryHeader：仅当库中总数大于展示数时才出现后半句。
    public var statsText: String {
        totalCount > listedCount
            ? "共 \(totalCount) 条 · 显示最近 \(listedCount) 条"
            : "共 \(totalCount) 条"
    }

    public var dayTitle: String {
        if mode == .search { return "搜索结果" }
        guard let unit = currentUnit else { return "暂无记录" }
        return DurnClipboardTime.titleDate(unit.dayStartMs)
    }

    /// Perch AppModel.loadClipboardPage：整天桶条数 + 第 p/N 屏。
    /// 搜索态没有「天 / 屏」概念，明确写搜索结果数，不要显示误导性的「暂无记录」。
    public var dayMetaText: String {
        if mode == .search { return "共 \(searchResults.count) 条 · 按更新时间倒序" }
        guard let unit = currentUnit else { return "共 0 条" }
        return unit.pagesInDay > 1
            ? "共 \(unit.dayCount) 条 · 第 \(unit.pageNo + 1)/\(unit.pagesInDay) 屏"
            : "共 \(unit.dayCount) 条"
    }

    public var searchResultCountText: String { "找到 \(searchResults.count) 条匹配结果" }
    public var hasNewer: Bool { mode == .history && cursor > 0 }
    public var hasOlder: Bool { mode == .history && cursor < pageModel.units.count - 1 }

    // MARK: - 行动作（每个都真的改变状态或走真实通道）

    /// 复制：写真实 NSPasteboard + 自我复制标记；monitor 下次 tick 会识别并只更新时间戳。
    @discardableResult
    public func copy(rowAt index: Int,
                     using pasteboard: NSPasteboard = .general) -> Bool {
        let rows = visibleRows
        guard rows.indices.contains(index) else { return false }
        let row = rows[index]
        let item = NSPasteboardItem()
        item.setString(row.content, forType: .string)
        item.setString(row.id, forType: NSPasteboard.PasteboardType(
            DurnClipboardConfig.selfCopyMarkerType))
        pasteboard.clearContents()
        let written = pasteboard.writeObjects([item])
        if written {
            DurnClipboardSession.shared.beginCopy(content: row.content, chunkID: row.id)
        }
        lastActionMessage = written ? "已复制该条记录" : "复制失败"
        onChange?()
        return written
    }

    /// 上屏：走录音笔 / 语音输入共用的真实 IMK 通知，由 DurnInputController 插入宿主输入框。
    @discardableResult
    public func commitToInput(rowAt index: Int) -> Bool {
        let rows = visibleRows
        guard rows.indices.contains(index) else { return false }
        NotificationCenter.default.post(
            name: DurnRecorderActions.sendTextNotification, object: nil,
            userInfo: [DurnRecorderActions.textKey: rows[index].content])
        lastActionMessage = "已发送到当前输入框"
        onChange?()
        return true
    }

    /// 剪贴板同步：复用 DurnSync 已交付的 transferRequest 通道，不新造第二套协议。
    /// 没有在线已配对设备时如实返回 coordinator 的失败说明，绝不假装已送达。
    @discardableResult
    public func sendToPeers(rowAt index: Int) -> String {
        let rows = visibleRows
        guard rows.indices.contains(index) else { return "没有选中记录" }
        guard let coordinator = syncCoordinator else {
            lastActionMessage = "同步协调器未连接"
            onChange?()
            return lastActionMessage
        }
        coordinator.sendText(rows[index].content, scope: .clipboard, note: "剪贴板历史同步")
        lastActionMessage = coordinator.lastMessage
        onChange?()
        return lastActionMessage
    }

    @discardableResult
    public func delete(rowAt index: Int) -> Bool {
        let rows = visibleRows
        guard rows.indices.contains(index) else { return false }
        do {
            let removed = try store.deleteChunk(rows[index].id)
            refresh()
            lastActionMessage = removed ? "已删除该条记录" : "记录不存在"
            onChange?()
            return removed
        } catch {
            lastActionMessage = "删除失败：\(error)"
            return false
        }
    }

    @discardableResult
    public func clearAll() -> Int {
        do {
            let removed = try store.clearAll()
            refresh()
            lastActionMessage = "已清空 \(removed) 条剪贴板历史"
            onChange?()
            return removed
        } catch {
            lastActionMessage = "清空失败：\(error)"
            return 0
        }
    }
}
