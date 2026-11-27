import AppKit
import CoreGraphics
import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnSession

/// 候选窗口自检报告。
///
/// 这个诊断存在的理由：2026-11-25 的 P0「候选列表不出来」中，NSPanel 的
/// `isVisible` 与 CGWindowList 注册信息都是「正常」的，只有「窗口 backing store
/// 能否被 WindowServer 捕获」才能真实反映用户是否看得见窗口。
/// 因此诊断不依赖 isVisible，而用 CGWindowListCreateImage 判定窗口是否真正映射。
///
/// K-026 起诊断**必须走生产会话链路**（DurnSettingsStore → SessionConfiguration
/// → InputSession → CandidatePanel），而不是硬编码 `engine.candidates(limit: 5)`：
/// 后者无论「每页候选数」设成几都只画 5 行，正是「设置 7 完全无效」这类问题的
/// 假证据来源。
public struct DurnPanelDiagnosticsReport: Codable, Equatable {
    public var candidatesGenerated: Int
    public var engineIdentifier: String
    public var dictionaryEntries: Int
    public var hidesOnDeactivate: Bool
    public var panelIsVisible: Bool
    public var windowMapped: Bool
    public var frame: String
    /// 第三列 AI 优化开启后的窗口宽度与映射状态；0 / false 表示三列未渲染。
    public var basePanelWidth: Int
    public var aiPanelWidth: Int
    public var aiWindowMapped: Bool
    /// 本轮生效的每页候选数、实际渲染行数、候选池总数。
    /// 契约：renderedCandidateCount == min(pageSize, candidatePoolCount)。
    public var pageSize: Int
    public var renderedCandidateCount: Int
    public var candidatePoolCount: Int
    /// 候选窗顶部组合串条真实渲染出来的文本。
    public var compositionText: String
    /// 本轮是否使用了用户拖拽过的自定义位置（false = 默认居中底部）。
    public var usesCustomPosition: Bool
    /// 两列 / 三列截图的真实来源。WindowServer 在窗口被遮挡时会给出全透明
    /// backing store，此时必须回退到视图层真实重绘；值为 blank / none 代表取证失败。
    public var screenshotSource: String
    public var aiScreenshotSource: String
    public var conclusion: String
}

public enum DurnPanelDiagnostics {
    /// 只创建一次面板读取配置，用于无窗口服务器环境下的回归断言。
    public static var windowConfigurationIsSafe: Bool {
        let panel = CandidatePanel()
        return !panel.hidesOnDeactivate
    }

    /// 构造一份真实候选并显示面板，然后验证窗口是否被 WindowServer 真正合成。
    /// 候选必须来自生产默认引擎（Durn 自有 C++17 内核 + Bundle 内 DDB），
    /// 否则自检通过也不能证明用户实际输入时能看到候选；仅在词库缺失时退回兜底引擎。
    /// 不记录任何用户输入内容，只报告数量与窗口状态。
    @discardableResult
    public static func probe() -> DurnPanelDiagnosticsReport {
        // DURN_DIAG_INPUT 可指定复现用户实机截图的输入串（如 xiufu），
        // 默认仍用 nihao 保持既有回归口径不变。
        let input = ProcessInfo.processInfo.environment["DURN_DIAG_INPUT"] ?? "nihao"
        // DURN_DIAG_PAGE_SIZE 用于验证「每页候选数」真实生效，例如设 7 断言渲染 7 行。
        var settings = DurnSettingsStore().load()
        if let override = ProcessInfo.processInfo.environment["DURN_DIAG_PAGE_SIZE"],
           let size = Int(override), (1...10).contains(size) {
            settings.pageSize = size
        }
        // 诊断固定走中文 / 简体 / 开启分页，只让 pageSize 这一个变量变化，
        // 避免真机上用户把偏好切成英文导致「没走原生引擎」的误报。
        settings.outputScript = .simplified
        settings.defaultMode = .chinese
        settings.pagingEnabled = true
        settings.maxCandidates = max(settings.normalized().maxCandidates, settings.normalized().pageSize)
        settings = settings.normalized()

        let native = DurnNativeEngine()
        let engine: InputEngine = native.isAvailable ? native : PinyinEngine()
        let configuration = SessionConfiguration.applying(settings)
        let session = InputSession(
            configuration: configuration,
            chineseEngine: engine,
            englishEngine: EnglishEngine(),
            candidateManager: CandidateManager()
        )
        var output = SessionOutput.ignored
        for character in input { output = session.handle(KeyInput(key: String(character))) }
        let candidates = output.candidates
        let poolCount = output.totalCandidateCount
        let pageSize = configuration.pageSize

        let panel = CandidatePanel()
        let detail = candidates.first.map { CandidateDetail(candidate: $0, availableActions: []) }
        let related = Array(candidates.dropFirst().prefix(3))
        let appearance = CandidatePanelAppearance.applying(
            settings,
            outputPageIndex: output.pageIndex,
            outputPageCount: output.pageCount,
            total: poolCount
        )

        panel.show(
            candidates: candidates,
            selectedIndex: output.selectedIndex,
            detail: detail,
            glossary: EnglishGlossary(),
            appearance: appearance,
            caretRect: NSRect(x: 320, y: 620, width: 0, height: 20),
            relatedCandidates: related,
            composition: input
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        let compositionText = panel.displayedComposition
        let usesCustomPosition = DurnPanelPosition.shared.hasCustomPosition

        let capture = DurnWindowCapture.capture(
            windowNumber: panel.windowNumber, contentView: panel.contentView)
        let mapped = capture.windowMapped
        // 基础两列布局单独留图：用户反馈的「右侧英文 + 例句 / 上屏按钮」就在这一版里。
        if let path = ProcessInfo.processInfo.environment["DURN_DIAG_BASE_SCREENSHOT"] {
            _ = DurnWindowCapture.writePNG(capture.image, to: path)
        }
        let visible = panel.isVisible
        let frame = "\(Int(panel.frame.origin.x)),\(Int(panel.frame.origin.y)),\(Int(panel.frame.width)),\(Int(panel.frame.height))"
        let hides = panel.hidesOnDeactivate
        let baseWidth = Int(panel.frame.width)

        // 再按「开启第三列」渲染一次，验证多列布局不会破坏窗口映射或把面板裁没。
        // DURN_DIAG_SCREENSHOT 可指定的路径用于人工视觉核对（只在诊断时写出，不随包启用）。
        var aiAppearance = appearance
        aiAppearance.showAIOptimizationColumn = true
        aiAppearance.showAIAssistant = true
        aiAppearance.aiAssistantPrompt = "改写：{text}"
        aiAppearance.translatePrompt = "翻译：{text}"
        panel.show(
            candidates: candidates,
            selectedIndex: output.selectedIndex,
            detail: detail,
            glossary: EnglishGlossary(),
            appearance: aiAppearance,
            caretRect: NSRect(x: 320, y: 620, width: 0, height: 20),
            relatedCandidates: related,
            composition: input
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let aiCapture = DurnWindowCapture.capture(
            windowNumber: panel.windowNumber, contentView: panel.contentView)
        let aiMapped = aiCapture.windowMapped
        let aiWidth = Int(panel.frame.width)
        if let path = ProcessInfo.processInfo.environment["DURN_DIAG_SCREENSHOT"] {
            _ = DurnWindowCapture.writePNG(aiCapture.image, to: path)
        }
        panel.hidePanel()

        let expectedRows = min(pageSize, poolCount)
        let conclusion: String
        if candidates.isEmpty {
            conclusion = "FAIL: 候选数据为空，检查引擎与 Provider 开关"
        } else if engine.identifier != "durn.native" {
            conclusion = "FAIL: 未走 Durn 自有 C++17 引擎，检查 Bundle 内 durn-base.ddb"
        } else if candidates.count != expectedRows {
            conclusion = "FAIL: 每页候选数未生效，期望 \(expectedRows) 行，实际 \(candidates.count) 行"
        } else if compositionText != input {
            conclusion = "FAIL: 顶部组合串未显示输入字符，期望 \(input)，实际 \(compositionText)"
        } else if !mapped || !aiMapped {
            conclusion = "FAIL: 窗口未映射到屏幕，检查 hidesOnDeactivate / 进程激活策略"
        } else if !capture.isUsable || !aiCapture.isUsable {
            conclusion = "FAIL: 窗口已映射但截图全空白（base=\(capture.source) ai=\(aiCapture.source)），视觉证据无效"
        } else {
            conclusion = "PASS: 候选已生成且窗口可见"
        }
        return DurnPanelDiagnosticsReport(
            candidatesGenerated: candidates.count,
            engineIdentifier: engine.identifier,
            dictionaryEntries: native.isAvailable ? native.entryCount : 0,
            hidesOnDeactivate: hides,
            panelIsVisible: visible,
            windowMapped: mapped,
            frame: frame,
            basePanelWidth: baseWidth,
            aiPanelWidth: aiWidth,
            aiWindowMapped: aiMapped,
            pageSize: pageSize,
            renderedCandidateCount: candidates.count,
            candidatePoolCount: poolCount,
            compositionText: compositionText,
            usesCustomPosition: usesCustomPosition,
            screenshotSource: capture.source,
            aiScreenshotSource: aiCapture.source,
            conclusion: conclusion
        )
    }
}
