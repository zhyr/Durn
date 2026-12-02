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
            guard let url = center.capture() else {
                return DurnCaptureHotKeyOutcome(
                    action: id.rawValue, consumed: true, path: "", bytes: 0,
                    note: center.lastError.isEmpty ? "截图失败" : center.lastError, ok: false)
            }
            let bytes = DurnCaptureOutputStore.fileSize(url.path)
            return DurnCaptureHotKeyOutcome(
                action: id.rawValue, consumed: true, path: url.path, bytes: bytes,
                note: "Ctrl+1 截图已保存到本机", ok: bytes > 0)

        case .screenRecording:
            if center.recording.isRecording {
                let result = center.stopRecording()
                let path = center.lastRecordingURL?.path ?? ""
                return DurnCaptureHotKeyOutcome(
                    action: id.rawValue, consumed: true, path: path,
                    bytes: result.bytes,
                    note: result.exists
                        ? "Ctrl+Command+S 停止录屏，MOV 已保存到本机"
                        : (center.lastError.isEmpty ? "录屏停止但没有有效文件" : center.lastError),
                    ok: result.exists)
            }
            guard let url = center.startRecording() else {
                return DurnCaptureHotKeyOutcome(
                    action: id.rawValue, consumed: true, path: "", bytes: 0,
                    note: center.lastError.isEmpty ? "录屏启动失败" : center.lastError, ok: false)
            }
            return DurnCaptureHotKeyOutcome(
                action: id.rawValue, consumed: true, path: url.path, bytes: 0,
                note: "录屏已开始，再按一次 Ctrl+Command+S 停止并保存", ok: true)

        case .copyTranslate, .screenshotTranslate:
            return .idle(id.rawValue, note: "该动作由快速翻译链路处理")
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
