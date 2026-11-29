import AppKit
import CoreGraphics
import Foundation

// K-040 品牌图标唯一真源。
//
// 素材（用户 2026-11-28 指定，取代 docs/readme.txt 里的两张旧设计稿）：
//   docs/黑色图标.png  → 浅色模式：黑色实心卷轴 + 镂空「启」字
//   docs/白色图标.png  → 深色模式：白色线条卷轴 + 白色「启」字
// 两张都由 scripts/make-icons.swift 裁主体 → 去白底 → 按主题着色，禁止用代码重画。
//
// 系统限制（如实说明）：HIToolbox 只从 Info.plist 的 tsInputMethodIconFileKey
// 读一个文件名，运行时无法按主题换文件；菜单栏模板 PDF 由 macOS 自动按明暗着色。
// 因此 Durn 自己窗口内的品牌图走这里的 DurnBrandImageView 真实切换，
// 菜单栏图标用浅色素材的 18×18pt 模板 PDF（系统自动染成黑 / 白）。

public enum DurnBrandIcon {
    public static let lightResourceName = "Durn-Brand-Light"
    public static let darkResourceName = "Durn-Brand-Dark"
    public static let menuIconName = "DurnMenuIcon"
    public static let menuIconDarkName = "DurnMenuIconDark"

    /// 装机后读 app bundle 的 Resources；开发 / 诊断二进制没有 bundle 资源，
    /// 回退到 DURN_PROJECT_ROOT/dist/icons 里同一份打包产物，绝不用占位图冒充。
    public static func url(forResource name: String, extension ext: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext),
           FileManager.default.fileExists(atPath: url.path) { return url }
        if let root = ProcessInfo.processInfo.environment["DURN_PROJECT_ROOT"] {
            let url = URL(fileURLWithPath: root)
                .appendingPathComponent("dist/icons/\(name).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    public static func image(isDark: Bool) -> NSImage? {
        let name = isDark ? darkResourceName : lightResourceName
        guard let url = url(forResource: name, extension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }

    public static func currentImage() -> NSImage? { image(isDark: DS.current.isDark) }

    /// 12×12 像素指纹：用来证明浅 / 深两套图真的是不同资源、UI 跟主题真的换了图，
    /// 而不是把同一张 PNG 复制两份改个名字。
    public static func fingerprint(_ image: NSImage?) -> String {
        guard let image,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: 12, height: 12,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return "" }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: 12, height: 12))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var out = ""
        for index in 0..<(12 * 12) {
            let offset = index * 4
            out += String(format: "%02x%02x%02x%02x",
                          pixels[offset], pixels[offset + 1],
                          pixels[offset + 2], pixels[offset + 3])
        }
        return out
    }
}

/// 跟随 AppearanceManager 的品牌图视图。主题变化广播后立刻换真实资源，
/// 不缓存 CGColor / NSImage 快照，避免深色模式里还留着浅色图。
public final class DurnBrandImageView: NSImageView {
    private var observer: NSObjectProtocol?
    /// 诊断用：强制指定主题，走的是与生产完全相同的 image(isDark:) 路径。
    public var forcedDark: Bool? { didSet { apply() } }

    public init(size: CGFloat = 96) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        imageScaling = .scaleProportionallyUpOrDown
        imageAlignment = .alignCenter
        wantsLayer = true
        setAccessibilityLabel("启椟 Durn 品牌图标")
        observer = NotificationCenter.default.addObserver(
            forName: AppearanceManager.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.apply() }
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    public func apply() {
        // 开发 / 诊断二进制没有 bundle 资源时，退回当前进程的真实应用图标，
        // 绝不显示空白占位，也绝不用代码重画的假 logo。
        image = DurnBrandIcon.image(isDark: forcedDark ?? DS.current.isDark)
            ?? NSApp.applicationIconImage
        needsDisplay = true
    }
}
