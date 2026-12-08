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

    TestCase(name: "recorder_send_notification_is_text_only") {
        try expectEqual(DurnRecorderActions.sendTextNotification.rawValue,
                        "com.durn.recorder.sendText")
        try expectEqual(DurnRecorderActions.textKey, "text")
    }
])

// 说明：本文件不引入 mock；录音笔 UI 的真实交互由 --diagnose-panel / 实机验收覆盖。
