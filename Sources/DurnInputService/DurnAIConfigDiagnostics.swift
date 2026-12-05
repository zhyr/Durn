import AppKit
import Foundation
import DurnProtocol

// K-036 自检：预设表 / URL 拼接 / 统一真源 / 0600 与密钥不泄漏 /
// 真 HTTP 连通（本机 Ollama /api/tags /api/chat）/ 窗口 / 菜单。
// 只连本机默认 Ollama，绝不向任何远程厂商发请求或上传内容。

public struct DurnAIConfigDiagnosticsReport: Codable, Equatable {
    public var healthy: Bool
    public var page: String
    public var windowMapped: Bool
    public var screenshotSource: String
    public var screenshotUsable: Bool
    public var actionButtons: [String]
    public var statusText: String
    public var lastError: String

    public var vendorCatalogCount: Int
    public var localVendorCount: Int
    public var remoteVendorCount: Int
    public var searchLocalCount: Int
    public var searchRemoteCount: Int
    public var aliasResolves: Bool
    public var chatURLRules: [String]
    public var modelsURLRules: [String]
    public var urlRulesCorrect: Bool
    public var anthropicNoteHonest: Bool
    public var ollamaNativeStyle: Bool
    public var ollamaChatURL: String
    public var ollamaModelsURL: String

    public var configSaved: Bool
    public var configLoaded: Bool
    public var configFileMode: String
    public var keyNotInReport: Bool
    public var safeSummaryNoKey: Bool
    public var legacyProjectionWorks: Bool

    public var connectionOK: Bool
    public var connectionStatus: String
    public var connectionHTTP: Int
    public var connectionModels: [String]
    public var connectionDetail: String
    public var connectionElapsedMS: Int
    public var modelChoicesAfterFetch: [String]
    public var requestedModel: String
    public var resolvedModel: String
    public var modelFallbackUsed: Bool
    public var modelWarning: String

    public var chatOK: Bool
    public var chatStatus: String
    public var chatHTTP: Int
    public var chatAnswer: String
    public var chatDetail: String
    public var chatElapsedMS: Int
    public var reasoningNeverAnAnswer: Bool

    public var menuCount: Int
    public var menuActionIsReal: Bool
    public var windowState: DurnAIConfigWindowState
}

public enum DurnAIConfigDiagnostics {
    private static let diagSecret = "k036-diag-secret-7C41-not-a-real-key"

    private static func failure(_ error: String) -> DurnAIConfigDiagnosticsReport {
        DurnAIConfigDiagnosticsReport(
            healthy: false, page: "", windowMapped: false,
            screenshotSource: "none", screenshotUsable: false,
            actionButtons: [], statusText: "", lastError: error,
            vendorCatalogCount: 0, localVendorCount: 0, remoteVendorCount: 0,
            searchLocalCount: 0, searchRemoteCount: 0, aliasResolves: false,
            chatURLRules: [], modelsURLRules: [], urlRulesCorrect: false,
            anthropicNoteHonest: false, ollamaNativeStyle: false,
            ollamaChatURL: "", ollamaModelsURL: "",
            configSaved: false, configLoaded: false, configFileMode: "",
            keyNotInReport: false, safeSummaryNoKey: false, legacyProjectionWorks: false,
            connectionOK: false, connectionStatus: "", connectionHTTP: 0,
            connectionModels: [], connectionDetail: "", connectionElapsedMS: 0,
            modelChoicesAfterFetch: [],
            requestedModel: "", resolvedModel: "", modelFallbackUsed: false,
            modelWarning: "",
            chatOK: false, chatStatus: "", chatHTTP: 0, chatAnswer: "",
            chatDetail: "", chatElapsedMS: 0, reasoningNeverAnAnswer: false,
            menuCount: 0, menuActionIsReal: false,
            windowState: DurnAIConfigWindowState(
                windowTitle: "", actionButtons: [], vendorCount: 0,
                selectedVendor: "", chatURL: "", modelsURL: "", requestStyle: "",
                isLocal: false, model: "", modelChoices: [], statusText: "",
                safeSummary: "", compatibilityNote: ""))
    }

    @MainActor
    public static func probe(screenshotPath: String? = nil) async -> DurnAIConfigDiagnosticsReport {
        let root = NSTemporaryDirectory() + "durn-ai-config-diag-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }

        // ① 预设表 / 搜索 / 别名。
        let catalog = DurnAIVendorCatalog.all
        let localCount = catalog.filter(\.isLocal).count
        let remoteCount = catalog.count - localCount
        let searchLocalCount = DurnAIVendorCatalog.search("本地").count
        let searchRemoteCount = DurnAIVendorCatalog.search("远程").count
        let aliasResolves = DurnAIVendorCatalog.find("kimi")?.id == "moonshot"
            && DurnAIVendorCatalog.find("智谱")?.id == "zhipu"

        // ② URL 拼接规则（与 DocCraft tst_llmendpoint 同口径）。
        let chatRules = [
            DurnAIEndpoint.chatURL(forBase: "http://127.0.0.1:58691"),
            DurnAIEndpoint.chatURL(forBase: "https://api.deepseek.com/v1"),
            DurnAIEndpoint.chatURL(forBase: "https://yueli.com/api/yueliai/v1"),
            DurnAIEndpoint.chatURL(forBase: "https://api.deepseek.com/v1/chat/completions")
        ]
        let modelsRules = [
            DurnAIEndpoint.modelsURL(forBase: "https://api.deepseek.com/v1"),
            DurnAIEndpoint.modelsURL(forBase: "https://api.deepseek.com/v1/chat/completions"),
            DurnAIEndpoint.modelsURL(forBase: "https://yueli.com/api/yueliai/v1")
        ]
        let urlRulesCorrect = chatRules == [
            "http://127.0.0.1:58691/v1/chat/completions",
            "https://api.deepseek.com/v1/chat/completions",
            "https://yueli.com/api/yueliai/v1/completions",
            "https://api.deepseek.com/v1/chat/completions"
        ] && modelsRules == [
            "https://api.deepseek.com/v1/models",
            "https://api.deepseek.com/v1/models",
            "https://yueli.com/api/yueliai/v1/models"
        ]
        let anthropicNoteHonest = (DurnAIVendorCatalog.compatibilityNote(for: "anthropic") ?? "")
            .contains("不是 OpenAI chat")

        // ③ 窗口 + 本机 Ollama 配置（只连本机，不发远程请求）。
        let controller = DurnAIConfigWindowController.shared
        controller.configureForDiagnostics(root: root)
        controller.selectVendorForDiagnostics("ollama")
        let ollamaConfig = DurnAIConfiguration(vendor: "ollama")
        let ollamaEndpoints = ollamaConfig.endpoints
        let ollamaNativeStyle = ollamaEndpoints.style == .ollamaNative
            && ollamaEndpoints.isLocal

        // ④ 真写盘 / 0600 / 密钥不进摘要。
        controller.setAPIKeyForDiagnostics(diagSecret)
        controller.saveForDiagnostics()
        let saved = DurnAIConfigStore.load(root: root)
        let configSaved = saved.apiKey == diagSecret && saved.vendor == "ollama"
        let configLoaded = DurnAIConfigStore.load(root: root) == saved
        let configFileMode = DurnAIConfigStore.fileMode(root: root)
        let safeSummaryNoKey = !saved.safeSummary.contains(diagSecret)
        let projected = DurnLLMConfigStore.project(saved)
        let legacyProjectionWorks = projected.endpoint == saved.endpoints.chatURLString
            && projected.model == saved.model
            && projected.apiKey == saved.apiKey

        // ⑤ 真 HTTP：GET /api/tags 连通 + 模型列表。
        await controller.testConnectionForDiagnostics()
        let connection = controller.lastConnectionForDiagnostics
        await controller.fetchModelsForDiagnostics()
        let fetchedState = controller.stateForDiagnostics()
        await controller.sendTestChatForDiagnostics()
        let chat = controller.lastChatForDiagnostics

        // ⑤b 模型可用性只做 warning：用户随时可以在偏好设置里换模型，
        // 不能因为某个具体模型名不存在就让整个打包门禁失败。
        let requestedModel = saved.model
        let resolvedModel = await DurnAIService.resolveChatModel(config: saved)
        let localModels = (connection?.models ?? []).filter {
            !$0.lowercased().contains("embed")
        }
        let requestedModelPresent = localModels.contains {
            $0 == requestedModel || $0.hasPrefix(requestedModel + ":")
        }
        let modelFallbackUsed = ollamaNativeStyle
            && !resolvedModel.isEmpty && resolvedModel != requestedModel
        let modelMissing = ollamaNativeStyle
            && !requestedModel.isEmpty && !requestedModelPresent
        let modelWarning: String
        if localModels.isEmpty && ollamaNativeStyle {
            modelWarning = "本机推理服务未返回任何对话模型，已跳过严格对话断言"
        } else if modelFallbackUsed {
            modelWarning = "配置模型 \(requestedModel) 不在本机模型列表中，"
                + "已使用 \(resolvedModel) 验证连通性"
        } else if modelMissing {
            modelWarning = "配置模型 \(requestedModel) 不在本机模型列表中，已跳过严格对话断言"
        } else {
            modelWarning = ""
        }

        // ⑥ 响应解析：reasoning 不能当答案。
        let reasoningOnly = "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"\",\"reasoning_content\":\"thinking trace\"}}]}"
        let reasoningNeverAnAnswer = DurnAIService.parseChatText(
            Data(reasoningOnly.utf8)).isEmpty
            && DurnAIService.parseChatText(
                Data("{\"message\":{\"content\":\"真答案\"}}".utf8)) == "真答案"

        // ⑦ 窗口截图与按钮清单。show() 会 render 回填控件，
        // 所以清空 UI 掩码必须放在它之后；已保存的配置真源不动。
        controller.showForDiagnostics()
        controller.clearKeyDisplayForDiagnostics()
        try? await Task.sleep(nanoseconds: 240_000_000)
        let state = controller.stateForDiagnostics()
        let capture = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let screenshotPath {
            _ = DurnWindowCapture.writePNG(capture.image, to: screenshotPath)
        }

        // ⑧ 菜单唯一入口。
        var menuCount = 0
        var menuActionIsReal = false
        func scan(_ menu: NSMenu) {
            for item in menu.items {
                if item.title == "AI API 配置…" {
                    menuCount += 1
                    menuActionIsReal = item.action == #selector(DurnMenuActions.openAIConfig(_:))
                        && (item.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared
                }
                if let sub = item.submenu { scan(sub) }
            }
        }
        scan(DurnMenuActions.makeMenu(settings: .default, version: "0.1.0"))

        let requiredButtons = ["测试连接", "拉取模型", "发送测试对话", "保存配置",
                              "恢复默认", "打开配置文件…", "在截图翻译里试跑", "关闭"]
        let buttonsOK = requiredButtons.allSatisfy { state.actionButtons.contains($0) }

        let connectionReady = (connection?.ok == true) && (connection?.httpCode == 200)
        let hasLocalModels = !localModels.isEmpty
        // 模型具体名字不是硬依赖：有可用模型时用真实解析出的模型验证对话；
        // 一个模型都没有时只告警，不阻断打包（连通性仍由 /api/tags 200 证明）。
        let chatAcceptable = hasLocalModels ? (chat?.ok == true) : true
        let modelChoicesAcceptable = hasLocalModels ? !fetchedState.modelChoices.isEmpty : true
        let coreHealthy = (catalog.count == 32)
            && (searchLocalCount == localCount) && (searchRemoteCount == remoteCount)
            && aliasResolves && urlRulesCorrect && anthropicNoteHonest
            && ollamaNativeStyle
            && ollamaEndpoints.chatURLString.hasSuffix("/api/chat")
            && ollamaEndpoints.modelsURLString.hasSuffix("/api/tags")
            && configSaved && configLoaded && (configFileMode == "600")
            && safeSummaryNoKey && legacyProjectionWorks
            && reasoningNeverAnAnswer
            && capture.isUsable && capture.windowMapped && buttonsOK
            && (menuCount == 1) && menuActionIsReal
        let healthy = coreHealthy && connectionReady
            && chatAcceptable && modelChoicesAcceptable

        var report = DurnAIConfigDiagnosticsReport(
            healthy: healthy, page: "ai-config",
            windowMapped: capture.windowMapped,
            screenshotSource: capture.source, screenshotUsable: capture.isUsable,
            actionButtons: state.actionButtons,
            statusText: state.statusText,
            lastError: healthy ? "" : "见各字段；任一不达标都不放宽断言",
            vendorCatalogCount: catalog.count,
            localVendorCount: localCount, remoteVendorCount: remoteCount,
            searchLocalCount: searchLocalCount, searchRemoteCount: searchRemoteCount,
            aliasResolves: aliasResolves,
            chatURLRules: chatRules, modelsURLRules: modelsRules,
            urlRulesCorrect: urlRulesCorrect,
            anthropicNoteHonest: anthropicNoteHonest,
            ollamaNativeStyle: ollamaNativeStyle,
            ollamaChatURL: ollamaEndpoints.chatURLString,
            ollamaModelsURL: ollamaEndpoints.modelsURLString,
            configSaved: configSaved, configLoaded: configLoaded,
            configFileMode: configFileMode, keyNotInReport: false,
            safeSummaryNoKey: safeSummaryNoKey,
            legacyProjectionWorks: legacyProjectionWorks,
            connectionOK: connection?.ok ?? false,
            connectionStatus: connection?.status ?? "",
            connectionHTTP: connection?.httpCode ?? 0,
            connectionModels: connection?.models ?? [],
            connectionDetail: connection?.detail ?? "",
            connectionElapsedMS: connection?.elapsedMilliseconds ?? 0,
            modelChoicesAfterFetch: fetchedState.modelChoices,
            requestedModel: requestedModel,
            resolvedModel: resolvedModel,
            modelFallbackUsed: modelFallbackUsed,
            modelWarning: modelWarning,
            chatOK: chat?.ok ?? false,
            chatStatus: chat?.status ?? "",
            chatHTTP: chat?.httpCode ?? 0,
            chatAnswer: chat?.answer ?? "",
            chatDetail: chat?.detail ?? "",
            chatElapsedMS: chat?.elapsedMilliseconds ?? 0,
            reasoningNeverAnAnswer: reasoningNeverAnAnswer,
            menuCount: menuCount, menuActionIsReal: menuActionIsReal,
            windowState: state)

        // 真检查：完整 JSON 报告里不能出现诊断密钥明文。
        if let data = try? JSONEncoder().encode(report),
           let text = String(data: data, encoding: .utf8) {
            report.keyNotInReport = !text.contains(diagSecret)
        }
        report.healthy = healthy && report.keyNotInReport
        report.lastError = report.healthy ? "" : "见各字段；任一不达标都不放宽断言"
        return report
    }
}
