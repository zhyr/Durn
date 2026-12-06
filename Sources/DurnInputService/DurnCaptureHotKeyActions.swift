import AppKit
import Foundation

// K-039：截图 / 录屏快捷键的真动作，以及四个热键的统一分发入口。
// IMK 事件通道与 Carbon 全局通道都只走 DurnHotKeyDispatcher.perform，
// 不存在「菜单能点、快捷键另写一套状态」的假实现。

public enum DurnCaptureActions {
    public static let didUpdateNotification = Notification.Name("com.durn.capture.didUpdate")
}

public struct DurnCaptureHotKeyOutcome: Codable, Equatable {
    public var action: String
    /// 是否消费按键。热键已启用时即使动作失败也消费，避免组合键漏给宿主产生乱码。
    public var consumed: Bool
    public var path: String
    public var bytes: Int64
    public var note: String
    public var ok: Bool

    public static func idle(_ action: String, note: String) -> DurnCaptureHotKeyOutcome {
        DurnCaptureHotKeyOutcome(action: action, consumed: false, path: "", bytes: 0,
                                 note: note, ok: false)
    }
}

public enum DurnCaptureHotKeyActions {
    /// Ctrl+1 真抓屏并落盘；Ctrl+Command+S 第一次开始录屏、第二次停止并封装 MOV。
    /// 两条路径都走 DurnCaptureCenter，与窗口按钮完全同一套状态。
    @discardableResult
    public static func perform(_ id: DurnHotKeyID,
                               center: DurnCaptureCenter = .shared) -> DurnCaptureHotKeyOutcome {
        switch id {
        case .screenshot:
            // 抓屏 / PNG 编码放到后台 Task；热键回调立即消费按键并返回。
            screenshotInBackground(center: center, source: "hotkey-screenshot")
            return DurnCaptureHotKeyOutcome(
                action: id.rawValue, consumed: true, path: "", bytes: 0,
                note: "", ok: true)

        case .screenRecording:
            if center.recording.isRecording {
                guard !center.recording.isStopping else {
                    return DurnCaptureHotKeyOutcome(
                        action: id.rawValue, consumed: true,
                        path: center.lastRecordingURL?.path ?? "", bytes: 0,
                        note: "正在停止录屏并封装 MOV…", ok: true)
                }
                // 停止录屏需要等系统进程退出并封装 MOV。这里立即返回「已消费按键」，
                // 真正的等待、文件校验与结果提示在后台 Task 中完成，绝不让菜单 /
                // Carbon 热键回调在输入法主线程上阻塞数秒。
                stopRecordingInBackground(center: center, source: "hotkey-recording")
                return DurnCaptureHotKeyOutcome(
                    action: id.rawValue, consumed: true,
                    path: center.lastRecordingURL?.path ?? "", bytes: 0,
                    note: "", ok: true)
            }
            // 启动录屏同样交给后台 Task：helper 进程负责 spawn screencapture，
            // 热键回调立即消费按键并返回，绝不在输入法主线程等待进程启动。
            startRecordingInBackground(center: center, source: "hotkey-recording")
            return DurnCaptureHotKeyOutcome(
                action: id.rawValue, consumed: true, path: "", bytes: 0,
                note: "", ok: true)

        case .copyTranslate, .screenshotTranslate, .composeSelectionWord:
            return .idle(id.rawValue, note: "该动作由独立链路处理")
        }
    }

    /// 异步截图：调用方立即返回，完成后再上报真实路径与失败原因。
    private static func screenshotInBackground(center: DurnCaptureCenter, source: String) {
        Task { @MainActor in
            let url = await center.captureAsync()
            let bytes = url.map { DurnCaptureOutputStore.fileSize($0.path) } ?? 0
            DurnEventLog.record("screenshot ok=\(url != nil) bytes=\(bytes)")
            DurnNoticeCenter.shared.show(DurnNotice(
                kind: url != nil ? .success : .error,
                title: url != nil ? "截图已保存到本机"
                    : (center.lastError.isEmpty ? "截图失败" : center.lastError),
                detail: url?.path,
                source: source))
        }
    }

    /// 异步开始录屏：helper 真实拉起 screencapture 后，再把结果提示给用户。
    private static func startRecordingInBackground(center: DurnCaptureCenter,
                                                    source: String) {
        Task { @MainActor in
            let url = await center.startRecording()
            DurnEventLog.record("screen recording start ok=\(url != nil)")
            DurnNoticeCenter.shared.show(DurnNotice(
                kind: url != nil ? .success : .error,
                title: url != nil ? "录屏已开始，再按一次快捷键停止并保存"
                    : (center.lastError.isEmpty ? "录屏启动失败" : center.lastError),
                detail: url?.path,
                source: source))
        }
    }

    /// 异步停止录屏：调用方立即返回，完成后再上报真实路径与失败原因。
    private static func stopRecordingInBackground(center: DurnCaptureCenter,
                                                   source: String) {        Task { @MainActor in
            let result = await center.stopRecording()
            let path = center.lastRecordingURL?.path ?? ""
            DurnEventLog.record("screen recording stop ok=\(result.exists) bytes=\(result.bytes)")
            DurnNoticeCenter.shared.show(DurnNotice(
                kind: result.exists ? .success : .error,
                title: result.exists
                    ? "停止录屏，MOV 已保存到本机"
                    : (center.lastError.isEmpty ? "录屏停止但没有有效文件" : center.lastError),
                detail: path.isEmpty ? nil : path,
                source: source))
        }
    }
}

public enum DurnHotKeyDispatcher {
    /// IMK / Carbon / 诊断共用的唯一入口。返回是否消费按键。
    /// 每次热键按下才读一次设置 JSON（低频路径），保证窗口里改完开关立刻生效，
    /// 又不会在每个普通按键上多做一次磁盘 IO。
    @discardableResult
    public static func perform(_ id: DurnHotKeyID,
                               source: DurnQuickTranslateSource) -> Bool {
        let center = DurnQuickTranslateCenter.shared
        center.reloadSettings()
        let settings = center.settings
        guard DurnHotKeyCatalog.isEnabled(id, settings: settings) else { return false }

        // 选中组词：只有真的读到 AX 选中文字才消费按键；
        // 没读到就返回 false，把宿主自己的组合键（如编辑器放大）原样放行。
        if id == .composeSelectionWord {
            let outcome = DurnSelectionWordComposer.perform()
            if outcome.consumed {
                DurnNoticeCenter.shared.show(DurnNotice(
                    kind: outcome.ok ? .success : .error,
                    title: outcome.ok ? "已加入个人词库：\(outcome.word)" : outcome.detail,
                    detail: outcome.ok ? "读音 \(outcome.reading) · 立即参与候选" : nil,
                    source: "selection-word"))
            }
            return outcome.consumed
        }

        if let action = id.quickTranslateAction {
            let decision = center.prepare(action: action, source: source)
            return decision == .consumeAndTranslate
        }
        let outcome = DurnCaptureHotKeyActions.perform(id)
        DurnEventLog.record("hotkey \(DurnHotKeyCatalog.binding(id).label) \(id.rawValue) ok=\(outcome.ok)")
        if !outcome.note.isEmpty {
            // 截图成功后必须让用户一眼看到真实落盘位置：标题只报结果，
            // 具体路径放在 detail 里（`~/Downloads/Durn/screenshots/...`），
            // 避免「截图已保存」却没人知道文件在哪。
            let detail = (id == .screenshot && outcome.ok && !outcome.path.isEmpty)
                ? "已保存到 " + (outcome.path as NSString).abbreviatingWithTildeInPath
                : nil
            DurnNoticeCenter.shared.show(
                DurnNotice(kind: outcome.ok ? .success : .error,
                           title: outcome.note,
                           detail: detail,
                           source: "hotkey-capture"))
        }
        return outcome.consumed
    }
}
