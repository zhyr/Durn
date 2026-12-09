import AppKit
import Foundation
import DurnCore
import DurnInputService
import DurnProtocol

/// 录音笔 + 候选窗拖拽定位的真实性回归（K-027 / K-028）。
/// 只驱动真实文件读写与真实系统能力探测，不 mock 出一个「看起来能用」的界面。
private func temporaryRecorderStore() -> (DurnRecorderStore, URL) {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-recorder-\(UUID().uuidString)", isDirectory: true)
    return (DurnRecorderStore(rootURL: url), url)
}

let recorderSuite = TestSuite(name: "Recorder", cases: [
    TestCase(name: "notes_are_really_persisted_and_editable") {
        let (store, root) = temporaryRecorderStore()
        defer { try? FileManager.default.removeItem(at: root) }
        var note = DurnRecorderNote(id: "n1", title: "录音笔记 A", duration: 63,
                                    audioFileName: "n1.caf", transcript: "第一段转写",
                                    asrStatus: "onDevice")
        let inserted = store.insert(note)
        try expectEqual(inserted.count, 1)
        try expect(FileManager.default.fileExists(atPath: store.notesURL.path),
                   "notes.json must be written to disk")
        var loaded = store.load()
        try expectEqual(loaded.first?.transcript, "第一段转写")

        // 编辑修改必须落盘，不是只改内存里的字符串。
        _ = store.setTranscript(id: "n1", text: "用户改过的文本")
        loaded = DurnRecorderStore(rootURL: root).load()
        try expectEqual(loaded.first?.transcript, "用户改过的文本")
        try expectEqual(loaded.first?.asrStatus, "onDevice")

        // 清空必须真的写空串；再插入第二条仍能按时间倒序读回。
        _ = store.clearTranscript(id: "n1")
        try expectEqual(DurnRecorderStore(rootURL: root).load().first?.transcript, "")
        note = DurnRecorderNote(id: "n2", title: "录音笔记 B", createdAt: Date().timeIntervalSince1970 + 10)
        let two = store.insert(note)
        try expectEqual(two.count, 2)
        try expectEqual(two.first?.id, "n2", "newest note must be first")
    },

    TestCase(name: "note_subtitle_and_summary_are_honest") {
        let note = DurnRecorderNote(id: "x", duration: 63, audioFileName: "x.caf",
                                    transcript: "abc", asrStatus: "unavailable")
        try expect(note.subtitle.contains("01:03"), "clock must reflect real duration")
        try expect(note.subtitle.contains("仅音频"), "unavailable ASR must not claim transcription")
        let onDevice = DurnRecorderNote(id: "y", duration: 3, asrStatus: "onDevice")
        try expect(onDevice.subtitle.contains("本机转写"), "on-device result must be labelled")
        try expect(DurnRecorderStore.summary([note, onDevice]).contains("|"),
                   "summary must stay text-only, no audio bytes")
    },

    TestCase(name: "capability_gates_recording_and_transcription") {
        let base = DurnRecorderCapability(
            microphoneStatus: "已授权", microphoneAuthorized: true,
            speechStatus: "已授权", speechAuthorized: true,
            inputDeviceNames: ["MacBook Pro麦克风"], onDeviceASRAvailable: true,
            asrLocaleAvailable: true, storageWritable: true)
        try expect(base.canRecord, "all green → can record")
        try expect(base.canTranscribe, "on-device ASR ready → can transcribe")
        try expectEqual(base.blockingReason, "")
        try expect(base.transcriptionNotice.contains("不联网"), "must state no network")
        try expectEqual(base.checklist.count, 4, "four real checks")

        var denied = base
        denied.microphoneAuthorized = false
        denied.microphoneStatus = "已拒绝，请到系统设置开启"
        try expect(!denied.canRecord, "denied microphone must block recording")
        try expect(denied.blockingReason.contains("麦克风"), "reason must be specific")

        var noModel = base
        noModel.onDeviceASRAvailable = false
        try expect(noModel.canRecord, "recording still allowed without ASR")
        try expect(!noModel.canTranscribe, "must not fake transcription")
        try expect(noModel.transcriptionNotice.contains("手动文本"),
                   "must offer manual text instead of a fake summary")

        var noDevice = base
        noDevice.inputDeviceNames = []
        try expect(!noDevice.canRecord, "missing input device must block recording")
        try expect(noDevice.blockingReason.contains("输入设备"), "reason must name the device")
    },

    TestCase(name: "environment_probe_reports_real_system_state") {
        let (store, root) = temporaryRecorderStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let caps = DurnRecorderEnvironment.probe(store: store)
        try expectEqual(caps.checklist.count, 4)
        try expect(!caps.microphoneStatus.isEmpty, "microphone status must come from AVCaptureDevice")
        try expect(!caps.speechStatus.isEmpty, "speech status must come from SFSpeechRecognizer")
        try expect(caps.storageWritable, "temporary directory must be writable")
        try expect(!caps.transcriptionNotice.isEmpty, "notice must always be explicit")
        // 这里的断言只校验「真实取值」，不假设测试机一定有麦克风或一定授权。
        try expectEqual(caps.canRecord,
                        caps.microphoneAuthorized && !caps.inputDeviceNames.isEmpty && caps.storageWritable)
        try expectEqual(caps.canTranscribe,
                        caps.canRecord && caps.speechAuthorized && caps.asrLocaleAvailable && caps.onDeviceASRAvailable)
    },

    TestCase(name: "panel_position_remembers_drag_and_resets") {
        let position = DurnPanelPosition.shared
        position.reset()
        defer { position.reset() }
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let fallback = NSPoint(x: 500, y: 123)
        let size = NSSize(width: 438, height: 314)
        try expectEqual(position.origin(for: screen, defaultOrigin: fallback, panelSize: size),
                        fallback, "no drag → default anchor")
        try expect(!position.hasCustomPosition, "no custom position yet")

        position.store(origin: NSPoint(x: 220, y: 430), screen: screen)
        try expect(position.hasCustomPosition, "drag must be remembered")
        try expectEqual(position.relativeOrigin, NSPoint(x: 220, y: 430))
        let dragged = position.origin(for: screen, defaultOrigin: fallback, panelSize: size)
        try expectEqual(dragged, NSPoint(x: 220, y: 430), "subsequent windows follow the drag")

        // 换一块屏幕 / 分辨率变化后仍落在同一相对位置，并夹回可见区。
        let smaller = NSRect(x: 100, y: 50, width: 600, height: 400)
        let mapped = position.origin(for: smaller, defaultOrigin: fallback, panelSize: size)
        try expect(mapped.x >= smaller.minX + 4 && mapped.y >= smaller.minY + 4,
                   "custom position must stay on screen")
        try expect(mapped.x + size.width <= smaller.maxX + 0.001,
                   "custom position must be clamped horizontally")

        position.reset()
        try expect(!position.hasCustomPosition, "no custom position yet")
        try expectEqual(position.origin(for: screen, defaultOrigin: fallback, panelSize: size), fallback,
                        "re-initializing the input method returns to the default anchor")
    },

    TestCase(name: "candidate_panel_follows_caret_and_flips_at_edges") {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = NSSize(width: 420, height: 320)
        let gap = DurnPanelCaretAnchor.gap
        let margin = DurnPanelCaretAnchor.margin

        // 屏幕中部：候选窗顶边贴在插入点下方、左边缘贴在插入点右侧。
        let mid = DurnPanelCaretAnchor.origin(
            caret: NSRect(x: 400, y: 500, width: 2, height: 20),
            panelSize: panel, screen: screen)
        try expectEqual(mid.x, 402 + gap, "默认必须紧贴插入点右下方")
        try expectEqual(mid.y, 500 - gap - panel.height)

        // 靠近右边缘：翻到插入点左侧，面板整体不出屏。
        let right = DurnPanelCaretAnchor.origin(
            caret: NSRect(x: 1380, y: 500, width: 2, height: 20),
            panelSize: panel, screen: screen)
        try expectEqual(right.x + panel.width, 1380 - gap,
                        "右侧放不下时必须翻到插入点左侧，而不是被屏幕裁掉一半")
        try expect(right.x >= margin, "翻转后必须仍在屏幕可视区内")

        // 靠近底部：翻到插入点上方。
        let bottom = DurnPanelCaretAnchor.origin(
            caret: NSRect(x: 400, y: 10, width: 2, height: 20),
            panelSize: panel, screen: screen)
        try expectEqual(bottom.y, 30 + gap, "下方放不下时必须翻到插入点上方")

        // 右下角同时翻转后仍完整落在可视区内。
        let corner = DurnPanelCaretAnchor.origin(
            caret: NSRect(x: 1420, y: 4, width: 2, height: 20),
            panelSize: panel, screen: screen)
        try expect(corner.x >= margin && corner.x + panel.width <= 1440 - margin,
                   "右下角翻转后水平方向不得出屏")
        try expect(corner.y >= margin && corner.y + panel.height <= 900 - margin,
                   "右下角翻转后垂直方向不得出屏")

        // 面板比屏幕还宽时只能夹取，不能把起点挤到屏幕外。
        let clamped = DurnPanelCaretAnchor.origin(
            caret: NSRect(x: 600, y: 500, width: 2, height: 20),
            panelSize: NSSize(width: 2000, height: 320), screen: screen)
        try expectEqual(clamped.x, margin)
    },

    TestCase(name: "candidate_panel_picks_screen_containing_caret") {
        let frames = [
            NSRect(x: 0, y: 0, width: 1440, height: 900),
            NSRect(x: 1440, y: 0, width: 1920, height: 1080),
            NSRect(x: -1920, y: 0, width: 1920, height: 1080)
        ]
        try expectEqual(DurnPanelCaretAnchor.screenIndex(
            for: NSRect(x: 2000, y: 400, width: 2, height: 20), screenFrames: frames), 1,
            "光标在右侧显示器时必须按右侧屏幕定位")
        try expectEqual(DurnPanelCaretAnchor.screenIndex(
            for: NSRect(x: -500, y: 300, width: 2, height: 20), screenFrames: frames), 2,
            "光标在左侧负坐标显示器时必须按该屏幕定位")
        // 零宽光标（只有行高）也必须能判定所在屏幕。
        try expectEqual(DurnPanelCaretAnchor.screenIndex(
            for: NSRect(x: 100, y: 100, width: 0, height: 18), screenFrames: frames), 0)
        try expect(DurnPanelCaretAnchor.screenIndex(
            for: NSRect(x: 5000, y: 5000, width: 2, height: 20), screenFrames: frames) == nil,
            "完全不在任何屏幕内的矩形必须被判为不可用，交给默认锚点回退")
    },

    TestCase(name: "candidate_panel_rejects_invalid_caret_rects") {
        try expect(DurnPanelCaretAnchor.validated(nil) == nil, "宿主不提供光标时必须回退")
        try expect(DurnPanelCaretAnchor.validated(
            NSRect(x: 10, y: 10, width: 0, height: 0)) == nil, "零高矩形不是插入点")
        try expect(DurnPanelCaretAnchor.validated(
            NSRect(x: 10, y: 10, width: 0, height: 20)) != nil, "纯光标（零宽有行高）必须可用")
        try expect(DurnPanelCaretAnchor.validated(
            NSRect(x: CGFloat.nan, y: 10, width: 0, height: 20)) == nil, "非有限坐标必须回退")
        try expect(DurnPanelCaretAnchor.validated(
            NSRect(x: 10, y: 10, width: 0, height: 5000)) == nil, "整块文档矩形不能当成插入点")
        try expect(DurnPanelCaretAnchor.validated(
            NSRect(x: 10, y: 10, width: 500, height: 20)) == nil, "整行矩形不能当成插入点")
    },

    TestCase(name: "candidate_panel_keeps_placement_when_size_changes") {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let caret = NSRect(x: 1000, y: 300, width: 1, height: 20)
        var latch = DurnPanelPlacementLatch()

        let narrow = latch.resolve(caret: caret,
                                   panelSize: NSSize(width: 300, height: 200),
                                   screen: screen)
        try expectEqual(narrow.placement.horizontal, .right)
        let baseX = narrow.origin.x

        // 候选变多 / 扩展列展开：宽度变但仍在右侧空间内，左边缘不能动。
        let wider = latch.resolve(caret: caret,
                                  panelSize: NSSize(width: 360, height: 220),
                                  screen: screen)
        try expectEqual(wider.placement, narrow.placement)
        try expectEqual(wider.origin.x, baseX, "宽高变化不能重新选边")
        try expectEqual(wider.origin.y + 220, narrow.origin.y + 200,
                        "下方定位时顶边必须固定，只允许向远处生长")

        // 宽到右侧放不下：只允许翻转一次。
        let flipped = latch.resolve(caret: caret,
                                    panelSize: NSSize(width: 500, height: 220),
                                    screen: screen)
        try expectEqual(flipped.placement.horizontal, .left)

        // 宽到两侧都放不下：保持原方向夹取，不能再翻一次。
        let oversize = latch.resolve(caret: caret,
                                     panelSize: NSSize(width: 2000, height: 220),
                                     screen: screen)
        try expectEqual(oversize.placement.horizontal, .left)

        // 又变窄（右侧重新放得下）：保持左侧，不能来回跳。
        let shrunk = latch.resolve(caret: caret,
                                   panelSize: NSSize(width: 300, height: 200),
                                   screen: screen)
        try expectEqual(shrunk.placement.horizontal, .left,
                        "尺寸回落后不能再次翻转")
    },

    TestCase(name: "candidate_panel_vertical_flip_is_latched_for_same_line") {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let caret = NSRect(x: 400, y: 100, width: 1, height: 20)
        var latch = DurnPanelPlacementLatch()

        let small = latch.resolve(caret: caret,
                                  panelSize: NSSize(width: 300, height: 80),
                                  screen: screen)
        try expectEqual(small.placement.vertical, .below)

        // 高度变大后下方放不下 → 翻到上方。
        let tall = latch.resolve(caret: caret,
                                 panelSize: NSSize(width: 300, height: 200),
                                 screen: screen)
        try expectEqual(tall.placement.vertical, .above)

        // 高度回落：保持上方，不能又跳回下方。
        let shrunk = latch.resolve(caret: caret,
                                   panelSize: NSSize(width: 300, height: 80),
                                   screen: screen)
        try expectEqual(shrunk.placement.vertical, .above,
                        "尺寸回落后不能上下来回跳")
        try expectEqual(shrunk.origin.y, tall.origin.y,
                        "保持上方时贴光标的下边缘不能移动")
    },

    TestCase(name: "candidate_panel_releases_placement_on_new_line_or_screen") {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = NSSize(width: 500, height: 200)
        var latch = DurnPanelPlacementLatch()
        let nearRight = NSRect(x: 1000, y: 300, width: 1, height: 20)
        _ = latch.resolve(caret: nearRight, panelSize: panel, screen: screen)
        try expectEqual(latch.placement?.horizontal, .left)

        // 换到下一行（y 变化）：允许重新评估，回到右侧。
        let nextLine = NSRect(x: 400, y: 330, width: 1, height: 20)
        let resolved = latch.resolve(caret: nextLine, panelSize: panel, screen: screen)
        try expectEqual(resolved.placement.horizontal, .right,
                        "换行后应重新评估落位方向")

        // 换屏 / 屏幕可视区变化：同样重新评估。
        let otherScreen = NSRect(x: 0, y: 0, width: 1440, height: 700)
        let onOther = latch.resolve(caret: NSRect(x: 1000, y: 300, width: 1, height: 20),
                                    panelSize: panel, screen: otherScreen)
        try expectEqual(onOther.placement.horizontal, .left)
    },

    TestCase(name: "candidate_panel_keeps_last_caret_on_transient_failure") {
        var state = DurnCaretAnchorState()
        let first = NSRect(x: 100, y: 200, width: 1, height: 20)
        try expectEqual(state.update(hostKey: "com.app.a", rect: first), .resolved)
        try expectEqual(state.rect, first)

        // 同一宿主瞬时查询失败（窗口未 key / 宿主尚未布局）：沿用上一次可信位置。
        try expectEqual(state.update(hostKey: "com.app.a", rect: nil), .keptLast)
        try expectEqual(state.rect, first, "瞬时失败必须保留上一次光标，不能回退到中部")

        // 恢复后覆盖旧值。
        let moved = NSRect(x: 300, y: 400, width: 1, height: 20)
        try expectEqual(state.update(hostKey: "com.app.a", rect: moved), .resolved)
        try expectEqual(state.rect, moved)

        // 切换宿主：不能沿用上一个应用的光标。
        try expectEqual(state.update(hostKey: "com.app.b", rect: nil), .unavailable)
        try expect(state.rect == nil, "换应用后不得沿用旧光标")
        try expectEqual(state.update(hostKey: "com.app.b", rect: first), .resolved)

        // 失活 / 输入源切走：清空。
        state.reset()
        try expect(state.rect == nil && state.hostKey == nil, "失活后必须清空")
    },

    TestCase(name: "candidate_panel_does_not_jump_to_fallback_after_transient_failure") {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = NSSize(width: 320, height: 240)
        let caret = NSRect(x: 700, y: 300, width: 1, height: 20)
        var state = DurnCaretAnchorState()
        _ = state.update(hostKey: "com.app.a", rect: caret)
        let followed = DurnPanelCaretAnchor.origin(
            caret: state.rect!, panelSize: panel, screen: screen)

        // 组合串仍在、宿主仍是同一个，只是这一帧没取到矩形。
        _ = state.update(hostKey: "com.app.a", rect: nil)
        let afterFailure = DurnPanelCaretAnchor.origin(
            caret: state.rect!, panelSize: panel, screen: screen)
        try expectEqual(afterFailure, followed,
                        "瞬时失败后必须继续用上一次光标，不能重新定位")
        let fallback = NSPoint(x: screen.midX - panel.width / 2, y: screen.minY + 123)
        try expect(afterFailure != fallback, "候选窗不能飘回屏幕中部回退锚点")
    },

    TestCase(name: "candidate_panel_reacquires_caret_after_same_host_refocus") {
        var state = DurnCaretAnchorState()
        let caret = NSRect(x: 120, y: 300, width: 1, height: 20)
        _ = state.update(hostKey: "com.app.a", rect: caret)
        state.beginContext(hostKey: "com.app.a")
        try expectEqual(state.rect, caret, "同一宿主重新聚焦保留上一次可信光标")
        state.beginContext(hostKey: "com.app.b")
        try expect(state.rect == nil, "切换宿主必须丢弃旧光标")
    },

    TestCase(name: "candidate_panel_screen_tolerates_edge_transients") {
        let frames = [NSRect(x: 0, y: 0, width: 1440, height: 900)]
        try expectEqual(DurnPanelCaretAnchor.screenIndex(
            for: NSRect(x: 1444, y: 500, width: 1, height: 20), screenFrames: frames), 0,
            "跨屏 / 贴边瞬间允许少量误差，不能误判为无屏幕")
        try expect(DurnPanelCaretAnchor.screenIndex(
            for: NSRect(x: 5000, y: 5000, width: 1, height: 20), screenFrames: frames) == nil,
            "远离所有屏幕的矩形仍应判为不可用")
    },

    TestCase(name: "recorder_send_notification_is_text_only") {
        try expectEqual(DurnRecorderActions.sendTextNotification.rawValue,
                        "com.durn.recorder.sendText")
        try expectEqual(DurnRecorderActions.textKey, "text")
    }
])

// 说明：本文件不引入 mock；录音笔 UI 的真实交互由 --diagnose-panel / 实机验收覆盖。
