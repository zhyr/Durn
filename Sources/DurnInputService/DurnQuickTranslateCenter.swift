import AppKit
import CoreGraphics
import DurnProtocol
import Foundation

// K-035 快速翻译唯一状态真源。
// 生产链路全部是真调用：真读选中文字 / 真抓屏 / 真 Vision OCR / 真 Apple Translation /
// 真 OpenAI 兼容 HTTP 请求。诊断只允许替换「输入图片」（程序生成白底黑字真图，
// 与 K-034 同口径），其余每一级仍走真实系统 API，绝不注入假译文。

public enum DurnQuickTranslateActions {
    public static let didUpdateNotification = Notification.Name("com.durn.quickTranslate.didUpdate")
    public static let showNotification = Notification.Name("com.durn.quickTranslate.show")
}

private struct DurnQuickTranslateAnalysis {
    let ok: Bool
    /// 失败时面向使用者的短原因；成功为空。
    let message: String
    let image: CGImage?
    let savedPath: String?
    let ocr: DurnCaptureOCR.Result?
}

public struct DurnQuickTranslateResult: Codable, Equatable {
    public var action: String
    public var source: String
    public var originalText: String
    public var translatedText: String
    public var channel: String
    public var steps: [DurnQuickTranslateStep]
    public var statusText: String
    public var savedScreenshotPath: String
    public var accessibilityTrusted: Bool
    public var textChannel: String

    public static let empty = DurnQuickTranslateResult(
        action: "", source: "", originalText: "", translatedText: "",
        channel: "none", steps: [], statusText: "尚未翻译 · 选中文字后按 Ctrl+A，或按 Command+S 截屏翻译",
        savedScreenshotPath: "", accessibilityTrusted: false, textChannel: "none")
}

public final class DurnQuickTranslateCenter {
    public static let shared = DurnQuickTranslateCenter()

    private let throttle = DurnQuickTranslateThrottle()
    private var settingsRoot: String?
    private var clipboardBaseline: Int?
    private var pendingReading: DurnSelectedTextReading?
    private var isRunning = false
    private var runtimeEnabled = true

    /// 插件禁用/启用：禁用后不再发布任何迟到结果，运行时状态由 PluginRuntimeCenter 上报。
    public func setRuntimeEnabled(_ enabled: Bool) {
        runtimeEnabled = enabled
        if !enabled { clear() }
    }
    /// 偏好设置里改了快捷键后，Carbon 注册必须跟着换键；只在按键集合真的变化时重注册，
    /// 避免普通开关（每页候选数、主题等）也反复抢占系统热键。
    private var shortcutObservers: [NSObjectProtocol] = []
    private var lastHotKeySignature: String?

    public private(set) var result = DurnQuickTranslateResult.empty
    public private(set) var settings: DurnQuickTranslateSettings = .default
    public private(set) var lastDecision: DurnQuickTranslateDecision = .disabled

    /// 框选区域的生产实现（覆盖所有屏幕的透明 overlay）。
    /// 单测可注入固定矩形或 nil（模拟用户取消），翻译 / 抓屏链路本身仍是真实实现。
    public var regionSelector: (@escaping (CGRect?) -> Void) -> Void = {
        DurnRegionSelector.shared.select(completion: $0)
    }

    public init() {
        settings = DurnQuickTranslateSettingsStore.load()
        clipboardBaseline = DurnSelectedTextReader.systemClipboardGeneration()
    }

    /// 诊断 / 测试用隔离目录；不传就用真实 ~/Library/Application Support/Durn。
    public func configure(root: String?) {
        settingsRoot = root
        settings = DurnQuickTranslateSettingsStore.load(root: root)
        clipboardBaseline = DurnSelectedTextReader.systemClipboardGeneration()
        throttle.reset()
    }

    public func reloadSettings() {
        settings = DurnQuickTranslateSettingsStore.load(root: settingsRoot)
    }

    @discardableResult
    public func updateSettings(_ new: DurnQuickTranslateSettings) -> Bool {
        let ok = DurnQuickTranslateSettingsStore.save(new, root: settingsRoot)
        if ok { settings = new }
        return ok
    }

    // MARK: - 同步阶段：IMK 用它决定「消费 / 放行」

    /// 返回 .consumeAndTranslate 时按键已被 Durn 接管，异步翻译随即开始。
    /// 返回 .passThrough 时宿主照常收到 Ctrl+A（移到行首不受影响）。
    public func prepare(action: DurnQuickTranslateAction,
                        source: DurnQuickTranslateSource,
                        reading: DurnSelectedTextReading? = nil) -> DurnQuickTranslateDecision {
        reloadSettings()
        guard throttle.shouldPerform(action) else { return .passThrough }
        let resolved: DurnSelectedTextReading?
        if action == .selection {
            // Carbon 全局通道无法「放行保存」，所以它可能绕过 IMK 直接带 reading 进来；
            // 没有注入时按真实双通道读取。
            resolved = reading ?? DurnSelectedTextReader.read(baseline: clipboardBaseline)
        } else {
            resolved = reading
        }
        let decision = DurnQuickTranslatePolicy.decision(
            action: action, settings: settings, reading: resolved)
        lastDecision = decision
        guard decision == .consumeAndTranslate else { return decision }
        pendingReading = resolved
        clipboardBaseline = resolved?.clipboardGeneration ?? clipboardBaseline
        Task { @MainActor in
            await self.execute(action: action, source: source, imageOverride: nil)
        }
        return decision
    }

    /// 菜单 / 诊断的显式入口：不经过按键决策，直接跑真实链路。
    /// `reading` 只替换「读文本」这一步（该步已由单测覆盖），翻译每一级仍是真 API。
    public func run(action: DurnQuickTranslateAction,
                    source: DurnQuickTranslateSource = .menu,
                    reading: DurnSelectedTextReading? = nil,
                    imageOverride: CGImage? = nil,
                    axFrontmostPID: pid_t? = nil,
                    axSelectedText: String? = nil) async {
        guard runtimeEnabled else { return }
        pendingReading = action == .selection
            ? (reading ?? DurnSelectedTextReader.read(baseline: clipboardBaseline)) : nil
        lastDecision = .consumeAndTranslate
        await execute(action: action, source: source, imageOverride: imageOverride,
                      axFrontmostPID: axFrontmostPID, axSelectedText: axSelectedText)
    }

    // MARK: - 异步真实链路

    @MainActor
    private func execute(action: DurnQuickTranslateAction,
                         source: DurnQuickTranslateSource,
                         imageOverride: CGImage?,
                         axFrontmostPID: pid_t? = nil,
                         axSelectedText: String? = nil) async {
        guard !isRunning, runtimeEnabled else { return }
        isRunning = true
        DurnPluginRuntimeCenter.shared.report(.translation, .running, "翻译链路执行中")
        defer {
            isRunning = false
            if runtimeEnabled {
                DurnPluginRuntimeCenter.shared.report(.translation, .idle, "翻译链路结束")
            }
        }

        var original = ""
        var steps: [DurnQuickTranslateStep] = []
        var savedPath = ""
        var trusted = false
        var textChannel = "none"
        var screenshotFallbackPrefix: String?

        if action == .selection {
            let reading = pendingReading ?? DurnSelectedTextReader.read(baseline: clipboardBaseline)
            original = reading.text
            trusted = reading.accessibilityTrusted
            textChannel = reading.channel
            steps.append(DurnQuickTranslateStep(
                stage: "input", status: reading.hasText ? "ok" : "noText",
                detail: reading.detail))
        } else {
            // ① 优先路径：宿主机里已经有选中文字时直接送系统翻译，
            //    不抓屏、不做 OCR。只有读不到文字时才退回框选截图。
            if imageOverride == nil, source == .imk || source == .globalHotKey {
                let ax: DurnAXSelectionOutcome
                if let axSelectedText {
                    ax = .text(axSelectedText, source: .focusedElement)
                } else if let axFrontmostPID {
                    ax = DurnAXSelectionProbe.read(frontmostPID: axFrontmostPID,
                                                   trusted: AXIsProcessTrusted())
                } else {
                    ax = DurnAXSelectionProbe.read()
                }
                if case let .text(text, axSource) = ax {
                    steps.append(DurnQuickTranslateStep(
                        stage: "selection", status: "ok",
                        detail: "辅助功能读取\(axSource.displayName)的选中文字 \(text.count) 字，不抓屏"))
                    await translateText(text, action: action, source: source, baseSteps: steps,
                                        savedPath: "", trusted: true, textChannel: "axSelection",
                                        pathNote: "选中文字")
                    return
                }
                steps.append(DurnQuickTranslateStep(
                    stage: "selection", status: selectionStatus(ax), detail: ax.note))
                guard ax.shouldFallBackToOCR else {
                    publish(action: action, source: source, original: "", translated: "",
                            channel: "none", steps: steps, savedPath: "",
                            trusted: true, textChannel: "none", status: ax.note)
                    return
                }
                screenshotFallbackPrefix = ax.shortReason
            }
            // ② 兜底路径：框选屏幕区域，只翻译框住的那块内容。
            // 诊断注入图片时跳过框选（图片就是输入），其余每一级仍是真实实现。
            var region: CGRect?
            if imageOverride == nil {
                guard let selected = await selectRegion() else {
                    steps.append(DurnQuickTranslateStep(
                        stage: "region", status: "cancelled",
                        detail: "用户取消框选，没有抓屏"))
                    publish(action: action, source: source, original: "", translated: "",
                            channel: "none", steps: steps, savedPath: "",
                            trusted: false, textChannel: "none",
                            status: "已取消截图翻译：没有选择区域")
                    return
                }
                region = selected
                steps.append(DurnQuickTranslateStep(
                    stage: "region", status: "ok",
                    detail: String(format: "已框选 %.0f×%.0f 点区域",
                                   selected.width, selected.height)))
            }
            let analysis = await analyzeScreenshot(region: region,
                                                   imageOverride: imageOverride,
                                                   root: settingsRoot)
            if imageOverride != nil {
                steps.append(DurnQuickTranslateStep(
                    stage: "capture", status: "diagnosticImage",
                    detail: "诊断使用程序生成的白底黑字真图，不抓用户桌面"))
            } else {
                steps.append(DurnQuickTranslateStep(
                    stage: "capture",
                    status: analysis.ok ? "ok" : "screenCaptureDenied",
                    detail: analysis.ok
                        ? "helper 进程真实抓屏（主进程不执行 CGDisplayCreateImage）"
                        : "抓屏失败：\(analysis.message)"))
            }
            guard analysis.ok, let ocr = analysis.ocr else {
                publish(action: action, source: source, original: "", translated: "",
                        channel: "none", steps: steps, savedPath: "",
                        trusted: false, textChannel: "none",
                        status: analysis.message.isEmpty
                            ? "截屏失败：请到「系统设置 → 隐私与安全性 → 屏幕录制」授权 Durn"
                            : "截屏失败：\(analysis.message)")
                return
            }
            savedPath = analysis.savedPath ?? ""
            // OCR 结果先做可用性判定：空结果 / 一整片乱码不进入翻译，
            // 超大区域按行截断，避免把整屏内容塞进一次翻译。
            let usability = DurnOCRSanity.evaluate(ocr.lines)
            original = usability.text
            if usability.rejected {
                steps.append(DurnQuickTranslateStep(stage: "ocr", status: "noText",
                                                    detail: usability.reason))
                publish(action: action, source: source, original: "", translated: "",
                        channel: "none", steps: steps, savedPath: savedPath,
                        trusted: false, textChannel: "none",
                        status: "没有可翻译的文字：\(usability.reason)")
                return
            }
            steps.append(DurnQuickTranslateStep(
                stage: "ocr", status: "ok",
                detail: usability.truncated
                    ? "文字识别到 \(usability.lineCount) 行，\(usability.reason)"
                    : "文字识别到 \(usability.lineCount) 行文字（后台执行）"))
        }

        guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let hint = action == .selection
                ? "没有可翻译的文字：请先在宿主里选中文字，或复制后再按 Ctrl+A"
                : "截图里没有识别到文字，请框住有文字的区域再试"
            publish(action: action, source: source, original: original, translated: "",
                    channel: "none", steps: steps, savedPath: savedPath,
                    trusted: trusted, textChannel: textChannel, status: hint)
            return
        }

        // 截图翻译的目标是中文：原文已经是中文时直接保留，不做「中文翻中文」。
        if action == .screenshot, DurnTranslationProviders.isPredominantlyChinese(original) {
            steps.append(DurnQuickTranslateStep(
                stage: "apple", status: "sourceIsChinese",
                detail: "识别到的原文已是中文，未翻译"))
            publish(action: action, source: source, original: original, translated: "",
                    channel: "none", steps: steps, savedPath: savedPath,
                    trusted: trusted, textChannel: textChannel,
                    status: "识别到中文原文，已保留原文、未翻译")
            return
        }

        await translateText(original, action: action, source: source, baseSteps: steps,
                            savedPath: savedPath, trusted: trusted, textChannel: textChannel,
                            pathNote: action == .screenshot ? "框选截图" : nil,
                            prefixNote: screenshotFallbackPrefix)
    }

    /// 选中文字失败时的内部状态码，只用于结果窗口的链路行。
    private func selectionStatus(_ outcome: DurnAXSelectionOutcome) -> String {
        switch outcome {
        case .text: return "ok"
        case .emptyWithTextElement: return "empty"
        case .emptyWithoutTextElement: return "noText"
        case .selectionAcrossElements: return "multiElement"
        case .secureField: return "secureField"
        case .notTrusted: return "notTrusted"
        case .ownApp: return "ownApp"
        case .unreadable: return "unreadable"
        }
    }

    /// 用户在结果窗口里编辑原文后重新翻译：仍走真实的系统翻译 → LLM 兜底链路，
    /// 不在 UI 层另写一套「看起来能翻译」的假逻辑。
    public func retranslate(text: String,
                            action: DurnQuickTranslateAction = .selection,
                            source: DurnQuickTranslateSource = .menu) async {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            publish(action: action, source: source, original: text, translated: "",
                    channel: "none",
                    steps: [DurnQuickTranslateStep(stage: "input", status: "noText",
                                                   detail: "原文为空，无法翻译")],
                    savedPath: result.savedScreenshotPath,
                    trusted: result.accessibilityTrusted,
                    textChannel: result.textChannel,
                    status: "原文为空：请先输入或选中要翻译的文字")
            return
        }
        let base = [DurnQuickTranslateStep(
            stage: "input", status: "edited",
            detail: "使用结果窗口中编辑后的原文重新翻译")]
        await translateText(text, action: action, source: source, baseSteps: base,
                            savedPath: result.savedScreenshotPath,
                            trusted: result.accessibilityTrusted,
                            textChannel: result.textChannel)
    }

    @MainActor
    private func translateText(_ original: String,
                               action: DurnQuickTranslateAction,
                               source: DurnQuickTranslateSource,
                               baseSteps: [DurnQuickTranslateStep],
                               savedPath: String,
                               trusted: Bool,
                               textChannel: String,
                               pathNote: String? = nil,
                               prefixNote: String? = nil) async {
        var steps = baseSteps
        // ① 系统默认自带翻译（Apple Translation framework）。
        let apple = await DurnTranslationProviders.appleTranslate(original)
        steps.append(DurnQuickTranslateStep(stage: "apple", status: apple.status,
                                            detail: apple.detail))

        // ② LLM 兜底：只有用户显式允许时才接手。截图翻译严格只走系统 OCR + 系统翻译，
        //    不依赖、也不经过任何用户配置的 AI 服务。
        let allowLLM = DurnQuickTranslateChain.allowsLLMFallback(action: action,
                                                                 settings: settings)
        var llm: DurnTranslationOutcome?
        if DurnQuickTranslateChain.needsLLMFallback(apple, allow: allowLLM) {
            let config = DurnLLMConfigStore.load()
            let outcome = await DurnTranslationProviders.llmTranslate(original, config: config)
            llm = outcome
            steps.append(DurnQuickTranslateStep(stage: "llm", status: outcome.status,
                                                detail: outcome.detail))
        }

        let final = DurnQuickTranslateChain.finalTranslation(apple: apple, llm: llm)
        let status: String
        if !final.text.isEmpty {
            var parts: [String] = []
            if let prefixNote { parts.append(prefixNote) }
            parts.append("翻译完成")
            parts.append(final.channel)
            if let pathNote { parts.append(pathNote) }
            status = parts.joined(separator: " · ")
        } else if llm != nil {
            status = "翻译未完成：\(DurnTranslationProviders.failureMessage(apple))；AI 补充也没有结果"
        } else {
            status = "翻译未完成：\(DurnTranslationProviders.failureMessage(apple))"
        }
        publish(action: action, source: source, original: original,
                translated: final.text, channel: final.channel, steps: steps,
                savedPath: savedPath, trusted: trusted, textChannel: textChannel,
                status: status)
    }

    private func publish(action: DurnQuickTranslateAction, source: DurnQuickTranslateSource,
                         original: String, translated: String, channel: String,
                         steps: [DurnQuickTranslateStep], savedPath: String,
                         trusted: Bool, textChannel: String, status: String) {
        guard runtimeEnabled else { return }
        result = DurnQuickTranslateResult(
            action: action.rawValue, source: source.rawValue,
            originalText: original, translatedText: translated,
            channel: channel, steps: steps, statusText: status,
            savedScreenshotPath: savedPath,
            accessibilityTrusted: trusted, textChannel: textChannel)
        NotificationCenter.default.post(name: DurnQuickTranslateActions.didUpdateNotification,
                                        object: nil)
        NotificationCenter.default.post(name: DurnQuickTranslateActions.showNotification,
                                        object: nil)
        // 翻译是显式触发的动作，结果必须进入全局提示：
        // 热键触发时窗口可能还没打开，不能只更新窗口内联状态。
        let detail = translated.isEmpty
            ? String(original.prefix(60))
            : String(translated.prefix(80))
        DurnNoticeCenter.shared.show(DurnNotice(kind: .inferred(from: status),
                                                title: status,
                                                detail: detail.isEmpty ? nil : detail,
                                                source: "quick-translate"))
    }

    /// IMK 入口启动 / 设置变更后调用：按当前设置重新注册 Carbon 全局热键。
    /// 设置关闭时会先注销，保证开关真的生效，而不是只改 JSON。
    public func registerGlobalHotKeys() -> DurnGlobalHotKeyReport {
        reloadSettings()
        let bindings = DurnSettingsStore().load()
        lastHotKeySignature = DurnShortcutCatalog.hotKeySignature(settings: bindings)
        // 四个动作统一分发：两个翻译走本 Center，截图 / 录屏走 DurnCaptureCenter。
        return DurnGlobalHotKeys.shared.register(settings: settings, keyBindings: bindings) { id, source in
            _ = DurnHotKeyDispatcher.perform(id, source: source)
        }
    }

    /// 只在 IMK 主进程调用。偏好设置窗口保存后，进程内 / 跨进程两路通知都会到这里，
    /// 真的注销旧 Carbon 热键再按新键注册；快捷键页保存后无需重启输入法。
    public func startGlobalHotKeyObservation() {
        guard shortcutObservers.isEmpty else { return }
        let center = NotificationCenter.default
        shortcutObservers.append(center.addObserver(
            forName: DurnSettingsStore.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.reloadGlobalHotKeysIfShortcutChanged() })
        shortcutObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: DurnSettingsStore.distributedDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.reloadGlobalHotKeysIfShortcutChanged() })
    }

    private func reloadGlobalHotKeysIfShortcutChanged() {
        let bindings = DurnSettingsStore().load()
        let signature = DurnShortcutCatalog.hotKeySignature(settings: bindings)
        guard signature != lastHotKeySignature else { return }
        _ = registerGlobalHotKeys()
        DurnEventLog.record("global hotkeys re-registered signature=\(signature)")
    }

    /// 抓屏 + 落盘 + OCR：生产走隔离 helper（按框选区域裁剪），诊断注入图仍走本进程插件队列。
    private func analyzeScreenshot(region: CGRect?,
                                   imageOverride: CGImage?,
                                   root: String?) async -> DurnQuickTranslateAnalysis {
        if let imageOverride {
            let result = try? await DurnPluginRuntimeCenter.shared.perform(.translation) {
                let paths = root.map { DurnCapturePaths(root: $0 + "/capture") }
                    ?? DurnCapturePaths.resolved()
                _ = paths.ensureDirectories()
                let url = DurnScreenCapture.timestampedURL(directory: paths.screenshots,
                                                           prefix: "quick-translate", extension: "png")
                let saved = DurnScreenCapture.writePNG(imageOverride, to: url) ? url.path : nil
                let ocr = DurnCaptureOCR.recognize(imageOverride)
                return DurnQuickTranslateAnalysis(
                    ok: true, message: "", image: imageOverride, savedPath: saved, ocr: ocr)
            }
            return result
                ?? DurnQuickTranslateAnalysis(ok: false, message: "后台插件队列不可用",
                                              image: nil, savedPath: nil, ocr: nil)
        }
        let paths = root.map { DurnCapturePaths(root: $0 + "/capture") }
            ?? DurnCapturePaths.resolved()
        guard paths.ensureDirectories() else {
            return DurnQuickTranslateAnalysis(ok: false, message: "本机保存目录不可写",
                                              image: nil, savedPath: nil, ocr: nil)
        }
        var displayID: UInt32?
        var rect: DurnPluginWorkerRect?
        if let region {
            // 框选可能落在外接屏：按目标屏幕换算像素坐标，交给 helper 抓对应屏幕再裁剪。
            guard let target = DurnCaptureRegion.target(appKitRect: region) else {
                return DurnQuickTranslateAnalysis(
                    ok: false, message: "选区横跨多块屏幕或超出屏幕范围，请在一块屏幕内重新框选",
                    image: nil, savedPath: nil, ocr: nil)
            }
            displayID = target.displayID
            rect = DurnPluginWorkerRect(x: Int(target.pixelRect.origin.x),
                                        y: Int(target.pixelRect.origin.y),
                                        width: Int(target.pixelRect.width),
                                        height: Int(target.pixelRect.height))
        }
        let url = DurnScreenCapture.timestampedURL(directory: paths.screenshots,
                                                   prefix: "quick-translate", extension: "png")
        do {
            let result = try await DurnPluginWorkerHost.shared(.translation)
                .requestScreenshot(
                    DurnPluginWorkerScreenshotPayload(
                        outputPath: url.path, displayID: displayID, rect: rect, runOCR: true),
                    timeout: 30)
            return DurnQuickTranslateAnalysis(
                ok: true, message: "", image: nil, savedPath: result.path,
                ocr: DurnCaptureOCR.Result(lines: result.ocrLines))
        } catch {
            return DurnQuickTranslateAnalysis(
                ok: false, message: error.localizedDescription,
                image: nil, savedPath: nil, ocr: nil)
        }
    }

    /// 等待用户在 overlay 上框选。Esc / 选区过小 → nil；90s 兜底取消，避免链路永远卡住。
    @MainActor
    private func selectRegion() async -> CGRect? {
        await withCheckedContinuation { (continuation: CheckedContinuation<CGRect?, Never>) in
            let once = DurnRegionSelectionOnce(continuation)
            regionSelector { rect in _ = once.finish(rect) }
            Task {
                try? await Task.sleep(nanoseconds: 90_000_000_000)
                if once.finish(nil) {
                    // 超时后收起 overlay；既有的 DurnRegionSelector 只保留一份选中会话。
                    DurnRegionSelector.shared.cancelForDiagnostics()
                }
            }
        }
    }

    // MARK: - 结果动作（全部是真动作）

    @discardableResult
    public func copyTranslation() -> Bool {
        guard !result.translatedText.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(result.translatedText, forType: .string)
    }

    @discardableResult
    public func sendTranslationToInput() -> Bool {
        guard !result.translatedText.isEmpty else { return false }
        NotificationCenter.default.post(
            name: DurnRecorderActions.sendTextNotification, object: nil,
            userInfo: [DurnRecorderActions.textKey: result.translatedText])
        return true
    }

    public func clear() {
        result = .empty
        lastDecision = .disabled
        NotificationCenter.default.post(name: DurnQuickTranslateActions.didUpdateNotification,
                                        object: nil)
    }

    public func requestAccessibility() -> Bool {
        let granted = DurnSelectedTextReader.requestAccessibility()
        reloadSettings()
        return granted
    }

    public func openSystemTranslationSettings() {
        DurnTranslationProviders.openSystemTranslationSettings()
    }
}

/// 框选回调与 90s 兜底超时只允许一个完成者，避免 continuation 被二次恢复。
private final class DurnRegionSelectionOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let continuation: CheckedContinuation<CGRect?, Never>

    init(_ continuation: CheckedContinuation<CGRect?, Never>) {
        self.continuation = continuation
    }

    /// 返回 true 表示本次调用真正完成了等待。
    @discardableResult
    func finish(_ rect: CGRect?) -> Bool {
        lock.lock()
        if finished {
            lock.unlock()
            return false
        }
        finished = true
        lock.unlock()
        continuation.resume(returning: rect)
        return true
    }
}
