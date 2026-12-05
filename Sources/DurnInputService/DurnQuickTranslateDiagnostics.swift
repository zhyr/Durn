import AppKit
import CoreGraphics
import Foundation
import DurnProtocol

// K-035 自检，K-039 按需求文本把两个翻译快捷键改为 Ctrl+A / Command+S。
// 真链路口径与 K-034 一致：
//   · 白底黑字程序生成真图 → Vision OCR 真识别 → Apple Translation 真调用 →
//     本机 Ollama OpenAI 兼容端点真 HTTP 请求。
//   · 只注入「读到的文本」和「输入图片」这两处输入，绝不注入译文或成功状态。
//   · Carbon 全局热键只验证注册；回调验证如实为 false 并写明原因。
//   · 另外两个动作（Ctrl+1 截图 / Ctrl+Command+S 录屏）由 --diagnose-hotkeys 覆盖。

public struct DurnQuickTranslateDiagnosticsReport: Codable, Equatable {
    public var healthy: Bool
    public var page: String
    public var windowMapped: Bool
    public var screenshotSource: String
    public var screenshotUsable: Bool
    public var actionButtons: [String]
    public var settingTitles: [String]
    public var settingStates: [Bool]

    public var hotKeyCopyTranslate: String
    public var hotKeyScreenshotTranslate: String
    public var hotKeyScreenshot: String
    public var hotKeyScreenRecording: String
    public var oldBindingsRetired: Bool
    public var capsLockIgnored: Bool
    public var routerStrict: Bool
    public var passThroughWithoutText: Bool
    public var passThroughStaleClipboard: Bool
    public var consumeAXSelection: Bool
    public var consumeFreshClipboard: Bool
    public var consumeScreenshot: Bool
    public var throttleDedupes: Bool

    public var settingsPersisted: Bool
    public var settingsAffectDecision: Bool
    public var axTrusted: Bool
    public var axReadChannel: String
    public var clipboardFallbackWorks: Bool

    public var carbonHandlerInstalled: Bool
    public var carbonRegistered: [String]
    public var carbonFailures: [String]
    public var carbonCallbackVerified: Bool
    public var carbonLimitation: String
    public var carbonSelectionNotGloballyRegistered: Bool

    public var systemServicesHaveTranslation: Bool
    public var translationFrameworkPresent: Bool
    public var appleStatusSelection: String
    public var appleHonest: Bool
    public var selectionNeverUsedLLM: Bool
    public var selectionTranslatedText: String

    public var ocrText: String
    public var ocrRecognized: Bool
    public var chainStages: [String]
    public var llmStatus: String
    public var llmDetail: String
    public var llmHonest: Bool
    public var llmReached: Bool
    public var screenshotTranslatedText: String
    public var screenshotChannel: String
    public var screenshotSavedPath: String
    public var screenshotSavedBytes: Int64
    public var translationDiffersFromOriginal: Bool

    public var menuCount: Int
    public var menuActionIsReal: Bool
    public var editedTranslationCopied: Bool
    public var sendTextNotificationText: String
    public var statusText: String
    public var lastError: String
}

private final class QuickTranslateCommitObserver {
    private var token: NSObjectProtocol?
    private(set) var text = ""

    init() {
        token = NotificationCenter.default.addObserver(
            forName: DurnRecorderActions.sendTextNotification, object: nil, queue: nil
        ) { [weak self] note in
            self?.text = note.userInfo?[DurnRecorderActions.textKey] as? String ?? ""
        }
    }

    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}

public enum DurnQuickTranslateDiagnostics {
    private static func failure(_ error: String) -> DurnQuickTranslateDiagnosticsReport {
        DurnQuickTranslateDiagnosticsReport(
            healthy: false, page: "", windowMapped: false,
            screenshotSource: "none", screenshotUsable: false,
            actionButtons: [], settingTitles: [], settingStates: [],
            hotKeyCopyTranslate: "", hotKeyScreenshotTranslate: "",
            hotKeyScreenshot: "", hotKeyScreenRecording: "",
            oldBindingsRetired: false, capsLockIgnored: false, routerStrict: false,
            passThroughWithoutText: false, passThroughStaleClipboard: false,
            consumeAXSelection: false, consumeFreshClipboard: false,
            consumeScreenshot: false, throttleDedupes: false,
            settingsPersisted: false, settingsAffectDecision: false,
            axTrusted: false, axReadChannel: "", clipboardFallbackWorks: false,
            carbonHandlerInstalled: false, carbonRegistered: [], carbonFailures: [],
            carbonCallbackVerified: false, carbonLimitation: "",
            carbonSelectionNotGloballyRegistered: false,
            systemServicesHaveTranslation: false, translationFrameworkPresent: false,
            appleStatusSelection: "", appleHonest: false,
            selectionNeverUsedLLM: false, selectionTranslatedText: "",
            ocrText: "", ocrRecognized: false, chainStages: [],
            llmStatus: "", llmDetail: "", llmHonest: false, llmReached: false,
            screenshotTranslatedText: "", screenshotChannel: "", screenshotSavedPath: "",
            screenshotSavedBytes: 0, translationDiffersFromOriginal: false,
            menuCount: 0, menuActionIsReal: false,
            editedTranslationCopied: false, sendTextNotificationText: "",
            statusText: "", lastError: error)
    }

    /// 白底黑字纯英文真图（不改 K-034 共用的中英混排图）。
    /// 语言对明确 en→zh，用来证明 LLM 兜底给的是译文而不是原文回填。
    public static func makeEnglishTestImage() -> CGImage? {
        let width = 800, height = 240
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let text = "Good morning, have a nice day" as NSString
        text.draw(at: CGPoint(x: 40, y: 90), withAttributes: [
            .font: NSFont.boldSystemFont(ofSize: 42),
            .foregroundColor: NSColor.black
        ])
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// 必须 @MainActor：probe 会真的创建 NSWindow、NSTextView 并取窗口截图。
    @MainActor
    public static func probe(screenshotPath: String? = nil) async -> DurnQuickTranslateDiagnosticsReport {
        let root = NSTemporaryDirectory() + "durn-quick-translate-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }

        let center = DurnQuickTranslateCenter.shared
        center.configure(root: root)
        center.clear()
        let controller = DurnQuickTranslateWindowController.shared

        // ① K-039：四个动作严格按需求文本路由，K-035 旧映射必须真的作废。
        func snap(_ keyCode: UInt16, _ mods: KeyEventModifiers) -> DurnKeyEventSnapshot {
            DurnKeyEventSnapshot(keyCode: keyCode, characters: nil,
                                 charactersIgnoringModifiers: nil, modifiers: mods)
        }
        let hotKeyCopyTranslate = DurnHotKeyCatalog.resolve(snap(0, .control))?.rawValue ?? ""
        let hotKeyScreenshotTranslate = DurnHotKeyCatalog.resolve(snap(1, .command))?.rawValue ?? ""
        let hotKeyScreenshot = DurnHotKeyCatalog.resolve(snap(18, .control))?.rawValue ?? ""
        let hotKeyScreenRecording =
            DurnHotKeyCatalog.resolve(snap(1, [.control, .command]))?.rawValue ?? ""
        let oldBindingsRetired = DurnHotKeyCatalog.resolve(snap(1, .control)) == nil
            && DurnQuickTranslateRouter.action(for: snap(1, .control)) == nil
            && DurnQuickTranslateRouter.action(for: snap(18, .control)) == nil
        // K-037：Caps Lock 亮灯时四个热键仍然必须命中。
        let capsLockIgnored = DurnHotKeyCatalog.all.allSatisfy { id in
            let binding = DurnHotKeyCatalog.binding(id)
            let bits = binding.modifierBits | KeyEventModifiers.capsLock.rawValue
            return DurnHotKeyCatalog.resolve(
                snap(binding.keyCode, KeyEventModifiers(rawValue: bits))) == id
        }
        let routerStrict = DurnHotKeyCatalog.resolve(snap(0, [.control, .shift])) == nil
            && DurnHotKeyCatalog.resolve(snap(1, [.command, .shift])) == nil
            && DurnHotKeyCatalog.resolve(snap(1, [])) == nil
            && DurnHotKeyCatalog.resolve(snap(18, [.control, .option])) == nil
            && DurnHotKeyCatalog.resolve(snap(2, .control)) == nil

        // ② Ctrl+A 消费 / 放行策略：没有明确意图时绝不吞掉宿主「移到行首」。
        func reading(_ text: String, _ channel: String, _ changed: Bool) -> DurnSelectedTextReading {
            DurnSelectedTextReading(text: text, channel: channel, detail: "诊断构造",
                                    accessibilityTrusted: channel == "axSelection",
                                    clipboardGeneration: 7,
                                    clipboardChangedSinceBaseline: changed)
        }
        let ax = reading("Hello World", "axSelection", true)
        let policy = DurnQuickTranslatePolicy.self
        let defaults = DurnQuickTranslateSettings.default
        let passThroughWithoutText = policy.decision(
            action: .selection, settings: defaults, reading: .empty) == .passThrough
        let passThroughStaleClipboard = policy.decision(
            action: .selection, settings: defaults,
            reading: reading("Old copy", "clipboard", false)) == .passThrough
        let consumeAXSelection = policy.decision(
            action: .selection, settings: defaults, reading: ax) == .consumeAndTranslate
        let consumeFreshClipboard = policy.decision(
            action: .selection, settings: defaults,
            reading: reading("Just copied", "clipboard", true)) == .consumeAndTranslate
        let consumeScreenshot = policy.decision(
            action: .screenshot, settings: defaults) == .consumeAndTranslate

        // ③ IMK 与 Carbon 双通道去重。
        let throttle = DurnQuickTranslateThrottle()
        let throttleDedupes = throttle.shouldPerform(.selection, now: 100)
            && !throttle.shouldPerform(.selection, now: 100.1)
            && throttle.shouldPerform(.selection, now: 100.5)

        // ④ 设置真写盘、真影响判定。
        var disabledSelection = defaults
        disabledSelection.selectionHotKeyEnabled = false
        let settingsPersisted = center.updateSettings(disabledSelection)
        let reloaded = DurnQuickTranslateSettingsStore.load(root: root)
        let settingsAffectDecision = policy.decision(
            action: .selection, settings: reloaded, reading: ax) == .disabled
        _ = center.updateSettings(defaults)

        // ⑤ 选中 / 复制双通道读取。
        let axTrusted = AXIsProcessTrusted()
        let axRead = DurnSelectedTextReader.read(
            trusted: true, selection: { "  Hello World  " }, clipboard: { "" },
            generation: { 7 }, baseline: 6)
        let clipRead = DurnSelectedTextReader.read(
            trusted: false, selection: { nil }, clipboard: { "Copied text" },
            generation: { 7 }, baseline: 6)
        let clipboardFallbackWorks = clipRead.channel == "clipboard"
            && clipRead.text == "Copied text" && !clipRead.accessibilityTrusted

        // ⑥ Carbon 全局热键：注册状态与「回调是否验证」严格分开。
        // 默认只全局注册 Ctrl+1 截图与 Ctrl+Command+S 录屏，绝不接管宿主
        // Ctrl+A 行首与 Command+S 保存。
        let carbon = center.registerGlobalHotKeys()
        let carbonSelectionNotGloballyRegistered = !carbon.registeredActions.contains {
            $0.hasPrefix("Ctrl+A") || $0.hasPrefix("Command+S")
        }

        // ⑦ 「系统默认自带翻译」真源：系统 Services 里没有翻译服务，
        //    唯一可编程入口是 Translation.framework。
        let services = (try? FileManager.default.contentsOfDirectory(
            atPath: "/System/Library/Services")) ?? []
        let systemServicesHaveTranslation = services.contains {
            $0.lowercased().contains("translat")
        }
        let translationFrameworkPresent = FileManager.default.fileExists(
            atPath: "/System/Library/Frameworks/Translation.framework")

        // ⑧ Ctrl+A：只走系统翻译，绝不拿 LLM 译文冒充。
        center.clear()
        await center.run(action: .selection, source: .diagnostics, reading: ax)
        let selection = center.result
        let appleStatusSelection = selection.steps.first { $0.stage == "apple" }?.status ?? ""
        let appleHonest = !appleStatusSelection.isEmpty
            && (appleStatusSelection == "ok"
                ? !selection.translatedText.isEmpty
                : selection.translatedText.isEmpty)
        let selectionNeverUsedLLM = !selection.steps.contains { $0.stage == "llm" }

        // ⑨ Command+S：真 OCR → 真系统翻译 → 真 LLM 兜底。
        // 纯英文真图：语言对明确 en→zh，能验证译文确实不是「回填原文」。
        guard let image = makeEnglishTestImage() else {
            return failure("测试图生成失败")
        }
        center.clear()
        await center.run(action: .screenshot, source: .diagnostics, imageOverride: image)
        let shot = center.result
        let chainStages = shot.steps.map(\.stage)
        let llmStatus = shot.steps.first { $0.stage == "llm" }?.status ?? "notRun"
        let llmDetail = shot.steps.first { $0.stage == "llm" }?.detail ?? ""
        let llmReached = chainStages.contains("llm")
        let llmHonest = llmStatus == "ok"
            ? !shot.translatedText.isEmpty
            : (shot.translatedText.isEmpty && llmStatus != "notRun")
        let translationDiffersFromOriginal = !shot.translatedText.isEmpty
            && shot.translatedText != shot.originalText
        var screenshotBytes: Int64 = 0
        if !shot.savedScreenshotPath.isEmpty,
           let attrs = try? FileManager.default.attributesOfItem(atPath: shot.savedScreenshotPath),
           let size = attrs[.size] as? NSNumber {
            screenshotBytes = size.int64Value
        }

        // ⑩ 窗口真实渲染 + 截图证据。
        controller.showForDiagnostics()
        try? await Task.sleep(nanoseconds: 220_000_000)
        let state = controller.stateForDiagnostics()
        let capture = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let screenshotPath {
            _ = DurnWindowCapture.writePNG(capture.image, to: screenshotPath)
        }

        // ⑪ 编辑后的译文：复制 / 上屏取的都是编辑后的内容。
        let edited = "诊断编辑后的译文 ABC"
        controller.setEditedTranslationForDiagnostics(edited)
        controller.clickCopyForDiagnostics()
        let editedTranslationCopied = (NSPasteboard.general.string(forType: .string) == edited)
        let observer = QuickTranslateCommitObserver()
        controller.clickSendForDiagnostics()
        let sentText = observer.text

        // ⑫ 菜单唯一入口 + 真实 action。
        var menuCount = 0
        var menuActionIsReal = false
        func scan(_ menu: NSMenu) {
            for item in menu.items {
                if item.title == "快速翻译…" {
                    menuCount += 1
                    menuActionIsReal = item.action == #selector(DurnMenuActions.openQuickTranslate(_:))
                        && (item.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared
                }
                if let sub = item.submenu { scan(sub) }
            }
        }
        scan(DurnMenuActions.makeMenu(settings: .default, version: "0.1.0"))

        let requiredButtons = ["重新翻译当前原文", "复制译文", "上屏译文", "清空", "关闭",
                               "申请辅助功能授权…", "打开系统翻译设置…", "重新注册全局热键",
                               "试跑 Command+S 链路"]
        let buttonsOK = requiredButtons.allSatisfy { state.actionButtons.contains($0) }
        // 八个开关的标题必须逐字带上需求文本里的四个组合键，不能只改逻辑不改界面。
        let settingTitles = state.settingTitles.joined(separator: " | ")
        let settingsCarryRequirementText = ["Ctrl+A", "Command+S", "Ctrl+1", "Ctrl+Command+S"]
            .allSatisfy { settingTitles.contains($0) }

        // 显式括号：K-034 踩过 && / ?? / || 优先级导致假通过的坑。
        let healthy = (hotKeyCopyTranslate == "copyTranslate")
            && (hotKeyScreenshotTranslate == "screenshotTranslate")
            && (hotKeyScreenshot == "screenshot")
            && (hotKeyScreenRecording == "screenRecording")
            && oldBindingsRetired && capsLockIgnored
            && routerStrict
            && passThroughWithoutText && passThroughStaleClipboard
            && consumeAXSelection && consumeFreshClipboard && consumeScreenshot
            && throttleDedupes
            && settingsPersisted && settingsAffectDecision
            && (axRead.channel == "axSelection") && clipboardFallbackWorks
            && carbon.healthy && !carbon.callbackVerified
            && carbonSelectionNotGloballyRegistered
            && !systemServicesHaveTranslation && translationFrameworkPresent
            && appleHonest && selectionNeverUsedLLM
            && !shot.originalText.isEmpty && chainStages.contains("ocr")
            && chainStages.contains("apple") && llmReached && llmHonest
            && (llmStatus != "ok" || translationDiffersFromOriginal)
            && (screenshotBytes > 0)
            && capture.isUsable && capture.windowMapped
            && buttonsOK && (state.settingTitles.count == 8)
            && settingsCarryRequirementText
            && (menuCount == 1) && menuActionIsReal
            && editedTranslationCopied && (sentText == edited)

        return DurnQuickTranslateDiagnosticsReport(
            healthy: healthy, page: "quick-translate",
            windowMapped: capture.windowMapped,
            screenshotSource: capture.source, screenshotUsable: capture.isUsable,
            actionButtons: state.actionButtons,
            settingTitles: state.settingTitles, settingStates: state.settingStates,
            hotKeyCopyTranslate: hotKeyCopyTranslate,
            hotKeyScreenshotTranslate: hotKeyScreenshotTranslate,
            hotKeyScreenshot: hotKeyScreenshot,
            hotKeyScreenRecording: hotKeyScreenRecording,
            oldBindingsRetired: oldBindingsRetired,
            capsLockIgnored: capsLockIgnored, routerStrict: routerStrict,
            passThroughWithoutText: passThroughWithoutText,
            passThroughStaleClipboard: passThroughStaleClipboard,
            consumeAXSelection: consumeAXSelection,
            consumeFreshClipboard: consumeFreshClipboard,
            consumeScreenshot: consumeScreenshot,
            throttleDedupes: throttleDedupes,
            settingsPersisted: settingsPersisted,
            settingsAffectDecision: settingsAffectDecision,
            axTrusted: axTrusted, axReadChannel: axRead.channel,
            clipboardFallbackWorks: clipboardFallbackWorks,
            carbonHandlerInstalled: carbon.handlerInstalled,
            carbonRegistered: carbon.registeredActions,
            carbonFailures: carbon.registrationFailures,
            carbonCallbackVerified: carbon.callbackVerified,
            carbonLimitation: carbon.limitation,
            carbonSelectionNotGloballyRegistered: carbonSelectionNotGloballyRegistered,
            systemServicesHaveTranslation: systemServicesHaveTranslation,
            translationFrameworkPresent: translationFrameworkPresent,
            appleStatusSelection: appleStatusSelection, appleHonest: appleHonest,
            selectionNeverUsedLLM: selectionNeverUsedLLM,
            selectionTranslatedText: selection.translatedText,
            ocrText: shot.originalText, ocrRecognized: !shot.originalText.isEmpty,
            chainStages: chainStages, llmStatus: llmStatus,
            llmDetail: llmDetail, llmHonest: llmHonest, llmReached: llmReached,
            screenshotTranslatedText: shot.translatedText,
            screenshotChannel: shot.channel,
            screenshotSavedPath: shot.savedScreenshotPath,
            screenshotSavedBytes: screenshotBytes,
            translationDiffersFromOriginal: translationDiffersFromOriginal,
            menuCount: menuCount, menuActionIsReal: menuActionIsReal,
            editedTranslationCopied: editedTranslationCopied,
            sendTextNotificationText: sentText,
            statusText: state.statusText,
            lastError: healthy ? "" : "见各布尔字段；任一为 false 都不放宽断言")
    }
}
