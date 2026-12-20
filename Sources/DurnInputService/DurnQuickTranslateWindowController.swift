import AppKit
import Foundation

// K-035 建立、K-039 扩展为「四个动作的唯一快捷键配置入口」。
// 八个开关都真写 quick-translate.json 并真重新注册 Carbon 热键，
// 不存在「只改界面文字」的占位配置。窗口文案逐字引用需求文本：
//   复制翻译(Ctrl+A) · 截图翻译(Command+S) · 截图(Ctrl+1) · 录屏(Ctrl+Command+S)
// 页面容器使用 AppKit 默认非翻转坐标系，y 从窗口底部算（K-028 / K-034 同款坑）。

private final class QuickTranslatePageView: DSView {}

public struct DurnQuickTranslateWindowState: Codable, Equatable {
    public var windowTitle: String
    public var actionButtons: [String]
    public var settingTitles: [String]
    public var settingStates: [Bool]
    public var originalText: String
    public var translatedText: String
    public var chainText: String
    public var statusText: String
    public var globalHotKeySummary: String
}

private enum QuickSettingTag: Int, CaseIterable {
    case selectionEnabled = 1
    case screenshotEnabled = 2
    case captureEnabled = 3
    case recordingEnabled = 4
    case globalHotKeys = 5
    case globalSelection = 6
    case allowLLM = 7
    case passThrough = 8
}

public final class DurnQuickTranslateWindowController: NSObject {
    public static let shared = DurnQuickTranslateWindowController()

    private var window: NSWindow?

    /// K-041 诊断只读接口：验证 accessory 进程里窗口的真实呈现属性。
    var windowForDiagnostics: NSWindow? { window }
    private var page: QuickTranslatePageView?
    private var statusLabel: NSTextField!
    private var originalView: NSTextView!
    private var translatedView: NSTextView!
    private var chainView: NSTextView!
    private var checkboxes: [QuickSettingTag: NSButton] = [:]
    private var observers: [NSObjectProtocol] = []
    private var lastAction: DurnQuickTranslateAction = .selection
    private var isProgrammaticUpdate = false

    private let center = DurnQuickTranslateCenter.shared
    private let width: CGFloat = 780
    private let height: CGFloat = 780

    private override init() {
        super.init()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(
            forName: DurnQuickTranslateActions.didUpdateNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.render() })
        observers.append(nc.addObserver(
            forName: DurnQuickTranslateActions.showNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.show() })
    }

    // MARK: - 构建

    private func buildIfNeeded() {
        guard window == nil else { return }
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let win = NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        win.title = "启椟 Durn · 快捷键与快速翻译"
        win.minSize = NSSize(width: 700, height: 760)
        win.isReleasedWhenClosed = false
        win.level = .floating
        let container = QuickTranslatePageView(frame: rect)
        container.wantsLayer = true
        container.layer?.backgroundColor = DS.current.window.cgColor
        container.themeStyle = { [weak self] theme in self?.applyTheme(theme) }
        win.contentView = container
        page = container

        addLabel("快捷键与快速翻译", size: 20, bold: true,
                 frame: NSRect(x: 20, y: 740, width: 740, height: 28))
        addLabel(DurnHotKeyCatalog.requirementText,
                 size: 12, secondary: true,
                 frame: NSRect(x: 20, y: 710, width: 740, height: 22))

        statusLabel = addLabel("", size: 12,
                               frame: NSRect(x: 20, y: 666, width: 740, height: 40))
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 2

        addLabel("原文", size: 13, bold: true,
                 frame: NSRect(x: 20, y: 634, width: 360, height: 20))
        originalView = addTextView(frame: NSRect(x: 20, y: 456, width: 360, height: 172))
        addLabel("译文", size: 13, bold: true,
                 frame: NSRect(x: 400, y: 634, width: 360, height: 20))
        translatedView = addTextView(frame: NSRect(x: 400, y: 456, width: 360, height: 172))

        addLabel("本次链路真实状态", size: 13, bold: true,
                 frame: NSRect(x: 20, y: 426, width: 740, height: 20))
        chainView = addTextView(frame: NSRect(x: 20, y: 328, width: 740, height: 92))
        chainView.isEditable = false
        chainView.font = NSFont.systemFont(ofSize: 11)

        addLabel("快捷键设置，改动立即写盘并重新注册热键", size: 13, bold: true,
                 frame: NSRect(x: 20, y: 298, width: 740, height: 20))
        let rows: [(QuickSettingTag, String, CGFloat, CGFloat)] = [
            (.selectionEnabled, "启用 Ctrl+A 复制翻译", 20, 266),
            (.screenshotEnabled, "启用 Command+S 截图翻译", 400, 266),
            (.captureEnabled, "启用 Ctrl+1 截图并存到本地", 20, 238),
            (.recordingEnabled, "启用 Ctrl+Command+S 录屏并存到本地", 400, 238),
            (.globalHotKeys, "全局注册 Ctrl+1 和 Ctrl+Command+S", 20, 210),
            (.globalSelection, "全局注册 Ctrl+A 和 Command+S，会占用宿主快捷键", 400, 210),
            (.allowLLM, "Ctrl+A 系统翻译失败时允许 LLM API 兜底", 20, 182),
            (.passThrough, "没读到文本时放行 Ctrl+A，保护行首", 400, 182)
        ]
        let conflictByTag: [QuickSettingTag: DurnHotKeyID] = [
            .selectionEnabled: .copyTranslate, .screenshotEnabled: .screenshotTranslate,
            .captureEnabled: .screenshot, .recordingEnabled: .screenRecording,
            .globalHotKeys: .screenshot, .globalSelection: .copyTranslate,
            .allowLLM: .copyTranslate, .passThrough: .copyTranslate
        ]
        for (tag, title, x, y) in rows {
            let box = NSButton(frame: NSRect(x: x, y: y, width: 350, height: 22))
            box.setButtonType(.switch)
            box.title = title
            box.tag = tag.rawValue
            box.target = self
            box.action = #selector(settingChanged(_:))
            box.font = NSFont.systemFont(ofSize: 11)
            // 复选框强调色统一为品牌蓝，避免和系统强调蓝出现两种蓝。
            box.identifier = DS.Role.brand
            box.contentTintColor = DS.current.brand
            if let id = conflictByTag[tag] {
                box.toolTip = "\(id.title) \(DurnHotKeyCatalog.binding(id).label)：\(id.conflictNote)"
            }
            container.addSubview(box)
            checkboxes[tag] = box
        }

        addLabel("系统翻译说明：截图翻译优先翻选中的文字，没有选中才框选截图。\n"
                 + "语言包在「系统设置 → 通用 → 语言与地区 → 翻译语言」下载：中文（普通话，简体）和英语（美国）。",
                 size: 11, secondary: true,
                 frame: NSRect(x: 20, y: 146, width: 740, height: 32))

        let row1: [(String, Selector, CGFloat, CGFloat)] = [
            ("重新翻译当前原文", #selector(retranslate(_:)), 20, 140),
            ("复制译文", #selector(copyTranslation(_:)), 170, 110),
            ("上屏译文", #selector(sendTranslation(_:)), 290, 110),
            ("清空", #selector(clear(_:)), 410, 90),
            ("关闭", #selector(closeWindow(_:)), 510, 90)
        ]
        for (title, action, x, w) in row1 {
            addButton(title, action: action, frame: NSRect(x: x, y: 108, width: w, height: 30))
        }
        let row2: [(String, Selector, CGFloat, CGFloat)] = [
            ("申请辅助功能授权…", #selector(requestAccessibility(_:)), 20, 190),
            ("打开系统翻译设置…", #selector(openTranslationSettings(_:)), 220, 190),
            ("重新注册全局热键", #selector(reregister(_:)), 420, 190),
            ("试跑 Command+S 链路", #selector(tryScreenshot(_:)), 620, 140)
        ]
        for (title, action, x, w) in row2 {
            addButton(title, action: action, frame: NSRect(x: x, y: 68, width: w, height: 30))
        }
        addLabel("冲突提示：Ctrl+A 原为「移到行首」、Command+S 原为「保存」；默认不全局接管这两个键，可在上方单独关闭。截图 / 录屏文件只存本机。",
                 size: 10, secondary: true,
                 frame: NSRect(x: 20, y: 26, width: 740, height: 24))

        window = win
        container.applyTheme()
        render()
    }

    /// 主题变化时统一重刷窗口底、文本与输入区。
    /// 只改 `DS.current` 的快照会停留在旧主题，造成「深色窗口 + 浅色文本」的混搭。
    private func applyTheme(_ theme: DS.Theme) {
        guard let page else { return }
        DS.applyTheme(theme, to: page, window: window)
    }

    private func setStatus(_ text: String) {
        statusLabel.stringValue = text
        // 翻译 / 复制 / 上屏等动作结果进入全局提示，窗口不在前台也能看到。
        DurnNoticeCenter.shared.show(DurnNotice(kind: .inferred(from: text),
                                                title: text, source: "quick-translate"))
    }

    @discardableResult
    private func addLabel(_ text: String, size: CGFloat, bold: Bool = false,
                          secondary: Bool = false,
                          frame: NSRect) -> NSTextField {
        let field = NSTextField(frame: frame)
        field.stringValue = text
        field.isEditable = false
        field.isBezeled = false
        field.drawsBackground = false
        // 与 AI 配置窗口一致：字号走 DS 档位（缩放到系统首选字号，且不低于 11pt）。
        field.font = DS.Font.scaled(size, weight: bold ? .bold : .regular)
        field.textColor = secondary ? DS.current.textSecondary : DS.current.text
        field.identifier = secondary ? DS.Role.secondary : DS.Role.text
        field.lineBreakMode = .byWordWrapping
        page?.addSubview(field)
        return field
    }

    private func addTextView(frame: NSRect) -> NSTextView {
        let scroll = NSScrollView(frame: frame)
        scroll.borderType = .lineBorder
        scroll.hasVerticalScroller = true
        scroll.autoresizingMask = [.width, .height]
        let text = NSTextView(frame: NSRect(origin: .zero, size: frame.size))
        text.isEditable = true
        text.isRichText = false
        text.font = NSFont.systemFont(ofSize: 13)
        text.textColor = DS.current.text
        text.backgroundColor = DS.current.surface
        text.drawsBackground = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.autoresizingMask = [.width]
        scroll.documentView = text
        page?.addSubview(scroll)
        return text
    }

    private func addButton(_ title: String, action: Selector, frame: NSRect) {
        let button = NSButton(frame: frame)
        button.title = title
        button.bezelStyle = .rounded
        button.target = self
        button.action = action
        button.font = DS.Font.scaled(11)
        page?.addSubview(button)
    }

    // MARK: - 展示与刷新

    public func show() {
        buildIfNeeded()
        render()
        if let win = window { DurnWindowPresentation.present(win) }
    }

    public func showForDiagnostics() {
        buildIfNeeded()
        render()
        window?.makeKeyAndOrderFront(nil)
    }

    public var windowNumberForDiagnostics: Int { window?.windowNumber ?? -1 }
    public var diagnosticsContentView: NSView? { window?.contentView }

    public func render() {
        guard window != nil else { return }
        let result = center.result
        if let action = DurnQuickTranslateAction(rawValue: result.action) { lastAction = action }
        isProgrammaticUpdate = true
        originalView.string = result.originalText
        translatedView.string = result.translatedText
        chainView.string = chainDescription(result.steps)
        statusLabel.stringValue = result.statusText
        isProgrammaticUpdate = false

        let settings = center.settings
        let values: [QuickSettingTag: Bool] = [
            .selectionEnabled: settings.selectionHotKeyEnabled,
            .screenshotEnabled: settings.screenshotHotKeyEnabled,
            .captureEnabled: settings.captureHotKeyEnabled,
            .recordingEnabled: settings.recordingHotKeyEnabled,
            .globalHotKeys: settings.globalHotKeysEnabled,
            .globalSelection: settings.globalSelectionHotKeyEnabled,
            .allowLLM: settings.allowLLMForSelection,
            .passThrough: settings.onlyConsumeWhenTextFound
        ]
        for (tag, value) in values {
            checkboxes[tag]?.state = value ? .on : .off
        }
    }

    private func chainDescription(_ steps: [DurnQuickTranslateStep]) -> String {
        guard !steps.isEmpty else {
            return "尚未执行 · 按 Ctrl+A 或 Command+S 后显示每一级的真实状态"
        }
        return steps.enumerated().map { index, step in
            "\(index + 1). [\(Self.readableStage(step.stage))] "
                + "\(Self.readableStatus(step.status)) — \(step.detail)"
        }.joined(separator: "\n")
    }

    /// 链路行面向使用者：不把 apple / ocr / capture 这类内部名直接摆到界面上。
    static func readableStage(_ stage: String) -> String {
        switch stage {
        case "selection": return "选中文字"
        case "region": return "框选"
        case "capture": return "抓屏"
        case "ocr": return "文字识别"
        case "apple": return "系统翻译"
        case "llm": return "AI 翻译"
        case "input": return "原文"
        default: return stage
        }
    }

    static func readableStatus(_ status: String) -> String {
        switch status {
        case "ok": return "成功"
        case "noText": return "没有文字"
        case "empty": return "没有选中"
        case "cancelled": return "已取消"
        case "diagnosticImage": return "诊断图"
        case "notTrusted": return "没有权限"
        case "ownApp": return "Durn 窗口"
        case "multiElement": return "跨多个区域"
        case "secureField": return "密码框"
        case "sourceIsChinese": return "原文是中文"
        case "languagePackMissing": return "缺少语言包"
        case "tooLong": return "内容太长"
        default: return status
        }
    }

    public func stateForDiagnostics() -> DurnQuickTranslateWindowState {
        buildIfNeeded()
        var buttons: [String] = []
        var titles: [String] = []
        var states: [Bool] = []
        if let content = window?.contentView {
            for sub in content.subviews {
                if let button = sub as? NSButton, button.target === self {
                    // NSButton.tag 默认值不是 0，不能用 tag 区分开关与普通按钮；
                    // 直接以已登记的 switch 实例为准（K-032 同类清单污染问题）。
                    if checkboxes.values.contains(where: { $0 === button }) {
                        titles.append(button.title)
                        states.append(button.state == .on)
                    } else {
                        buttons.append(button.title)
                    }
                }
            }
        }
        return DurnQuickTranslateWindowState(
            windowTitle: window?.title ?? "",
            actionButtons: buttons.sorted(),
            settingTitles: titles.sorted(),
            settingStates: states,
            originalText: originalView.string,
            translatedText: translatedView.string,
            chainText: chainView.string,
            statusText: statusLabel.stringValue,
            globalHotKeySummary: DurnGlobalHotKeys.shared.report.registeredActions.joined(separator: ","))
    }

    // MARK: - 诊断注入点（只驱动真实按钮动作，不改写业务逻辑）

    public func setEditedTranslationForDiagnostics(_ text: String) {
        buildIfNeeded()
        translatedView.string = text
    }

    public func setEditedOriginalForDiagnostics(_ text: String) {
        buildIfNeeded()
        originalView.string = text
    }

    public func clickCopyForDiagnostics() { copyTranslation(nil) }
    public func clickSendForDiagnostics() { sendTranslation(nil) }
    public func clickClearForDiagnostics() { clear(nil) }
    public func clickRetranslateForDiagnostics() { retranslate(nil) }

    // MARK: - 真实动作

    @objc private func settingChanged(_ sender: NSButton) {
        guard !isProgrammaticUpdate, let tag = QuickSettingTag(rawValue: sender.tag) else { return }
        var settings = center.settings
        let on = sender.state == .on
        switch tag {
        case .selectionEnabled: settings.selectionHotKeyEnabled = on
        case .screenshotEnabled: settings.screenshotHotKeyEnabled = on
        case .captureEnabled: settings.captureHotKeyEnabled = on
        case .recordingEnabled: settings.recordingHotKeyEnabled = on
        case .globalHotKeys: settings.globalHotKeysEnabled = on
        case .globalSelection: settings.globalSelectionHotKeyEnabled = on
        case .allowLLM: settings.allowLLMForSelection = on
        case .passThrough: settings.onlyConsumeWhenTextFound = on
        }
        _ = center.updateSettings(settings)
        _ = center.registerGlobalHotKeys()
        render()
    }

    @objc private func retranslate(_ sender: Any?) {
        let text = originalView.string
        Task { @MainActor in
            await center.retranslate(text: text, action: lastAction)
        }
    }

    /// 复制 / 上屏取的是窗口里用户可能编辑过的译文，不是缓存的旧结果。
    @objc private func copyTranslation(_ sender: Any?) {
        let text = translatedView.string
        guard !text.isEmpty else {
            statusLabel.stringValue = "没有译文可复制：请等翻译完成，或先在译文区输入内容"
            DurnNoticeCenter.shared.show(DurnNotice(kind: .warning, title: "没有译文可复制",
                                                    detail: "请等翻译完成，或先在译文区输入", source: "quick-translate"))
            return
        }
        NSPasteboard.general.clearContents()
        let ok = NSPasteboard.general.setString(text, forType: .string)
        setStatus(ok ? "已复制编辑后的译文到剪贴板" : "复制失败：剪贴板不可用")
    }

    @objc private func sendTranslation(_ sender: Any?) {
        let text = translatedView.string
        guard !text.isEmpty else {
            statusLabel.stringValue = "没有译文可上屏：请等翻译完成，或先在译文区输入内容"
            DurnNoticeCenter.shared.show(DurnNotice(kind: .warning, title: "没有译文可上屏",
                                                    detail: "请等翻译完成，或先在译文区输入", source: "quick-translate"))
            return
        }
        NotificationCenter.default.post(
            name: DurnRecorderActions.sendTextNotification, object: nil,
            userInfo: [DurnRecorderActions.textKey: text])
        setStatus("已把编辑后的译文发送到当前输入框")
    }

    @objc private func clear(_ sender: Any?) {
        center.clear()
        render()
    }

    @objc private func closeWindow(_ sender: Any?) { window?.orderOut(nil) }

    @objc private func requestAccessibility(_ sender: Any?) {
        let granted = center.requestAccessibility()
        setStatus(granted
            ? "辅助功能已授权：现在可以直接选中文字后按 Ctrl+A"
            : "辅助功能尚未授权：请在系统设置里勾选启椟 Durn；未授权时可用「复制后按 Ctrl+A」")
    }

    @objc private func openTranslationSettings(_ sender: Any?) {
        center.openSystemTranslationSettings()
        setStatus("已打开系统翻译设置：下载对应语言包后 Ctrl+A 可直接得到系统译文")
    }

    @objc private func reregister(_ sender: Any?) {
        let report = center.registerGlobalHotKeys()
        setStatus(report.registrationFailures.isEmpty
            ? "全局热键已重新注册：\(report.registeredActions.joined(separator: "、"))，回调需实机物理按键验收"
            : "注册失败：\(report.registrationFailures.joined(separator: "；"))")
        render()
    }

    @objc private func tryScreenshot(_ sender: Any?) {
        Task { @MainActor in
            await center.run(action: .screenshot, source: .menu)
        }
    }
}
