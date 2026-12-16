import AppKit
import DurnProtocol

/// 启椟 Durn 设计系统（Design System / DS）。
///
/// 唯一允许出现原始色值的地方在本文件；其余 UI 代码只消费语义 token。
/// 色板来自产品规范：科技蓝 #165DFF、蒂芙尼蓝 #0ABAB5 / #81D8D0、灰 #F3F3F3、
/// 深色 #10141C / #1A1F2B、浅色 #FFFFFF / #F7F8FA、警告橙红。
///
/// 关键实现约束（来自 ui-ux-pro-max pro-rules §Light/Dark Mode Contrast）：
/// 1. 深色主题使用**提亮 / 降饱和**的品牌变体，而不是把浅色反转；
/// 2. 正文与背景对比 >= 4.5:1，非文本边界 / 焦点环 >= 3:1，双主题分别校验；
/// 3. layer 的 CGColor 是 NSColor 的**快照**，主题变化必须重设，不能依赖动态色自动刷新；
/// 4. 强制浅色 / 深色时同步设置 NSApp.appearance，让原生控件与自绘面板保持一致。
public enum DS {

    // MARK: - 原始色板

    public enum Palette {
        public static func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
            NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        }

        // 产品指定的基准色
        public static let brand = color(0x165DFF)        // 科技蓝
        public static let teal = color(0x0ABAB5)         // 蒂芙尼蓝（深）
        public static let tealLight = color(0x81D8D0)    // 蒂芙尼蓝（浅）
        public static let neutral = color(0xF3F3F3)      // 灰
        public static let ink = color(0x10141C)          // 深色·底
        public static let inkElevated = color(0x1A1F2B)  // 深色·面
        public static let white = color(0xFFFFFF)        // 浅色·面
        public static let paper = color(0xF7F8FA)        // 浅色·底
        // 橙红警告：在白底与警告浅底上都需 >= 4.5:1，故比原派生色略深。
        public static let warning = color(0xC2300A)
        // 录音 / 成功属于状态语义，不是品牌色：录音沿用红，成功用绿。
        // 两者都取双主题各自达标的变体，避免深色下红点发黑、绿点发荧光。
        public static let recording = color(0xD92D20)
        public static let recordingDark = color(0xFF6B6B)
        public static let success = color(0x067647)
        public static let successDark = color(0x4ED8A0)

        // 为保证 WCAG 达标而从基准色派生的语义变体，仅在本文件内使用
        public static let textSecondaryLight = color(0x4A5262)
        public static let textTertiaryLight = color(0x667085)
        public static let borderLight = color(0xD8DCE5)
        public static let borderStrongLight = color(0x7F8795)
        public static let brandSubtleLight = color(0xE9F0FF)
        public static let tealSubtleLight = color(0xE3F7F6)
        public static let tealTextLight = color(0x0A7C78)
        // #0ABAB5 在白底只有 2.41:1，承载信息的波形 / 指示需 >= 3:1；
        // 浅色主题取加深变体，文字仍用对比度更高的 tealTextLight。
        public static let tealGraphicLight = color(0x0A8F8A)
        public static let warningSubtleLight = color(0xFDEDE7)

        public static let brandDark = color(0x6E9BFF)     // 深色主题的品牌提亮变体
        public static let warningDark = color(0xFF8A5C)   // 深色主题的橙红提亮变体
        public static let surfaceDark = color(0x232A38)
        public static let borderDark = color(0x394152)
        public static let borderStrongDark = color(0x8A93A6)
        public static let textSecondaryDark = color(0xC7CDD9)
        public static let textTertiaryDark = color(0x9AA3B2)
        public static let brandSubtleDark = color(0x25314F)
        public static let tealSubtleDark = color(0x173A3B)
        public static let warningSubtleDark = color(0x3B2119)
    }

    /// 截图标注与框选叠层的固定墨色。
    /// 这些颜色画在**任意屏幕截图**之上，并随 PNG 一起导出；若跟随用户主题，
    /// 同一张图在浅色 / 深色偏好下会导出成两种颜色。因此固定取品牌原色，
    /// 但仍由本文件统一定义，不在 UI 代码里散落色值。
    public enum ExportInk {
        public static let stroke = Palette.brand
        public static let highlight = Palette.teal.withAlphaComponent(0.28)
        public static let labelText = Palette.brand
        public static let labelBackground = NSColor.white.withAlphaComponent(0.85)
        public static let outline = NSColor.white
        public static let scrim = NSColor.black.withAlphaComponent(0.28)
        public static let hintText = NSColor.white
    }

    // MARK: - 语义主题

    public struct Theme {
        public let isDark: Bool
        public let window: NSColor        // 窗口 / 面板主底
        public let surface: NSColor       // 卡片 / 详情区
        public let surfaceAlt: NSColor    // 次级面 / 斑马纹
        public let border: NSColor        // 分组线（低对比）
        public let borderStrong: NSColor  // 控件边界 / 焦点（>= 3:1）
        public let text: NSColor          // 主文本
        public let textSecondary: NSColor // 次要文本
        public let textTertiary: NSColor  // 辅助文本
        public let brand: NSColor         // 品牌主色（选中 / 强调）
        public let onBrand: NSColor       // 品牌底上的文字
        public let brandSubtle: NSColor   // 选中行底色
        public let teal: NSColor          // 蒂芙尼强调（图形 / 指示）
        public let tealText: NSColor      // 蒂芙尼强调（文字，达 4.5:1）
        public let tealSubtle: NSColor
        public let warning: NSColor       // 橙红警告（文字 / 图标）
        public let onWarning: NSColor
        public let warningSubtle: NSColor // 破坏性操作提示底
        public let recording: NSColor     // 录音中状态点 / 波形
        public let success: NSColor       // 成功 / 已连接的图形指示
        public let scrim: NSColor         // 覆盖层遮罩（连接码页等）
        public let focusRing: NSColor

        /// 供单测与运行时自检：所有必须达标的正文 / 非文本配对。
        /// 双主题分别校验，且覆盖次级面、三种语义浅底、图形色与边界色；
        /// 分组线只需可见（>= 1.2:1），不承载信息。
        public var contrastPairs: [(name: String, foreground: NSColor, background: NSColor, minimum: CGFloat)] {
            [
                ("主文本 / 窗口", text, window, 4.5),
                ("主文本 / 卡片", text, surface, 4.5),
                ("主文本 / 次级面", text, surfaceAlt, 4.5),
                ("次要文本 / 窗口", textSecondary, window, 4.5),
                ("次要文本 / 卡片", textSecondary, surface, 4.5),
                ("次要文本 / 次级面", textSecondary, surfaceAlt, 4.5),
                ("辅助文本 / 窗口", textTertiary, window, 4.5),
                ("辅助文本 / 卡片", textTertiary, surface, 4.5),
                ("辅助文本 / 次级面", textTertiary, surfaceAlt, 4.5),
                ("文本 / 选中底", text, brandSubtle, 4.5),
                ("文本 / 青色底", text, tealSubtle, 4.5),
                ("文本 / 警告底", text, warningSubtle, 4.5),
                ("品牌底文字", onBrand, brand, 4.5),
                ("警告底文字", onWarning, warning, 4.5),
                ("英文扩展文字 / 卡片", tealText, surface, 4.5),
                ("英文扩展文字 / 青色底", tealText, tealSubtle, 4.5),
                ("警告文字 / 窗口", warning, window, 4.5),
                ("警告文字 / 卡片", warning, surface, 4.5),
                ("警告文字 / 警告底", warning, warningSubtle, 4.5),
                ("录音状态 / 窗口", recording, window, 4.5),
                ("录音状态 / 卡片", recording, surface, 4.5),
                ("成功状态 / 窗口", success, window, 4.5),
                ("成功状态 / 卡片", success, surface, 4.5),
                ("青色图形 / 窗口", teal, window, 3.0),
                ("青色图形 / 卡片", teal, surface, 3.0),
                ("青色图形 / 次级面", teal, surfaceAlt, 3.0),
                ("焦点环 / 窗口", focusRing, window, 3.0),
                ("焦点环 / 卡片", focusRing, surface, 3.0),
                ("控件边界 / 窗口", borderStrong, window, 3.0),
                ("控件边界 / 次级面", borderStrong, surfaceAlt, 3.0),
                ("分组线 / 窗口", border, window, 1.2)
            ]
        }
    }

    public static func theme(for mode: DurnAppearanceMode, systemIsDark: Bool = DS.systemIsDark) -> Theme {
        let dark = mode == .dark || (mode == .system && systemIsDark)
        return dark ? darkTheme : lightTheme
    }

    public static let lightTheme = Theme(
        isDark: false,
        window: Palette.white,
        surface: Palette.white,
        surfaceAlt: Palette.paper,
        border: Palette.borderLight,
        borderStrong: Palette.borderStrongLight,
        text: Palette.ink,
        textSecondary: Palette.textSecondaryLight,
        textTertiary: Palette.textTertiaryLight,
        brand: Palette.brand,
        onBrand: Palette.white,
        brandSubtle: Palette.brandSubtleLight,
        teal: Palette.tealGraphicLight,
        tealText: Palette.tealTextLight,
        tealSubtle: Palette.tealSubtleLight,
        warning: Palette.warning,
        onWarning: Palette.white,
        warningSubtle: Palette.warningSubtleLight,
        recording: Palette.recording,
        success: Palette.success,
        scrim: Palette.ink.withAlphaComponent(0.32),
        focusRing: Palette.brand
    )

    public static let darkTheme = Theme(
        isDark: true,
        window: Palette.ink,
        surface: Palette.inkElevated,
        surfaceAlt: Palette.surfaceDark,
        border: Palette.borderDark,
        borderStrong: Palette.borderStrongDark,
        text: Palette.paper,
        textSecondary: Palette.textSecondaryDark,
        textTertiary: Palette.textTertiaryDark,
        brand: Palette.brandDark,
        onBrand: Palette.ink,
        brandSubtle: Palette.brandSubtleDark,
        teal: Palette.tealLight,
        tealText: Palette.tealLight,
        tealSubtle: Palette.tealSubtleDark,
        warning: Palette.warningDark,
        onWarning: Palette.ink,
        warningSubtle: Palette.warningSubtleDark,
        recording: Palette.recordingDark,
        success: Palette.successDark,
        scrim: Palette.ink.withAlphaComponent(0.62),
        focusRing: Palette.tealLight
    )

    /// 当前主题（唯一入口，UI 不得自行判断明暗）。
    public static var current: Theme { AppearanceManager.shared.theme }

    /// 系统外观判断：优先用本进程 effectiveAppearance，命令行 / 测试环境回退到 AppleInterfaceStyle。
    public static var systemIsDark: Bool {
        if let appearance = NSApp?.effectiveAppearance {
            return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    // MARK: - 对比度（WCAG 2.1 相对亮度）

    public static func contrastRatio(_ foreground: NSColor, against background: NSColor) -> CGFloat {
        let a = relativeLuminance(foreground)
        let b = relativeLuminance(background)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private static func relativeLuminance(_ color: NSColor) -> CGFloat {
        guard let rgb = color.usingColorSpace(NSColorSpace.sRGB) else { return 0 }
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent)
            + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
    }

    // MARK: - 排版 / 间距 / 圆角 / 动效

    public enum Font {
        /// macOS 无 iOS 式全局 Dynamic Type；以「正文首选字号 / 13」为可解释基准，
        /// 并保留 ≥11pt 下限（技能规则：正文不得小于 12px，辅助文字不低于 11pt）。
        public static let minimum: CGFloat = 11

        public static var scaleFactor: CGFloat {
            let preferred = NSFont.preferredFont(forTextStyle: .body, options: [:]).pointSize
            return min(max(preferred / 13, 1), 1.5)
        }

        public static func scaled(_ base: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
            NSFont.systemFont(ofSize: max(minimum, base * scaleFactor), weight: weight)
        }

        public static func digits(_ base: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
            NSFont.monospacedDigitSystemFont(ofSize: max(minimum, base * scaleFactor), weight: weight)
        }

        public static func bold(_ base: CGFloat) -> NSFont { scaled(base, weight: .bold) }
    }

    public enum Space {
        public static let xxs: CGFloat = 2
        public static let xs: CGFloat = 4
        public static let sm: CGFloat = 6
        public static let md: CGFloat = 10
        public static let lg: CGFloat = 16
        public static let xl: CGFloat = 20
        public static let rowHeight: CGFloat = 30
        public static let controlHeight: CGFloat = 24
        public static let minTouchTarget: CGFloat = 28
    }

    public enum Radius {
        public static let small: CGFloat = 5
        public static let medium: CGFloat = 8
        public static let large: CGFloat = 10
    }

    public enum Motion {
        public static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        public static var duration: TimeInterval { reduce ? 0 : 0.15 }
    }

    // MARK: - 独立窗口的主题角色

    /// 独立窗口用 `identifier` 声明语义角色，主题切换时由 `applyTheme(_:to:)` 统一重刷。
    /// 不在 UI 代码里缓存 NSColor 快照是硬约束：CGColor 一旦写进 layer 就不会跟随
    /// NSApp.appearance 自动变化，深浅色切换后会留下「旧底色 + 新控件」的撕裂。
    public enum Role {
        public static let text = NSUserInterfaceItemIdentifier("durn.role.text")
        public static let secondary = NSUserInterfaceItemIdentifier("durn.role.secondary")
        public static let brand = NSUserInterfaceItemIdentifier("durn.role.brand")
        public static let warning = NSUserInterfaceItemIdentifier("durn.role.warning")
    }

    public static func walk(_ root: NSView, _ visit: (NSView) -> Void) {
        visit(root)
        for subview in root.subviews { walk(subview, visit) }
    }

    /// 给独立窗口统一上色：窗口底、按 role 标注的文本、文本输入区与表格。
    public static func applyTheme(_ theme: Theme, to root: NSView, window: NSWindow? = nil) {
        window?.backgroundColor = theme.window
        root.layer?.backgroundColor = theme.window.cgColor
        walk(root) { view in
            if let role = view.identifier {
                if let field = view as? NSTextField {
                    switch role {
                    case Role.text: field.textColor = theme.text
                    case Role.secondary: field.textColor = theme.textSecondary
                    case Role.brand: field.textColor = theme.brand
                    case Role.warning: field.textColor = theme.warning
                    default: break
                    }
                }
                // 复选框 / 开关的强调色默认取系统强调色，会和品牌蓝出现两种蓝。
                if let button = view as? NSButton, role == Role.brand {
                    button.contentTintColor = theme.brand
                }
            }
            if let text = view as? NSTextView {
                text.textColor = theme.text
                text.backgroundColor = theme.surface
                if let scroll = text.enclosingScrollView {
                    scroll.wantsLayer = true
                    scroll.backgroundColor = theme.surface
                    scroll.layer?.borderColor = theme.border.cgColor
                }
            }
            if let table = view as? NSTableView {
                table.backgroundColor = theme.surfaceAlt
                table.reloadData()
            }
        }
    }
}

// MARK: - 外观状态

/// 三态外观的唯一状态源：读设置、跟随系统主题变化、广播刷新、同步 NSApp.appearance。
/// 输入法进程独立，设置 NSApp.appearance 只影响本进程的候选面板与偏好设置窗口。
public final class AppearanceManager {
    public static let shared = AppearanceManager()
    public static let didChangeNotification = Notification.Name("com.durn.appearance.didChange")

    private let store = DurnSettingsStore()
    private var observers: [NSObjectProtocol] = []
    private var lastStamp = ""
    public private(set) var theme: DS.Theme
    public private(set) var mode: DurnAppearanceMode

    private init() {
        let initialMode = DurnSettingsStore().load().appearanceMode
        self.mode = initialMode
        self.theme = DS.theme(for: initialMode)
        observers.append(NotificationCenter.default.addObserver(
            forName: DurnSettingsStore.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refresh() })
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in self?.refresh() })
    }

    /// 重新解析主题、同步原生控件外观，并通知所有已挂载视图重绘 layer 颜色。
    public func refresh() {
        // 诊断截图可在不写用户设置的前提下强制浅色 / 深色，验证双主题布局。
        let envMode = ProcessInfo.processInfo.environment["DURN_DIAG_APPEARANCE"]
        let nextMode: DurnAppearanceMode
        switch envMode {
        case "dark": nextMode = .dark
        case "light": nextMode = .light
        default: nextMode = store.load().appearanceMode
        }
        let dark = nextMode == .dark || (nextMode == .system && DS.systemIsDark)
        let stamp = "\(nextMode.rawValue)|\(dark)"
        mode = nextMode
        theme = DS.theme(for: nextMode)

        // 系统控件（NSPopUpButton / NSButton / NSTableView / NSAlert）必须同主题，
        // 否则强制深色时会出现「面板深色 + 控件浅色」的撕裂。
        let appearance: NSAppearance? = {
            switch nextMode {
            case .system: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
            }
        }()
        let currentName = NSApp?.appearance?.name
        let targetName = appearance?.name
        if currentName != targetName { NSApp?.appearance = appearance }

        // 去重：系统外观通知与设置变更可能连续到达，避免同一主题反复重绘。
        guard stamp != lastStamp else { return }
        lastStamp = stamp
        NotificationCenter.default.post(name: AppearanceManager.didChangeNotification, object: nil)
    }
}

// MARK: - 主题化视图基类

/// 统一处理三件事：注入主题色、监听主题变更、系统外观变化时重设 CGColor 快照。
class DSView: NSView {
    var themeStyle: ((DS.Theme) -> Void)?
    private var observer: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        observer = NotificationCenter.default.addObserver(
            forName: AppearanceManager.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.applyTheme() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let observer = observer { NotificationCenter.default.removeObserver(observer) }
    }

    func applyTheme() {
        themeStyle?(DS.current)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // 跟随系统时，NSApp.appearance 为 nil，系统主题变化只会走这里。
        // 先让管理器重算缓存，再重绘，避免使用上一套颜色。
        if AppearanceManager.shared.mode == .system {
            AppearanceManager.shared.refresh()
            applyTheme()
        }
    }
}
