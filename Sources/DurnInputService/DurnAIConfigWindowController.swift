import AppKit
import Foundation

// K-036 AI API 配置窗口（单页）。参考 DocCraft「推理服务」页：服务商搜索/分类、
// API Key 密码态、默认模型可拉取、测试连接。每个按钮都发真 HTTP 请求或真写盘。
// 非翻转坐标系，y 从窗口底部算（K-028/K-034 同款坑）。

private final class AIConfigPageView: DSView {}

public struct DurnAIConfigWindowState: Codable, Equatable {
    public var windowTitle: String
    public var actionButtons: [String]
    public var vendorCount: Int
    public var selectedVendor: String
    public var chatURL: String
    public var modelsURL: String
    public var requestStyle: String
    public var isLocal: Bool
    public var model: String
    public var modelChoices: [String]
    public var statusText: String
    public var safeSummary: String
    public var compatibilityNote: String
}

public final class DurnAIConfigWindowController: NSObject, NSTextFieldDelegate, NSComboBoxDelegate, NSSearchFieldDelegate {
    public static let shared = DurnAIConfigWindowController()

    private let width: CGFloat = 820
    private let height: CGFloat = 760
    private var window: NSWindow?

    /// K-041 诊断只读接口：验证 accessory 进程里窗口的真实呈现属性。
    var windowForDiagnostics: NSWindow? { window }
    private var page: AIConfigPageView?

    private var searchField: NSSearchField!
    private var vendorPopup: NSPopUpButton!
    private var baseField: NSTextField!
    private var keyField: NSSecureTextField!
    private var modelCombo: NSComboBox!
    private var embedField: NSTextField!
    private var temperatureField: NSTextField!
    private var maxTokensField: NSTextField!
    private var timeoutField: NSTextField!
    private var endpointLabel: NSTextField!
    private var statusLabel: NSTextField!
    private var vendorHintLabel: NSTextField!

    private var config: DurnAIConfiguration = .default
    private var configRoot: String?
    private var filteredVendors: [DurnAIVendor] = DurnAIVendorCatalog.all
    private var lastConnection: DurnAIConnectionResult?
    private var lastChat: DurnAIChatResult?
    private var isProgrammaticUpdate = false

    public var lastConnectionForDiagnostics: DurnAIConnectionResult? { lastConnection }
    public var lastChatForDiagnostics: DurnAIChatResult? { lastChat }

    private override init() {
        super.init()
        config = DurnAIConfigStore.load()
    }

    // MARK: - 构建

    private func buildIfNeeded() {
        guard window == nil else { return }
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        let win = NSWindow(contentRect: rect,
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = "启椟 Durn · AI API 配置"
        win.minSize = NSSize(width: 760, height: 700)
        win.isReleasedWhenClosed = false
        win.level = .floating
        let container = AIConfigPageView(frame: rect)
        container.wantsLayer = true
        container.layer?.backgroundColor = DS.current.window.cgColor
        container.themeStyle = { [weak self] theme in self?.applyTheme(theme) }
        win.contentView = container
        page = container

        addLabel("AI API 配置与服务联通", size: 20, bold: true,
                 frame: NSRect(x: 20, y: 718, width: 780, height: 28))
        addLabel("同一时间只启用一个推理服务。配置写入本机 0600 文件；测试连接 / 拉取模型 / 测试对话都发真实 HTTP 请求。",
                 size: 11, secondary: true,
                 frame: NSRect(x: 20, y: 688, width: 780, height: 24))

        addLabel("服务商，可输入「本地」「远程」「智谱」「kimi」等关键词筛选", size: 12, bold: true,
                 frame: NSRect(x: 20, y: 656, width: 780, height: 20))
        searchField = NSSearchField(frame: NSRect(x: 20, y: 624, width: 780, height: 28))
        searchField.placeholderString = "搜索服务商；也可直接输入 http(s) 自定义地址"
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.delegate = self
        page?.addSubview(searchField)

        vendorPopup = NSPopUpButton(frame: NSRect(x: 20, y: 590, width: 420, height: 28))
        vendorPopup.target = self
        vendorPopup.action = #selector(vendorChanged(_:))
        page?.addSubview(vendorPopup)
        vendorHintLabel = addLabel("", size: 11, secondary: true,
                                   frame: NSRect(x: 460, y: 578, width: 340, height: 42))
        vendorHintLabel.lineBreakMode = .byWordWrapping
        vendorHintLabel.maximumNumberOfLines = 3

        addLabel("服务地址，留空则用预设，也可直接填 http(s) 自定义", size: 12, bold: true,
                 frame: NSRect(x: 20, y: 552, width: 780, height: 20))
        baseField = editableField(NSRect(x: 20, y: 520, width: 780, height: 28))
        baseField.placeholderString = "http://127.0.0.1:11434/v1"

        addLabel("API Key，密码态保存；留空时可用环境变量 DURN_AI_API_KEY / YUELIAI_API_KEY",
                 size: 12, bold: true,
                 frame: NSRect(x: 20, y: 484, width: 780, height: 20))
        keyField = NSSecureTextField(frame: NSRect(x: 20, y: 452, width: 780, height: 28))
        keyField.placeholderString = "可留空，本地服务通常不需要密钥"
        keyField.delegate = self
        page?.addSubview(keyField)

        addLabel("默认模型", size: 12, bold: true,
                 frame: NSRect(x: 20, y: 416, width: 400, height: 20))
        modelCombo = NSComboBox(frame: NSRect(x: 20, y: 384, width: 400, height: 28))
        modelCombo.isEditable = true
        modelCombo.delegate = self
        page?.addSubview(modelCombo)
        addLabel("向量模型，预留，不参与对话", size: 12, bold: true,
                 frame: NSRect(x: 440, y: 416, width: 360, height: 20))
        embedField = editableField(NSRect(x: 440, y: 384, width: 360, height: 28))

        addLabel("temperature", size: 11, frame: NSRect(x: 20, y: 352, width: 120, height: 18))
        temperatureField = editableField(NSRect(x: 20, y: 322, width: 120, height: 26))
        addLabel("max_tokens", size: 11, frame: NSRect(x: 160, y: 352, width: 120, height: 18))
        maxTokensField = editableField(NSRect(x: 160, y: 322, width: 120, height: 26))
        addLabel("超时，秒", size: 11, frame: NSRect(x: 300, y: 352, width: 120, height: 18))
        timeoutField = editableField(NSRect(x: 300, y: 322, width: 120, height: 26))

        addLabel("解析后的真实端点", size: 12, bold: true,
                 frame: NSRect(x: 20, y: 292, width: 780, height: 20))
        endpointLabel = addLabel("", size: 11,
                                frame: NSRect(x: 20, y: 232, width: 780, height: 56))
        endpointLabel.lineBreakMode = .byWordWrapping
        endpointLabel.maximumNumberOfLines = 4

        statusLabel = addLabel("尚未测试 · 点「测试连接」验证服务可达，点「发送测试对话」验证能否真的出答案",
                              size: 12, frame: NSRect(x: 20, y: 176, width: 780, height: 48))
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 3

        let row1: [(String, Selector, CGFloat, CGFloat)] = [
            ("测试连接", #selector(testConnection(_:)), 20, 120),
            ("拉取模型", #selector(fetchModels(_:)), 150, 120),
            ("发送测试对话", #selector(sendTestChat(_:)), 280, 140),
            ("保存配置", #selector(saveConfig(_:)), 430, 120),
            ("恢复默认", #selector(resetConfig(_:)), 560, 120)
        ]
        for (title, action, x, w) in row1 {
            addButton(title, action: action, frame: NSRect(x: x, y: 132, width: w, height: 30))
        }
        let row2: [(String, Selector, CGFloat, CGFloat)] = [
            ("打开配置文件…", #selector(openConfigFile(_:)), 20, 140),
            ("在截图翻译里试跑", #selector(openCapture(_:)), 170, 160),
            ("关闭", #selector(closeWindow(_:)), 340, 100)
        ]
        for (title, action, x, w) in row2 {
            addButton(title, action: action, frame: NSRect(x: x, y: 92, width: w, height: 30))
        }
        addLabel("Anthropic 原生接口不是 OpenAI chat；切换到它时会明确提示不能直连，不会假装可用。",
                 size: 11, secondary: true, frame: NSRect(x: 20, y: 48, width: 780, height: 28))

        window = win
        container.applyTheme()
        rebuildVendorPopup()
        render()
    }

    /// 主题变化时统一重刷窗口底、文本与输入区，避免残留旧主题的 CGColor 快照。
    private func applyTheme(_ theme: DS.Theme) {
        guard let page else { return }
        DS.applyTheme(theme, to: page, window: window)
    }

    @discardableResult
    private func addLabel(_ text: String, size: CGFloat, bold: Bool = false,
                          secondary: Bool = false, frame: NSRect) -> NSTextField {
        let field = NSTextField(frame: frame)
        field.stringValue = text
        field.isEditable = false
        field.isBezeled = false
        field.drawsBackground = false
        // 走 DS 字号档：跟随系统首选字号缩放，且不低于 11pt 可读下限（此前有 10pt 直写）。
        field.font = DS.Font.scaled(size, weight: bold ? .bold : .regular)
        field.textColor = secondary ? DS.current.textSecondary : DS.current.text
        field.identifier = secondary ? DS.Role.secondary : DS.Role.text
        field.lineBreakMode = .byWordWrapping
        page?.addSubview(field)
        return field
    }

    private func editableField(_ frame: NSRect) -> NSTextField {
        let field = NSTextField(frame: frame)
        field.isEditable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.font = DS.Font.scaled(12)
        field.delegate = self
        page?.addSubview(field)
        return field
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

    // MARK: - 展示 / 刷新

    public func show() {
        buildIfNeeded()
        config = DurnAIConfigStore.load(root: configRoot)
        rebuildVendorPopup()
        render()
        if let win = window { DurnWindowPresentation.presentCentered(win) }
    }

    public func showForDiagnostics() {
        buildIfNeeded()
        rebuildVendorPopup()
        render()
        if let win = window { DurnWindowPresentation.centerOnMainScreen(win) }
        window?.makeKeyAndOrderFront(nil)
    }

    public func configureForDiagnostics(root: String) {
        configRoot = root
        config = DurnAIConfigStore.load(root: root)
        lastConnection = nil
        lastChat = nil
    }

    public var windowNumberForDiagnostics: Int { window?.windowNumber ?? -1 }
    public var diagnosticsContentView: NSView? { window?.contentView }

    private func rebuildVendorPopup() {
        vendorPopup.removeAllItems()
        for vendor in filteredVendors {
            vendorPopup.addItem(withTitle: "\(vendor.title) · \(vendor.id)")
        }
        if let index = filteredVendors.firstIndex(where: {
            $0.id == DurnAIVendorCatalog.find(config.vendor)?.id
        }) {
            vendorPopup.selectItem(at: index)
        } else if !filteredVendors.isEmpty {
            vendorPopup.selectItem(at: 0)
        }
    }

    private func render() {
        guard window != nil else { return }
        isProgrammaticUpdate = true
        baseField.stringValue = config.apiBase
        keyField.stringValue = config.apiKey
        modelCombo.stringValue = config.model
        embedField.stringValue = config.embedModel
        temperatureField.stringValue = String(config.temperature)
        maxTokensField.stringValue = String(config.maxTokens)
        timeoutField.stringValue = String(config.timeoutSeconds)
        isProgrammaticUpdate = false

        updateEndpointPreview()
        let vendor = DurnAIVendorCatalog.find(config.vendor)
        vendorHintLabel.stringValue = [
            vendor.map { "预设：\($0.title) · \($0.isLocal ? "本地" : "远程")" } ?? "自定义地址",
            DurnAIVendorCatalog.compatibilityNote(for: config.vendor) ?? ""
        ].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func collectFromControls() -> DurnAIConfiguration {
        var next = config
        next.apiBase = baseField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        next.apiKey = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        next.model = modelCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        next.embedModel = embedField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        next.temperature = Double(temperatureField.stringValue) ?? config.temperature
        next.maxTokens = Int(maxTokensField.stringValue) ?? config.maxTokens
        next.timeoutSeconds = Double(timeoutField.stringValue) ?? config.timeoutSeconds
        return next
    }

    private func setStatus(_ text: String) {
        statusLabel.stringValue = text
    }

    /// AI 配置窗口的所有结果同时进入全局提示中心：
    /// 成功、保存失败、连接错误在窗口失焦或用户暂时看向别处时也不会丢。
    private func notify(_ kind: DurnNotice.Kind, _ title: String, _ detail: String? = nil) {
        DurnNoticeCenter.shared.show(DurnNotice(kind: kind, title: title,
                                                detail: detail, source: "ai-config"))
    }

    private func updateEndpointPreview() {
        let e = config.endpoints
        endpointLabel.stringValue =
            "chat   : \(e.chatURLString)\n"
            + "models : \(e.modelsURLString)\n"
            + "协议   : \(e.style.rawValue) · \(e.isLocal ? "本机" : "远程") · \(config.safeSummary)"
    }

    // MARK: - 搜索与厂商选择

    public func controlTextDidChange(_ obj: Notification) {
        guard !isProgrammaticUpdate else { return }
        config = collectFromControls()
        updateEndpointPreview()
    }

    @objc private func searchChanged(_ sender: Any?) {
        let text = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("http://") || text.lowercased().hasPrefix("https://") {
            config.vendor = "custom"
            config.apiBase = text
            filteredVendors = DurnAIVendorCatalog.all
            rebuildVendorPopup()
            render()
            setStatus("已使用自定义地址：\(text)，点「保存配置」后生效")
            return
        }
        filteredVendors = DurnAIVendorCatalog.search(text)
        rebuildVendorPopup()
        setStatus(filteredVendors.isEmpty
                  ? "没有匹配的服务商；可直接输入 http(s) 自定义地址"
                  : "匹配 \(filteredVendors.count) 个服务商")
    }

    @objc private func vendorChanged(_ sender: Any?) {
        let index = vendorPopup.indexOfSelectedItem
        guard index >= 0, index < filteredVendors.count else { return }
        let vendor = filteredVendors[index]
        config.vendor = vendor.id
        config.apiBase = ""
        config.model = vendor.defaultModel
        render()
        rebuildVendorPopup()
        if let note = DurnAIVendorCatalog.compatibilityNote(for: vendor.id) {
            setStatus("注意：\(note)")
        } else {
            setStatus("已选择 \(vendor.title) · 默认模型 \(vendor.defaultModel) · 点「保存配置」后生效")
        }
    }

    // MARK: - 真 HTTP 动作

    @MainActor
    private func runConnectionTest(updateModels: Bool) async {
        let active = collectFromControls()
        setStatus("正在连接 \(active.endpoints.modelsURLString) …")
        let result = await DurnAIService.testConnection(config: active)
        lastConnection = result
        if updateModels, !result.models.isEmpty {
            modelCombo.removeAllItems()
            modelCombo.addItems(withObjectValues: result.models)
            modelCombo.stringValue = active.model
        }
        setStatus(result.ok
                  ? "连接成功 · HTTP \(result.httpCode) · \(result.elapsedMilliseconds)ms · \(result.detail)"
                  : "连接失败 · \(result.status) · \(result.detail)")
        if result.ok {
            notify(.success,
                   updateModels ? "已拉取 \(result.models.count) 个模型" : "AI 连接正常",
                   "HTTP \(result.httpCode) · \(result.elapsedMilliseconds)ms · \(active.model)")
        } else {
            notify(.error,
                   updateModels ? "AI 模型拉取失败" : "AI 连接失败",
                   "\(result.status) · \(result.detail)")
        }
    }

    @MainActor
    private func runChatTest() async {
        let active = collectFromControls()
        setStatus("正在向 \(active.endpoints.chatURLString) 发送真实对话…")
        let result = await DurnAIService.sendTestChat(config: active)
        lastChat = result
        setStatus(result.ok
                  ? "对话成功 · HTTP \(result.httpCode) · \(result.elapsedMilliseconds)ms · 回复：\(result.answer.prefix(60))"
                  : "对话失败 · \(result.status) · \(result.detail)")
        if result.ok {
            notify(.success, "AI 测试对话成功",
                   "HTTP \(result.httpCode) · \(result.elapsedMilliseconds)ms · \(active.model)")
        } else {
            notify(.error, "AI 测试对话失败", "\(result.status) · \(result.detail)")
        }
    }

    @objc private func testConnection(_ sender: Any?) {
        Task { @MainActor in await runConnectionTest(updateModels: false) }
    }

    @objc private func fetchModels(_ sender: Any?) {
        Task { @MainActor in await runConnectionTest(updateModels: true) }
    }

    @objc private func sendTestChat(_ sender: Any?) {
        Task { @MainActor in await runChatTest() }
    }

    // MARK: - 真写盘 / 真动作

    @objc private func saveConfig(_ sender: Any?) {
        let next = collectFromControls()
        guard !next.model.isEmpty, !next.endpoints.chatURLString.isEmpty else {
            setStatus("保存失败：模型与解析后的对话地址都不能为空")
            notify(.error, "AI 配置未保存", "模型与解析后的对话地址不能为空")
            return
        }
        guard DurnAIConfigStore.save(next, root: configRoot) else {
            setStatus("保存失败：本机配置文件不可写")
            notify(.error, "AI 配置保存失败", "本机配置文件不可写，未做任何修改")
            return
        }
        config = next
        setStatus("配置已保存到本机，权限 0600：\(next.safeSummary)")
        notify(.success, "AI 配置已保存", "\(next.safeSummary) · 权限 0600")
        updateEndpointPreview()
    }

    @objc private func resetConfig(_ sender: Any?) {
        let defaults = DurnAIConfiguration.default
        guard DurnAIConfigStore.save(defaults, root: configRoot) else {
            setStatus("恢复默认失败：本机配置文件不可写")
            notify(.error, "恢复默认 AI 配置失败", "本机配置文件不可写")
            return
        }
        config = defaults
        filteredVendors = DurnAIVendorCatalog.all
        searchField.stringValue = ""
        rebuildVendorPopup()
        render()
        setStatus("已恢复默认配置：\(defaults.safeSummary)")
        notify(.success, "已恢复默认 AI 配置", defaults.safeSummary)
    }

    @objc private func openConfigFile(_ sender: Any?) {
        let path = DurnAIConfigStore.path(root: configRoot)
        guard FileManager.default.fileExists(atPath: path) else {
            setStatus("配置文件尚不存在，请先点「保存配置」")
            notify(.warning, "AI 配置文件尚不存在", "请先点「保存配置」写入本机")
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
        setStatus("已用系统默认应用打开本机配置文件，权限 0600，含密钥，请自行妥善保管")
        notify(.warning, "AI 配置文件已打开", "文件含 API Key，请勿分享或上传")
    }

    @objc private func openCapture(_ sender: Any?) {
        // 真入口：K-034 窗口的 LLM 通道现在读的就是这份统一配置。
        DurnCaptureWindowController.shared.show()
        setStatus("已打开截图 / 翻译 / 录屏窗口；三通道里的 LLM 会使用当前统一配置")
        notify(.info, "截图 / 翻译窗口已打开", "LLM 通道使用当前统一配置")
    }

    @objc private func closeWindow(_ sender: Any?) { window?.orderOut(nil) }

    // MARK: - 诊断注入点（只驱动真实动作）

    public func setSearchForDiagnostics(_ text: String) {
        buildIfNeeded()
        searchField.stringValue = text
        searchChanged(nil)
    }

    public func selectVendorForDiagnostics(_ id: String) {
        buildIfNeeded()
        config.vendor = id
        config.apiBase = ""
        filteredVendors = DurnAIVendorCatalog.all
        searchField.stringValue = ""
        rebuildVendorPopup()
        render()
    }

    public func setAPIKeyForDiagnostics(_ key: String) {
        buildIfNeeded()
        keyField.stringValue = key
        config = collectFromControls()
    }

    /// 证据截图前只清 UI 显示，不动已保存的配置真源：
    /// 既不泄漏密钥，也不让交付图里出现一长串密码掩码圆点。
    public func clearKeyDisplayForDiagnostics() {
        buildIfNeeded()
        isProgrammaticUpdate = true
        keyField.stringValue = ""
        isProgrammaticUpdate = false
    }

    public func saveForDiagnostics() { buildIfNeeded(); saveConfig(nil) }

    @MainActor public func testConnectionForDiagnostics() async {
        await runConnectionTest(updateModels: false)
    }

    @MainActor public func fetchModelsForDiagnostics() async {
        await runConnectionTest(updateModels: true)
    }

    @MainActor public func sendTestChatForDiagnostics() async {
        await runChatTest()
    }

    public func stateForDiagnostics() -> DurnAIConfigWindowState {
        buildIfNeeded()
        var buttons: [String] = []
        if let content = window?.contentView {
            for sub in content.subviews {
                if let button = sub as? NSButton,
                   !(button is NSPopUpButton), button.target === self {
                    buttons.append(button.title)
                }
            }
        }
        let e = config.endpoints
        return DurnAIConfigWindowState(
            windowTitle: window?.title ?? "",
            actionButtons: buttons.sorted(),
            vendorCount: filteredVendors.count,
            selectedVendor: config.vendor,
            chatURL: e.chatURLString,
            modelsURL: e.modelsURLString,
            requestStyle: e.style.rawValue,
            isLocal: e.isLocal,
            model: modelCombo.stringValue,
            modelChoices: modelCombo.objectValues.compactMap { $0 as? String },
            statusText: statusLabel.stringValue,
            safeSummary: config.safeSummary,
            compatibilityNote: DurnAIVendorCatalog.compatibilityNote(for: config.vendor) ?? "")
    }
}
