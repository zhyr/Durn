import AppKit
import Foundation
import DurnProtocol
import DurnSync

// K-032 自检：不读真机剪贴板历史、不启动 Bonjour / socket、不伪造列表数据。
// 全部断言走隔离临时目录下的真实 SQLite + 真实 AppKit 窗口 + 真实 NSPasteboard。
public struct DurnClipboardHistoryDiagnosticsReport: Codable, Equatable {
    public var page: String
    public var windowMapped: Bool
    public var screenshotSource: String
    public var screenshotUsable: Bool
    public var searchPage: String
    public var searchScreenshotSource: String
    public var searchScreenshotUsable: Bool

    public var statsText: String
    public var totalCount: Int
    public var listedCount: Int
    public var dayJumpCount: Int
    public var firstPageRows: Int
    public var firstPageMeta: String
    public var secondPageRows: Int
    public var secondPageMeta: String
    public var lastPageRows: Int

    public var searchCounts: [String: Int]
    public var wildcardEscaped: Bool
    public var underscoreEscaped: Bool
    public var caseInsensitive: Bool
    public var emptyKeywordIsEmpty: Bool

    public var copyWorked: Bool
    public var selfCopyMarkerPresent: Bool
    public var selfCopyDoesNotAddRow: Bool
    public var commitNotificationWorked: Bool
    public var sendResultHonest: Bool
    public var sendResult: String
    public var clearRemoved: Int
    public var afterClearTotal: Int
    public var menuHasSingleEntry: Bool
    public var clearRequiresConfirmation: Bool
    public var captureToggleWorks: Bool
    public var actionButtons: [String]
    public var healthy: Bool
}

public enum DurnClipboardHistoryDiagnostics {
    public static func probe(screenshotPath: String? = nil,
                             searchScreenshotPath: String? = nil) -> DurnClipboardHistoryDiagnosticsReport {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-clipboard-diag-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let store = DurnClipboardHistoryStore(root: root)
        seed(store)

        let syncRoot = root.appendingPathComponent("sync", isDirectory: true)
        let coordinator = LocalSyncCoordinator(
            identityStore: DeviceIdentityStore(url: syncRoot.appendingPathComponent("identity.json")),
            store: SyncStore(root: syncRoot),
            airTransferCodes: DurnAirTransferCodeStore(
                url: syncRoot.appendingPathComponent("air-transfer-code.json")))
        let center = DurnClipboardHistoryCenter(root: root, syncCoordinator: coordinator)
        let controller = DurnClipboardHistoryWindowController(center: center)
        controller.showForDiagnostics()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        // 界面 1：历史列表（今天 14 条 / 昨天 3 条，库里另有 3 条重复内容）。
        let first = controller.stateForDiagnostics()
        let listCapture = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let screenshotPath {
            _ = DurnWindowCapture.writePNG(listCapture.image, to: screenshotPath)
        }

        controller.goOlderForDiagnostics()
        let second = controller.stateForDiagnostics()
        controller.goOlderForDiagnostics()
        let last = controller.stateForDiagnostics()
        controller.goNewerForDiagnostics()
        controller.goNewerForDiagnostics()
        let backToFirst = controller.stateForDiagnostics()

        // 界面 2：搜索结果页（输入即搜 / 立即搜索共用同一真源）。
        controller.applySearchForDiagnostics("50%")
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let searchState = controller.stateForDiagnostics()
        let searchCapture = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let searchScreenshotPath {
            _ = DurnWindowCapture.writePNG(searchCapture.image, to: searchScreenshotPath)
        }

        // 搜索边界：LIKE 通配符转义、大小写、空关键词、200 上限语义。
        func count(_ query: String) -> Int {
            center.performSearch(query)
            return center.searchResults.count
        }
        let percentHits = count("50%")
        let underscoreHits = count("user_")
        center.performSearch("user_")
        let underscoreAllAreLiteral = center.searchResults.allSatisfy {
            $0.content.contains("user_id") && !$0.content.contains("userid 不是")
        }
        let helloHits = count("HELLO")
        let blankHits = count("   ") + count("")
        let searchCounts = [
            "50%": percentHits,
            "user_": underscoreHits,
            "HELLO": helloHits,
            "blank": blankHits
        ]
        controller.applySearchForDiagnostics("")

        // 行动作：真实隔离粘贴板、真实通知、真实同步协调器（无配对设备时如实失败）。
        let expectedText = center.visibleRows.first?.content ?? ""
        let expectedID = center.visibleRows.first?.id ?? ""
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(
            "com.durn.diag.clipboard.\(UUID().uuidString)"))
        let copied = controller.copyRowForDiagnostics(0, using: pasteboard)
        let pasteboardText = pasteboard.string(forType: .string) ?? ""
        let marker = pasteboard.string(forType: NSPasteboard.PasteboardType(
            DurnClipboardConfig.selfCopyMarkerType)) ?? ""
        let copyWorked = copied && !expectedText.isEmpty && pasteboardText == expectedText
        let markerWorked = marker == expectedID && !marker.isEmpty

        // 自我复制只更新时间戳：真实 performSelfCopy 之后库中行数不变，且写入 last_copied_at。
        let beforeSelfCopy = (try? store.totalCount()) ?? -1
        _ = try? store.performSelfCopy(chunkID: expectedID)
        let afterSelfCopy = (try? store.totalCount()) ?? -2
        let selfCopyDoesNotAddRow = beforeSelfCopy == afterSelfCopy && beforeSelfCopy > 0

        var observedCommit = ""
        var observer: NSObjectProtocol?
        observer = NotificationCenter.default.addObserver(
            forName: DurnRecorderActions.sendTextNotification, object: nil, queue: nil) { note in
            observedCommit = note.userInfo?[DurnRecorderActions.textKey] as? String ?? ""
        }
        let commitPosted = controller.commitRowForDiagnostics(0)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        let commitWorked = commitPosted && observedCommit == expectedText

        let sendResult = controller.sendRowForDiagnostics(0)
        // 隔离 coordinator 没有任何已配对在线设备：诚实回报，绝不假装送达。
        let sendHonest = sendResult.contains("没有在线的已配对设备")

        // 采集开关：真的启动 / 停止 0.5s 轮询（不放进 RunLoop，避免采集真机剪贴板）。
        controller.setCaptureForDiagnostics(true)
        let captureOn = controller.stateForDiagnostics().monitorRunning
        controller.setCaptureForDiagnostics(false)
        let captureOff = !controller.stateForDiagnostics().monitorRunning

        let clearRemoved = controller.clearAllForDiagnostics()
        controller.refreshForDiagnostics()
        let afterClear = controller.stateForDiagnostics()

        let menuOK = menuEntryIsUnique()
        let requiredActions = ["清空", "返回", "搜索", "刷新", "较新", "较旧", "复制", "上屏", "发送"]
        let actionsPresent = requiredActions.allSatisfy { first.actionButtons.contains($0) }

        let healthy =
            listCapture.windowMapped && listCapture.isUsable
            && searchCapture.isUsable
            && first.page == "history" && searchState.page == "search"
            && first.statsText == "共 20 条 · 显示最近 17 条"
            && first.totalCount == 20 && first.listedCount == 17
            && first.dayJumpCount == 2
            && first.visibleRowCount == 10
            && first.dayMetaText == "共 14 条 · 第 1/2 屏"
            && !first.hasNewer && first.hasOlder
            && second.visibleRowCount == 4
            && second.dayMetaText == "共 14 条 · 第 2/2 屏"
            && last.visibleRowCount == 3 && !last.hasOlder
            && backToFirst.visibleRowCount == 10
            && searchState.visibleRowCount == percentHits
            && percentHits == 2 && underscoreHits == 2 && underscoreAllAreLiteral
            && helloHits == 1 && blankHits == 0
            && copyWorked && markerWorked && selfCopyDoesNotAddRow && commitWorked
            && sendHonest && captureOn && captureOff
            && clearRemoved == 20 && afterClear.totalCount == 0
            && afterClear.listedCount == 0 && afterClear.visibleRowCount == 0
            && menuOK && actionsPresent
            && first.clearRequiresConfirmation && first.storageHealthy

        return DurnClipboardHistoryDiagnosticsReport(
            page: first.page,
            windowMapped: listCapture.windowMapped,
            screenshotSource: listCapture.source,
            screenshotUsable: listCapture.isUsable,
            searchPage: searchState.page,
            searchScreenshotSource: searchCapture.source,
            searchScreenshotUsable: searchCapture.isUsable,
            statsText: first.statsText,
            totalCount: first.totalCount,
            listedCount: first.listedCount,
            dayJumpCount: first.dayJumpCount,
            firstPageRows: first.visibleRowCount,
            firstPageMeta: first.dayMetaText,
            secondPageRows: second.visibleRowCount,
            secondPageMeta: second.dayMetaText,
            lastPageRows: last.visibleRowCount,
            searchCounts: searchCounts,
            wildcardEscaped: percentHits == 2 && percentHits < 20,
            underscoreEscaped: underscoreHits == 2 && underscoreAllAreLiteral,
            caseInsensitive: helloHits == 1,
            emptyKeywordIsEmpty: blankHits == 0,
            copyWorked: copyWorked,
            selfCopyMarkerPresent: markerWorked,
            selfCopyDoesNotAddRow: selfCopyDoesNotAddRow,
            commitNotificationWorked: commitWorked,
            sendResultHonest: sendHonest,
            sendResult: sendResult,
            clearRemoved: clearRemoved,
            afterClearTotal: afterClear.totalCount,
            menuHasSingleEntry: menuOK,
            clearRequiresConfirmation: first.clearRequiresConfirmation,
            captureToggleWorks: captureOn && captureOff,
            actionButtons: first.actionButtons,
            healthy: healthy
        )
    }

    /// 20 条真实 chunk：昨天 3 条 + 今天 14 条 + 今天重复 3 条。
    /// 预期去重后展示 17 条，按天分成 2 个桶 / 3 屏（10 + 4 + 3）。
    private static func seed(_ store: DurnClipboardHistoryStore) {
        let now = DurnClipboardTime.msNow()
        let today = DurnClipboardTime.dayRangeMs(now)
        let yesterday = DurnClipboardTime.dayRangeMs(today.start - 3_600_000)

        let todayTexts = [
            "今天天气很好我们去公园散步",
            "项目周报 50% 完成度",
            "user_id 是数据库主键",
            "userid 不是同一个字段",
            "Hello World 大小写混合",
            "启椟 Durn 输入法候选窗",
            "https://example.com/report.png",
            "剪贴板历史按内容去重",
            "Perch 保存机制 maintree 与 chunk",
            "LIKE 通配符转义 percent 与 underscore",
            "本地同步不上传云端",
            "0.5 秒轮询与 260 毫秒防抖",
            "每屏十条按天分桶",
            "最近九十九条之外仍可搜索"
        ]
        let yesterdayTexts = [
            "昨天的会议纪要已经归档",
            "昨天复制的第二段文本内容",
            "昨天复制的第三段文本内容"
        ]
        let duplicates = [todayTexts[0], todayTexts[1], todayTexts[2]]

        func insert(_ content: String, at ms: Int64) {
            _ = try? store.insertExternal(content: content, source: "诊断种子", atMs: ms)
        }
        var t = yesterday.start + 61_000
        for text in yesterdayTexts { insert(text, at: t); t += 61_000 }
        t = today.start + 61_000
        for text in todayTexts { insert(text, at: t); t += 61_000 }
        for text in duplicates { insert(text, at: t); t += 61_000 }
    }

    private static func menuEntryIsUnique() -> Bool {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        func count(_ title: String, in items: [NSMenuItem]) -> Int {
            items.reduce(0) { total, item in
                total + (item.title == title ? 1 : 0)
                    + (item.submenu.map { count(title, in: $0.items) } ?? 0)
            }
        }
        guard count("剪贴板历史…", in: menu.items) == 1 else { return false }
        // K-041 把功能项收进「插件管理」子菜单后，入口已不在顶层；
        // 必须递归查找，否则唯一性数到 1 却取不到 item，产生假阴性。
        func find(_ title: String, in items: [NSMenuItem]) -> NSMenuItem? {
            for item in items {
                if item.title == title { return item }
                if let submenu = item.submenu,
                   let found = find(title, in: submenu.items) { return found }
            }
            return nil
        }
        guard let entry = find("剪贴板历史…", in: menu.items) else { return false }
        return entry.action == #selector(DurnMenuActions.openClipboardHistory(_:))
            && entry.isEnabled
    }
}
