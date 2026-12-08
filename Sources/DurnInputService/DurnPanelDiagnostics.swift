import AppKit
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
    /// DURN_DIAG_COMMIT 指定按键（如 "1" / "space"）时，真实会话上屏的文本与残余组合串。
    /// 用于验证「数字键上屏 / 空格上屏当前列」在生产二进制里确实生效；未设置时为 nil。
    public var committedText: String?
    public var compositionAfterCommit: String?
    /// 第一列候选摘要（按排序）：`词|读音|来源|分数`。用于复盘用户实机截图里
    /// 「he 第一位是不是 和」「zi 第一位是不是 子」这类排序问题，不记录用户输入内容以外的东西。
    public var candidateSummaries: [String]
    /// 第二列（同音不同字）候选摘要，格式同上。
    public var relatedSummaries: [String]
    /// DURN_DIAG_AI=1 时真实调用配置模型的结果；未开启时为 nil。
    public var aiOptimizationResult: String?
    /// 从真实 AppKit 视图树读取的原 AI 优化结果与辅助条目数，防止结果被挤出后仍误报通过。
    public var aiOptimizationRenderedText: String
    public var aiPromptItemsRendered: Int
    /// 长提示词诊断：三条提示词各自的估算行数、可滚动上限与本次滚动到的行。
    /// 只由 DURN_DIAG_LONG_PROMPTS=1 触发，用于验证「最多 3 行 + 内部滚动」。
    public var aiPromptLineCounts: [Int]
    public var aiPromptMaxScrollLine: Int
    public var aiPromptScrollLine: Int
    /// 长提示词诊断：向条目内 NSScrollView 投递真实滚轮事件后的内容偏移变化（pt）。
    public var aiPromptWheelDelta: Int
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
        // 基础对照必须固定为「两列」：否则用户偏好里开了第三列时，
        // base 与 ai 宽度相同，回归脚本会把「第三列没让面板变宽」误判成失败。
        settings.showAIOptimizationColumn = false
        settings.maxCandidates = max(settings.normalized().maxCandidates, settings.normalized().pageSize)
        settings = settings.normalized()

        let native = DurnNativeEngine()
        let engine: InputEngine = native.isAvailable ? native : PinyinEngine()
        let configuration = SessionConfiguration.applying(settings)
        // 与生产控制器一致：真实加载本机个性化排序与连续输入习惯模型。
        // 这样沙箱里能直接复现「用户自己机器上 he / zi / disan 的第一位是什么」。
        let session = InputSession(
            configuration: configuration,
            chineseEngine: engine,
            englishEngine: EnglishEngine(),
            candidateManager: CandidateManager(),
            selectionPolicy: SelectionRankingStore.load(),
            continuousInput: ContinuousInputStore.load()
        )
        var output = SessionOutput.ignored
        for character in input { output = session.handle(KeyInput(key: String(character))) }
        let candidates = output.candidates
        let poolCount = output.totalCandidateCount
        let pageSize = configuration.pageSize
        func summarize(_ items: [Candidate]) -> [String] {
            items.map { candidate in
                let reading = candidate.content.secondary ?? ""
                return "\(candidate.content.primary)|\(reading)|\(candidate.metadata.source)"
            }
        }
        let candidateSummaries = summarize(Array(session.allCandidates.prefix(12)))
        let relatedSummaries = summarize(output.relatedCandidates)

        let panel = CandidatePanel()
        let detail = candidates.first.map { CandidateDetail(candidate: $0, availableActions: []) }
        let related = output.relatedCandidates
        var appearance = CandidatePanelAppearance.applying(
            settings,
            outputPageIndex: output.pageIndex,
            outputPageCount: output.pageCount,
            total: poolCount
        )
        // DURN_DIAG_CARET="x,y,w,h" 指定宿主插入点；"none" 模拟宿主不提供光标矩形，
        // 用于验证候选窗回退到默认锚点。未设置时用一份屏幕中部的固定矩形，保持旧口径。
        let diagCaretRect: NSRect? = {
            guard let raw = ProcessInfo.processInfo.environment["DURN_DIAG_CARET"],
                  !raw.isEmpty else {
                return NSRect(x: 320, y: 620, width: 0, height: 20)
            }
            if raw.lowercased() == "none" { return nil }
            let parts = raw.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 4 else { return nil }
            return NSRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
        }()
        // DURN_DIAG_EN_TRANSLATIONS：用竖线分隔的英文翻译，仅供诊断真实渲染取证。
        // 与生产会话无关（生产由本机模型返回），不写进任何发布配置。
        if let raw = ProcessInfo.processInfo.environment["DURN_DIAG_EN_TRANSLATIONS"], !raw.isEmpty {
            appearance.englishTranslations = Array(raw.split(separator: "|").map(String.init).prefix(3))
        }

        panel.show(
            candidates: candidates,
            selectedIndex: output.selectedIndex,
            detail: detail,
            glossary: EnglishGlossary(),
            appearance: appearance,
            caretRect: diagCaretRect,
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
        aiAppearance.aiModelTitle = DurnAIConfigStore.load().displayTarget

        // 长提示词诊断：验证按列宽折行、每条最多 3 行、超出后条目内部可滚动。
        // 文本是固定样例，不含用户输入，也不会写进任何发布配置。
        var aiPromptLineCounts: [Int] = []
        var aiPromptMaxScrollLine = 0
        var aiPromptScrollLine = 0
        if ProcessInfo.processInfo.environment["DURN_DIAG_LONG_PROMPTS"] == "1" {
            let prompts = [
                "请以资深产品经理身份，结合我当前正在编辑的文档，逐段指出结构、信息密度与语气问题，并给出可直接替换的改写版本；保留所有数字、链接与专有名词，不要新增事实，也不要省略任何一段。",
                "你是一名写作副驾驶。请沿用我上一段的语气与术语继续写三句，保持相同的段落节奏；不要重复已有内容，不要使用夸张形容词，并在最后用一句话说明你做了哪些改写。",
                "你是任务执行代理。请把我下一条指令拆成可验证的步骤：标出每一步需要的输入、执行动作与完成标准；遇到缺失信息先列出需要我确认的问题，不要臆测，也不要在未确认前执行。"
            ]
            aiPromptLineCounts = prompts.map { DurnPromptTextLayout.estimatedLineCount($0) }
            aiPromptMaxScrollLine = max(0, (aiPromptLineCounts.first ?? 0) - AIPromptItemView.visibleLines)
            aiPromptScrollLine = min(max(
                Int(ProcessInfo.processInfo.environment["DURN_DIAG_AI_SCROLL_LINE"] ?? "0") ?? 0,
                0), aiPromptMaxScrollLine)
            aiAppearance.aiPrompts = prompts
            aiAppearance.aiPromptSelectedIndex = 0
            aiAppearance.aiPromptFocused = true
            aiAppearance.aiPromptScrollLine = aiPromptScrollLine
        }
        // 状态截图：不改生产状态，只用于验证生成中 / 不可用时条目的禁用视觉。
        switch ProcessInfo.processInfo.environment["DURN_DIAG_AI_STATE"] {
        case "loading": aiAppearance.aiOptimization = .loading(model: "qwen3.5")
        case "failed": aiAppearance.aiOptimization = .failed("连接超时，未返回结果")
        case "ready": aiAppearance.aiOptimization = .ready(
            text: "请把这段文字改写得更清楚，保留数字与专有名词，并逐段说明修改原因。",
            model: "qwen3.5")
        default: break
        }

        // DURN_DIAG_AI=1：真实请求本机模型，验证第三列不是占位骨架。
        // 只写「成功 / 失败原因 + 模型名」，最多 40 字，不记录用户输入以外的内容。
        var aiOptimizationResult: String?
        if ProcessInfo.processInfo.environment["DURN_DIAG_AI"] == "1" {
            let word = candidates.first?.content.primary ?? input
            let phrase = related.first?.content.primary ?? ""
            let config = DurnAIConfigStore.load()
            let template = settings.aiAssistantPrompt
            var state: DurnAIOptimizationState = .failed("请求超时")
            let semaphore = DispatchSemaphore(value: 0)
            Task {
                state = await DurnAIService.optimizeInput(
                    word: word, phrase: phrase,
                    promptTemplate: template, config: config
                )
                semaphore.signal()
            }
            // URLSession 的回调需要主 RunLoop 继续转动。
            while semaphore.wait(timeout: .now()) == .timedOut {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            switch state {
            case .ready(let text, let model):
                aiOptimizationResult = "ok|\(model)|\(text.prefix(40))"
                aiAppearance.aiOptimization = .ready(text: text, model: model)
            case .failed(let reason):
                aiOptimizationResult = "failed|\(reason.prefix(60))"
                aiAppearance.aiOptimization = .failed(String(reason.prefix(60)))
            case .loading(let model):
                aiOptimizationResult = "loading|\(model)"
            case .idle:
                aiOptimizationResult = "idle"
            case .unavailable(let reason):
                aiOptimizationResult = "unavailable|\(reason)"
            }
        }

        panel.show(
            candidates: candidates,
            selectedIndex: output.selectedIndex,
            detail: detail,
            glossary: EnglishGlossary(),
            appearance: aiAppearance,
            caretRect: diagCaretRect,
            relatedCandidates: related,
            composition: input
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        // 悬停态截图：只悬停第二条，第一条保持选中，方便对照两种状态的视觉差异。
        if ProcessInfo.processInfo.environment["DURN_DIAG_AI_HOVER"] == "1" {
            let items = DurnPanelDiagnostics.promptItems(in: panel.contentView)
            if items.count > 1 { items[1].setHoveredForDiagnostics(true) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        }
        let aiCapture = DurnWindowCapture.capture(
            windowNumber: panel.windowNumber, contentView: panel.contentView)
        let aiMapped = aiCapture.windowMapped
        let aiWidth = Int(panel.frame.width)
        let renderedOptimization = optimizationText(in: panel.contentView)
        let renderedPromptItems = promptItems(in: panel.contentView).count
        if let path = ProcessInfo.processInfo.environment["DURN_DIAG_SCREENSHOT"] {
            _ = DurnWindowCapture.writePNG(aiCapture.image, to: path)
        }
        // 鼠标滚轮验证：截图后再滚，避免改变验收截图内容。
        var aiPromptWheelDelta = 0
        if ProcessInfo.processInfo.environment["DURN_DIAG_LONG_PROMPTS"] == "1",
           let item = DurnPanelDiagnostics.firstPromptItem(in: panel.contentView) {
            aiPromptWheelDelta = Int(item.scrollWheelForDiagnostics(lines: -2).rounded())
        }
        panel.hidePanel()

        // DURN_DIAG_COMMIT：用同一个真实会话按一次键，验证「数字键上屏当前列」在
        // 生产二进制里确实提交了候选；不设置时完全不影响既有回归口径。
        var committedText: String?
        var compositionAfterCommit: String?
        if let key = ProcessInfo.processInfo.environment["DURN_DIAG_COMMIT"], !key.isEmpty {
            let commitOutput = session.handle(KeyInput(key: key))
            committedText = commitOutput.committedText
            compositionAfterCommit = commitOutput.composition
        }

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
            committedText: committedText,
            compositionAfterCommit: compositionAfterCommit,
            candidateSummaries: candidateSummaries,
            relatedSummaries: relatedSummaries,
            aiOptimizationResult: aiOptimizationResult,
            aiOptimizationRenderedText: renderedOptimization,
            aiPromptItemsRendered: renderedPromptItems,
            aiPromptLineCounts: aiPromptLineCounts,
            aiPromptMaxScrollLine: aiPromptMaxScrollLine,
            aiPromptScrollLine: aiPromptScrollLine,
            aiPromptWheelDelta: aiPromptWheelDelta,
            conclusion: conclusion
        )
    }

    private static func optimizationText(in view: NSView?) -> String {
        guard let view else { return "" }
        if let column = view as? AIOptimizationColumnView {
            return column.subviews.compactMap { subview -> String? in
                guard let label = subview as? NSTextField, label.tag == 4 else { return nil }
                return label.stringValue
            }.joined(separator: "\n")
        }
        return view.subviews.map { optimizationText(in: $0) }.first { !$0.isEmpty } ?? ""
    }

    private static func firstPromptItem(in view: NSView?) -> AIPromptItemView? {
        promptItems(in: view).first
    }

    private static func promptItems(in view: NSView?) -> [AIPromptItemView] {
        guard let view else { return [] }
        if let item = view as? AIPromptItemView { return [item] }
        return view.subviews.flatMap { promptItems(in: $0) }
    }
}
