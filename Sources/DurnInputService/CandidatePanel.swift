import AppKit
import DurnCore
import DurnProtocol

final class CandidateRowView: NSView {
    var onSelect: (() -> Void)?

    private let titleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")

    init(index: Int, candidate: Candidate, selected: Bool, width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 28))
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.backgroundColor = selected
            ? NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
            : NSColor.clear.cgColor

        metaLabel.stringValue = "\(index + 1)"
        metaLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.alignment = .center
        metaLabel.frame = NSRect(x: 2, y: 7, width: 20, height: 14)

        titleLabel.stringValue = candidate.content.primary
        titleLabel.font = .systemFont(ofSize: 15)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = NSRect(x: 28, y: 4, width: width - 76, height: 20)

        let typeLabel = NSTextField(labelWithString: candidate.type.displayName)
        typeLabel.font = .systemFont(ofSize: 9, weight: .medium)
        typeLabel.textColor = .tertiaryLabelColor
        typeLabel.alignment = .right
        typeLabel.frame = NSRect(x: width - 46, y: 7, width: 40, height: 14)

        addSubview(metaLabel)
        addSubview(titleLabel)
        addSubview(typeLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

/// 横向详情条：展示选中候选的完整描述、来源与可用动作。
final class CandidateDetailView: NSView {
    static let height: CGFloat = 60

    private let primaryLabel = NSTextField(labelWithString: "")
    private let descriptionLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let separator = NSView()

    init(detail: CandidateDetail, width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: CandidateDetailView.height))
        wantsLayer = true
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.06).cgColor

        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.separatorColor.cgColor

        let candidate = detail.candidate
        primaryLabel.stringValue = candidate.content.primary
        primaryLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        primaryLabel.textColor = .labelColor
        primaryLabel.lineBreakMode = .byTruncatingTail

        descriptionLabel.stringValue = candidate.metadata.description
            ?? candidate.content.secondary
            ?? candidate.content.raw
            ?? "无更多描述"
        descriptionLabel.font = .systemFont(ofSize: 11)
        descriptionLabel.textColor = .secondaryLabelColor
        descriptionLabel.lineBreakMode = .byTruncatingTail

        var meta: [String] = [candidate.type.displayName, candidate.metadata.source]
        if !candidate.metadata.languages.isEmpty {
            meta.append(candidate.metadata.languages.joined(separator: "/"))
        }
        if !candidate.metadata.tags.isEmpty {
            meta.append(candidate.metadata.tags.joined(separator: ","))
        }
        let actions = detail.availableActions.map { $0.label }
        meta.append("动作: " + (actions.isEmpty ? "无" : actions.joined(separator: " / ")))
        metaLabel.stringValue = meta.joined(separator: "  ·  ")
        metaLabel.font = .systemFont(ofSize: 10)
        metaLabel.textColor = .tertiaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail

        addSubview(separator)
        addSubview(primaryLabel)
        addSubview(descriptionLabel)
        addSubview(metaLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 8
        separator.frame = NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
        primaryLabel.frame = NSRect(x: inset, y: bounds.height - 26, width: bounds.width - inset * 2, height: 18)
        descriptionLabel.frame = NSRect(x: inset, y: 22, width: bounds.width - inset * 2, height: 14)
        metaLabel.frame = NSRect(x: inset, y: 6, width: bounds.width - inset * 2, height: 13)
    }
}

/// 轻量候选面板：纯代码构建，不依赖 xib，避免打包时的资源依赖。
final class CandidatePanel: NSPanel {
    private static let rowHeight: CGFloat = 28
    private static let spacing: CGFloat = 2
    private static let padding: CGFloat = 6

    var onSelect: ((Int) -> Void)?

    private let container = NSView()
    private let outerStack = NSStackView()
    private let stack = NSStackView()
    private var detailView: CandidateDetailView?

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
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        animationBehavior = .none

        container.wantsLayer = true
        container.layer?.cornerRadius = 9
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.98).cgColor
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.separatorColor.cgColor

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = CandidatePanel.spacing
        stack.edgeInsets = NSEdgeInsets()

        outerStack.orientation = .vertical
        outerStack.alignment = .leading
        outerStack.spacing = 4
        outerStack.edgeInsets = NSEdgeInsets(
            top: CandidatePanel.padding,
            left: CandidatePanel.padding,
            bottom: CandidatePanel.padding,
            right: CandidatePanel.padding
        )
        outerStack.addArrangedSubview(stack)

        container.addSubview(outerStack)
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            outerStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            outerStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            outerStack.topAnchor.constraint(equalTo: container.topAnchor),
            outerStack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(candidates: [Candidate], selectedIndex: Int, detail: CandidateDetail?, caretRect: NSRect?) {
        guard !candidates.isEmpty else {
            hidePanel()
            return
        }

        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if let existing = detailView {
            outerStack.removeArrangedSubview(existing)
            existing.removeFromSuperview()
            detailView = nil
        }

        let width = max(180, min(360, measuredWidth(candidates)))

        for (index, candidate) in candidates.enumerated() {
            let row = CandidateRowView(
                index: index,
                candidate: candidate,
                selected: index == selectedIndex,
                width: width
            )
            row.translatesAutoresizingMaskIntoConstraints = false
            row.widthAnchor.constraint(equalToConstant: width).isActive = true
            row.heightAnchor.constraint(equalToConstant: CandidatePanel.rowHeight).isActive = true
            row.onSelect = { [weak self] in
                self?.onSelect?(index)
            }
            stack.addArrangedSubview(row)
        }

        if let detail = detail {
            let view = CandidateDetailView(detail: detail, width: width)
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalToConstant: width).isActive = true
            view.heightAnchor.constraint(equalToConstant: CandidateDetailView.height).isActive = true
            outerStack.addArrangedSubview(view)
            detailView = view
        }

        var contentHeight = CGFloat(candidates.count) * (CandidatePanel.rowHeight + CandidatePanel.spacing)
            + CandidatePanel.padding * 2
        if detail != nil {
            contentHeight += CandidateDetailView.height + outerStack.spacing
        }
        let contentWidth = width + CandidatePanel.padding * 2
        setContentSize(NSSize(width: contentWidth, height: contentHeight))

        let anchor = caretRect ?? NSRect(x: NSEvent.mouseLocation.x, y: NSEvent.mouseLocation.y, width: 0, height: 0)
        var origin = NSPoint(x: anchor.minX, y: anchor.minY - contentHeight - 6)
        if let screen = NSScreen.main?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - contentWidth - 4)
            if origin.y < screen.minY + 4 {
                origin.y = anchor.maxY + 6
            }
        }
        setFrameOrigin(origin)
        orderFrontRegardless()
    }

    func hidePanel() {
        orderOut(nil)
    }

    private func measuredWidth(_ candidates: [Candidate]) -> CGFloat {
        var widest: CGFloat = 0
        for candidate in candidates {
            let size = (candidate.content.primary as NSString).size(
                withAttributes: [.font: NSFont.systemFont(ofSize: 15)]
            )
            widest = max(widest, size.width)
        }
        return ceil(widest) + 28 + 46 + 12
    }
}
