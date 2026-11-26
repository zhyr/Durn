import AppKit
import DurnCore
import DurnProtocol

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
    /// 第三列「AI 优化」：默认关闭，只展示本地配置骨架，不产生 AI 结果。
    public var showAIOptimizationColumn: Bool
    public var showAIAssistant: Bool
    public var aiAssistantPrompt: String
    public var translatePrompt: String
    /// 固定锚点：默认屏幕中间底部（横向居中 + 123px 底边距），不跟随 caretRect。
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
        showAIOptimizationColumn: Bool = false,
        showAIAssistant: Bool = false,
        aiAssistantPrompt: String = "",
        translatePrompt: String = "",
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
        self.showAIOptimizationColumn = showAIOptimizationColumn
        self.showAIAssistant = showAIAssistant
        self.aiAssistantPrompt = aiAssistantPrompt
        self.translatePrompt = translatePrompt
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
    private let briefLabel = NSTextField(labelWithString: "")
    private let typeLabel = NSTextField(labelWithString: "")
    private let selectionBar = DSView()
    private let selected: Bool
    private let candidateText: String
    private let briefText: String

    init(index: Int, candidate: Candidate, selected: Bool, brief: String?, appearance: CandidatePanelAppearance, width: CGFloat) {
        self.selected = selected
        self.candidateText = candidate.content.primary
        self.briefText = brief ?? ""
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: DS.Space.rowHeight))
        layer?.cornerRadius = DS.Radius.small

        selectionBar.frame = NSRect(x: 2, y: 5, width: 3, height: DS.Space.rowHeight - 10)
        let bar = selectionBar
        bar.themeStyle = { [weak bar] theme in
            bar?.layer?.backgroundColor = (selected ? theme.brand : NSColor.clear).cgColor
        }
        bar.applyTheme()
        bar.isHidden = !selected
        addSubview(bar)

        indexLabel.stringValue = "\(index + 1)"
        indexLabel.font = DS.Font.digits(11, weight: selected ? .semibold : .regular)
        indexLabel.alignment = .center
        indexLabel.frame = NSRect(x: 8, y: 6, width: 20, height: 17)

        let typeWidth: CGFloat = appearance.showTypeBadge ? 46 : 0
        var briefWidth: CGFloat = 0
        if !briefText.isEmpty {
            briefWidth = min(140, ceil((briefText as NSString).size(withAttributes: [.font: DS.Font.scaled(11)]).width) + 8)
            briefLabel.stringValue = briefText
            briefLabel.font = DS.Font.scaled(11, weight: .medium)
            briefLabel.lineBreakMode = .byTruncatingTail
            briefLabel.alignment = .right
        }

        titleLabel.stringValue = candidateText
        titleLabel.font = DS.Font.scaled(appearance.fontSize, weight: selected ? .medium : .regular)
        titleLabel.lineBreakMode = .byTruncatingTail

        typeLabel.stringValue = candidate.type.displayName
        typeLabel.font = DS.Font.scaled(11)
        typeLabel.alignment = .right

        let titleX: CGFloat = 32
        let titleWidth = max(40, width - titleX - briefWidth - typeWidth - 8)
        titleLabel.frame = NSRect(x: titleX, y: 4, width: titleWidth, height: 22)
        briefLabel.frame = NSRect(x: titleX + titleWidth + 2, y: 6, width: briefWidth, height: 17)
        typeLabel.frame = NSRect(x: width - typeWidth - 4, y: 6, width: typeWidth, height: 17)

        addSubview(indexLabel)
        addSubview(titleLabel)
        if briefWidth > 0 { addSubview(briefLabel) }
        if typeWidth > 0 { addSubview(typeLabel) }

        themeStyle = { [weak self] theme in
            guard let self = self else { return }
            self.layer?.backgroundColor = (selected ? theme.brandSubtle : NSColor.clear).cgColor
            self.indexLabel.textColor = selected ? theme.brand : theme.textTertiary
            self.titleLabel.textColor = theme.text
            self.briefLabel.textColor = selected ? theme.tealText : theme.textTertiary
            self.typeLabel.textColor = theme.textTertiary
        }
        applyTheme()

        // 非激活面板的首次点击必须立即生效，否则用户第一次点击只会被窗口系统吞掉。
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("第 \(index + 1) 个候选，\(candidateText)\(briefText.isEmpty ? "" : "，\(briefText)")\(selected ? "，已选中" : "")")
        setAccessibilityHelp("单击选中并展开右侧详情，双击直接上屏")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 { onCommit?() } else { onSelect?() }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

// MARK: - 右侧相关性候选行

/// 右侧扩展列表的一行：→ / Shift+D 把焦点移到这里，↑↓ 在三项内移动，
/// 单击选中、双击上屏；左侧列表不会被挤动。
final class RelatedCandidateRowView: DSView {
    var onSelect: (() -> Void)?
    var onCommit: (() -> Void)?

    private let numberLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let typeLabel = NSTextField(labelWithString: "")
    private let selectionBar = DSView()
    private let selected: Bool

    init(index: Int, candidate: Candidate, selected: Bool, width: CGFloat) {
        self.selected = selected
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 24))
        layer?.cornerRadius = DS.Radius.small

        selectionBar.frame = NSRect(x: 0, y: 3, width: 3, height: 18)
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
        numberLabel.frame = NSRect(x: 5, y: 4, width: 16, height: 16)

        titleLabel.stringValue = candidate.content.primary
        titleLabel.font = DS.Font.scaled(13, weight: selected ? .medium : .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: 24, y: 2, width: max(40, width - 78), height: 20)

        typeLabel.stringValue = candidate.type.displayName
        typeLabel.font = DS.Font.scaled(10)
        typeLabel.alignment = .right
        typeLabel.frame = NSRect(x: width - 52, y: 4, width: 48, height: 15)

        addSubview(numberLabel)
        addSubview(titleLabel)
        addSubview(typeLabel)

        themeStyle = { [weak self] theme in
            guard let self = self else { return }
            self.layer?.backgroundColor = (selected ? theme.brandSubtle : NSColor.clear).cgColor
            self.numberLabel.textColor = selected ? theme.brand : theme.textTertiary
            self.titleLabel.textColor = theme.text
            self.typeLabel.textColor = theme.textTertiary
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
        if event.clickCount >= 2 { onCommit?() } else { onSelect?() }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

// MARK: - 右侧详情区

/// PRD 4.2：选中候选后向右展开详情；「学单词模式」在此显示英文释义、例句与扩展词句。
/// 详情顶部下方追加「相关性排序前三」的候选列表，焦点可由 → / Shift+D 移入。
final class CandidateDetailView: DSView {
    var onAction: ((CandidateAction) -> Void)?

    private let actions: [CandidateAction]
    private let candidateNeedsConfirmation: Bool
    private var pendingConfirmationID: String?
    private var textLabels: [NSTextField] = []
    private var actionButtons: [(NSButton, Bool)] = []
    private let separator = DSView()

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
        onRelatedCommit: ((Int) -> Void)? = nil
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
            // 底部留白给分隔线与动作按钮，内容再多也不覆盖可点击区域。
            guard !text.isEmpty, y - (size + 5) > bottomReserve else { return }
            let lineHeight: CGFloat = size + 5
            let label = NSTextField(labelWithString: text)
            label.font = DS.Font.scaled(size, weight: weight)
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: DS.Space.md, y: y - lineHeight, width: width - DS.Space.md * 2, height: lineHeight)
            label.setAccessibilityLabel(text)
            addSubview(label)
            // semantic: 0 主文本 / 1 次要 / 2 辅助 / 3 品牌 / 4 蒂芙尼 / 5 警告
            textLabels.append(label)
            label.tag = semantic
            y -= lineHeight + DS.Space.xxs
        }

        addLabel(candidate.content.primary, size: 16, weight: .semibold)

        // 相关性前三：→ / Shift+D 把焦点移入，↑↓ 三项内移动，← 返回左侧。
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
                guard y - 24 > bottomReserve else { break }
                let row = RelatedCandidateRowView(
                    index: index,
                    candidate: related,
                    selected: focus == .detail && index == relatedSelectedIndex,
                    width: rowWidth
                )
                row.frame = NSRect(x: DS.Space.md, y: y - 24, width: rowWidth, height: 24)
                row.onSelect = { onRelatedSelect?(index) }
                row.onCommit = { onRelatedCommit?(index) }
                addSubview(row)
                y -= 26
            }
            y -= 4
        }

        // 学单词模式：右侧必须是「对应英文单词 + 例句」，而不是候选元数据。
        // 此前 gloss == nil 时回退显示 `xiufu / 单词 · durn.native · zh-CN`，
        // 用户看到的就是一堆内部字段，没有任何英文与例句。
        if appearance.showEnglishInDetail, let gloss = gloss {
            addLabel("英：" + gloss.primary, size: 14, weight: .semibold, semantic: 4)
            if let pos = gloss.partOfSpeech {
                addLabel(pos + (gloss.meaning.map { " · " + $0 } ?? ""), semantic: 1)
            } else if let meaning = gloss.meaning {
                addLabel(meaning, semantic: 1)
            }
            let examples = gloss.examples.isEmpty
                ? ["e.g. \"\(gloss.primary)\" in a sentence."] : gloss.examples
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
            addLabel("英文释义显示已关闭（可在偏好设置开启）", semantic: 2)
        }
        addLabel(candidate.metadata.description ?? "", semantic: 2)

        var meta: [String] = [candidate.type.displayName, candidate.metadata.source]
        if !candidate.metadata.languages.isEmpty { meta.append(candidate.metadata.languages.joined(separator: "/")) }
        addLabel(meta.joined(separator: " · "), semantic: 2)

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
            self.layer?.backgroundColor = theme.surfaceAlt.cgColor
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

/// 可点击的配置行。候选面板是 nonactivatingPanel，首击必须 acceptedFirstMouse，
/// 否则第一次点击只会激活窗口而不触发动作。
final class AIConfigRowView: DSView {
    var onTap: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    init(title: String, preview: String, width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 50))
        layer?.cornerRadius = DS.Radius.small

        titleLabel.stringValue = title
        titleLabel.font = DS.Font.scaled(11, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: DS.Space.md, y: 27, width: width - DS.Space.md * 2, height: 17)
        titleLabel.tag = 1
        titleLabel.setAccessibilityLabel(title)
        addSubview(titleLabel)

        detailLabel.stringValue = preview.isEmpty ? "未配置 · 点击编辑" : preview
        detailLabel.font = DS.Font.scaled(10)
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.frame = NSRect(x: DS.Space.md, y: 6, width: width - DS.Space.md * 2, height: 17)
        detailLabel.tag = 2
        detailLabel.setAccessibilityLabel(preview)
        addSubview(detailLabel)

        themeStyle = { [weak self] theme in
            guard let self = self else { return }
            self.layer?.backgroundColor = theme.surfaceAlt.cgColor
            self.titleLabel.textColor = theme.brand
            self.detailLabel.textColor = theme.textTertiary
        }
        applyTheme()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(title)，点击打开偏好设置进行配置")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onTap?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// 第三列：只显示本机配置状态与两个 Prompt 预览。
/// 当前版本未接入远程或本地模型，因此这里不生成任何「AI 优化结果」，
/// 明确写出「本地配置 · 未接入模型」，避免把开关伪装成 AI 已经工作。
final class AIOptimizationColumnView: DSView {
    private var textLabels: [NSTextField] = []
    private let separator = DSView()

    init(
        appearance: CandidatePanelAppearance,
        width: CGFloat,
        height: CGFloat,
        onConfigure: ((String) -> Void)?
    ) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        layer?.cornerRadius = DS.Radius.medium

        func addLabel(_ text: String, y: CGFloat, size: CGFloat = 11,
                      weight: NSFont.Weight = .regular, semantic: Int = 0) {
            guard !text.isEmpty else { return }
            let lineHeight: CGFloat = size + 4
            let label = NSTextField(labelWithString: text)
            label.font = DS.Font.scaled(size, weight: weight)
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: DS.Space.md, y: y - lineHeight,
                                 width: width - DS.Space.md * 2, height: lineHeight)
            label.tag = semantic
            label.setAccessibilityLabel(text)
            addSubview(label)
            textLabels.append(label)
        }

        var y = height - 8
        addLabel("AI 优化 · 第三列", y: y, size: 13, weight: .semibold, semantic: 3)
        y -= 22
        addLabel("本地配置 · 未接入模型", y: y, semantic: 2)
        y -= 18
        addLabel("AI 助手：\(appearance.showAIAssistant ? "已显示" : "已隐藏")", y: y, semantic: 1)
        y -= 18
        addLabel("不联网 · 不发送输入内容", y: y, semantic: 2)
        y -= 22

        separator.frame = NSRect(x: DS.Space.md, y: y, width: width - DS.Space.md * 2, height: 1)
        let line = separator
        line.themeStyle = { [weak line] theme in line?.layer?.backgroundColor = theme.border.cgColor }
        line.applyTheme()
        addSubview(line)
        y -= 8

        if appearance.showAIAssistant {
            addLabel("AI 助手 · 本机占位", y: y, size: 12, weight: .medium, semantic: 3)
            y -= 20
            addLabel("未调用模型 · 执行需显式确认", y: y, semantic: 2)
            y -= 26
        }

        let rows: [(String, String, String)] = [
            ("AI 助手提示词", appearance.aiAssistantPrompt, "assistant"),
            ("边写边译 Prompt", appearance.translatePrompt, "translate")
        ]
        for (title, prompt, kind) in rows {
            guard y - 50 > 20 else { break }
            let row = AIConfigRowView(title: title, preview: prompt, width: width - DS.Space.md * 2)
            row.frame = NSRect(x: 0, y: y - 50, width: width - DS.Space.md * 2, height: 50)
            row.onTap = { onConfigure?(kind) }
            addSubview(row)
            y -= 56
        }
        addLabel("点击条目打开配置", y: 22, semantic: 2)

        themeStyle = { [weak self] theme in
            guard let self = self else { return }
            self.layer?.backgroundColor = theme.window.cgColor
            for label in self.textLabels {
                switch label.tag {
                case 1: label.textColor = theme.textSecondary
                case 2: label.textColor = theme.textTertiary
                case 3: label.textColor = theme.brand
                default: label.textColor = theme.text
                }
            }
        }
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - 面板

/// 轻量候选面板：纯代码构建、手动 frame 布局，不依赖 xib 与 Auto Layout。
/// 手动布局保证窗口尺寸完全由「候选条数 + 右侧详情」决定，不会被约束撑成全屏空白面板。
final class CandidatePanel: NSPanel {
    private static let detailWidth: CGFloat = 240
    private static let aiColumnWidth: CGFloat = 190
    private static let aiColumnMinHeight: CGFloat = 220
    private static let footerHeight: CGFloat = 22

    var onSelect: ((Int) -> Void)?
    var onCommit: ((Int) -> Void)?
    var onPageChange: ((Int) -> Void)?
    var onAction: ((CandidateAction, Int) -> Void)?
    var onRelatedSelect: ((Int) -> Void)?
    var onRelatedCommit: ((Int) -> Void)?
    /// 第三列配置行：kind = "assistant" / "translate"。
    var onConfigureAIPrompt: ((String) -> Void)?

    private let container = DSView()
    private let footerLabel = NSTextField(labelWithString: "")
    private let previousPageButton = NSButton(title: "‹", target: nil, action: nil)
    private let nextPageButton = NSButton(title: "›", target: nil, action: nil)
    private var currentDetail: CandidateDetail?
    private var pageIndex = 0
    private var pageCount = 1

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
            self.container.layer?.backgroundColor = theme.window.cgColor
            self.container.layer?.borderColor = theme.border.cgColor
            self.footerLabel.textColor = theme.textTertiary
            self.previousPageButton.contentTintColor = theme.brand
            self.nextPageButton.contentTintColor = theme.brand
        }
        container.applyTheme()

        footerLabel.font = DS.Font.scaled(11)
        footerLabel.alignment = .right
        footerLabel.lineBreakMode = .byTruncatingTail
        container.addSubview(footerLabel)

        for (button, delta) in [(previousPageButton, -1), (nextPageButton, 1)] {
            button.bezelStyle = .rounded
            button.font = DS.Font.bold(15)
            button.frame = NSRect(x: 0, y: 0, width: 26, height: 20)
            button.target = self
            button.action = #selector(pageButtonTapped(_:))
            button.tag = delta
            button.setAccessibilityLabel(delta < 0 ? "上一页候选" : "下一页候选")
            button.setAccessibilityHelp("也可用 - / = 或 PageUp / PageDown 翻页")
            container.addSubview(button)
        }

        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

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
        correctionHint: String? = nil
    ) {
        guard !candidates.isEmpty else {
            hidePanel()
            return
        }
        for view in container.subviews where view !== footerLabel
            && view !== previousPageButton && view !== nextPageButton {
            view.removeFromSuperview()
        }
        currentDetail = detail
        pageIndex = appearance.pageIndex
        pageCount = appearance.pageCount

        // 产品要求「选中某个候选后，右侧出现括在括号里的英文扩展」：
        // 只为选中项生成 brief，避免整列被英文挤窄、也避免未选中项抢视觉焦点。
        let briefs: [String?] = candidates.indices.map { index in
            guard index == selectedIndex, appearance.showEnglishGloss else { return nil }
            return glossary?.brief(for: candidates[index].content.primary, style: appearance.glossStyle)
        }
        let listWidth = measuredListWidth(candidates, briefs: briefs, appearance: appearance)
        let wantsDetail = appearance.showDetail && detail != nil
        let wantsAI = appearance.showAIOptimizationColumn
        let detailW = wantsDetail ? CandidatePanel.detailWidth : 0
        let aiW = wantsAI ? CandidatePanel.aiColumnWidth : 0
        let gaps = CGFloat((wantsDetail ? 1 : 0) + (wantsAI ? 1 : 0)) * DS.Space.sm
        let rowsHeight = CGFloat(candidates.count) * DS.Space.rowHeight
        // 相关候选占 3 行 + 标题，详情文字与动作按钮需要更高的右侧区域；
        // 第三列状态 + 两行 Prompt 预览至少 220pt，由 bodyHeight 统一三列高度。
        let bodyHeight = max(max(rowsHeight, wantsDetail ? 280 : 0),
                             wantsAI ? CandidatePanel.aiColumnMinHeight : 0)
        let detailHeight = bodyHeight

        var contentHeight = bodyHeight + CandidatePanel.footerHeight + DS.Space.sm * 2
        var contentWidth = listWidth + detailW + aiW + gaps + DS.Space.sm * 2
        // 硬性上限：任何情况下都不允许面板超过屏幕可见区域；
        // 底部固定 123px 边距也要预留出来，否则小屏幕上会与 Dock / 安全区重叠。
        if let screen = NSScreen.main?.visibleFrame {
            let reserved = max(0, appearance.panelBottomInset)
            contentHeight = min(contentHeight, screen.height - reserved - 16)
            contentWidth = min(contentWidth, screen.width - 16)
        }
        setContentSize(NSSize(width: contentWidth, height: contentHeight))
        container.frame = NSRect(x: 0, y: 0, width: contentWidth, height: contentHeight)
        container.applyTheme()

        let top = contentHeight - DS.Space.sm - CandidatePanel.footerHeight
        for (index, candidate) in candidates.enumerated() {
            let row = CandidateRowView(
                index: index,
                candidate: candidate,
                selected: index == selectedIndex,
                brief: briefs[index],
                appearance: appearance,
                width: listWidth
            )
            row.frame = NSRect(
                x: DS.Space.sm,
                y: top - CGFloat(index + 1) * DS.Space.rowHeight,
                width: listWidth,
                height: DS.Space.rowHeight
            )
            row.onSelect = { [weak self] in self?.onSelect?(index) }
            row.onCommit = { [weak self] in self?.onCommit?(index) }
            container.addSubview(row)
        }

        if wantsDetail, let detail = detail {
            let gloss = appearance.showEnglishInDetail ? glossary?.gloss(for: detail.candidate.content.primary) : nil
            let view = CandidateDetailView(
                detail: detail,
                gloss: gloss,
                appearance: appearance,
                width: detailW,
                height: detailHeight,
                relatedCandidates: relatedCandidates,
                relatedSelectedIndex: relatedSelectedIndex,
                focus: focus,
                onRelatedSelect: { [weak self] index in self?.onRelatedSelect?(index) },
                onRelatedCommit: { [weak self] index in self?.onRelatedCommit?(index) }
            )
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
            container.addSubview(view)
        }

        if wantsAI {
            let aiX = DS.Space.sm + listWidth
                + (wantsDetail ? DS.Space.sm + detailW : 0) + DS.Space.sm
            let view = AIOptimizationColumnView(
                appearance: appearance,
                width: aiW,
                height: bodyHeight
            ) { [weak self] kind in
                self?.onConfigureAIPrompt?(kind)
            }
            view.frame = NSRect(
                x: aiX,
                y: DS.Space.sm + CandidatePanel.footerHeight,
                width: aiW,
                height: bodyHeight
            )
            container.addSubview(view)
        }

        let canPage = appearance.pagingEnabled && appearance.pageCount > 1
        previousPageButton.isHidden = !canPage
        nextPageButton.isHidden = !canPage
        previousPageButton.isEnabled = canPage && appearance.pageIndex > 0
        nextPageButton.isEnabled = canPage && appearance.pageIndex < appearance.pageCount - 1
        nextPageButton.frame = NSRect(x: contentWidth - 30, y: 1, width: 26, height: 20)
        previousPageButton.frame = NSRect(x: contentWidth - 58, y: 1, width: 26, height: 20)

        var hints = ["↑↓ 选择", "数字上屏"]
        // 拼音习惯修正提示放在最前：footer 是右对齐 + 尾部截断，放末尾会被截掉。
        if let correctionHint = correctionHint, !correctionHint.isEmpty {
            hints.insert(correctionHint, at: 0)
        }
        if appearance.showDetail { hints.append("Tab 展开详情") }
        if !relatedCandidates.isEmpty { hints.append("→ / ⇧D 相关候选 · ← 返回") }
        if canPage { hints.append("PageUp/PageDown 翻页") }
        footerLabel.stringValue = canPage
            ? "第 \(appearance.pageIndex + 1)/\(appearance.pageCount) 页 · 共 \(appearance.totalCandidateCount) 项 · " + hints.joined(separator: " · ")
            : hints.joined(separator: " · ")
        footerLabel.frame = NSRect(
            x: DS.Space.sm,
            y: 3,
            width: contentWidth - DS.Space.sm * 2 - (canPage ? 62 : 0),
            height: 16
        )

        // 固定定位（2026-11-26）：候选窗固定在「屏幕中间底部」——横向居中、
        // 底部保留 123px 边距，绝不跟随 caretRect 或鼠标 anchor 漂移。
        // 右侧详情与 AI 第三列都是同一个 container 的 subview，主面板固定后
        // 它们也一起固定，不会再出现「后侧扩展容器满屏乱跑」。
        // caretRect 参数保留只为兼容既有调用方（控制器 / 面板诊断），不再参与定位。
        _ = caretRect
        let screen = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var origin = NSPoint(
            x: screen.midX - contentWidth / 2,
            y: screen.minY + appearance.panelBottomInset
        )
        if appearance.panelAnchor == .screenCenter {
            origin.y = screen.midY - contentHeight / 2
        }
        let minY = screen.minY + 4
        let maxY = max(minY, screen.maxY - contentHeight - 4)
        origin.x = min(max(origin.x, screen.minX + 4), max(screen.minX + 4, screen.maxX - contentWidth - 4))
        origin.y = min(max(origin.y, minY), maxY)
        setFrameOrigin(origin)
        orderFrontRegardless()
    }

    func hidePanel() { orderOut(nil) }

    /// 主题切换后重设所有 layer 的 CGColor 快照（动态 NSColor 转 CGColor 不会自动刷新）。
    func refreshTheme() {
        container.applyTheme()
        for view in container.subviews {
            (view as? DSView)?.applyTheme()
            for nested in view.subviews { (nested as? DSView)?.applyTheme() }
        }
    }

    private func measuredListWidth(_ candidates: [Candidate], briefs: [String?], appearance: CandidatePanelAppearance) -> CGFloat {
        var widest: CGFloat = 0
        let titleFont = DS.Font.scaled(appearance.fontSize)
        let briefFont = DS.Font.scaled(11)
        for (index, candidate) in candidates.enumerated() {
            var size = (candidate.content.primary as NSString).size(withAttributes: [.font: titleFont]).width
            if let brief = briefs[index] {
                size += (brief as NSString).size(withAttributes: [.font: briefFont]).width + 8
            }
            widest = max(widest, size)
        }
        let extra: CGFloat = 36 + (appearance.showTypeBadge ? 50 : 8) + 12
        return min(max(widest + extra, 180), appearance.listWidth)
    }
}
