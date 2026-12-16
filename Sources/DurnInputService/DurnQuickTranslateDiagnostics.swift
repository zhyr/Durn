import AppKit
import CoreGraphics
import Foundation
import ImageIO
import DurnProtocol

// K-035 自检，K-039 按需求文本把两个翻译快捷键改为 Ctrl+A / Command+S。
// 2026-12 修正实现方向：截图翻译 = 框选区域 → helper 抓屏裁剪 → 系统 Vision OCR →
// 系统翻译（不经过任何云端 AI / 用户 AI 配置）；第二列英文翻译 = 系统优先、AI 补充、硬超时。
// 真链路口径：只注入「读到的文本」「输入图片」「框选矩形」三处输入，绝不注入译文或成功状态。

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
    public var systemStatusEnglish: String
    public var systemStatusChinese: String

    public var ocrText: String
    public var ocrRecognized: Bool
    public var chainStages: [String]
    public var screenshotUsesAI: Bool
    public var chineseSourceNotTranslated: Bool
    public var blankImageNoFakeText: Bool
    public var garbageOCRRejected: Bool
    public var regionCancelHonest: Bool
    public var regionCropOCR: String
    public var regionCropCorrect: Bool
    public var realCaptureRegionLabel: String
    public var windowPath: String
    public var windowPathTranslated: String
    public var initialFrontmostApp: String

    public var englishColumnText: String
    public var englishColumnLegacyStatus: String
    public var englishColumnLegacyElapsedMs: Int
    public var englishColumnNewStatus: String
    public var englishColumnNewElapsedMs: Int
    public var englishColumnNewRows: [String]
    public var englishColumnNewSource: String
    public var englishColumnNewMessage: String
    public var englishColumnTerminal: Bool

    public var screenshotTranslatedText: String
    public var screenshotElapsedMs: Int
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
            systemStatusEnglish: "", systemStatusChinese: "",
            ocrText: "", ocrRecognized: false, chainStages: [],
            screenshotUsesAI: false, chineseSourceNotTranslated: false,
            blankImageNoFakeText: false, garbageOCRRejected: false,
            regionCancelHonest: false, regionCropOCR: "", regionCropCorrect: false,
            realCaptureRegionLabel: "", windowPath: "", windowPathTranslated: "",
            initialFrontmostApp: "",
            englishColumnText: "", englishColumnLegacyStatus: "",
            englishColumnLegacyElapsedMs: 0, englishColumnNewStatus: "",
            englishColumnNewElapsedMs: 0, englishColumnNewRows: [],
            englishColumnNewSource: "", englishColumnNewMessage: "",
            englishColumnTerminal: false,
            screenshotTranslatedText: "", screenshotElapsedMs: 0,
            screenshotChannel: "", screenshotSavedPath: "",
            screenshotSavedBytes: 0, translationDiffersFromOriginal: false,
            menuCount: 0, menuActionIsReal: false,
            editedTranslationCopied: false, sendTextNotificationText: "",
            statusText: "", lastError: error)
    }

    /// 白底黑字纯英文真图（不改 K-034 共用的中英混排图）。
    public static func makeEnglishTestImage() -> CGImage? {
        makeTextImage("Good morning, have a nice day", width: 900, height: 240)
    }

    /// 纯中文真图：验证「原文已是中文就不硬翻」。
    public static func makeChineseTestImage() -> CGImage? {
        makeTextImage("今天天气很好", width: 700, height: 200)
    }

    /// 纯空白图：验证 OCR 空结果不会回填任何占位文本。
    public static func makeBlankTestImage() -> CGImage? {
        let width = 600, height = 240
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// 左右两块文字的整屏尺寸真图：用来验证 helper 的区域裁剪只 OCR 框住的那一半。
    public static func makeRegionTestImage() -> CGImage? {
        let width = 1200, height = 600
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("LEFT AREA" as NSString).draw(at: CGPoint(x: 60, y: 260), withAttributes: [
            .font: NSFont.boldSystemFont(ofSize: 48),
            .foregroundColor: NSColor.black
        ])
        ("RIGHT AREA" as NSString).draw(at: CGPoint(x: 760, y: 260), withAttributes: [
            .font: NSFont.boldSystemFont(ofSize: 48),
            .foregroundColor: NSColor.black
        ])
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    private static func makeTextImage(_ text: String, width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (text as NSString).draw(at: CGPoint(x: 40, y: 90), withAttributes: [
            .font: NSFont.boldSystemFont(ofSize: 42),
            .foregroundColor: NSColor.black
        ])
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// 旧第二列链路（改前）：直接拿统一 AI 配置请求模型，不查系统翻译、不解析本机模型名。
    /// 只用于「同一输入、同一候选」的改前对照；最多等 15s，避免诊断自己挂住。
    private static func legacyEnglishColumn(text: String) async -> DurnAIChatResult? {
        let config = DurnAIConfigStore.cached()
        let messages: [[String: String]] = [
            ["role": "system",
             "content": "你是中文输入法的英译助手。把用户给出的中文翻译成 3 条不同表达的地道英文，每行一条；不要编号、不要解释、不要引号。"],
            ["role": "user", "content": "把下面这段中文翻译为英文：\(text)"]
        ]
        return await DurnEnglishTranslationChain.withDeadline(seconds: 15) {
            await DurnAIService.chat(messages: messages, config: config)
        }
    }

    /// 必须 @MainActor：probe 会真的创建 NSWindow 并取窗口截图。
    @MainActor
    public static func probe(screenshotPath: String? = nil) async -> DurnQuickTranslateDiagnosticsReport {
        let root = NSTemporaryDirectory() + "durn-quick-translate-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }

        let center = DurnQuickTranslateCenter.shared
        center.configure(root: root)
        center.clear()
        let controller = DurnQuickTranslateWindowController.shared
        // 探针会弹提示 / 窗口，之后再取「前台应用」就不准了：先记下启动时的宿主。
        // DURN_DIAG_AX_PID 只给自动化取证用：把选区测试窗口当成宿主 App。
        let forcedAXPID = ProcessInfo.processInfo.environment["DURN_DIAG_AX_PID"]
            .flatMap { pid_t($0) }
        let initialFrontmost = forcedAXPID
            .flatMap { NSRunningApplication(processIdentifier: $0) }
            ?? NSWorkspace.shared.frontmostApplication
        let initialFrontmostPID = initialFrontmost?.processIdentifier
        // 启动瞬间就把选区读出来：探针后面会弹窗口，宿主的键盘焦点可能被抢走。
        let earlyAXText: String? = {
            if let forced = ProcessInfo.processInfo.environment["DURN_DIAG_AX_TEXT"],
               !forced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return forced
            }
            guard let pid = initialFrontmostPID else { return nil }
            if case let .text(text, _) = DurnAXSelectionProbe.read(
                frontmostPID: pid, trusted: AXIsProcessTrusted()) {
                return text
            }
            return nil
        }()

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
        let carbon = center.registerGlobalHotKeys()
        let carbonSelectionNotGloballyRegistered = !carbon.registeredActions.contains {
            $0.hasPrefix("Ctrl+A") || $0.hasPrefix("Command+S")
        }

        // ⑦ 「系统默认自带翻译」真源：唯一可编程入口是 Translation.framework。
        let services = (try? FileManager.default.contentsOfDirectory(
            atPath: "/System/Library/Services")) ?? []
        let systemServicesHaveTranslation = services.contains {
            $0.lowercased().contains("translat")
        }
        let translationFrameworkPresent = FileManager.default.fileExists(
            atPath: "/System/Library/Frameworks/Translation.framework")

        // ⑧ 系统翻译真实可用性（en→zh 与 zh→en 分开记录，不假设一定能用）。
        let systemStatusEnglish = (await DurnTranslationProviders.systemStatus(
            for: DurnLanguagePair(source: "en", target: "zh-Hans"))).rawValue
        let systemStatusChinese = (await DurnTranslationProviders.systemStatus(
            for: DurnLanguagePair(source: "zh-Hans", target: "en"))).rawValue

        // ⑨ Ctrl+A：只走系统翻译，绝不拿 LLM 译文冒充。
        center.clear()
        await center.run(action: .selection, source: .diagnostics, reading: ax)
        let selection = center.result
        let appleStatusSelection = selection.steps.first { $0.stage == "apple" }?.status ?? ""
        let appleHonest = !appleStatusSelection.isEmpty
            && (appleStatusSelection == "ok"
                ? !selection.translatedText.isEmpty
                : selection.translatedText.isEmpty)
        let selectionNeverUsedLLM = !selection.steps.contains { $0.stage == "llm" }

        // ⑩ Command+S 截图翻译（注入真图，跳过框选）：系统 OCR → 系统翻译，不经过 AI。
        guard let image = makeEnglishTestImage() else {
            return failure("测试图生成失败")
        }
        center.clear()
        let screenshotStarted = Date()
        await center.run(action: .screenshot, source: .diagnostics, imageOverride: image)
        let screenshotElapsedMs = Int(Date().timeIntervalSince(screenshotStarted) * 1000)
        let shot = center.result
        let chainStages = shot.steps.map(\.stage)
        let screenshotUsesAI = chainStages.contains("llm")
        let translationDiffersFromOriginal = !shot.translatedText.isEmpty
            && shot.translatedText != shot.originalText

        // ⑩b 窗口真实渲染 + 截图证据：前台有选中文字时固定展示「选中文字」优先路径，
        // 否则展示「英文图 → 中文译文」的框选路径；后面的诊断步骤不再影响这张截图。
        if let axText = earlyAXText {
            center.clear()
            await center.run(action: .screenshot, source: .globalHotKey,
                             axFrontmostPID: initialFrontmostPID, axSelectedText: axText)
        }
        controller.showForDiagnostics()
        try? await Task.sleep(nanoseconds: 220_000_000)
        let state = controller.stateForDiagnostics()
        let capture = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let screenshotPath {
            _ = DurnWindowCapture.writePNG(capture.image, to: screenshotPath)
        }
        let usedAXPath = center.result.steps.contains {
            $0.stage == "selection" && $0.status == "ok"
        }
        let windowPath = usedAXPath ? "选中文字" : "框选截图"
        let windowPathTranslated = center.result.translatedText

        // ⑪ 中文原文不硬翻 / 空白图不伪造文字 / 乱码判定。
        center.clear()
        if let chinese = makeChineseTestImage() {
            await center.run(action: .screenshot, source: .diagnostics, imageOverride: chinese)
        }
        let chineseStep = center.result.steps.first { $0.stage == "apple" }
        let chineseSourceNotTranslated = chineseStep?.status == "sourceIsChinese"
            && center.result.translatedText.isEmpty
            && !center.result.originalText.trimmingCharacters(in: .whitespaces).isEmpty

        center.clear()
        if let blank = makeBlankTestImage() {
            await center.run(action: .screenshot, source: .diagnostics, imageOverride: blank)
        }
        let blankImageNoFakeText = center.result.originalText.isEmpty
            && center.result.translatedText.isEmpty
            && center.result.steps.contains { $0.stage == "ocr" && $0.status == "noText" }

        let garbageOCRRejected = DurnOCRSanity.evaluate(["— — —", "••••", "////"]).rejected
            && DurnOCRSanity.evaluate(["   ", ""]).rejected
            && !DurnOCRSanity.evaluate(["Hello 世界", "第二行"]).rejected

        // ⑫ 框选取消必须如实结束；框选区域必须真的裁剪（helper inputPath + rect）。
        var cancelStatus = ""
        let originalSelector = center.regionSelector
        center.regionSelector = { $0(nil) }
        center.clear()
        await center.run(action: .screenshot, source: .diagnostics)
        cancelStatus = center.result.statusText
        let regionCancelHonest = cancelStatus.contains("已取消截图翻译")
            && !center.result.steps.contains { $0.stage == "capture" }
        center.regionSelector = originalSelector

        var regionCropOCR = ""
        var regionCropCorrect = false
        if let regionImage = makeRegionTestImage() {
            let path = root + "/region-source.png"
            if DurnScreenCapture.writePNG(regionImage, to: URL(fileURLWithPath: path)) {
                do {
                    // 只框右半边（像素坐标：x=600,width=600）。
                    let result = try await DurnPluginWorkerHost.shared(.translation)
                        .requestScreenshot(DurnPluginWorkerScreenshotPayload(
                            inputPath: path, rect: DurnPluginWorkerRect(x: 600, y: 0,
                                                                       width: 600, height: 600),
                            runOCR: true), timeout: 30)
                    regionCropOCR = result.ocrLines.joined(separator: " | ")
                    let upper = regionCropOCR.uppercased()
                    regionCropCorrect = upper.contains("RIGHT") && !upper.contains("LEFT")
                        && result.width == 600 && result.height == 600
                } catch {
                    regionCropOCR = "helper 失败：\(error.localizedDescription)"
                }
            }
        }

        // ⑬ 真实抓屏 + 区域裁剪（需要屏幕录制权限；结果如实记录，不作为硬门禁）。
        var realCaptureRegionLabel = ""
        if DurnCaptureEnvironment.snapshot(paths: DurnCapturePaths(root: root + "/capture"))
            .screenCaptureAuthorized {
            center.regionSelector = { completion in
                completion(CGRect(x: 40, y: 40, width: 320, height: 160))
            }
            center.clear()
            await center.run(action: .screenshot, source: .diagnostics)
            let label = center.result.savedScreenshotPath
            if !label.isEmpty,
               let source = CGImageSourceCreateWithURL(
                URL(fileURLWithPath: label) as CFURL, nil),
               let captured = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                realCaptureRegionLabel = "\(captured.width)x\(captured.height)px"
            } else {
                realCaptureRegionLabel = center.result.statusText
            }
            if !label.isEmpty { realCaptureRegionLabel += " · " + label }
            center.regionSelector = originalSelector
        } else {
            realCaptureRegionLabel = "屏幕录制权限未授予，跳过真实抓屏"
        }

        // ⑭ 第二列英文翻译：同一输入、同一候选的改前 / 改后对照。
        let englishText = "今天天气很好"
        let legacyStarted = Date()
        let legacy = await legacyEnglishColumn(text: englishText)
        let legacyElapsed = Int(Date().timeIntervalSince(legacyStarted) * 1000)
        let legacyStatus: String
        if let legacy {
            legacyStatus = legacy.ok ? "ok" : "\(legacy.status)/HTTP\(legacy.httpCode)"
        } else {
            legacyStatus = "pending>15s"
        }
        let newStarted = Date()
        let newStatus = await DurnTranslationProviders.systemStatus(for: englishText)
        let config = DurnAIConfigStore.cached()
        let aiConfigured = FileManager.default.fileExists(atPath: DurnAIConfigStore.path())
            && !config.model.isEmpty && !config.endpoints.chatURLString.isEmpty
        let newResult = await DurnEnglishTranslationChain.resolve(
            text: englishText,
            systemStatus: newStatus,
            system: { await DurnTranslationProviders.appleTranslate(englishText) },
            aiConfigured: aiConfigured,
            ai: {
                await DurnEnglishTranslationChain.aiChat(
                    text: englishText,
                    promptTemplate: DurnSettingsStore().load().translatePrompt,
                    config: config)
            })
        let newElapsed = Int(Date().timeIntervalSince(newStarted) * 1000)
        let newSource: String
        if !newResult.rows.isEmpty {
            newSource = newResult.source.rawValue
        } else {
            newSource = "none"
        }
        let newState = !newResult.rows.isEmpty
            ? "ready(\(newSource))"
            : "unavailable(\(newResult.message ?? "未说明"))"
        let englishColumnTerminal = newElapsed < Int(
            (DurnEnglishTranslationChain.systemDeadlineSeconds
             + DurnEnglishTranslationChain.aiDeadlineSeconds) * 1000)
            && (!newResult.rows.isEmpty || !(newResult.message ?? "").isEmpty)
        let englishColumnNewMessage = newResult.message ?? ""

        // ⑯ 编辑后的译文：复制 / 上屏取的都是编辑后的内容。
        let edited = "诊断编辑后的译文 ABC"
        controller.setEditedTranslationForDiagnostics(edited)
        controller.clickCopyForDiagnostics()
        let editedTranslationCopied = (NSPasteboard.general.string(forType: .string) == edited)
        let observer = QuickTranslateCommitObserver()
        controller.clickSendForDiagnostics()
        let sentText = observer.text

        // ⑰ 菜单唯一入口 + 真实 action。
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
        let settingTitles = state.settingTitles.joined(separator: " | ")
        let settingsCarryRequirementText = ["Ctrl+A", "Command+S", "Ctrl+1", "Ctrl+Command+S"]
            .allSatisfy { settingTitles.contains($0) }

        var screenshotBytes: Int64 = 0
        if !shot.savedScreenshotPath.isEmpty,
           let attrs = try? FileManager.default.attributesOfItem(atPath: shot.savedScreenshotPath),
           let size = attrs[.size] as? NSNumber {
            screenshotBytes = size.int64Value
        }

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
            && !systemStatusEnglish.isEmpty && !systemStatusChinese.isEmpty
            && appleHonest && selectionNeverUsedLLM
            && !shot.originalText.isEmpty && chainStages.contains("ocr")
            && chainStages.contains("apple") && !screenshotUsesAI
            && chineseSourceNotTranslated && blankImageNoFakeText
            && garbageOCRRejected && regionCancelHonest && regionCropCorrect
            && englishColumnTerminal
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
            systemStatusEnglish: systemStatusEnglish,
            systemStatusChinese: systemStatusChinese,
            ocrText: shot.originalText, ocrRecognized: !shot.originalText.isEmpty,
            chainStages: chainStages, screenshotUsesAI: screenshotUsesAI,
            chineseSourceNotTranslated: chineseSourceNotTranslated,
            blankImageNoFakeText: blankImageNoFakeText,
            garbageOCRRejected: garbageOCRRejected,
            regionCancelHonest: regionCancelHonest,
            regionCropOCR: regionCropOCR, regionCropCorrect: regionCropCorrect,
            realCaptureRegionLabel: realCaptureRegionLabel,
            windowPath: windowPath,
            windowPathTranslated: windowPathTranslated,
            initialFrontmostApp: initialFrontmost?.localizedName ?? "",
            englishColumnText: englishText,
            englishColumnLegacyStatus: legacyStatus,
            englishColumnLegacyElapsedMs: legacyElapsed,
            englishColumnNewStatus: newState,
            englishColumnNewElapsedMs: newElapsed,
            englishColumnNewRows: newResult.rows,
            englishColumnNewSource: newSource,
            englishColumnNewMessage: englishColumnNewMessage,
            englishColumnTerminal: englishColumnTerminal,
            screenshotTranslatedText: shot.translatedText,
            screenshotElapsedMs: screenshotElapsedMs,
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
