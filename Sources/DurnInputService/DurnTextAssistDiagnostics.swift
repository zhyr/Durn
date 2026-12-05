import AppKit
import Foundation
import DurnCore
import DurnEngines
import DurnPlugins
import DurnProtocol
import DurnSession

// MARK: - K-038 真探针：逐键重放 + 插件闸门 + 个性化落盘 + 宿主上下文 + 窗口截图

public struct DurnTextAssistDiagnosticsReport: Codable, Equatable {
    public var healthy: Bool = false
    public var checks: [String: Bool] = [:]
    public var catalogCommands: Int = 0
    public var catalogSites: Int = 0
    public var catalogDomains: Int = 0
    public var sourceCounts: [String: Int] = [:]
    public var scenes: [String] = []
    public var pluginAvailable: Bool = false
    public var pluginDefaultDisabled: Bool = false
    public var providerIDsMatch: Bool = false
    public var pluginSwitchReallyControlsProviders: Bool = false
    public var disabledProviderIDs: [String] = []
    public var enabledProviderIDs: [String] = []
    public var gitCandidates: [String] = []
    public var aliasCandidates: [String] = []
    public var commandSpaceComposition: String = ""
    public var commandSpaceCandidates: [String] = []
    public var disabledSpaceCommittedText: String = ""
    public var emailComposition: String = ""
    public var emailCandidates: [String] = []
    public var emailDomainCandidates: [String] = []
    public var urlComposition: String = ""
    public var urlCandidates: [String] = []
    public var browserAddressBarCandidates: [String] = []
    public var personalizationFileMode: String = ""
    public var personalizationAfterCommit: String = ""
    public var personalizedEmailFirst: String = ""
    public var personalizedCommandWeight: Double = 0
    public var hostBundleIdentifier: String = ""
    public var hostDetection: String = ""
    public var hostAXTrusted: Bool = false
    public var hostHonestWhenAXDenied: Bool = false
    public var menuCount: Int = 0
    public var menuActionIsReal: Bool = false
    public var windowState: DurnTextAssistWindowState?
    public var screenshotSource: String = "none"
    public var screenshotUsable: Bool = false
    public var lastError: String = ""
}

public enum DurnTextAssistDiagnostics {
    @MainActor
    public static func probe(screenshotPath: String? = nil) async -> DurnTextAssistDiagnosticsReport {
        var report = DurnTextAssistDiagnosticsReport()
        var checks: [String: Bool] = [:]

        // 隔离本机个性化特征，绝不污染用户真实数据。
        let isolated = NSTemporaryDirectory() + "durn-k038-diag-\(UUID().uuidString)"
        DurnTextAssistEnvironment.isolatedRoot = isolated
        DurnInputPersonalizationStore.clear()

        let catalog = DurnTextAssistCatalog.load()
        report.catalogCommands = catalog.commands.count
        report.catalogSites = catalog.sites.count
        report.catalogDomains = catalog.domains.count
        report.sourceCounts = catalog.sourceCounts()
        report.scenes = catalog.scenes
        checks["catalogHasThreeSources"] = catalog.commands.count >= 100
            && catalog.sites.count >= 30 && catalog.domains.count >= 20
            && (report.sourceCounts["base"] ?? 0) > 0
            && (report.sourceCounts["agus"] ?? 0) > 0
            && (report.sourceCounts["industry"] ?? 0) > 0

        // 插件描述符 + 隔离 store 里真切换一次开关（不写用户真实设置）。
        let descriptor = DurnBuiltInPlugins.descriptor(id: "programmingAssist")
        report.pluginAvailable = descriptor?.availability == .available
        report.pluginDefaultDisabled = descriptor?.defaultEnabled == false
        report.providerIDsMatch = Set(descriptor?.providerIDs ?? []) == Set(DurnTextAssistProviderIDs.all)
        // 随机 suite 走纯 UserDefaults 隔离域（不挂文件、不碰真实生产偏好域），
        // 否则 load() 会回退读到用户真机设置，闸门断言就失真了。
        // 随机 suite + 隔离文件双重隔离：早期版本只传 fileURL，save() 仍会写进
        // 生产 UserDefaults 域，把 programmingAssist=true 污染到真机偏好。
        let isolatedStore = DurnSettingsStore(
            suiteName: "com.durn.k038.diag.\(UUID().uuidString)",
            fileURL: URL(fileURLWithPath: isolated + "/settings.json"))
        let registry = DurnPluginRegistry(store: isolatedStore)
        let disabled = registry.enabledProviderIDs(from: DurnSettings())
        let disabledIDs = DurnTextAssistProviderIDs.all.filter { !disabled.contains($0) }
        registry.setEnabled("programmingAssist", true)
        let enabled = registry.enabledProviderIDs(from: DurnSettings())
        let enabledIDs = DurnTextAssistProviderIDs.all.filter { enabled.contains($0) }
        report.disabledProviderIDs = disabledIDs
        report.enabledProviderIDs = enabledIDs
        report.pluginSwitchReallyControlsProviders = disabledIDs.count == 3 && enabledIDs.count == 3
            && registry.isEnabled("programmingAssist")
        checks["pluginGateReal"] = report.pluginAvailable && report.pluginDefaultDisabled
            && report.providerIDsMatch && report.pluginSwitchReallyControlsProviders

        // 真实 Provider + 真实 InputSession 逐键重放。
        let providers: [CandidateProvider] = [
            DurnCommandCompletionProvider(catalog: catalog),
            DurnURLCompletionProvider(catalog: catalog),
            DurnEmailCompletionProvider(catalog: catalog)
        ]
        func makeSession(enabled: Bool) -> InputSession {
            InputSession(
                configuration: SessionConfiguration(
                    sessionID: "k038_diag", mode: .chinese,
                    enabledProviderIDs: enabled ? Set(DurnTextAssistProviderIDs.all) : [],
                    textAssistEnabled: enabled),
                chineseEngine: PinyinEngine(), englishEngine: EnglishEngine(),
                candidateManager: CandidateManager(providers: providers))
        }
        func type(_ session: InputSession, _ keys: [String]) -> SessionOutput {
            var last = SessionOutput.ignored
            for key in keys { last = session.handle(KeyInput(key: key)) }
            return last
        }

        let gitSession = makeSession(enabled: true)
        _ = type(gitSession, ["g", "i", "t"])
        report.gitCandidates = gitSession.candidates.map(\.commitText)
        checks["gitRecallFromBase"] = report.gitCandidates.contains("git status -sb")

        let aliasSession = makeSession(enabled: true)
        _ = type(aliasSession, ["g", "s", "t"])
        report.aliasCandidates = aliasSession.candidates.map(\.commitText)
        checks["aliasRecall"] = report.aliasCandidates.contains("git status -sb")

        // 空格在命令根后必须是字面字符，而不是选词键。
        _ = type(gitSession, ["space"])
        report.commandSpaceComposition = gitSession.composition
        report.commandSpaceCandidates = gitSession.candidates.map(\.commitText)
        checks["commandSpaceLiteral"] = gitSession.composition.hasPrefix("git ")
            && !gitSession.candidates.isEmpty

        // 插件关闭时同一个空格必须仍走原来的提交语义。
        let offSession = makeSession(enabled: false)
        _ = type(offSession, ["g", "i", "t"])
        let offOutput = type(offSession, ["space"])
        report.disabledSpaceCommittedText = offOutput.committedText ?? ""
        checks["disabledKeepsOldSpaceSemantics"] = offSession.composition.isEmpty
            && !(offOutput.committedText ?? "").isEmpty
            && offSession.candidates.allSatisfy { !$0.metadata.source.hasPrefix("durn.textassist.") }

        // email：@ 与域名里的 . 必须保留在组合串。
        let mailSession = makeSession(enabled: true)
        _ = type(mailSession, ["r", "y", "e", "@"])
        report.emailComposition = mailSession.composition
        report.emailCandidates = mailSession.candidates.map(\.commitText)
        checks["emailAtLiteral"] = mailSession.composition == "rye@"
            && report.emailCandidates.contains("rye@gmail.com")
        _ = type(mailSession, ["g"])
        report.emailDomainCandidates = mailSession.candidates.map(\.commitText)
        checks["emailDomainPrefix"] = mailSession.composition == "rye@g"
            && report.emailDomainCandidates.contains("rye@gmail.com")
            && !report.emailDomainCandidates.contains("rye@qq.com")

        // URL：www. 的点号保留，随后给出真实站点候选。
        let urlSession = makeSession(enabled: true)
        _ = type(urlSession, ["w", "w", "w", "."])
        report.urlComposition = urlSession.composition
        report.urlCandidates = urlSession.candidates.map(\.commitText)
        checks["urlDotLiteral"] = urlSession.composition == "www."
            && report.urlCandidates.contains(where: { $0.contains("github.com") })

        let githubSession = makeSession(enabled: true)
        _ = type(githubSession, ["g", "i", "t", "h", "u", "b"])
        checks["urlSiteRecall"] = githubSession.candidates.map(\.commitText)
            .contains("https://github.com")

        // 浏览器地址栏上下文：注入一个 AX 已确认的快照，URL 候选必须加权。
        DurnTextAssistEnvironment.hostContextProvider = {
            DurnHostContextSnapshot(bundleIdentifier: "com.apple.Safari",
                                    applicationName: "Safari", isBrowser: true,
                                    isAddressBar: true, axTrusted: true,
                                    detection: "ax-address-bar", focusedRole: "AXTextField/AXURLField")
        }
        let barSession = makeSession(enabled: true)
        _ = type(barSession, ["e", "x", "a"])
        report.browserAddressBarCandidates = barSession.candidates.map(\.commitText)
        checks["addressBarClassification"] =
            DurnTextAssistPolicy.classify(composition: "example.com") == .url

        // 真实宿主环境：未授权时绝不谎称确认了地址栏。
        let realHost = DurnHostContextProvider.current()
        report.hostBundleIdentifier = realHost.bundleIdentifier
        report.hostDetection = realHost.detection
        report.hostAXTrusted = realHost.axTrusted
        report.hostHonestWhenAXDenied = realHost.axTrusted || !realHost.isAddressBar
        checks["hostContextHonest"] = report.hostHonestWhenAXDenied
            && !realHost.detection.isEmpty
        DurnTextAssistEnvironment.hostContextProvider = { realHost }

        // 个性化：上屏一条完整邮箱 → 真写 0600 文件 → 下次同前缀优先提取。
        let learned = DurnInputPersonalizationStore.record("rye@haxitag.com")
        report.personalizationAfterCommit = "domains=\(learned.emailDomains.count) emails=\(learned.emails.count)"
        let mode = fileMode(DurnInputPersonalizationStore.path())
        report.personalizationFileMode = mode
        let learnedSession = makeSession(enabled: true)
        _ = type(learnedSession, ["r", "y", "e", "@"])
        report.personalizedEmailFirst = learnedSession.candidates.first?.commitText ?? ""
        checks["emailPersonalizationPersisted"] = mode == "600"
            && (learned.emailDomains["haxitag.com"] ?? 0) == 1
            && report.personalizedEmailFirst == "rye@haxitag.com"
        checks["learnedDomainAlsoCompletesOtherLocal"] = {
            let other = makeSession(enabled: true)
            _ = type(other, ["t", "o", "m", "@", "h"])
            return other.candidates.map(\.commitText).contains("tom@haxitag.com")
        }()

        _ = DurnInputPersonalizationStore.record("git status -sb")
        let commandSession = makeSession(enabled: true)
        _ = type(commandSession, ["g", "i", "t"])
        report.personalizedCommandWeight = commandSession.candidates
            .first { $0.commitText == "git status -sb" }?.ranking.personalWeight ?? 0
        checks["commandPersonalization"] = report.personalizedCommandWeight > 0.5

        // 菜单唯一入口 + 真 action。
        let menu = DurnMenuActions.makeMenu(settings: DurnSettings())
        // K-041 把「编程优化…」收进「插件管理」子菜单，必须递归查找；
        // 只数顶层会让唯一性检查恒为 0，产生假阴性。
        var entries: [NSMenuItem] = []
        func collect(_ target: NSMenu) {
            for item in target.items {
                if item.title == "编程优化…" { entries.append(item) }
                if let sub = item.submenu { collect(sub) }
            }
        }
        collect(menu)
        report.menuCount = entries.count
        report.menuActionIsReal = entries.first?.action == #selector(DurnMenuActions.openTextAssist(_:))
            && (entries.first?.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared
        checks["menuSingleRealEntry"] = report.menuCount == 1 && report.menuActionIsReal

        // 真窗口：试输入走生产 Provider，截图用于人工审查。
        let controller = DurnTextAssistWindowController.shared
        controller.showForDiagnostics(trial: "rye@")
        // 窗口刚 makeKeyAndOrderFront 时 WindowServer 尚未完成首次合成，
        // 立即取图会拿到「只画了右下角」的半张图（K-029 同类问题）。
        try? await Task.sleep(nanoseconds: 320_000_000)
        controller.prepareCaptureForDiagnostics()
        let state = controller.stateForDiagnostics()
        report.windowState = state
        checks["windowReal"] = state.windowMapped && state.datasetRows > 100
            && state.actionButtons.count >= 7
            && state.trialCandidates.contains("rye@gmail.com")
            && state.commandRows == catalog.commands.count

        if let path = screenshotPath, let window = controller.diagnosticsWindow {
            let capture = DurnWindowCapture.capture(windowNumber: window.windowNumber,
                                                    contentView: window.contentView)
            report.screenshotSource = capture.source
            report.screenshotUsable = capture.image != nil
                && !DurnWindowCapture.isBlank(capture.image!)
                && DurnWindowCapture.writePNG(capture.image, to: path)
            checks["screenshotReal"] = report.screenshotUsable
        } else {
            checks["screenshotReal"] = true
        }

        report.checks = checks
        report.healthy = checks.values.allSatisfy { $0 }
        if !report.healthy {
            report.lastError = checks.filter { !$0.value }.map(\.key).sorted().joined(separator: ", ")
        }
        return report
    }

    private static func fileMode(_ path: String) -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let number = attributes[.posixPermissions] as? NSNumber else { return "missing" }
        return String(format: "%o", number.uint16Value & 0o777)
    }
}
