import AppKit
import DurnCore
import DurnProtocol
import DurnSession

/// 候选面板外观：全部来自用户设置，UI 层不自己保存默认值。
/// 颜色不在这里定义：视图在渲染和主题变更时统一读取 DS.current。
public struct CandidatePanelAppearance: Equatable {
    public var fontSize: CGFloat
    public var listWidth: CGFloat
    public var showTypeBadge: Bool
    public var showEnglishGloss: Bool
    public var glossStyle: DurnGlossStyle
    public var showEnglishInDetail: Bool
    public var horizontalDetail: Bool
    public var showDetail: Bool
    /// 第二列「解释扩展」：默认关闭。开启时 composer 增加右侧扩展列，
    /// 关闭时第二列不参与宽度 / 高度布局（与第三列 AI 优化互相独立）。
    public var showExplanationColumn: Bool
    /// 第二列下半部分：英文翻译（编号 4 起，最多 3 条）。系统翻译优先，AI 仅补充。
    public var englishTranslations: [String]
    public var englishSelectedIndex: Int
    public var englishTranslationLoading: Bool
    /// 当前译文来自系统翻译还是 AI 补充；标题里如实标注。
    public var englishTranslationSource: DurnEnglishTranslationSource
    /// 翻译不可用时的如实提示（语言包未下载 / AI 超时等短原因）。
    public var englishTranslationMessage: String?
    /// 输入法窗口透明度（0–30，百分比），来自偏好设置「外观」。
    public var panelTransparency: CGFloat
    /// 当前输出模式：简体中文 / 繁体中文 / 英文。只用于底部状态栏展示，不改变任何切换方式。
    public var outputScript: DurnOutputScript
    /// 第三列「AI 优化」：默认关闭，只展示本地配置骨架，不产生 AI 结果。
    public var showAIOptimizationColumn: Bool
    public var showAIAssistant: Bool
    public var aiAssistantPrompt: String
    public var translatePrompt: String
    /// 第三列标题的真实目标：`AI localhost：<模型>` 或 `AI <服务商>：<模型>`。
    public var aiModelTitle: String
    /// 第三列的真实状态：待机 / 生成中 / 结果 / 失败。由控制器异步回填。
    public var aiOptimization: DurnAIOptimizationState
    /// AI 辅助提示词（chatbot / copilot / agent workflow），Tab 可进入第三列选择。
    public var aiPrompts: [String]
    public var aiPromptSelectedIndex: Int
    public var aiPromptFocused: Bool
    /// 选中提示词内部的行滚动偏移（PageUp / PageDown）；鼠标滚轮由条目自己的 NSScrollView 处理。
    public var aiPromptScrollLine: Int
    /// 回退锚点：拿不到宿主真实插入点（或用户显式选择屏幕正中央）时的位置。
    /// 默认跟随插入点右下方；`.bottomCenter` 回退到横向居中 + 123px 底边距。
    public var panelAnchor: DurnPanelAnchor
    public var panelBottomInset: CGFloat
    public var pagingEnabled: Bool
    public var pageIndex: Int
    public var pageCount: Int
    public var totalCandidateCount: Int

    public init(
        fontSize: CGFloat = 15,
        listWidth: CGFloat = 260,
        showTypeBadge: Bool = true,
        showEnglishGloss: Bool = true,
        glossStyle: DurnGlossStyle = .parentheses,
        showEnglishInDetail: Bool = true,
        horizontalDetail: Bool = true,
        showDetail: Bool = true,
        showExplanationColumn: Bool = false,
        englishTranslations: [String] = [],
        englishSelectedIndex: Int = -1,
        englishTranslationLoading: Bool = false,
        englishTranslationSource: DurnEnglishTranslationSource = .none,
        englishTranslationMessage: String? = nil,
        panelTransparency: CGFloat = 0,
        outputScript: DurnOutputScript = .simplified,
        showAIOptimizationColumn: Bool = false,
        showAIAssistant: Bool = false,
        aiAssistantPrompt: String = "",
        translatePrompt: String = "",
        aiModelTitle: String = "",
        aiOptimization: DurnAIOptimizationState = .idle,
        aiPrompts: [String] = [],
        aiPromptSelectedIndex: Int = 0,
        aiPromptFocused: Bool = false,
        aiPromptScrollLine: Int = 0,
        panelAnchor: DurnPanelAnchor = .bottomCenter,
        panelBottomInset: CGFloat = 123,
        pagingEnabled: Bool = true,
        pageIndex: Int = 0,
        pageCount: Int = 1,
        totalCandidateCount: Int = 0
    ) {
        self.fontSize = fontSize
        self.listWidth = listWidth
        self.showTypeBadge = showTypeBadge
        self.showEnglishGloss = showEnglishGloss
        self.glossStyle = glossStyle
        self.showEnglishInDetail = showEnglishInDetail
        self.horizontalDetail = horizontalDetail
        self.showDetail = showDetail
        self.showExplanationColumn = showExplanationColumn
        self.englishTranslations = englishTranslations
        self.englishSelectedIndex = englishSelectedIndex
        self.englishTranslationLoading = englishTranslationLoading
        self.englishTranslationSource = englishTranslationSource
        self.englishTranslationMessage = englishTranslationMessage
        self.panelTransparency = panelTransparency
        self.outputScript = outputScript
        self.showAIOptimizationColumn = showAIOptimizationColumn
        self.showAIAssistant = showAIAssistant
        self.aiAssistantPrompt = aiAssistantPrompt
        self.translatePrompt = translatePrompt
        self.aiModelTitle = aiModelTitle
        self.aiOptimization = aiOptimization
        self.aiPrompts = aiPrompts
        self.aiPromptSelectedIndex = aiPromptSelectedIndex
        self.aiPromptFocused = aiPromptFocused
        self.aiPromptScrollLine = aiPromptScrollLine
        self.panelAnchor = panelAnchor
        self.panelBottomInset = panelBottomInset
        self.pagingEnabled = pagingEnabled
        self.pageIndex = pageIndex
        self.pageCount = pageCount
        self.totalCandidateCount = totalCandidateCount
    }

    public static func applying(_ settings: DurnSettings, outputPageIndex: Int = 0, outputPageCount: Int = 1, total: Int = 0) -> CandidatePanelAppearance {
        let normalized = settings.normalized()
        return CandidatePanelAppearance(
            fontSize: CGFloat(normalized.candidateFontSize),
            listWidth: CGFloat(normalized.panelWidth),
            showTypeBadge: normalized.showTypeBadge,
            showEnglishGloss: normalized.showEnglishGloss,
            glossStyle: normalized.glossStyle,
            showEnglishInDetail: normalized.showEnglishInDetail,
            horizontalDetail: normalized.horizontalDetail,
            showDetail: normalized.horizontalDetail || normalized.learningMode,
            showExplanationColumn: normalized.showExplanationColumn,
            panelTransparency: CGFloat(normalized.panelTransparency),
            outputScript: normalized.outputScript,
            showAIOptimizationColumn: normalized.showAIOptimizationColumn,
            showAIAssistant: normalized.showAIAssistant,
            aiAssistantPrompt: normalized.aiAssistantPrompt,
            translatePrompt: normalized.translatePrompt,
            panelAnchor: normalized.panelAnchor,
            panelBottomInset: CGFloat(normalized.panelBottomInset),
            pagingEnabled: normalized.pagingEnabled,
            pageIndex: outputPageIndex,
            pageCount: outputPageCount,
            totalCandidateCount: total
        )
    }
}

// MARK: - 候选行

/// 单击 = 选中（右侧展开英文与详情），双击 = 上屏。
/// 此前单击直接 commit，与「选中后横向扩展」的产品交互模型冲突，且极易误上屏。
final class CandidateRowView: DSView {
    var onSelect: (() -> Void)?
    var onCommit: (() -> Void)?

    private let indexLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    /// 来源标记：上下文预测候选与普通词库候选视觉区分，避免被误认为词典词。
    private let predictionBadge = NSTextField(labelWithString: "预测")
    private let selectionBar = DSView()
    private var selected: Bool
    private var candidateText: String
    private var downLocation: NSPoint?

    init(index: Int, candidate: Candidate, selected: Bool, appearance: CandidatePanelAppearance, width: CGFloat) {
        self.selected = selected
        self.candidateText = candidate.content.primary
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: DS.Space.rowHeight))
        layer?.cornerRadius = DS.Radius.small

        selectionBar.frame = NSRect(x: 2, y: 5, width: 3, height: DS.Space.rowHeight - 10)
        let bar = selectionBar
        bar.themeStyle = { [weak self, weak bar] theme in
            guard let self = self else { return }
            bar?.layer?.backgroundColor = (self.selected ? theme.brand : NSColor.clear).cgColor
        }
        bar.applyTheme()
        bar.isHidden = !selected
        addSubview(bar)

        indexLabel.stringValue = "\(index + 1)"
        indexLabel.font = DS.Font.digits(11, weight: selected ? .semibold : .regular)
        indexLabel.alignment = .center
        indexLabel.frame = NSRect(x: 8, y: 6, width: 20, height: 17)

        titleLabel.stringValue = candidateText
        titleLabel.font = DS.Font.scaled(appearance.fontSize, weight: selected ? .medium : .regular)
        titleLabel.lineBreakMode = .byTruncatingTail

        let titleX: CGFloat = 32
        titleLabel.frame = NSRect(x: titleX, y: 4, width: max(40, width - titleX - 8), height: 22)

        addSubview(indexLabel)
        addSubview(titleLabel)
        predictionBadge.alignment = .right
        predictionBadge.isHidden = true
        addSubview(predictionBadge)
        applyPredictionBadge(candidate: candidate, appearance: appearance, width: width)

        themeStyle = { [weak self] theme in
            guard let self = self else { return }
            self.layer?.backgroundColor = (selected
                ? theme.brandSubtle.withAlphaComponent(0.65)
                : NSColor.clear).cgColor
            self.indexLabel.textColor = selected ? theme.brand : theme.textTertiary
            self.titleLabel.textColor = theme.text
            self.predictionBadge.textColor = theme.textTertiary
        }
        applyTheme()

        // 非激活面板的首次点击必须立即生效，否则用户第一次点击只会被窗口系统吞掉。
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("第 \(index + 1) 个候选，\(candidateText)\(selected ? "，已选中" : "")")
        setAccessibilityHelp("单击选中并展开右侧详情，双击直接上屏")
    }

    /// 逐键刷新只更新现有行的内容，避免重复分配视图与注册主题观察者。
    /// 内容与选中态都没变时直接返回：字体对象、无障碍标签、主题色与重绘标记
    /// 都是「用户看不见的重复工作」。主题切换由 `DSView` 自己的观察者负责，
    /// 不依赖这里每键调用 `applyTheme()`。
    func update(index: Int, candidate: Candidate, selected: Bool,
                appearance: CandidatePanelAppearance, width: CGFloat) {
        isHidden = false
        downLocation = nil
        let badge = CandidateRowView.badge(for: candidate, appearance: appearance)
        let signature = ContentSignature(
            index: index, text: candidate.content.primary, selected: selected,
            fontSize: appearance.fontSize, width: width,
            badgeText: badge.text, badgeVisible: badge.visible)
        guard signature != lastSignature else { return }
        lastSignature = signature
        self.selected = selected
        self.candidateText = candidate.content.primary
        selectionBar.isHidden = !selected
        indexLabel.stringValue = "\(index + 1)"
        indexLabel.font = DS.Font.digits(11, weight: selected ? .semibold : .regular)
        titleLabel.stringValue = candidateText
        titleLabel.font = DS.Font.scaled(appearance.fontSize, weight: selected ? .medium : .regular)
        applyPredictionBadge(badge, appearance: appearance, width: width)
        let predictionSuffix = badge.visible ? "，\(badge.text)候选" : ""
        setAccessibilityLabel("第 \(index + 1) 个候选，\(candidateText)\(predictionSuffix)\(selected ? "，已选中" : "")")
        selectionBar.applyTheme()
        applyTheme()
    }

    /// 行的「用户可见内容」指纹：只有它变化时才需要重排文字、换字体与重绘。
    private struct ContentSignature: Equatable {
        var index: Int
        var text: String
        var selected: Bool
        var fontSize: CGFloat
        var width: CGFloat
        var badgeText: String
        var badgeVisible: Bool
    }

    private var lastSignature: ContentSignature?

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 右侧来源标记的纯计算：预测 / LLM 知识候选显示「预测 / 推断 / AI」，
    /// 其它来源不显示。抽出来是为了让刷新路径能先算指纹再决定要不要重建。
    static func badge(
        for candidate: Candidate, appearance: CandidatePanelAppearance
    ) -> (text: String, visible: Bool) {
        let isPrediction = CandidatePolicy.isContextPrediction(candidate)
            && candidate.metadata.tags.contains("prediction")
        let isKnowledge = candidate.metadata.source == "durn.knowledge"
        let text = isKnowledge
            ? (candidate.metadata.tags.contains("knowledge-inferred") ? "推断" : "AI")
            : "预测"
        return (text, appearance.showTypeBadge && (isPrediction || isKnowledge))
    }

    /// 预测 / LLM 知识候选仍显示在普通候选行里，只加一个右侧小标记；
    /// 关闭「显示候选类型」时保持与既有行完全一致的布局。
    private func applyPredictionBadge(
        candidate: Candidate, appearance: CandidatePanelAppearance, width: CGFloat
    ) {
        applyPredictionBadge(
            CandidateRowView.badge(for: candidate, appearance: appearance),
            appearance: appearance, width: width)
    }

    private func applyPredictionBadge(
        _ badge: (text: String, visible: Bool),
        appearance: CandidatePanelAppearance, width: CGFloat
    ) {
        predictionBadge.stringValue = badge.text
        predictionBadge.isHidden = !badge.visible
        predictionBadge.font = DS.Font.scaled(max(9, appearance.fontSize - 5), weight: .medium)
        if badge.visible {
            let badgeWidth: CGFloat = 26
            predictionBadge.frame = NSRect(
                x: width - badgeWidth - 8, y: 7, width: badgeWidth, height: 16)
            titleLabel.frame = NSRect(
                x: 32, y: 4, width: max(40, width - 32 - badgeWidth - 10), height: 22)
        } else {
            titleLabel.frame = NSRect(x: 32, y: 4, width: max(40, width - 40), height: 22)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // 选中推迟到 mouseUp：按住拖动是要移动候选窗，不是选词。
        downLocation = NSEvent.mouseLocation
        (window as? CandidatePanel)?.beginPanelDrag()
    }

    override func mouseDragged(with event: NSEvent) {
        (window as? CandidatePanel)?.continuePanelDrag()
    }

    override func mouseUp(with event: NSEvent) {
        let dragged = CandidatePanel.dragInProgress
        (window as? CandidatePanel)?.endPanelDrag()
        defer { downLocation = nil }
        guard downLocation != nil, !dragged else { return }
        if event.clickCount >= 2 { onCommit?() } else { onSelect?() }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

// MARK: - 右侧相关性候选行

/// 右侧扩展列表的一行：→ / Tab 把焦点移到这里，↑↓ 在三项内移动，
/// 单击选中、双击上屏；左侧列表不会被挤动。
final class RelatedCandidateRowView: DSView {
    var onSelect: (() -> Void)?
    var onCommit: (() -> Void)?

    private let numberLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let selectionBar = DSView()
    private let selected: Bool
    private var downLocation: NSPoint?

    /// 相关候选按详情区宽度折行，长英文/中文标题不再被省略号截断。
    static func height(for candidate: Candidate, width: CGFloat) -> CGFloat {
        let textWidth = max(40, width - 30)
        let rect = (candidate.content.primary as NSString).boundingRect(
            with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: DS.Font.scaled(13)])
        return max(24, ceil(rect.height) + 6)
    }

    init(index: Int, candidate: Candidate, selected: Bool, width: CGFloat, height: CGFloat) {
        self.selected = selected
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        layer?.cornerRadius = DS.Radius.small

        selectionBar.frame = NSRect(x: 0, y: 3, width: 3, height: max(18, height - 6))
        let bar = selectionBar
        bar.themeStyle = { [weak bar] theme in
            bar?.layer?.backgroundColor = (selected ? theme.brand : NSColor.clear).cgColor
        }
        bar.applyTheme()
        bar.isHidden = !selected
        addSubview(bar)

        numberLabel.stringValue = "\(index + 1)"
        numberLabel.font = DS.Font.digits(10, weight: selected ? .semibold : .regular)
        numberLabel.alignment = .center
        numberLabel.frame = NSRect(x: 5, y: (height - 16) / 2, width: 16, height: 16)

        titleLabel.stringValue = candidate.content.primary
        titleLabel.font = DS.Font.scaled(13, weight: selected ? .medium : .regular)
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.usesSingleLineMode = false
        titleLabel.maximumNumberOfLines = 0
        titleLabel.cell?.wraps = true
        titleLabel.frame = NSRect(x: 24, y: 3, width: max(40, width - 30), height: height - 6)

        addSubview(numberLabel)
        addSubview(titleLabel)

        themeStyle = { [weak self] theme in
            guard let self = self else { return }
            self.layer?.backgroundColor = (selected
                ? theme.brandSubtle.withAlphaComponent(0.65)
                : NSColor.clear).cgColor
            self.numberLabel.textColor = selected ? theme.brand : theme.textTertiary
            self.titleLabel.textColor = theme.text
        }
        applyTheme()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("右侧第 \(index + 1) 个相关候选，\(candidate.content.primary)\(selected ? "，已选中" : "")")
        setAccessibilityHelp("单击选中，双击上屏；← 返回左侧列表")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        downLocation = NSEvent.mouseLocation
        (window as? CandidatePanel)?.beginPanelDrag()
    }

    override func mouseDragged(with event: NSEvent) {
        (window as? CandidatePanel)?.continuePanelDrag()
    }

    override func mouseUp(with event: NSEvent) {
        let dragged = CandidatePanel.dragInProgress
        (window as? CandidatePanel)?.endPanelDrag()
        defer { downLocation = nil }
        guard downLocation != nil, !dragged else { return }
        if event.clickCount >= 2 { onCommit?() } else { onSelect?() }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

// MARK: - 第二列 AI 英文翻译行

/// 第二列下半部分的英文翻译行：固定编号 4/5/6，单击选中、双击上屏。
final class EnglishCandidateRowView: DSView {
    var onSelect: (() -> Void)?
    var onCommit: (() -> Void)?

    private let numberLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let selectionBar = DSView()
    private let selected: Bool
    private var downLocation: NSPoint?

    static func height(for text: String, width: CGFloat) -> CGFloat {
        let textWidth = max(40, width - 30)
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: DS.Font.scaled(13)])
        return max(24, ceil(rect.height) + 6)
    }

    init(number: Int, text: String, selected: Bool, width: CGFloat, height: CGFloat) {
        self.selected = selected
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        layer?.cornerRadius = DS.Radius.small

        selectionBar.frame = NSRect(x: 0, y: 3, width: 3, height: max(18, height - 6))
        let bar = selectionBar
        bar.themeStyle = { [weak bar] theme in
            bar?.layer?.backgroundColor = (selected ? theme.brand : NSColor.clear).cgColor
        }
        bar.applyTheme()
        bar.isHidden = !selected
        addSubview(bar)

        numberLabel.stringValue = "\(number)"
        numberLabel.font = DS.Font.digits(10, weight: selected ? .semibold : .regular)
        numberLabel.alignment = .center
        numberLabel.frame = NSRect(x: 5, y: (height - 16) / 2, width: 16, height: 16)

        titleLabel.stringValue = text
        titleLabel.font = DS.Font.scaled(13, weight: selected ? .medium : .regular)
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.usesSingleLineMode = false
        titleLabel.maximumNumberOfLines = 0
        titleLabel.cell?.wraps = true
        titleLabel.frame = NSRect(x: 24, y: 3, width: max(40, width - 30), height: height - 6)

        addSubview(numberLabel)
        addSubview(titleLabel)

        themeStyle = { [weak self] theme in
            guard let self = self else { return }
            self.layer?.backgroundColor = (selected
                ? theme.brandSubtle.withAlphaComponent(0.65)
                : NSColor.clear).cgColor
            self.numberLabel.textColor = selected ? theme.brand : theme.textTertiary
            self.titleLabel.textColor = theme.text
        }
        applyTheme()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("第 \(number) 个英文翻译，\(text)\(selected ? "，已选中" : "")")
        setAccessibilityHelp("单击选中，双击上屏英文；← 返回左侧列表")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        downLocation = NSEvent.mouseLocation
        (window as? CandidatePanel)?.beginPanelDrag()
    }

    override func mouseDragged(with event: NSEvent) {
        (window as? CandidatePanel)?.continuePanelDrag()
    }

    override func mouseUp(with event: NSEvent) {
        let dragged = CandidatePanel.dragInProgress
        (window as? CandidatePanel)?.endPanelDrag()
        defer { downLocation = nil }
        guard downLocation != nil, !dragged else { return }
        if event.clickCount >= 2 { onCommit?() } else { onSelect?() }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

// MARK: - 右侧详情区

/// PRD 4.2：选中候选后向右展开详情；「学单词模式」在此显示英文释义、例句与扩展词句。
/// 详情顶部下方追加「相关性排序前三」的候选列表，焦点可由 → / Tab 移入。
final class CandidateDetailView: DSView {
    var onAction: ((CandidateAction) -> Void)?

    private let actions: [CandidateAction]
    private let candidateNeedsConfirmation: Bool
    private var pendingConfirmationID: String?
    private var textLabels: [NSTextField] = []
    private var actionButtons: [(NSButton, Bool)] = []
    private let separator = DSView()
    /// K-033 详情区全文视图；诊断直接读 renderedFullText 断言「右侧真的显示正文」。
    private var fullTextScrollView: NSScrollView?
    private var fullTextView: NSTextView?
    private(set) var renderedFullText: String?

    /// 详情区按实际换行高度自适应：面板高度必须容纳全部正文，
    /// 不能让「本应显示的内容」因为固定 280pt 高度被静默丢弃。
    static func estimatedHeight(detail: CandidateDetail,
                                gloss: EnglishGloss?,
                                appearance: CandidatePanelAppearance,
                                width: CGFloat,
                                relatedCandidates: [Candidate]) -> CGFloat {
        let textWidth = width - DS.Space.md * 2
        func textHeight(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
            let font = DS.Font.scaled(size, weight: weight)
            let measured = ceil((text as NSString).boundingRect(
                with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]).height)
            return max(size + 5, measured)
        }

        var used: CGFloat = 10
        used += textHeight(detail.candidate.content.primary, size: 16, weight: .semibold) + DS.Space.xxs
        if detail.candidate.needsFullTextDetail {
            used += 15 + 140 + DS.Space.sm
        }
        let related = Array(relatedCandidates.prefix(3))
        let english = appearance.englishTranslations
        if !related.isEmpty {
            used += 20
            let rowWidth = width - DS.Space.md * 2
            for candidate in related {
                used += RelatedCandidateRowView.height(for: candidate, width: rowWidth) + 2
            }
            used += 4
        }
        if !english.isEmpty {
            used += 20
            let rowWidth = width - DS.Space.md * 2
            for text in english {
                used += EnglishCandidateRowView.height(for: text, width: rowWidth) + 2
            }
            used += 4
        } else if appearance.englishTranslationLoading || appearance.englishTranslationMessage != nil {
            used += 16 + DS.Space.xxs
        }
        if !english.isEmpty {
            // 已有 AI 英文候选时，下半部分只展示可上屏的英文，不再重复英文释义。
        } else if appearance.showEnglishInDetail, let gloss = gloss {
            used += textHeight("英：" + gloss.primary, size: 14, weight: .semibold) + DS.Space.xxs
            if let pos = gloss.partOfSpeech {
                used += textHeight(pos + (gloss.meaning.map { " · " + $0 } ?? ""), size: 11) + DS.Space.xxs
            } else if let meaning = gloss.meaning {
                used += textHeight(meaning, size: 11) + DS.Space.xxs
            }
            for example in gloss.examples.prefix(2) {
                used += textHeight("例：" + example, size: 11) + DS.Space.xxs
            }
            if !gloss.extensions.isEmpty {
                used += textHeight("扩展：" + gloss.extensions.prefix(3).joined(separator: " / "),
                                   size: 11) + DS.Space.xxs
            }
        } else if appearance.showEnglishInDetail {
            used += (11 + 5 + DS.Space.xxs) * 3
            if let reading = detail.candidate.content.secondary, !reading.isEmpty {
                used += 11 + 5 + DS.Space.xxs
            }
        } else {
            used += 11 + 5 + DS.Space.xxs
        }
        let actionCount = detail.availableActions.filter { $0.kind != .commitText }.prefix(3).count
        used += actionCount == 0 ? 8 : 46
        return max(260, ceil(used))
    }

    init(
        detail: CandidateDetail,
        gloss: EnglishGloss?,
        appearance: CandidatePanelAppearance,
        width: CGFloat,
        height: CGFloat,
        relatedCandidates: [Candidate] = [],
        relatedSelectedIndex: Int = 0,
        focus: CandidateFocus = .list,
        onRelatedSelect: ((Int) -> Void)? = nil,
        onRelatedCommit: ((Int) -> Void)? = nil,
        onEnglishSelect: ((Int) -> Void)? = nil,
        onEnglishCommit: ((Int) -> Void)? = nil,
        onSettings: (() -> Void)? = nil
    ) {
        // 「上屏」按钮没有意义：空格 / 数字键 / 双击 / 回车已经能上屏，
        // 详情区再放一个只会制造误触并挤占英文释义与例句的空间。
        // 保留「复制」等真正有独立语义的动作。
        self.actions = Array(detail.availableActions
            .filter { $0.kind != .commitText }
            .prefix(3))
        self.candidateNeedsConfirmation = detail.candidate.permissions.requiresUserConfirmation
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        layer?.cornerRadius = DS.Radius.medium

        let candidate = detail.candidate
        var y = height - 10
        // 动作按钮被移除后，详情区底部不再保留 46pt 空白，全部让给英文与例句。
        let bottomReserve: CGFloat = actions.isEmpty ? 8 : 46

        func addLabel(_ text: String, size: CGFloat = 11, weight: NSFont.Weight = .regular, semantic: Int = 0) {
            guard !text.isEmpty else { return }
            let font = DS.Font.scaled(size, weight: weight)
            let textWidth = width - DS.Space.md * 2
            // 详情区按窗口宽度折行：长英文标题 / 例句 / 扩展不再被省略号隐藏。
            let measured = ceil((text as NSString).boundingRect(
                with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]).height)
            let lineHeight = max(size + 5, measured)
            // 底部留白给分隔线与动作按钮，内容再多也不覆盖可点击区域。
            guard y - lineHeight > bottomReserve else { return }
            let label = NSTextField(labelWithString: text)
            label.font = font
            label.lineBreakMode = .byWordWrapping
            label.usesSingleLineMode = false
            label.maximumNumberOfLines = 0
            label.cell?.wraps = true
            label.frame = NSRect(x: DS.Space.md, y: y - lineHeight, width: textWidth, height: lineHeight)
            label.setAccessibilityLabel(text)
            addSubview(label)
            // semantic: 0 主文本 / 1 次要 / 2 辅助 / 3 品牌 / 4 蒂芙尼 / 5 警告
            textLabels.append(label)
            label.tag = semantic
            y -= lineHeight + DS.Space.xxs
        }

        addLabel(candidate.content.primary, size: 16, weight: .semibold)

        // 详情列右上角的齿轮：三处设置入口之一，长标题会为它让出宽度。
        if let onSettings {
            if let title = textLabels.first {
                title.frame.size.width = max(40, title.frame.width - PanelSettingsButton.size - 2)
            }
            let gear = PanelSettingsButton(size: 20)
            gear.frame = NSRect(x: width - DS.Space.md - 20, y: height - 26, width: 20, height: 20)
            gear.onTap = onSettings
            addSubview(gear)
        }

        // K-033：提示词候选的 primary 只是名称。用户输入标题 / 编码召回后，
        // 右侧必须直接显示指令正文全文，且「看到什么就上屏什么」。
        // 只在 needsFullTextDetail 时插入，普通中文词保持原单行布局，
        // 不改动 --diagnose-panel / test-panel.sh 的既有视觉门禁。
        if candidate.needsFullTextDetail {
            addLabel("指令正文 · 选中即插入全文", size: 10, semantic: 2)
            let available = y - bottomReserve - 84
            let boxHeight = max(56, min(140, available))
            let scroll = NSScrollView(frame: NSRect(
                x: DS.Space.md, y: y - boxHeight,
                width: width - DS.Space.md * 2, height: boxHeight))
            scroll.hasVerticalScroller = true
            scroll.borderType = .lineBorder
            scroll.wantsLayer = true
            scroll.layer?.cornerRadius = DS.Radius.small
            let body = NSTextView(frame: NSRect(
                x: 0, y: 0,
                width: width - DS.Space.md * 2 - 16, height: boxHeight))
            body.string = candidate.detailText
            body.isEditable = false
            body.isSelectable = true
            body.font = DS.Font.scaled(11)
            body.textColor = DS.current.text
            body.backgroundColor = DS.current.window
            body.setAccessibilityLabel("指令或常用语正文全文")
            scroll.documentView = body
            addSubview(scroll)
            fullTextScrollView = scroll
            fullTextView = body
            renderedFullText = candidate.detailText
            y -= boxHeight + DS.Space.sm
        }

        // 相关性前三：→ / Tab 把焦点移入，↑↓ 三项内移动，← 返回左侧。
        let relatedRows = Array(relatedCandidates.prefix(3))
        if !relatedRows.isEmpty {
            let header = NSTextField(labelWithString: "相关候选 · 前三")
            header.font = DS.Font.scaled(10, weight: .medium)
            header.frame = NSRect(x: DS.Space.md, y: y - 16, width: width - DS.Space.md * 2, height: 15)
            header.tag = 2
            header.setAccessibilityLabel("相关性排序前三的候选项")
            addSubview(header)
            textLabels.append(header)
            y -= 20
            let rowWidth = width - DS.Space.md * 2
            for (index, related) in relatedRows.enumerated() {
                let rowHeight = RelatedCandidateRowView.height(for: related, width: rowWidth)
                guard y - rowHeight > bottomReserve else { break }
                let row = RelatedCandidateRowView(
                    index: index,
                    candidate: related,
                    selected: focus == .detail && index == relatedSelectedIndex,
                    width: rowWidth,
                    height: rowHeight
                )
                row.frame = NSRect(x: DS.Space.md, y: y - rowHeight, width: rowWidth, height: rowHeight)
                row.onSelect = { onRelatedSelect?(index) }
                row.onCommit = { onRelatedCommit?(index) }
                addSubview(row)
                y -= rowHeight + 2
            }
            y -= 4
        }

        // 第二列下半部分：英文翻译（编号 4 起），↓ 从相关候选继续向下进入。
        let englishRows = appearance.englishTranslations
        if !englishRows.isEmpty {
            let numbers = englishRows.count > 1 ? "4-\(3 + englishRows.count)" : "4"
            let source = appearance.englishTranslationSource.shortLabel
            let title = source.isEmpty
                ? "英文翻译 · \(numbers)"
                : "英文翻译 · \(source) · \(numbers)"
            let header = NSTextField(labelWithString: title)
            header.font = DS.Font.scaled(10, weight: .medium)
            header.frame = NSRect(x: DS.Space.md, y: y - 16, width: width - DS.Space.md * 2, height: 15)
            header.tag = 2
            header.setAccessibilityLabel("英文翻译，编号 \(numbers)")
            addSubview(header)
            textLabels.append(header)
            y -= 20
            let rowWidth = width - DS.Space.md * 2
            for (index, text) in englishRows.enumerated() {
                let rowHeight = EnglishCandidateRowView.height(for: text, width: rowWidth)
                guard y - rowHeight > bottomReserve else { break }
                let row = EnglishCandidateRowView(
                    number: 4 + index,
                    text: text,
                    selected: focus == .detail && appearance.englishSelectedIndex == index,
                    width: rowWidth,
                    height: rowHeight
                )
                row.frame = NSRect(x: DS.Space.md, y: y - rowHeight, width: rowWidth, height: rowHeight)
                row.onSelect = { onEnglishSelect?(index) }
                row.onCommit = { onEnglishCommit?(index) }
                addSubview(row)
                y -= rowHeight + 2
            }
            y -= 4
        } else if appearance.englishTranslationLoading || appearance.englishTranslationMessage != nil {
            addLabel(appearance.englishTranslationLoading
                     ? "英文翻译：生成中…"
                     : "英文翻译：\(appearance.englishTranslationMessage ?? "暂不可用")",
                     semantic: 2)
        }

        // 学单词模式：右侧必须是「对应英文单词 + 例句」，而不是候选元数据。
        // 此前 gloss == nil 时回退显示 `xiufu / 单词 · durn.native · zh-CN`，
        // 用户看到的就是一堆内部字段，没有任何英文与例句。
        if !englishRows.isEmpty {
            // 已有可上屏的 AI 英文候选，不再重复展示本地英文释义。
        } else if appearance.showEnglishInDetail, let gloss = gloss {
            addLabel("英：" + gloss.primary, size: 14, weight: .semibold, semantic: 4)
            if let pos = gloss.partOfSpeech {
                addLabel(pos + (gloss.meaning.map { " · " + $0 } ?? ""), semantic: 1)
            } else if let meaning = gloss.meaning {
                addLabel(meaning, semantic: 1)
            }
            let examples = gloss.examples
            for example in examples.prefix(2) { addLabel("例：" + example, semantic: 1) }
            if !gloss.extensions.isEmpty {
                addLabel("扩展：" + gloss.extensions.prefix(3).joined(separator: " / "), semantic: 2)
            }
        } else if appearance.showEnglishInDetail {
            // 明确告诉用户「这一条本地词表还没收录」，不再用元数据伪装成释义；
            // 并给出导入通道，避免右侧看起来像坏掉了。
            addLabel("英文释义：本地词表暂未收录", semantic: 2)
            addLabel("可在「偏好设置 → 数据管理」导入中英对照表", semantic: 2)
            if let reading = candidate.content.secondary, !reading.isEmpty {
                addLabel("读音：" + reading, semantic: 2)
            }
        } else {
            addLabel("英文释义显示已关闭，可在偏好设置开启", semantic: 2)
        }

        separator.frame = NSRect(x: DS.Space.md, y: 38, width: width - DS.Space.md * 2, height: 1)
        let separatorLine = separator
        separatorLine.themeStyle = { [weak separatorLine] theme in
            separatorLine?.layer?.backgroundColor = theme.border.cgColor
        }
        separatorLine.applyTheme()
        separatorLine.isHidden = actions.isEmpty
        addSubview(separatorLine)

        var x: CGFloat = DS.Space.md
        for action in actions {
            let needsConfirmation = action.requiresConfirmation || candidateNeedsConfirmation
            let button = NSButton(title: action.label, target: self, action: #selector(actionTapped(_:)))
            button.bezelStyle = .rounded
            button.font = DS.Font.scaled(11)
            button.frame = NSRect(x: x, y: 8, width: 62, height: DS.Space.controlHeight)
            button.tag = actions.firstIndex(where: { $0.actionID == action.actionID }) ?? 0
            button.setAccessibilityLabel(action.label)
            button.setAccessibilityHelp(needsConfirmation ? "该动作需要二次确认" : "对当前候选执行「\(action.label)」")
            addSubview(button)
            actionButtons.append((button, needsConfirmation))
            x += 68
        }

        themeStyle = { [weak self] theme in
            guard let self = self else { return }
            self.layer?.backgroundColor = theme.surfaceAlt.withAlphaComponent(0.6).cgColor
            for label in self.textLabels {
                switch label.tag {
                case 1: label.textColor = theme.textSecondary
                case 2: label.textColor = theme.textTertiary
                case 3: label.textColor = theme.brand
                case 4: label.textColor = theme.tealText
                case 5: label.textColor = theme.warning
                default: label.textColor = theme.text
                }
            }
            for (button, dangerous) in self.actionButtons {
                button.contentTintColor = dangerous ? theme.warning : theme.brand
            }
            // layer 的 CGColor / NSTextView 的 NSColor 都是快照，主题切换必须重设。
            self.fullTextScrollView?.layer?.borderColor = theme.border.cgColor
            self.fullTextView?.textColor = theme.text
            self.fullTextView?.backgroundColor = theme.window
        }
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func actionTapped(_ sender: NSButton) {
        guard actions.indices.contains(sender.tag) else { return }
        let action = actions[sender.tag]
        let dangerous = action.requiresConfirmation || candidateNeedsConfirmation
        // 两步内联确认，替代 NSAlert.runModal()：
        // 输入法进程里嵌套运行循环会重入 handle(_:client:)，导致按键顺序错乱。
        // 第一次点击只把按钮切成「再次确认」态，第二次才真正派发动作。
        if dangerous {
            if pendingConfirmationID != action.actionID {
                for (index, entry) in actionButtons.enumerated() { entry.0.title = actions[index].label }
                sender.title = "再点一次确认"
                sender.contentTintColor = DS.current.warning
                sender.setAccessibilityLabel("确认执行 \(action.label)，再次点击以执行")
                pendingConfirmationID = action.actionID
                return
            }
            pendingConfirmationID = nil
        }
        onAction?(action)
    }
}

// MARK: - 第三列：AI 优化（本地配置骨架）

/// composer 的透明度由偏好设置控制（0–30%）。0 = 完全不透明；
/// 候选窗固定悬浮在宿主窗口之上，透明度越高越容易看不清上屏位置。
private func composerAlpha(for transparency: CGFloat) -> CGFloat {
    1 - min(max(transparency, 0), 30) / 100
}

/// 面板内的紧凑齿轮：直接打开 AI 偏好设置（AI 助手提示词 / 边写边译 Prompt）。
/// 只占 22pt 图标位，不再用两行 40pt 的设置行挤占列菜单空间。
/// 候选面板是 nonactivatingPanel，首击必须 acceptedFirstMouse，
/// 否则第一次点击只会激活窗口而不触发动作。
final class PanelSettingsButton: DSView {
    static let size: CGFloat = 22
    var onTap: (() -> Void)?

    private let icon = NSTextField(labelWithString: "⚙︎")
    private var hovered = false
    private var trackingArea: NSTrackingArea?

    init(size: CGFloat = PanelSettingsButton.size) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        layer?.cornerRadius = DS.Radius.small
        icon.font = DS.Font.scaled(13, weight: .medium)
        icon.alignment = .center
        icon.frame = NSRect(x: 0, y: (size - 15) / 2, width: size, height: 15)
        addSubview(icon)

        themeStyle = { [weak self] theme in
            guard let self else { return }
            self.layer?.backgroundColor = (self.hovered ? theme.surface : NSColor.clear).cgColor
            self.icon.textColor = self.hovered ? theme.brand : theme.textTertiary
        }
        applyTheme()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("打开设置")
        setAccessibilityHelp("配置 AI 助手提示词与边写边译 Prompt")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        applyTheme()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onTap?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// 第三列的单条 AI 提示词：按列宽折行，固定最多 3 行；
/// 超出部分放在条目内部的 NSScrollView 里，鼠标滚轮可滚，
/// PageUp / PageDown 的键盘滚动由会话状态驱动，不改变选中项与上屏键。
final class AIPromptItemView: DSView {
    static let visibleLines = 3
    /// 用真实字体行高，避免固定 16pt 时第三行被裁掉半行。
    /// 用 computed 而不是静态常量：系统字号放大后，面板重建会立即按新行高排版。
    static var lineHeight: CGFloat {
        ceil(NSLayoutManager().defaultLineHeight(for: DS.Font.scaled(11)))
    }
    static let verticalPadding: CGFloat = 6
    /// 3 行可视高度 + 2pt 安全余量，保证正好显示三条完整文字。
    static var visibleHeight: CGFloat { lineHeight * CGFloat(visibleLines) + 2 }
    static var height: CGFloat { visibleHeight + verticalPadding * 2 }
    private static let markerWidth: CGFloat = 14

    private let marker = NSTextField(labelWithString: "▶")
    private let scrollView = NSScrollView()
    private let documentView = FlippedDocumentView()
    private let contentLabel = NSTextField(wrappingLabelWithString: "")
    private let fadeLayer = CAGradientLayer()
    private let moreIndicator = NSTextField(labelWithString: "⌄")
    private let selected: Bool
    private let isFocused: Bool
    private let enabled: Bool
    private var hovered = false
    private var trackingArea: NSTrackingArea?
    private var scrollable = false
    private var maxScrollOffset: CGFloat = 0

    init(kind: String, text: String, selected: Bool, focused: Bool,
         enabled: Bool, width: CGFloat, scrollLine: Int) {
        self.selected = selected
        self.isFocused = focused
        self.enabled = enabled
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        layer?.cornerRadius = DS.Radius.medium

        marker.font = DS.Font.scaled(9, weight: .semibold)
        marker.alignment = .center
        marker.frame = NSRect(x: 3, y: Self.height - Self.lineHeight - Self.verticalPadding,
                              width: Self.markerWidth, height: Self.lineHeight)
        marker.tag = 6
        addSubview(marker)

        let contentWidth = max(20, width - Self.markerWidth - 14)
        let visibleHeight = Self.visibleHeight
        let display = "\(kind) · \(text)"
        let font = DS.Font.scaled(11, weight: selected ? .medium : .regular)
        contentLabel.stringValue = display
        contentLabel.font = font
        contentLabel.lineBreakMode = .byWordWrapping
        contentLabel.maximumNumberOfLines = 0
        contentLabel.cell?.wraps = true
        contentLabel.cell?.isScrollable = false
        contentLabel.isEditable = false
        contentLabel.isSelectable = false
        contentLabel.drawsBackground = false
        contentLabel.isBordered = false
        contentLabel.tag = 4

        let measured = ceil(display.boundingRect(
            with: NSSize(width: contentWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]).height)
        let labelHeight = max(visibleHeight, measured)
        scrollable = labelHeight > visibleHeight
        maxScrollOffset = max(0, labelHeight - visibleHeight)

        scrollView.frame = NSRect(x: Self.markerWidth + 6,
                                  y: Self.verticalPadding,
                                  width: contentWidth,
                                  height: visibleHeight)
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = scrollable
        scrollView.autohidesScrollers = false
        scrollView.scrollerStyle = .overlay
        scrollView.verticalScrollElasticity = .allowed
        documentView.frame = NSRect(x: 0, y: 0, width: contentWidth, height: labelHeight)
        contentLabel.frame = NSRect(x: 0, y: 0, width: contentWidth, height: labelHeight)
        documentView.addSubview(contentLabel)
        scrollView.documentView = documentView
        addSubview(scrollView)

        // 底部渐隐：内容超过 3 行时提示「下面还有」，滚到底自动消失。
        fadeLayer.frame = NSRect(x: Self.markerWidth + 6, y: Self.verticalPadding,
                                 width: contentWidth, height: 14)
        fadeLayer.startPoint = CGPoint(x: 0.5, y: 1)
        fadeLayer.endPoint = CGPoint(x: 0.5, y: 0)
        fadeLayer.isHidden = true
        layer?.addSublayer(fadeLayer)

        // 明确的「下面还有」指示：只有内容超出 3 行、且尚未滚到底时显示。
        moreIndicator.font = DS.Font.scaled(9, weight: .semibold)
        moreIndicator.alignment = .center
        moreIndicator.frame = NSRect(x: width - 20, y: 1, width: 12, height: 12)
        moreIndicator.tag = 7
        moreIndicator.isHidden = true
        addSubview(moreIndicator)

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollDidChange),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)

        // 键盘滚动：lineHeight 对齐；面板渲染时按真实内容高度夹紧，不会滚出空白。
        let offset = min(CGFloat(max(0, scrollLine)) * Self.lineHeight, maxScrollOffset)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(display)
        if !enabled {
            setAccessibilityHelp("当前不可交互：正在生成或所选服务不可用")
        }

        themeStyle = { [weak self] theme in self?.applyStyle(theme) }
        applyTheme()
    }

    private func background(_ theme: DS.Theme) -> NSColor {
        if !enabled { return theme.surfaceAlt.withAlphaComponent(0.45) }
        if selected { return theme.brandSubtle.withAlphaComponent(0.6) }
        if hovered { return theme.surface.withAlphaComponent(0.7) }
        return theme.surfaceAlt.withAlphaComponent(0.5)
    }

    private func applyStyle(_ theme: DS.Theme) {
        let bg = background(theme)
        layer?.backgroundColor = bg.cgColor
        marker.isHidden = !(enabled && selected)
        marker.textColor = theme.brand
        if !enabled {
            contentLabel.textColor = theme.textTertiary
        } else if selected {
            contentLabel.textColor = theme.text
        } else {
            contentLabel.textColor = theme.textSecondary
        }
        if enabled && selected && isFocused {
            layer?.borderWidth = 1.5
            layer?.borderColor = theme.brand.cgColor
        } else if enabled && selected {
            layer?.borderWidth = 1
            layer?.borderColor = theme.brand.withAlphaComponent(0.4).cgColor
        } else if enabled && hovered {
            layer?.borderWidth = 1
            layer?.borderColor = theme.borderStrong.cgColor
        } else {
            layer?.borderWidth = 0
        }
        fadeLayer.colors = [bg.withAlphaComponent(0).cgColor, bg.cgColor]
        moreIndicator.textColor = enabled && selected ? theme.brand : theme.textTertiary
        updateScrollAffordance()
    }

    private func updateScrollAffordance() {
        guard scrollable else {
            fadeLayer.isHidden = true
            moreIndicator.isHidden = true
            return
        }
        let y = scrollView.contentView.bounds.origin.y
        let atBottom = y >= maxScrollOffset - 0.5
        fadeLayer.isHidden = atBottom
        moreIndicator.isHidden = atBottom
    }

    @objc private func scrollDidChange() {
        updateScrollAffordance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        applyTheme()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        applyTheme()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// 诊断用：模拟悬停态，验证选中 / 悬停在同一张截图里可区分。
    func setHoveredForDiagnostics(_ value: Bool) {
        hovered = value
        applyTheme()
    }

    /// 诊断用：向条目自己的 NSScrollView 投递真实滚轮事件，返回滚动偏移变化。
    /// 走的是 AppKit 真实滚动路径，不是直接改 clipView，能验证鼠标滚轮确实生效。
    func scrollWheelForDiagnostics(lines: Int32) -> CGFloat {
        let before = scrollView.contentView.bounds.origin.y
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line,
                               wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0),
              let event = NSEvent(cgEvent: cg) else { return 0 }
        scrollView.scrollWheel(with: event)
        return scrollView.contentView.bounds.origin.y - before
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// NSScrollView 的 documentView 必须是 flipped，文字才会从第一行开始排列；
/// 非 flipped 视图会把内容压在底部，滚动方向也会反过来。
final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// 第三列：本机模型优化结果。
/// 状态真实来自控制器：待机 / 生成中 / 已返回 / 失败，任何一种都会明确写出来，
/// 不会把「开关打开」伪装成「AI 已经在工作」。
final class AIOptimizationColumnView: DSView {
    private var textLabels: [NSTextField] = []

    init(
        appearance: CandidatePanelAppearance,
        width: CGFloat,
        height: CGFloat,
        onSettings: (() -> Void)?
    ) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        layer?.cornerRadius = DS.Radius.medium

        func addLabel(_ text: String, y: CGFloat, size: CGFloat = 11,
                      weight: NSFont.Weight = .regular, semantic: Int = 0,
                      lines: Int = 1) {
            guard !text.isEmpty else { return }
            let lineHeight: CGFloat = size + 5
            let label = NSTextField(labelWithString: text)
            label.font = DS.Font.scaled(size, weight: weight)
            label.lineBreakMode = lines > 1 ? .byWordWrapping : .byTruncatingTail
            label.maximumNumberOfLines = lines
            label.cell?.wraps = lines > 1
            label.frame = NSRect(x: DS.Space.md, y: y - lineHeight * CGFloat(lines),
                                 width: width - DS.Space.md * 2,
                                 height: lineHeight * CGFloat(lines))
            label.tag = semantic
            label.setAccessibilityLabel(text)
            addSubview(label)
            textLabels.append(label)
        }

        var y = height - 10
        // 标题显示真实目标：本地是 AI localhost：模型，云端是 AI 服务商：模型。
        // 右上角的齿轮是设置入口：两个 Prompt 不再各占一整行，点齿轮直接进偏好设置。
        let settingsSize = PanelSettingsButton.size
        let headerWidth = width - DS.Space.md * 2 - settingsSize - DS.Space.xs
        let header = appearance.aiModelTitle.isEmpty ? "AI 优化" : appearance.aiModelTitle
        if !header.isEmpty {
            let label = NSTextField(labelWithString: header)
            label.font = DS.Font.scaled(12, weight: .semibold)
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: DS.Space.md, y: y - 17, width: max(40, headerWidth), height: 17)
            label.tag = 3
            label.setAccessibilityLabel(header)
            addSubview(label)
            textLabels.append(label)
        }
        if let onSettings {
            let gear = PanelSettingsButton(size: settingsSize)
            gear.frame = NSRect(x: width - DS.Space.md - settingsSize,
                                y: y - settingsSize + 2,
                                width: settingsSize, height: settingsSize)
            gear.onTap = onSettings
            addSubview(gear)
        }
        y -= 24

        // 第三列只展示原有 AI 优化结果。辅助提示词改写从偏好设置进入，
        // 不再占用结果区域，避免模型返回后被辅助条目挤出可视范围。

        // 状态行只使用光标上方的剩余空间，底部不再为两行设置块预留高度；
        // 列高由真实内容决定，避免候选列表下方出现大片空白。
        let contentLimit: CGFloat = 8

        switch appearance.aiOptimization {
        case .unavailable(let reason):
            guard y - 30 > contentLimit else { break }
            addLabel("不可用 · \(reason)", y: y, size: 10, semantic: 2, lines: 2)
            y -= 32
        case .idle:
            // 待机不占行：标题已经说明目标，不再重复「等待输入 / 不发送到云端」。
            break
        case .loading:
            guard y - 16 > contentLimit else { break }
            addLabel("生成中…", y: y, size: 10, semantic: 2)
            y -= 16
        case .ready(let text, _):
            let lines = Self.wrapped(text, perLine: 11).prefix(4)
            for lineText in lines {
                guard y - 16 > contentLimit else { break }
                addLabel(lineText, y: y, size: 11, semantic: 4)
                y -= 16
            }
        case .failed(let reason):
            guard y - 32 > contentLimit else { break }
            addLabel("不可用 · \(reason)", y: y, size: 10, semantic: 1, lines: 2)
            y -= 34
        }

        themeStyle = { [weak self] theme in
            guard let self = self else { return }
            // 与 composer 同一层半透明底：不要再用不透明 window 色盖住容器。
            self.layer?.backgroundColor = NSColor.clear.cgColor
            for label in self.textLabels {
                switch label.tag {
                case 1: label.textColor = theme.textSecondary
                case 2: label.textColor = theme.textTertiary
                case 3: label.textColor = theme.brand
                case 5: label.textColor = theme.brand
                default: label.textColor = theme.text
                }
            }
        }
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 中文结果按固定宽度折行，避免在 190pt 的窄列里被截断成一行。
    static func wrapped(_ text: String, perLine: Int) -> [String] {
        let cleaned = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        var lines: [String] = []
        var current = ""
        for character in cleaned {
            current.append(character)
            if current.count >= perLine {
                lines.append(current)
                current = ""
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }
}

// MARK: - 面板

/// 轻量候选面板：纯代码构建、手动 frame 布局，不依赖 xib 与 Auto Layout。
/// 手动布局保证窗口尺寸完全由「候选条数 + 右侧详情」决定，不会被约束撑成全屏空白面板。
final class CandidatePanel: NSPanel {
    private static let detailWidth: CGFloat = 240
    private static let aiColumnWidth: CGFloat = 210
    /// 第三列高度：标题 + 原 AI 优化状态与结果；辅助提示词不再撑高或占用这一列。
    private static let aiColumnMinHeight: CGFloat = 180
    private static let footerHeight: CGFloat = 22
    /// 顶部组合串（preedit）条高度：用户要求标注 1 的位置显示当前输入的字符。
    private static let preeditHeight: CGFloat = 34

    var onSelect: ((Int) -> Void)?
    var onCommit: ((Int) -> Void)?
    var onPageChange: ((Int) -> Void)?
    var onAction: ((CandidateAction, Int) -> Void)?
    var onRelatedSelect: ((Int) -> Void)?
    var onRelatedCommit: ((Int) -> Void)?
    var onEnglishSelect: ((Int) -> Void)?
    var onEnglishCommit: ((Int) -> Void)?
    /// 齿轮入口：直接打开偏好设置里的 AI 提示词与边写边译配置。
    var onOpenSettings: (() -> Void)?

    private let container = DSView()
    private var candidateRowViews: [CandidateRowView] = []
    /// 右侧详情列：内容指纹没变时复用上一帧的视图，避免每键 3ms 的重建。
    private var detailView: CandidateDetailView?
    private var detailSignature: DetailSignature?

    /// 详情列「建视图」的全部输入。任一字段变化都必须重建。
    private struct DetailSignature: Equatable {
        var detail: CandidateDetail
        var gloss: EnglishGloss?
        var appearance: CandidatePanelAppearance
        var width: CGFloat
        var height: CGFloat
        var related: [Candidate]
        var relatedSelectedIndex: Int
        var focus: CandidateFocus
    }

    /// 输入法窗口透明度（0–30，百分比），由 Appearance 设置下发。
    private var panelTransparency: CGFloat = 0
    private let footerLabel = NSTextField(labelWithString: "")
    private let previousPageButton = NSButton(title: "‹", target: nil, action: nil)
    private let nextPageButton = NSButton(title: "›", target: nil, action: nil)
    /// 底部常驻的紧凑设置入口（三处齿轮之一）：不随渲染被移除。
    private let settingsButton = PanelSettingsButton()
    /// 顶部组合串条：显示当前输入字符（如 tuozhuai），同时是明确的拖拽把手。
    private let preeditView = DSView()
    private let preeditLabel = NSTextField(labelWithString: "")
    private let preeditGrip = NSTextField(labelWithString: "⋮⋮")
    /// 拖拽状态：进程内记住位置，重新启用输入法（进程重启）才回到默认锚点。
    private var dragStartScreen: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var didDrag = false
    /// 跟随光标时的落位方向记忆：候选数 / 页码 / 扩展列导致宽高变化时，
    /// 不重新选边，避免面板在光标附近来回跳。
    private var placementLatch = DurnPanelPlacementLatch()
    private var currentDetail: CandidateDetail?
    private var pageIndex = 0
    private var pageCount = 1
    /// 听写悬浮条要结束 / 取消时回调控制器；悬浮条本身不碰会话。
    var onVoiceFinish: (() -> Void)?
    var onVoiceCancel: (() -> Void)?
    private var voiceHUD: DurnVoiceHUDView?

    /// 全局单实例：同一时刻只允许一个输入上下文的面板可见。
    /// 每个 IMKInputController 各持有一个 NSPanel；旧实现里只要有一个控制器
    /// 没收到 deactivateServer（Electron / 切换输入法时常见），它的 .popUpMenu
    /// 面板就会永久置顶，表现为「composer 卡死占屏」。弱引用表不会延长生命周期。
    private static let visiblePanels = NSHashTable<CandidatePanel>.weakObjects()

    /// 全局提示定位用：当前真实可见的候选 / composer 面板中最上方那个的屏幕坐标。
    /// 提示窗据此贴在 composer 上方，而不是固定弹在屏幕中央或盖住候选词。
    static var visibleComposerFrame: NSRect? {
        visiblePanels.allObjects
            .filter { $0.isVisible }
            .map(\.frame)
            .max { $0.maxY < $1.maxY }
    }

    private func claimExclusiveVisibility() {
        Self.visiblePanels.add(self)
        for other in Self.visiblePanels.allObjects where other !== self {
            if other.isVisible { other.hidePanel() }
        }
    }

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        // P0 根因（2026-11-25 实机对照实验）：输入法进程是 LSUIElement / accessory，
        // 永远不会成为 active app。NSPanel 一旦 hidesOnDeactivate = true，WindowServer
        // 会在 app 非 active 状态下直接隐藏窗口：isVisible 仍返回 true、CGWindowList
        // 仍登记 layer=101，但 CGWindowListCreateImage 返回 nil，屏幕上完全看不到面板。
        // 对照实验：仅把本项改为 false 即可让窗口真正映射；单独移除 .transient 或
        // 设置 becomesKeyOnlyIfNeeded 都无效。详见 reports/KNOWN_ISSUES.md。
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        animationBehavior = .none   // 遵守 reduced-motion：候选面板不做入场动画

        container.layer?.cornerRadius = DS.Radius.large
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.themeStyle = { [weak self] theme in
            guard let self = self else { return }
            // 半透明面板：让用户透过 composer 看到下面真实的输入框与上屏位置。
            self.container.layer?.backgroundColor = theme.window.withAlphaComponent(composerAlpha(for: self.panelTransparency)).cgColor
            self.container.layer?.borderColor = theme.border.withAlphaComponent(0.9).cgColor
            self.footerLabel.textColor = theme.textTertiary
            self.previousPageButton.contentTintColor = theme.brand
            self.nextPageButton.contentTintColor = theme.brand
        }
        container.applyTheme()

        footerLabel.font = DS.Font.scaled(11)
        footerLabel.alignment = .right
        footerLabel.lineBreakMode = .byTruncatingTail
        container.addSubview(footerLabel)

        // 底部齿轮：三处设置入口之一，始终固定，不参与每次重建的子视图清理。
        settingsButton.toolTip = "打开设置 · AI 助手提示词 / 边写边译 Prompt"
        settingsButton.onTap = { [weak self] in self?.onOpenSettings?() }
        container.addSubview(settingsButton)

        // 组合串条：圆角浅底 + 输入字符 + 右侧拖拽把手。
        // 用 themeStyle 而不是写死颜色，切换浅/深色主题时会重设 CGColor 快照。
        preeditView.wantsLayer = true
        preeditView.layer?.cornerRadius = DS.Radius.small
        preeditLabel.font = DS.Font.scaled(13, weight: .medium)
        preeditLabel.lineBreakMode = .byTruncatingTail
        preeditLabel.toolTip = "当前输入的组合串 · 拖拽此条可移动候选窗"
        preeditGrip.font = DS.Font.scaled(11)
        preeditGrip.alignment = .right
        preeditGrip.toolTip = "拖拽可移动候选窗；重新启用启椟输入法后回到默认居中位置"
        let bar = preeditView
        let label = preeditLabel
        let grip = preeditGrip
        bar.themeStyle = { [weak bar, weak label, weak grip] theme in
            bar?.layer?.backgroundColor = theme.brandSubtle.withAlphaComponent(0.8).cgColor
            label?.textColor = theme.text
            grip?.textColor = theme.textTertiary
        }
        bar.applyTheme()
        bar.addSubview(preeditLabel)
        bar.addSubview(preeditGrip)
        bar.toolTip = "拖拽可移动候选窗；重新启用启椟输入法后回到默认居中位置"
        container.addSubview(preeditView)

        for (button, delta) in [(previousPageButton, -1), (nextPageButton, 1)] {
            button.bezelStyle = .rounded
            button.font = DS.Font.bold(15)
            button.frame = NSRect(x: 0, y: 0, width: 26, height: 20)
            button.target = self
            button.action = #selector(pageButtonTapped(_:))
            button.tag = delta
            button.setAccessibilityLabel(delta < 0 ? "上一页候选" : "下一页候选")
            button.setAccessibilityHelp("键盘翻页请用 PageUp / PageDown 或 - / =（- 向上、= 向下），步长为每页候选数")
            container.addSubview(button)
        }

        contentView = container
    }

    /// 听写悬浮条永远保持 non-activating：焦点留在宿主输入框，文字才上屏得进去。
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 诊断 / 回归用：真实渲染出来的组合串文本。
    var displayedComposition: String { preeditLabel.stringValue }
    /// 诊断 / 回归用：听写悬浮条是否在窗口里、以及它真实渲染出来的文字。
    var isDictationHUDActive: Bool { voiceHUD != nil }
    var voiceHUDTitle: String? { voiceHUD?.renderedTitle }
    var voiceHUDDetail: String? { voiceHUD?.renderedDetail }
    var voiceHUDHint: String? { voiceHUD?.renderedHint }
    var voiceHUDActionTitle: String? { voiceHUD?.renderedActionTitle }
    var voiceHUDTimer: String? { voiceHUD?.renderedTimer }

    // MARK: - 拖拽定位

    /// 拖拽由窗口级统一处理：顶部组合串条 / 背景区域走 NSResponder 默认转发，
    /// 候选行则显式调用下面三个幂等方法，避免 NSView 转发行为差异导致拖不动。
    override func mouseDown(with event: NSEvent) { beginPanelDrag() }
    override func mouseDragged(with event: NSEvent) { continuePanelDrag() }
    override func mouseUp(with event: NSEvent) { endPanelDrag() }

    func beginPanelDrag() {
        guard dragStartScreen == nil else { return }
        CandidatePanel._currentDragPanel = self
        dragStartScreen = NSEvent.mouseLocation
        dragStartOrigin = frame.origin
        didDrag = false
    }

    func continuePanelDrag() {
        guard let start = dragStartScreen, let origin = dragStartOrigin else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - start.x
        let dy = now.y - start.y
        // 点击候选时的手抖不能把面板挪走并锁成自定义位置；超过阈值才算蓄意拖拽。
        if !didDrag, hypot(dx, dy) < CandidatePanel.dragActivationDistance { return }
        didDrag = true
        setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy))
    }

    func endPanelDrag() {
        guard dragStartScreen != nil else { return }
        if didDrag {
            let screen = NSScreen.main?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            DurnPanelPosition.shared.store(origin: frame.origin, screen: screen)
        }
        dragStartScreen = nil
        dragStartOrigin = nil
        didDrag = false
    }

    /// 拖拽是否正在进行：供候选行避免把一次拖拽误判成「单击选中」。
    static var dragInProgress: Bool { _currentDragPanel?.didDrag ?? false }
    /// 蓄意拖拽的最小距离；点击候选时的轻微手抖不能把面板锁到自定义位置。
    static let dragActivationDistance: CGFloat = 8
    private static weak var _currentDragPanel: CandidatePanel?

    /// 跟随插入点时只在位置真正变化后移动：亚像素级差异直接忽略，
    /// 避免面板在连续按键 / AI 回填重绘时来回抖动。
    private func movePanel(to origin: NSPoint) {
        let current = frame.origin
        guard abs(current.x - origin.x) >= 0.5 || abs(current.y - origin.y) >= 0.5 else { return }
        setFrameOrigin(origin)
    }

    /// 面板最终采用的定位来源。只写本地日志，帮助定位「为什么这次没跟光标」。
    /// 只在定位来源切换时写一条日志，避免连续按键刷盘；不记录任何输入内容。
    private static var lastAnchorDecision: DurnPanelPlacementMode?
    private func logAnchorDecision(_ decision: DurnPanelPlacementMode) {
        guard CandidatePanel.lastAnchorDecision != decision else { return }
        CandidatePanel.lastAnchorDecision = decision
        DurnEventLog.record("panel anchor=\(decision.rawValue)")
    }

    /// 主屏在 NSScreen.screens 中的索引；找不到时退回 0（与原有 NSScreen.main 口径一致）。
    private static var mainScreenIndex: Int {
        let screens = NSScreen.screens
        guard let main = NSScreen.main else { return 0 }
        return screens.firstIndex { $0.frame == main.frame } ?? 0
    }

    /// 落位方向（左右 / 上下）只在真正翻转时记录一次。
    private static var lastPlacement: DurnPanelCaretAnchor.Placement?
    private func logPlacementChange(_ placement: DurnPanelCaretAnchor.Placement) {
        guard CandidatePanel.lastPlacement != placement else { return }
        CandidatePanel.lastPlacement = placement
        DurnEventLog.record(
            "panel placement=\(placement.horizontal.rawValue)-\(placement.vertical.rawValue)")
    }

    /// 回退锚点：用户拖拽位置 > 屏幕中央 > 底部居中（均为原有策略）。
    private func fallbackOrigin(screen: NSRect,
                                size: NSSize,
                                appearance: CandidatePanelAppearance) -> NSPoint {
        var defaultOrigin = NSPoint(
            x: screen.midX - size.width / 2,
            y: screen.minY + appearance.panelBottomInset
        )
        if appearance.panelAnchor == .screenCenter {
            defaultOrigin.y = screen.midY - size.height / 2
        }
        var origin = DurnPanelPosition.shared.origin(
            for: screen,
            defaultOrigin: defaultOrigin,
            panelSize: size
        )
        let minY = screen.minY + 4
        let maxY = max(minY, screen.maxY - size.height - 4)
        origin.x = min(max(origin.x, screen.minX + 4),
                       max(screen.minX + 4, screen.maxX - size.width - 4))
        origin.y = min(max(origin.y, minY), maxY)
        return origin
    }

    @objc private func pageButtonTapped(_ sender: NSButton) {
        onPageChange?(sender.tag < 0 ? -1 : 1)
    }

    func show(
        candidates: [Candidate],
        selectedIndex: Int,
        detail: CandidateDetail?,
        glossary: EnglishGlossary?,
        appearance: CandidatePanelAppearance,
        caretRect: NSRect?,
        focus: CandidateFocus = .list,
        relatedCandidates: [Candidate] = [],
        relatedSelectedIndex: Int = 0,
        correctionHint: String? = nil,
        composition: String = ""
    ) {
        // 从听写悬浮条切回普通候选：先摘掉悬浮条，恢复 non-activating 语义。
        DurnInputLatencyTrace.mark("panel.enter")
        if isDictationHUDActive { hideDictationHUD() }
        guard !candidates.isEmpty else {
            hidePanel()
            return
        }
        // 先让其它上下文的旧面板退出，再渲染当前面板：任何时刻屏幕上最多一个 composer。
        claimExclusiveVisibility()
        for view in container.subviews where view !== footerLabel
            && view !== previousPageButton && view !== nextPageButton
            && view !== preeditView && view !== settingsButton
            && !(view is CandidateRowView) {
            view.removeFromSuperview()
        }
        preeditLabel.stringValue = composition
        // 透明度来自偏好设置「外观」，每次重建时同步，避免设置窗口改完不生效。
        // 只有真的变了才重跑主题闭包：容器是整窗底色，多余的 applyTheme 会把
        // 整个面板标记成需要重绘（panel.display 的主要来源）。
        let transparencyChanged = panelTransparency != appearance.panelTransparency
        panelTransparency = appearance.panelTransparency
        currentDetail = detail
        pageIndex = appearance.pageIndex
        pageCount = appearance.pageCount

        // 产品要求：候选行只保留序号与正文，不再显示英文括注与类型标签，
        // 避免长英文候选被两列标签挤成省略号。
        let listWidth = measuredListWidth(candidates, appearance: appearance)
        // 第一列与第二列是两个独立布局：关闭解释扩展列时，第二列的宽度 / 高度 /
        // 相关候选都不参与计算，面板自动收缩回单列。
        let wantsDetail = appearance.showExplanationColumn
            && appearance.showDetail && detail != nil
        let wantsAI = appearance.showAIOptimizationColumn
        let detailW = wantsDetail ? CandidatePanel.detailWidth : 0
        let aiW = wantsAI ? CandidatePanel.aiColumnWidth : 0
        let gaps = CGFloat((wantsDetail ? 1 : 0) + (wantsAI ? 1 : 0)) * DS.Space.sm
        let rowsHeight = CGFloat(candidates.count) * DS.Space.rowHeight
        // 顶部组合串条占 preeditHeight；候选行整体下移，不与输入串重叠。
        // 相关候选 / 英文释义按实际折行高度参与计算，详情区不再用固定高度截断内容；
        // 第三列只按真实提示词条数计算，设置入口已收进齿轮，不再为两行设置块预留列高。
        let detailGloss = wantsDetail && appearance.showEnglishInDetail
            ? glossary?.gloss(for: detail?.candidate.content.primary ?? "")
            : nil
        let detailNeeded = wantsDetail
            ? CandidateDetailView.estimatedHeight(
                detail: detail!, gloss: detailGloss, appearance: appearance,
                width: detailW, relatedCandidates: relatedCandidates)
            : 0
        let bodyHeight = max(max(CandidatePanel.preeditHeight + rowsHeight, detailNeeded),
                            wantsAI ? CandidatePanel.aiColumnMinHeight : 0)
        let detailHeight = bodyHeight
        DurnInputLatencyTrace.mark("panel.measure")

        let rawSize = NSSize(
            width: listWidth + detailW + aiW + gaps + DS.Space.sm * 2,
            height: bodyHeight + CandidatePanel.footerHeight + DS.Space.sm * 2
        )
        // 纯函数落位引擎：尺寸上限、目标屏幕、落位方向、亚像素阈值都在这里统一处理，
        // headless 仿真使用同一套逻辑，避免真实面板与仿真结论不一致。
        let screens = NSScreen.screens
        let placement = DurnPanelPlacementEngine.resolve(
            caretRect: caretRect,
            rawSize: rawSize,
            screenFrames: screens.map(\.frame),
            visibleFrames: screens.map(\.visibleFrame),
            mainScreenIndex: CandidatePanel.mainScreenIndex,
            hasCustomPosition: DurnPanelPosition.shared.hasCustomPosition,
            screenCentered: appearance.panelAnchor == .screenCenter,
            panelBottomInset: appearance.panelBottomInset,
            fallbackOrigin: { size, screen in
                self.fallbackOrigin(screen: screen, size: size, appearance: appearance)
            },
            latch: &placementLatch,
            previousOrigin: frame.origin
        )
        let contentWidth = placement.size.width
        let contentHeight = placement.size.height
        let newContentSize = placement.size
        if DurnInputLatencyTrace.isEnabled {
            DurnInputLatencyTrace.annotate(
                "panelSize",
                "\(Int(newContentSize.width))x\(Int(newContentSize.height))")
            DurnInputLatencyTrace.annotate(
                "panelResized", newContentSize == frame.size ? "0" : "1")
        }
        setContentSize(placement.size)
        container.frame = NSRect(x: 0, y: 0, width: contentWidth, height: contentHeight)
        if transparencyChanged { container.applyTheme() }

        let preeditY = contentHeight - DS.Space.sm - CandidatePanel.preeditHeight
        preeditView.frame = NSRect(x: DS.Space.sm, y: preeditY,
                                   width: listWidth,
                                   height: CandidatePanel.preeditHeight - DS.Space.xs)
        preeditLabel.frame = NSRect(x: 10, y: 4,
                                    width: max(40, listWidth - 46), height: 22)
        preeditGrip.frame = NSRect(x: listWidth - 34, y: 4, width: 26, height: 22)
        DurnInputLatencyTrace.mark("panel.size")

        let top = preeditY - DS.Space.xs
        for (index, candidate) in candidates.enumerated() {
            if index == candidateRowViews.count {
                candidateRowViews.append(CandidateRowView(
                    index: index, candidate: candidate,
                    selected: index == selectedIndex,
                    appearance: appearance, width: listWidth
                ))
            }
            let row = candidateRowViews[index]
            row.update(
                index: index, candidate: candidate,
                selected: index == selectedIndex,
                appearance: appearance, width: listWidth
            )
            row.frame = NSRect(
                x: DS.Space.sm,
                y: top - CGFloat(index + 1) * DS.Space.rowHeight,
                width: listWidth,
                height: DS.Space.rowHeight
            )
            row.onSelect = { [weak self] in self?.onSelect?(index) }
            row.onCommit = { [weak self] in self?.onCommit?(index) }
            if row.superview !== container { container.addSubview(row) }
        }
        if candidateRowViews.count > candidates.count {
            for index in candidates.count..<candidateRowViews.count {
                candidateRowViews[index].isHidden = true
            }
        }
        DurnInputLatencyTrace.mark("panel.rows")

        if wantsDetail, let detail = detail {
            let gloss = appearance.showEnglishInDetail ? glossary?.gloss(for: detail.candidate.content.primary) : nil
            // 详情区重建一次要 3ms 左右（每个标签都要 CoreText 折行度量 + 建
            // NSTextField + 注册无障碍）。相邻按键的选中候选与相关词经常没变，
            // 内容指纹一致时直接复用上一帧的视图，只挪位置。
            let signature = DetailSignature(
                detail: detail, gloss: gloss, appearance: appearance,
                width: detailW, height: detailHeight,
                related: relatedCandidates, relatedSelectedIndex: relatedSelectedIndex,
                focus: focus)
            let view: CandidateDetailView
            if let cached = detailView, detailSignature == signature {
                view = cached
                DurnInputLatencyTrace.annotate("detailReused", "1")
            } else {
                view = CandidateDetailView(
                    detail: detail,
                    gloss: gloss,
                    appearance: appearance,
                    width: detailW,
                    height: detailHeight,
                    relatedCandidates: relatedCandidates,
                    relatedSelectedIndex: relatedSelectedIndex,
                    focus: focus,
                    onRelatedSelect: { [weak self] index in self?.onRelatedSelect?(index) },
                    onRelatedCommit: { [weak self] index in self?.onRelatedCommit?(index) },
                    onEnglishSelect: { [weak self] index in self?.onEnglishSelect?(index) },
                    onEnglishCommit: { [weak self] index in self?.onEnglishCommit?(index) },
                    onSettings: { [weak self] in self?.onOpenSettings?() }
                )
                detailView = view
                detailSignature = signature
                DurnInputLatencyTrace.annotate("detailReused", "0")
            }
            view.frame = NSRect(
                x: DS.Space.sm + listWidth + DS.Space.sm,
                y: DS.Space.sm + CandidatePanel.footerHeight,
                width: detailW,
                height: detailHeight
            )
            view.onAction = { [weak self] action in
                // 用 actionID 从真实详情里取回动作，保证权限与确认要求不丢失。
                guard let real = self?.currentDetail?.availableActions.first(where: { $0.actionID == action.actionID }) else { return }
                self?.onAction?(real, selectedIndex)
            }
            if view.superview !== container { container.addSubview(view) }
        } else {
            detailView?.removeFromSuperview()
            detailView = nil
            detailSignature = nil
        }
        DurnInputLatencyTrace.mark("panel.detail")

        if wantsAI {
            let aiX = DS.Space.sm + listWidth
                + (wantsDetail ? DS.Space.sm + detailW : 0) + DS.Space.sm
            let view = AIOptimizationColumnView(
                appearance: appearance,
                width: aiW,
                height: bodyHeight
            ) { [weak self] in
                self?.onOpenSettings?()
            }
            view.frame = NSRect(
                x: aiX,
                y: DS.Space.sm + CandidatePanel.footerHeight,
                width: aiW,
                height: bodyHeight
            )
            container.addSubview(view)
        }
        DurnInputLatencyTrace.mark("panel.ai")

        let canPage = appearance.pagingEnabled && appearance.pageCount > 1
        DurnInputLatencyTrace.mark("panel.views")
        previousPageButton.isHidden = !canPage
        nextPageButton.isHidden = !canPage
        previousPageButton.isEnabled = canPage && appearance.pageIndex > 0
        nextPageButton.isEnabled = canPage && appearance.pageIndex < appearance.pageCount - 1
        nextPageButton.frame = NSRect(x: contentWidth - 30, y: 1, width: 26, height: 20)
        previousPageButton.frame = NSRect(x: contentWidth - 58, y: 1, width: 26, height: 20)
        // 底部齿轮固定在最右（翻页按钮左侧），是第三处设置入口。
        settingsButton.isHidden = false
        settingsButton.frame = NSRect(
            x: contentWidth - 26 - (canPage ? 58 : 0),
            y: 0,
            width: PanelSettingsButton.size,
            height: PanelSettingsButton.size)

        // - / = 在选词态是整屏翻页，必须写成可见提示而不是藏起来。
        var hints = ["↑↓ 选择", "数字上屏"]
        // 拖拽能力必须有可见提示，否则用户不知道可以把面板挪走。
        hints.insert(DurnPanelPosition.shared.hasCustomPosition
                      ? "已跟随拖拽位置 · 拖组合条可再移动"
                      : "拖组合条移动", at: 0)
        // 字面符号串优先提示：此时回车不会选第一个候选，而是整串原样上屏。
        if InputSession.containsLiteralSymbol(composition) {
            hints.insert("符号保留在组合串 · 回车整串原样上屏", at: 0)
        }
        // 拼音习惯修正提示放在最前：footer 是右对齐 + 尾部截断，放末尾会被截掉。
        if let correctionHint = correctionHint, !correctionHint.isEmpty {
            hints.insert(correctionHint, at: 0)
        }
        if !relatedCandidates.isEmpty { hints.append("Tab 切换列 · 数字选当前列") }
        if appearance.showDetail { hints.append("⇧Tab 展开详情") }
        if canPage { hints.append("-/= 或 PageUp/PageDown 翻页") }
        // 选中候选的类型属于用户能理解的状态；引擎标识（durn.native）与语言码（zh-CN）
        // 是开发期信息，不再放进状态栏：footer 右对齐 + 尾部截断，它们会挤掉
        // 「- /= 翻页」「Tab 切换列」这类真正可操作的提示。
        if candidates.indices.contains(selectedIndex) {
            let selected = candidates[selectedIndex]
            hints.insert(selected.type.displayName, at: 0)
        }
        // 当前输入模式固定放在最左：footer 右对齐 + 尾部截断，放末尾会被截掉。
        var footerParts = [appearance.outputScript.displayName]
        if canPage {
            footerParts.append("第 \(appearance.pageIndex + 1)/\(appearance.pageCount) 页")
            footerParts.append("共 \(appearance.totalCandidateCount) 项")
        }
        footerParts.append(contentsOf: hints)
        // 同一份文案不重复赋值：NSTextField 的 stringValue 赋值会触发
        // 段落样式与行内布局重算，纯文本没变时是白做的。
        let footerText = footerParts.joined(separator: " · ")
        if footerLabel.stringValue != footerText { footerLabel.stringValue = footerText }
        footerLabel.frame = NSRect(
            x: DS.Space.sm,
            y: 3,
            width: contentWidth - DS.Space.sm * 2 - 26 - (canPage ? 62 : 0),
            height: 16
        )
        DurnInputLatencyTrace.mark("panel.footer")

        // 定位与尺寸由 DurnPanelPlacementEngine 统一决策：
        // 用户拖拽位置 > 宿主真实插入点 > 现有默认锚点；
        // 同一行 / 同一屏幕内锁定落位方向，候选数 / 页码 / AI 回填改变宽高时不来回跳。
        logAnchorDecision(placement.mode)
        if let resolvedPlacement = placement.placement {
            logPlacementChange(resolvedPlacement)
        }
        DurnInputLatencyTrace.mark("panel.layout")
        movePanel(to: placement.origin)
        orderFrontRegardless()
        DurnInputLatencyTrace.mark("panel.orderFront")
        // 只在计时模式里把这一帧的绘制同步做掉：绘制成本本来就要发生，
        // 这里只是把它从 RunLoop 尾部前移到可观测区间，并单独记为 panel.display。
        if DurnInputLatencyTrace.isEnabled {
            displayIfNeeded()
            DurnInputLatencyTrace.mark("panel.display")
        }
    }

    // MARK: - 听写悬浮条

    /// 听写时只显示一条贴着光标的悬浮条：现在在听什么、怎么结束。
    /// 它不是笔记编辑器，不抢焦点；确认后的文字由控制器直接 insertText 到宿主光标处。
    func showDictationHUD(_ state: DurnVoiceHUDState,
                          appearance: CandidatePanelAppearance,
                          caretRect: NSRect?) {
        for view in container.subviews where view !== voiceHUD?.root {
            view.removeFromSuperview()
        }
        let view: DurnVoiceHUDView
        if let existing = voiceHUD {
            view = existing
        } else {
            view = DurnVoiceHUDView()
            view.onFinish = { [weak self] in self?.onVoiceFinish?() }
            view.onCancel = { [weak self] in self?.onVoiceCancel?() }
            voiceHUD = view
        }
        if view.root.superview !== container { container.addSubview(view.root) }

        let screens = NSScreen.screens
        let placement = DurnPanelPlacementEngine.resolve(
            caretRect: caretRect,
            rawSize: DurnVoiceHUDView.size,
            screenFrames: screens.map(\.frame),
            visibleFrames: screens.map(\.visibleFrame),
            mainScreenIndex: CandidatePanel.mainScreenIndex,
            hasCustomPosition: DurnPanelPosition.shared.hasCustomPosition,
            screenCentered: appearance.panelAnchor == .screenCenter,
            panelBottomInset: appearance.panelBottomInset,
            fallbackOrigin: { [weak self] size, screen in
                self?.fallbackOrigin(screen: screen, size: size, appearance: appearance)
                    ?? NSPoint(x: screen.midX - size.width / 2, y: screen.minY + 40)
            },
            latch: &placementLatch,
            previousOrigin: frame.origin
        )
        setContentSize(placement.size)
        container.frame = NSRect(origin: .zero, size: placement.size)
        container.applyTheme()
        view.root.frame = container.bounds
        setFrameOrigin(placement.origin)
        view.update(state)
        claimExclusiveVisibility()
        orderFrontRegardless()
    }

    /// 状态变化只更新文字 / 波形 / 按钮标题，不重建视图树（电平每 200ms 来一次）。
    func updateDictationHUD(_ state: DurnVoiceHUDState) {
        voiceHUD?.update(state)
    }

    func hideDictationHUD() {
        voiceHUD?.root.removeFromSuperview()
        voiceHUD = nil
    }

    func hidePanel() {
        placementLatch.reset()
        orderOut(nil)
    }

    /// 主题切换后重设所有 layer 的 CGColor 快照（动态 NSColor 转 CGColor 不会自动刷新）。
    func refreshTheme() {
        container.applyTheme()
        for view in container.subviews {
            (view as? DSView)?.applyTheme()
            for nested in view.subviews { (nested as? DSView)?.applyTheme() }
        }
    }

    /// 文本宽度记忆：相邻按键之间候选列表高度重叠，同一个词会被反复度量。
    /// 只按「字号 → 文本 → 宽度」缓存，条目上限 512，不会无限增长。
    private var titleWidthCache: [CGFloat: [String: CGFloat]] = [:]

    private func measuredListWidth(_ candidates: [Candidate], appearance: CandidatePanelAppearance) -> CGFloat {
        var widest: CGFloat = 0
        let titleFont = DS.Font.scaled(appearance.fontSize)
        var cache = titleWidthCache[appearance.fontSize] ?? [:]
        for candidate in candidates {
            let text = candidate.content.primary
            let width: CGFloat
            if let cached = cache[text] {
                width = cached
            } else {
                width = (text as NSString).size(withAttributes: [.font: titleFont]).width
                if cache.count < 512 { cache[text] = width }
            }
            widest = max(widest, width)
        }
        titleWidthCache[appearance.fontSize] = cache
        // 序号列 + 行内左右留白；类型/英文标签已移除，不再为其预留宽度。
        let extra: CGFloat = 44
        return min(max(widest + extra, 180), appearance.listWidth)
    }
}
