import AppKit
import Foundation
import DurnInputService
import DurnPlugins
import DurnProtocol
import DurnSync

// K-032 回归：把 Perch 剪贴板历史的算法边界逐条锁死。
// 与上一版不同，这里全部驱动真实 SQLite / 真实 NSPasteboard / 真实现有同步协调器，
// 不使用任何替身实现或「看起来像」的常量断言。

private func clipTempRoot() -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-clipboard-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func clipCoordinator(_ root: URL) -> LocalSyncCoordinator {
    let syncRoot = root.appendingPathComponent("sync", isDirectory: true)
    return LocalSyncCoordinator(
        identityStore: DeviceIdentityStore(url: syncRoot.appendingPathComponent("identity.json")),
        store: SyncStore(root: syncRoot),
        airTransferCodes: DurnAirTransferCodeStore(
            url: syncRoot.appendingPathComponent("air-transfer-code.json")))
}

private func clipItem(_ id: String, dayOffset: Int = 0, index: Int = 0,
                      content: String? = nil) -> DurnClipboardHistoryItem {
    let today = DurnClipboardTime.dayRangeMs(DurnClipboardTime.msNow()).start
    let ms = today - Int64(dayOffset) * 86_400_000 + Int64(index) * 60_000
    return DurnClipboardHistoryItem(
        id: id, treeID: "tree_\(id)", content: content ?? "内容 \(id)",
        attachment: "", sourceApp: "测试应用",
        createdAtMs: ms, updatedAtMs: ms, lastCopiedMs: nil)
}

private func clipInsert(_ store: DurnClipboardHistoryStore, _ content: String,
                        at ms: Int64, source: String = "单元测试") throws -> String {
    try store.insertExternal(content: content, source: source, atMs: ms)
}

let clipboardHistorySuite = TestSuite(name: "ClipboardHistory", cases: [
    TestCase(name: "perch_algorithm_constants_are_preserved") {
        try expectEqual(DurnClipboardConfig.mergeWindowMs, Int64(60_000), "60 秒聚合窗口")
        try expectEqual(DurnClipboardConfig.minCaptureTextLen, 5, "5 个非空白字符阈值")
        try expectEqual(DurnClipboardConfig.pageSize, 10, "每屏 10 条")
        try expectEqual(DurnClipboardConfig.clipboardRecentLimit, 99, "去重列表上限 99")
        try expectEqual(DurnClipboardConfig.searchLimit, 200, "搜索结果上限 200")
        try expectEqual(DurnClipboardConfig.historyPreviewLimit, 800, "历史行预览 800 字")
        try expectEqual(DurnClipboardConfig.compactPreviewLimit, 20, "搜索预览 20 字")
        try expectEqual(DurnClipboardConfig.selfCopyWindowMs, Int64(3_000), "自我复制窗口 3 秒")
        try expect(DurnClipboardConfig.pollInterval == 0.5, "轮询间隔必须是 0.5 秒")
        try expect(DurnClipboardConfig.searchDebounce == 0.26, "输入即搜防抖 260ms")
    },

    TestCase(name: "capture_filter_and_preview_match_perch") {
        try expectEqual(DurnClipboardCaptureFilter.visibleTextLength(" a\t b\n c "), 3,
                        "可见长度忽略所有空白")
        try expectEqual(DurnClipboardCaptureFilter.isTooShort("abcd"), true, "4 个非空白字符要清理")
        try expectEqual(DurnClipboardCaptureFilter.isTooShort("abcde"), false, "5 个字符保留")
        try expectEqual(DurnClipboardCaptureFilter.isTooShort("a b c d"), true, "空白不能凑数")
        let long = String(repeating: "字", count: 900)
        try expectEqual(clipItem("x", content: long).previewText.count, 800,
                        "历史行只截前 800 字")
        try expectEqual(DurnClipboardPreview.make("第一行\n第二行\r第三行"), "第一行 第二行 第三行",
                        "搜索预览折叠换行")
    },

    TestCase(name: "search_query_escapes_like_wildcards_in_the_right_order") {
        try expectEqual(DurnClipboardSearchQuery.pattern("50%"), "%50\\%%", "% 必须转义")
        try expectEqual(DurnClipboardSearchQuery.pattern("user_"), "%user\\_%", "_ 必须转义")
        try expectEqual(DurnClipboardSearchQuery.pattern("  HELLO  "), "%hello%", "去空格并转小写")
        try expectEqual(DurnClipboardSearchQuery.pattern("a\\b"), "%a\\\\b%", "反斜杠先转义")
        try expectEqual(DurnClipboardSearchQuery.pattern(""), nil, "空词不查")
        try expectEqual(DurnClipboardSearchQuery.pattern("   \n "), nil, "纯空白不查")
    },

    TestCase(name: "sensitive_clipboard_types_and_capture_decision") {
        try expect(DurnClipboardSensitiveTypes.isSensitive(["public.utf8-plain-text",
                                                            "org.nspasteboard.ConcealedType"]),
                   "密码管理器类型必须被过滤")
        try expect(DurnClipboardSensitiveTypes.isSensitive(["com.agilebits.onepassword4"]),
                   "1Password 类型必须被过滤")
        try expect(!DurnClipboardSensitiveTypes.isSensitive(["public.utf8-plain-text"]),
                   "普通文本不能误判为敏感")
        try expectEqual(DurnClipboardCapturePolicy.decide(text: "正常文本", hasImage: false),
                        .text("正常文本"), "纯文本按文本记录")
        try expectEqual(DurnClipboardCapturePolicy.decide(text: "a.png", hasImage: true),
                        .image, "图片路径 + 图片数据按图片记录")
        try expectEqual(DurnClipboardCapturePolicy.decide(text: "一段说明文字", hasImage: true),
                        .text("一段说明文字"), "有图片但文本不像路径时仍按文本")
        try expectEqual(DurnClipboardCapturePolicy.decide(text: nil, hasImage: false), .ignore)
        try expect(DurnClipboardCapturePolicy.looksLikeURLOrPath("https://a.com/x.png"),
                   "https 图片 URL")
        try expect(!DurnClipboardCapturePolicy.looksLikeURLOrPath("一段带空格的话 a.png"),
                   "带空格的正文不能当路径")
    },

    TestCase(name: "day_range_contains_timestamp_and_is_one_day_long") {
        let now = DurnClipboardTime.msNow()
        for candidate in [now, now - 86_400_000, now - 3_600_000] {
            let range = DurnClipboardTime.dayRangeMs(candidate)
            try expect(candidate >= range.start && candidate < range.end,
                       "时间戳必须落在自己的天区间内")
            try expectEqual(range.end - range.start, Int64(86_400_000), "日界长度 86,400,000ms")
        }
        let range = DurnClipboardTime.dayRangeMs(now)
        try expect(DurnClipboardTime.isSameDay(now, range.start + 1000), "同一天判断")
        try expect(!DurnClipboardTime.isSameDay(now, now - 86_400_000), "跨天判断")
    },

    TestCase(name: "pager_page_boundaries_9_10_11_15_and_gap_days") {
        for (count, pages) in [(9, 1), (10, 1), (11, 2), (15, 2), (99, 10)] {
            let items = (0..<count).map { clipItem("i\($0)", index: $0) }
                .sorted { $0.updatedAtMs > $1.updatedAtMs }
            let model = DurnClipboardPager.build(items)
            try expectEqual(model.units.count, pages, "\(count) 条应分成 \(pages) 屏")
            try expectEqual(model.units.reduce(0) { $0 + $1.count }, count, "每屏条数之和")
        }
        // 今天 + 前天：中间空天不补桶。
        let gapped = [clipItem("a", dayOffset: 0, index: 2),
                      clipItem("b", dayOffset: 0, index: 1),
                      clipItem("c", dayOffset: 3, index: 2),
                      clipItem("d", dayOffset: 3, index: 1)]
        let model = DurnClipboardPager.build(gapped)
        try expectEqual(model.dayJumps.count, 2, "不补空天")
        try expectEqual(DurnClipboardPager.build([]).units.count, 0, "空数据无屏")
    },

    TestCase(name: "pager_99_items_reproduce_reference_10_of_10_screens") {
        let items = (0..<99).map { clipItem("p\($0)", index: 98 - $0) }
        let model = DurnClipboardPager.build(items)
        try expectEqual(model.units.count, 10, "99 条 / 每屏 10 = 10 屏")
        let last = model.units[9]
        try expectEqual(last.count, 9, "最后一屏只有 9 条")
        try expectEqual(last.pageNo, 9, "0 基页码")
        try expectEqual(last.pagesInDay, 10)
        let rows = DurnClipboardPager.pageItems(items, unit: last)
        try expectEqual(rows.count, 9, "内存切片必须给出 9 行")
        try expectEqual(rows.first?.id, "p90", "切片起点是 globalOffset=90")
    },

    TestCase(name: "pager_cursor_four_level_fallback") {
        let items = (0..<25).map { clipItem("c\($0)", dayOffset: 0, index: 24 - $0) }
            + (0..<5).map { clipItem("y\($0)", dayOffset: 1, index: 4 - $0) }
        let model = DurnClipboardPager.build(items)
        try expectEqual(model.units.count, 4, "今天 3 屏 + 昨天 1 屏")
        let today = model.units[0].dayKey
        let yesterday = model.units[3].dayKey
        try expectEqual(DurnClipboardPager.resolveCursor(model.units, keepDayKey: today,
                                                         keepingPageNo: 1), 1, "精确命中第 2 屏")
        try expectEqual(DurnClipboardPager.resolveCursor(model.units, keepDayKey: today,
                                                         keepingPageNo: 9), 2, "页码消失回退当天最后一屏")
        try expectEqual(DurnClipboardPager.resolveCursor(model.units, keepDayKey: "1999-01-01",
                                                         keepingPageNo: 0), 3, "目标天更老回退最老一屏")
        try expectEqual(DurnClipboardPager.resolveCursor(model.units, keepDayKey: "9999-12-31",
                                                         keepingPageNo: 0), 0, "目标天更新回退首屏")
        try expectEqual(DurnClipboardPager.resolveCursor(model.units, keepDayKey: nil,
                                                         keepingPageNo: 2), 0, "无 day 回第 0 屏")
        try expectEqual(DurnClipboardPager.resolveCursor([], keepDayKey: yesterday,
                                                         keepingPageNo: 0), 0, "空数据回第 0 屏")
    },

    TestCase(name: "store_60s_merge_and_new_tree_after_window") {
        let store = DurnClipboardHistoryStore(root: clipTempRoot())
        try expect(store.isAvailable, "隔离临时库必须可写")
        let base = DurnClipboardTime.dayRangeMs(DurnClipboardTime.msNow()).start + 61_000
        let a = try clipInsert(store, "第一条连续复制的内容", at: base)
        let b = try clipInsert(store, "第二条连续复制的内容", at: base + 30_000)
        let c = try clipInsert(store, "间隔一分多钟之后的内容", at: base + 121_000)
        let treeA = try store.chunkInfo(a)?.treeID
        let treeB = try store.chunkInfo(b)?.treeID
        let treeC = try store.chunkInfo(c)?.treeID
        try expectEqual(treeA, treeB, "60 秒内的复制必须并入同一棵 maintree")
        try expect(treeC != treeA, "超过 60 秒必须新建树")
        try expectEqual(try store.treeCount(), 2, "共 2 棵树")
        try expectEqual(try store.totalCount(), 3, "共 3 个分段")
    },

    TestCase(name: "store_self_copy_updates_timestamp_without_adding_a_row") {
        let store = DurnClipboardHistoryStore(root: clipTempRoot())
        let base = DurnClipboardTime.dayRangeMs(DurnClipboardTime.msNow()).start + 61_000
        let id = try clipInsert(store, "这条内容会被再次复制", at: base)
        try expectEqual(try store.totalCount(), 1)
        let updated = try store.performSelfCopy(chunkID: id, atMs: base + 5_000)
        try expect(updated, "自我复制必须命中已有分段")
        try expectEqual(try store.totalCount(), 1, "绝不能新增历史条目")
        let item = try store.recentUnique().first
        try expectEqual(item?.id, id)
        try expectEqual(item?.lastCopiedMs, base + 5_000, "last_copied_at 必须写入")
        try expectEqual(item?.updatedAtMs, base + 5_000, "updated_at 必须推进，使该条排到最前")
        try expect(!(try store.performSelfCopy(chunkID: "不存在的ID")), "不存在的分段返回 false")
    },

    TestCase(name: "center_cleans_up_too_short_copies_like_perch") {
        let root = clipTempRoot()
        let store = DurnClipboardHistoryStore(root: root)
        let center = DurnClipboardHistoryCenter(root: root, syncCoordinator: clipCoordinator(root))
        try expectEqual(center.recordExternalText("abcd", source: "测试"), nil,
                        "4 个非空白字符先入库再撤销")
        try expectEqual(try store.totalCount(), 0, "过短复制不能留在库里")
        try expect(center.recordExternalText("abcde 有效内容", source: "测试") != nil,
                   "5 个以上字符必须入库")
        try expectEqual(try store.totalCount(), 1)
    },

    TestCase(name: "store_recent_unique_dedupes_but_total_counts_every_row") {
        let store = DurnClipboardHistoryStore(root: clipTempRoot())
        let base = DurnClipboardTime.dayRangeMs(DurnClipboardTime.msNow()).start + 61_000
        _ = try clipInsert(store, "重复内容 A", at: base)
        _ = try clipInsert(store, "独立内容 B", at: base + 61_000)
        _ = try clipInsert(store, "重复内容 A", at: base + 122_000)
        _ = try clipInsert(store, "独立内容 C", at: base + 183_000)
        _ = try clipInsert(store, "重复内容 A", at: base + 244_000)
        let recent = try store.recentUnique()
        try expectEqual(recent.count, 3, "按内容全文去重后 3 条")
        try expectEqual(try store.totalCount(), 5, "库中原始行数不删")
        try expectEqual(Set(recent.map(\.dedupeKey)).count, 3, "dedupeKey 唯一")
        try expectEqual(recent.first?.content, "重复内容 A", "保留最近一次出现")
        try expectEqual(try store.recentUnique(limit: 2).count, 2, "limit 生效")
        try expectEqual(try store.recentUnique(limit: 0).count, 0, "limit<=0 返回空")
    },

    TestCase(name: "store_search_escapes_wildcards_and_is_case_insensitive") {
        let store = DurnClipboardHistoryStore(root: clipTempRoot())
        let base = DurnClipboardTime.dayRangeMs(DurnClipboardTime.msNow()).start + 61_000
        let samples = ["项目周报 50% 完成度", "无通配符的普通文本",
                       "user_id 是主键", "userid 是另一个字段", "HELLO World 大小写"]
        for (index, text) in samples.enumerated() {
            _ = try clipInsert(store, text, at: base + Int64(index) * 61_000)
        }
        let percent = try store.search(keyword: "50%")
        try expectEqual(percent.count, 1, "% 必须按字面量匹配，不能命中全部")
        let underscore = try store.search(keyword: "user_")
        try expectEqual(underscore.count, 1, "_ 必须按字面量匹配")
        try expectEqual(underscore.first?.content, "user_id 是主键")
        try expectEqual(try store.search(keyword: "hello").count, 1, "大小写不敏感")
        try expectEqual(try store.search(keyword: "HeLLo").count, 1)
        try expectEqual(try store.search(keyword: "").count, 0, "空关键词返回空")
        try expectEqual(try store.search(keyword: "  \n ").count, 0, "纯空白返回空")
        try expectEqual(try store.search(keyword: "没有的内容").count, 0)
    },

    TestCase(name: "store_search_has_hard_200_limit") {
        let store = DurnClipboardHistoryStore(root: clipTempRoot())
        let base = DurnClipboardTime.dayRangeMs(DurnClipboardTime.msNow()).start + 61_000
        for index in 0..<205 {
            _ = try clipInsert(store, "limitprobe 第 \(index) 条", at: base + Int64(index))
        }
        try expectEqual(try store.totalCount(), 205, "库里全量保存")
        try expectEqual(try store.search(keyword: "limitprobe").count, 200, "搜索硬上限 200")
        try expectEqual(try store.recentUnique().count, 99, "列表只取最近 99 条")
    },

    TestCase(name: "store_clear_all_and_delete_last_chunk_removes_tree") {
        let store = DurnClipboardHistoryStore(root: clipTempRoot())
        let base = DurnClipboardTime.dayRangeMs(DurnClipboardTime.msNow()).start + 61_000
        let first = try clipInsert(store, "第一条待删除的记录", at: base)
        let second = try clipInsert(store, "第二条待清空的记录", at: base + 61_000)
        try expectEqual(try store.treeCount(), 2)
        try expect(try store.deleteChunk(first), "删除分段成功")
        try expectEqual(try store.treeCount(), 1, "最后一个分段被删时整树一并删除")
        try expectEqual(try store.totalCount(), 1)
        try expectEqual(try store.clearAll(), 1, "clearAll 返回真实删掉的行数")
        try expectEqual(try store.totalCount(), 0)
        try expectEqual(try store.treeCount(), 0)
        try expectEqual(try store.recentUnique().count, 0)
        try expectEqual(try store.fullContent(chunkID: second), nil, "清空后读不到旧内容")
    },

    TestCase(name: "image_attachment_path_and_path_traversal_guard") {
        let root = clipTempRoot()
        let store = DurnClipboardHistoryStore(root: root)
        let attachment = try store.savePNG(Data([0x89, 0x50, 0x4E, 0x47]), atMs: 1_700_000_000_000)
        try expect(attachment.hasPrefix("images/"), "入库只存相对路径")
        try expect(attachment.hasSuffix(".png"), "PNG 后缀")
        let file = root.appendingPathComponent(attachment)
        try expect(FileManager.default.fileExists(atPath: file.path), "附件真实落盘")
        let base = DurnClipboardTime.dayRangeMs(DurnClipboardTime.msNow()).start + 61_000
        let id = try store.insertExternal(content: "[图片] 2×2", attachment: attachment,
                                          source: "测试", atMs: base)
        let item = try store.recentUnique().first
        try expect(item?.isImage == true, "有附件即 isImage")
        try expectEqual(item?.dedupeKey, attachment, "图片按附件路径去重")
        // 路径穿越必须被拒绝：在 root 外放一个文件，删除时不能碰到它。
        let outside = root.appendingPathComponent("do-not-delete.txt")
        try Data("keep".utf8).write(to: outside)
        store.removeAttachmentIfExists("../do-not-delete.txt")
        try expect(FileManager.default.fileExists(atPath: outside.path), "路径穿越不能删文件")
        try expect(try store.deleteChunk(id), "删除图片记录")
        try expect(!FileManager.default.fileExists(atPath: file.path), "合法附件应被删除")
    },

    TestCase(name: "center_stats_pagination_and_search_are_real") {
        let root = clipTempRoot()
        let store = DurnClipboardHistoryStore(root: root)
        let today = DurnClipboardTime.dayRangeMs(DurnClipboardTime.msNow()).start
        for index in 0..<14 {
            _ = try clipInsert(store, "今天第 \(index) 条历史内容", at: today + 61_000 + Int64(index) * 61_000)
        }
        _ = try clipInsert(store, "今天的重复内容", at: today + 900_000)
        _ = try clipInsert(store, "今天的重复内容", at: today + 961_000)
        let center = DurnClipboardHistoryCenter(root: root, syncCoordinator: clipCoordinator(root))
        try expectEqual(center.totalCount, 16, "库中原始 16 行")
        try expectEqual(center.listedCount, 15, "去重后 15 条")
        try expectEqual(center.statsText, "共 16 条 · 显示最近 15 条", "Perch 统计文案公式")
        try expectEqual(center.visibleRows.count, 10, "第一屏 10 行")
        try expectEqual(center.dayMetaText, "共 15 条 · 第 1/2 屏")
        try expect(!center.hasNewer && center.hasOlder, "第一屏只有较旧")
        center.goOlder()
        try expectEqual(center.visibleRows.count, 5, "第二屏 5 行")
        try expect(!center.hasOlder, "最后一屏没有较旧")
        center.goNewer()
        try expectEqual(center.visibleRows.count, 10)
        center.performSearch("第 3 条")
        try expectEqual(center.mode, .search)
        try expectEqual(center.visibleRows.count, 1, "搜索命中 1 条")
        try expectEqual(center.dayMetaText, "共 1 条 · 按更新时间倒序")
        center.clearSearch()
        try expectEqual(center.mode, .history)
        try expectEqual(center.visibleRows.count, 10, "返回历史不丢分页")
        try expectEqual(center.clearAll(), 16, "清空真实返回行数")
        try expectEqual(center.totalCount, 0)
        try expectEqual(center.statsText, "共 0 条")
    },

    TestCase(name: "center_copy_commit_and_send_use_real_channels") {
        let root = clipTempRoot()
        let store = DurnClipboardHistoryStore(root: root)
        let base = DurnClipboardTime.dayRangeMs(DurnClipboardTime.msNow()).start + 61_000
        _ = try clipInsert(store, "需要被复制上屏发送的正文", at: base)
        let center = DurnClipboardHistoryCenter(root: root, syncCoordinator: clipCoordinator(root))
        let expected = center.visibleRows[0].content
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(
            "com.durn.test.clipboard.\(UUID().uuidString)"))
        try expect(center.copy(rowAt: 0, using: pasteboard), "复制必须真的写粘贴板")
        try expectEqual(pasteboard.string(forType: .string), expected, "内容完整不截断")
        try expectEqual(pasteboard.string(forType: NSPasteboard.PasteboardType(
            DurnClipboardConfig.selfCopyMarkerType)), center.visibleRows[0].id,
                        "自我复制标记必须带上 chunk id")
        try expectEqual(try store.totalCount(), 1, "复制动作本身不新增历史条目")
        try expect(!center.copy(rowAt: 99, using: pasteboard), "越界索引必须失败")

        var observed = ""
        var observer: NSObjectProtocol?
        observer = NotificationCenter.default.addObserver(
            forName: DurnRecorderActions.sendTextNotification, object: nil, queue: nil) { note in
            observed = note.userInfo?[DurnRecorderActions.textKey] as? String ?? ""
        }
        try expect(center.commitToInput(rowAt: 0), "上屏动作必须发出通知")
        if let observer { NotificationCenter.default.removeObserver(observer) }
        try expectEqual(observed, expected, "上屏内容交给 IMK 控制器")

        let sendResult = center.sendToPeers(rowAt: 0)
        try expect(sendResult.contains("没有在线的已配对设备"),
                   "没有配对设备时必须如实回报，不能假装送达")
    },

    TestCase(name: "center_capture_config_persists_and_manual_pause_is_respected") {
        let root = clipTempRoot()
        let first = DurnClipboardHistoryCenter(root: root)
        try expect(!first.captureEnabled, "默认不自动采集")
        try expect(!first.monitorIsRunning, "默认轮询未启动")
        first.authorizeFromMenuOpen()
        try expect(first.captureEnabled, "首次打开窗口视为一次明确授权")
        try expect(first.monitorIsRunning, "授权后 0.5s 轮询真的启动")
        first.setCaptureEnabled(false)
        try expect(!first.monitorIsRunning, "暂停后轮询真的停止")

        let second = DurnClipboardHistoryCenter(root: root)
        try expect(second.captureConfig.configured, "选择必须持久化")
        try expect(!second.captureEnabled, "重新初始化不能偷偷恢复采集")
        second.authorizeFromMenuOpen()
        try expect(!second.monitorIsRunning, "用户已明确暂停过，重开窗口也不能恢复")
    },

    TestCase(name: "clipboard_session_self_copy_window_and_pending") {
        let session = DurnClipboardSession()
        session.beginCopy(content: "一段自我复制的文本", chunkID: "chunk_1")
        try expectEqual(session.takePending(content: "一段自我复制的文本"), .chunk("chunk_1"),
                        "3 秒内内容一致判为自我复制")
        try expectEqual(session.takePending(content: "一段自我复制的文本"), nil, "pending 只能消费一次")
        session.beginCopy(content: "内容不一致", chunkID: "chunk_2")
        try expectEqual(session.takePending(content: "别的内容"), nil, "内容不一致不判为自我复制")
        try expect(session.hasPending, "失败的匹配不能清掉 pending")
        // 用负窗口做确定性过期：判定是 Δt > windowMs，0 窗口在同一毫秒内
        // 仍算「未过期」，让测试依赖时钟前进会变成偶发红测。
        session.windowMs = -1
        session.expirePendingIfNeeded()
        try expect(!session.hasPending, "过期 pending 必须清理")
        session.windowMs = DurnClipboardConfig.selfCopyWindowMs
        session.beginIgnoredCopy(content: "整段复制")
        try expectEqual(session.takePending(content: "整段复制"), .ignored)
    },

    TestCase(name: "menu_has_one_clipboard_history_entry_with_real_action") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        func count(_ title: String, in items: [NSMenuItem]) -> Int {
            items.reduce(0) { total, item in
                total + (item.title == title ? 1 : 0)
                    + (item.submenu.map { count(title, in: $0.items) } ?? 0)
            }
        }
        // K-041 后入口在「插件管理…」子菜单里；取入口也要递归，否则是假阴性。
        func find(_ title: String, in items: [NSMenuItem]) -> NSMenuItem? {
            for item in items {
                if item.title == title { return item }
                if let sub = item.submenu, let found = find(title, in: sub.items) { return found }
            }
            return nil
        }
        try expectEqual(count("剪贴板历史…", in: menu.items), 1, "K-026 去重口径：入口唯一")
        guard let entry = find("剪贴板历史…", in: menu.items) else {
            try expect(false, "缺少剪贴板历史入口")
            return
        }
        try expect(entry.isEnabled, "入口必须可点击")
        try expectEqual(entry.action, #selector(DurnMenuActions.openClipboardHistory),
                        "必须指向真实动作")
        try expectEqual(DurnBuiltInPlugins.descriptor(id: "clipboard")?.entryHint.contains("剪贴板历史…"),
                        true, "插件描述也要指向真实入口，不写空话")
    }
])
