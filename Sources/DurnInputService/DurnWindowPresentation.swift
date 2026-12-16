import AppKit
import DurnProtocol
import DurnStorage

// K-041：输入法进程窗口可见性的单一真源。
//
// 实机结论（CandidatePanel.swift 已记录，2026-11-25 对照实验）：
// Durn 是 LSUIElement / accessory 进程，永远不会成为 active app。
// NSWindow 默认 hidesOnDeactivate = true；生产 show() 里调用
// NSApp.activate(ignoringOtherApps: true) 对 accessory 无效，却会立刻触发一次
// deactivate，WindowServer 随即把窗口隐藏：isVisible 仍返回 true、
// CGWindowList 仍登记窗口号，但 CGWindowListCreateImage 取不到图，屏幕上完全
// 看不到。诊断入口 showForDiagnostics() 不调 activate，所以门禁截图一直通过，
// 掩盖了用户实机「菜单点了没反应」这个真故障。
//
// 因此所有功能窗口统一走 prepare / present：
//   · prepare 关掉 hidesOnDeactivate，允许跨 Space 显示；
//   · present 用 orderFrontRegardless() 把窗口真正带到前台，
//     绝不再调用对 accessory 进程无效、且会反向隐藏窗口的 activate。
// 这不是放宽断言，而是让生产路径和诊断路径走同一套真实呈现规则。

public enum DurnWindowPresentation {
    /// 功能窗口的最低 level。偏好设置窗固定 `.floating`（accessory 进程要压在其他
    /// app 之上），而 WindowServer 先按 level 分层、再在层内排序：`.normal` 的插件
    /// 配置窗即使调了 makeKeyAndOrderFront / orderFrontRegardless，也永远排在偏好
    /// 设置窗下面 —— 实机表现就是「点『配置…』打开的窗口被偏好设置挡住、点不到」。
    /// 因此经此入口呈现的窗口统一抬到 `.floating`，同级之间再由 orderFront 决定前后。
    public static let minimumLevel: NSWindow.Level = .floating

    /// 在窗口创建后、任何 orderFront 之前调用一次即可。
    public static func prepare(_ window: NSWindow) {
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
        raiseToMinimumLevel(window)
    }

    /// 只抬不降：已经是 `.floating` 以上（如截图浮层）的窗口保持原 level。
    static func raiseToMinimumLevel(_ window: NSWindow) {
        if window.level.rawValue < minimumLevel.rawValue { window.level = minimumLevel }
    }

    /// 复用的单例窗口可能因为换屏 / 分辨率变化整窗落到可视区之外：
    /// 与任何屏幕可视区都没有交集时按主屏重新居中，绝不让用户面对一个看不见的窗口。
    public static func keepOnScreen(_ window: NSWindow) {
        let visibleFrames = NSScreen.screens.map(\.visibleFrame)
        if needsRecentering(frame: window.frame, in: visibleFrames) {
            centerOnMainScreen(window)
        }
    }

    /// 纯几何判定，供单测覆盖「窗口跑到屏幕外」这一行为。
    public static func needsRecentering(frame: NSRect, in visibleFrames: [NSRect]) -> Bool {
        guard !visibleFrames.isEmpty else { return false }
        return !visibleFrames.contains { $0.intersects(frame) }
    }

    public static func centeredOrigin(for size: NSSize, in visibleFrame: NSRect) -> NSPoint {
        NSPoint(x: visibleFrame.midX - size.width / 2,
                y: visibleFrame.midY - size.height / 2)
    }

    /// 相对主屏可视区域居中，避开菜单栏与 Dock；供设置 / AI 配置窗口共用。
    public static func centerOnMainScreen(_ window: NSWindow) {
        if let visibleFrame = NSScreen.main?.visibleFrame {
            window.setFrameOrigin(centeredOrigin(for: window.frame.size, in: visibleFrame))
        } else {
            window.center()
        }
    }

    /// 偏好设置与 AI 配置的生产入口：每次打开都回到屏幕中央，而不是沿用上次的左下角。
    public static func presentCentered(_ window: NSWindow) {
        centerOnMainScreen(window)
        present(window)
    }

    /// 生产 show() 的唯一入口：显示并置前。
    /// prepare 已把 hidesOnDeactivate 关掉并抬到 `.floating`；此时再 activate 不会被
    /// deactivate 反向隐藏，也能让窗口与偏好设置同层、再靠 orderFront 排到它前面。
    /// 显式激活让窗口成为 key window，否则 accessory 进程的窗口虽然可见，
    /// 用户第一次点击会被系统当成「激活窗口」吞掉，表现为按钮点不动。
    public static func present(_ window: NSWindow) {
        prepare(window)
        keepOnScreen(window)
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        let name = window.title.isEmpty ? String(describing: type(of: window)) : window.title
        DurnEventLog.recordWindowShown(name, window: window)
    }

    /// 给诊断 / 门禁用的真实呈现判定。只看 isVisible 会被
    /// 「isVisible=true 但屏幕无图」骗过，因此同时要求窗口号有效、
    /// 窗口可见、且 hidesOnDeactivate 确实关闭。
    public static func isPresentable(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return window.windowNumber > 0 && window.isVisible && !window.hidesOnDeactivate
    }
}

/// 全局交互提示的数据模型。中英 / 简繁切换、AI 与 API Key 配置结果、
/// 多设备同步结果都走同一个面板，避免再出现「每个功能各弹一个灰条」。
/// `source` 标识来源（同一来源只保留最新一条），`duration` 按级别给默认值：
/// 错误停留更久，成功/信息类快速让位，不打断输入。
public struct DurnNotice: Equatable {
    public enum Kind: String, Equatable {
        case info, success, warning, error

        public var defaultDuration: TimeInterval {
            switch self {
            case .info: return 1.8
            case .success: return 2.2
            case .warning: return 3.4
            case .error: return 4.6
            }
        }

        /// 仅为已存在的真实文案做保守分级：不确定时一律 info，绝不把失败伪装成成功。
        public static func inferred(from text: String) -> Kind {
            if text.contains("失败") || text.contains("错误") || text.contains("异常")
                || text.contains("不可用") || text.contains("不可写") {
                return .error
            }
            if text.contains("请先") || text.contains("没有") || text.contains("未发送")
                || text.contains("不能") || text.contains("不是") || text.contains("无效")
                || text.contains("不支持") {
                return .warning
            }
            if text.contains("已") || text.contains("成功") || text.contains("完成") {
                return .success
            }
            return .info
        }
    }

    public var kind: Kind
    public var title: String
    public var detail: String?
    public var source: String
    public var duration: TimeInterval

    public init(kind: Kind,
                title: String,
                detail: String? = nil,
                source: String,
                duration: TimeInterval? = nil) {
        self.kind = kind
        self.title = title
        let trimmed = detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.detail = (trimmed?.isEmpty ?? true) ? nil : trimmed
        self.source = source
        self.duration = duration ?? kind.defaultDuration
    }
}

/// 全局提示中心：全进程唯一的面板，所有来源共用。
/// 输入控制器、偏好设置、AI 配置、同步窗口都只调用这里，
/// 因此不会再出现多个控制器各持一个提示窗、同时叠在屏幕上的问题。
public final class DurnNoticeCenter {
    public static let shared = DurnNoticeCenter()
    private let panel = DurnInputHintPanel()

    private init() {}

    public var isShowing: Bool { panel.isVisible }
    /// 诊断与单测读取最近一次真实展示的提示；面板自动隐藏后仍保留，便于断言。
    public var lastNotice: DurnNotice? { panel.lastNotice }

    @discardableResult
    public func show(_ notice: DurnNotice,
                     anchor: DurnPanelAnchor? = nil,
                     bottomInset: CGFloat? = nil) -> DurnNotice {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                _ = self?.show(notice, anchor: anchor, bottomInset: bottomInset)
            }
            return notice
        }
        // 输入状态类提示（切中英 / 简繁 / 全半角）每次按键都可能触发，
        // 调用方已经传入锚点，不要再读一遍 settings.json 增加切换顿挫。
        let settings = (anchor == nil || bottomInset == nil)
            ? DurnSettingsStore().load() : nil
        panel.show(notice,
                   anchor: anchor ?? settings?.panelAnchor ?? .bottomCenter,
                   bottomInset: bottomInset ?? CGFloat(settings?.panelBottomInset
                                                       ?? Double(DurnInputHintPanel.defaultBottomInset)))
        return notice
    }

    public func hide() { panel.hide() }
}

/// 全局提示面板：位置、视觉与 composer 同源。
/// 旧实现固定在屏幕正中央并使用 NSVisualEffectView(.popover)，与候选窗的
/// 底部锚点 / DS 主题是两套视觉；用户实机看到的是「屏幕中间突然弹出一个灰条」。
/// 现在默认复用与 `CandidatePanel` 相同的定位口径（横向居中 + 底部
/// `panelBottomInset`，用户拖拽过候选窗时跟随同一位置）；当 composer 正在屏幕上时，
/// 提示贴在 composer 正上方，避免盖住候选词，也不再和输入位置脱节。
public final class DurnInputHintPanel: NSPanel {
    public static let visibleDuration: TimeInterval = 3
    /// 与 composer 默认设置一致的初始锚点：屏幕中间底部、底部保留 123px。
    public static let defaultBottomInset: CGFloat = 123
    private static let contentWidth: CGFloat = 380
    private static let titleOnlyHeight: CGFloat = 64
    private static let detailHeight: CGFloat = 88
    /// 产品指定：提示窗左侧使用 Durn 品牌图标，48×48px，随深浅色切换真实素材。
    private static let iconSize: CGFloat = 48
    private static let inset: CGFloat = 10
    private static let iconGap: CGFloat = 12

    private let container = DSView()
    private let brandView = DurnBrandImageView(size: 48)
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private var hideWorkItem: DispatchWorkItem?
    private var showGeneration = 0
    /// 最近一次真实展示的提示（隐藏后仍保留，供诊断 / 单测核对文案与级别）。
    public private(set) var lastNotice: DurnNotice?

    public init() {
        super.init(contentRect: NSRect(origin: .zero,
                                       size: NSSize(width: Self.contentWidth,
                                                    height: Self.titleOnlyHeight)),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        // 比候选窗（.popUpMenu）再高一级，保证用户切模式时提示不会被 composer 盖住；
        // 面板不接收鼠标事件，不会影响任何点击与按键。
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // 纯状态提示：不接收任何鼠标事件。它与 composer 在同一锚点，
        // 若允许命中会挡住下面候选词的点击。
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        animationBehavior = .none

        // 与候选窗同一套外观：DS 主题底 / 1px 分组边框 / 大圆角 / 同一字体缩放入口。
        container.frame = NSRect(origin: .zero,
                                 size: NSSize(width: Self.contentWidth,
                                              height: Self.titleOnlyHeight))
        container.layer?.cornerRadius = DS.Radius.large
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.themeStyle = { [weak self] theme in
            guard let self else { return }
            self.container.layer?.backgroundColor = theme.window.cgColor
            self.container.layer?.borderColor = theme.border.cgColor
            self.titleLabel.textColor = theme.text
            self.detailLabel.textColor = theme.textSecondary
        }
        container.applyTheme()

        brandView.imageScaling = .scaleProportionallyUpOrDown
        brandView.frame = NSRect(x: Self.inset,
                                 y: (Self.titleOnlyHeight - Self.iconSize) / 2,
                                 width: Self.iconSize, height: Self.iconSize)
        container.addSubview(brandView)

        titleLabel.font = DS.Font.scaled(15, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.font = DS.Font.scaled(12)
        detailLabel.lineBreakMode = .byTruncatingTail
        container.addSubview(titleLabel)
        container.addSubview(detailLabel)
        contentView = container

        configure(notice: DurnNotice(kind: .info, title: "", source: "placeholder"))
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// 兼容旧调用：全/半角切换等纯文本状态提示按 info 级别展示 3 秒。
    public func show(_ text: String,
                     anchor: DurnPanelAnchor = .bottomCenter,
                     bottomInset: CGFloat = DurnInputHintPanel.defaultBottomInset) {
        show(DurnNotice(kind: .info, title: text, source: "input-hint",
                        duration: Self.visibleDuration),
             anchor: anchor, bottomInset: bottomInset)
    }

    public func show(_ notice: DurnNotice,
                     anchor: DurnPanelAnchor = .bottomCenter,
                     bottomInset: CGFloat = DurnInputHintPanel.defaultBottomInset) {
        hideWorkItem?.cancel()
        showGeneration += 1
        let generation = showGeneration
        lastNotice = notice
        configure(notice: notice)
        place(anchor: anchor, bottomInset: bottomInset)
        orderFrontRegardless()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.showGeneration == generation else { return }
            self.hide()
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + notice.duration, execute: work)
    }

    public func hide() {
        showGeneration += 1
        hideWorkItem?.cancel()
        hideWorkItem = nil
        orderOut(nil)
    }

    // MARK: - 内容与视觉

    private func configure(notice: DurnNotice) {
        let height = notice.detail == nil ? Self.titleOnlyHeight : Self.detailHeight
        let size = NSSize(width: Self.contentWidth, height: height)
        if frame.size != size {
            setFrame(NSRect(origin: frame.origin, size: size), display: false)
            container.frame = NSRect(origin: .zero, size: size)
        }

        let textX = Self.inset + Self.iconSize + Self.iconGap
        let textWidth = Self.contentWidth - textX - Self.inset
        brandView.frame = NSRect(x: Self.inset, y: (height - Self.iconSize) / 2,
                                 width: Self.iconSize, height: Self.iconSize)
        if let detail = notice.detail {
            titleLabel.frame = NSRect(x: textX, y: height - 16 - 19, width: textWidth, height: 19)
            detailLabel.frame = NSRect(x: textX, y: 18, width: textWidth, height: 17)
            detailLabel.stringValue = detail
            detailLabel.isHidden = false
        } else {
            titleLabel.frame = NSRect(x: textX, y: (height - 19) / 2,
                                      width: textWidth, height: 19)
            detailLabel.stringValue = ""
            detailLabel.isHidden = true
        }
        titleLabel.stringValue = notice.title
        brandView.apply()

        let spoken = notice.detail.map { "\(notice.title)，\($0)" } ?? notice.title
        setAccessibilityLabel(spoken)
        container.toolTip = spoken
    }

    // MARK: - 定位

    /// 与 `CandidatePanel.placeAtDefaultOrDraggedPosition` 相同的默认口径；
    /// composer 可见时改为贴在它正上方（或上方空间不足时贴下方），
    /// 让提示始终出现在用户正在看的位置，而不是屏幕中央。
    private func place(anchor: DurnPanelAnchor, bottomInset: CGFloat) {
        let size = frame.size
        let composer = CandidatePanel.visibleComposerFrame
        let screen = composer.flatMap { frame -> NSRect? in
            NSScreen.screens.first {
                $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY))
            }?.visibleFrame
        } ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var origin: NSPoint
        if let composer, composer.width > 0, composer.height > 0 {
            let above = composer.maxY + 8
            let below = composer.minY - size.height - 8
            let y = above + size.height <= screen.maxY - 4 ? above : below
            origin = NSPoint(x: composer.midX - size.width / 2, y: y)
        } else {
            let defaultOrigin = NSPoint(
                x: screen.midX - size.width / 2,
                y: screen.minY + max(0, bottomInset)
            )
            if anchor == .screenCenter {
                origin = NSPoint(x: defaultOrigin.x, y: screen.midY - size.height / 2)
            } else {
                origin = DurnPanelPosition.shared.origin(
                    for: screen, defaultOrigin: defaultOrigin, panelSize: size)
            }
        }
        origin.x = min(max(origin.x, screen.minX + 4),
                       max(screen.minX + 4, screen.maxX - size.width - 4))
        origin.y = min(max(origin.y, screen.minY + 4),
                       max(screen.minY + 4, screen.maxY - size.height - 4))
        setFrameOrigin(origin)
    }
}
