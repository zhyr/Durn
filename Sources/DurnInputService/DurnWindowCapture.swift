import AppKit
import CoreGraphics

/// 窗口截图取图的唯一真源。
///
/// 两种失败形态都会产出「看起来像证据、其实什么都没有」的白图：
/// ① 窗口被别的 App 遮住时，`CGWindowListCreateImage` 返回尺寸正确但 alpha 全 0 的
///    backing store；② 视图尚未刷新时返回一整块纯色。
/// 因此取图必须做像素级空白判定，空白时改走真实视图层 `cacheDisplay` 重绘
/// （不是 mock、不是画个占位框），并把最终来源写进诊断报告。
/// 来源只有三种可用值：`window-server` / `view-cache`；`blank` / `none` 视为取证失败。
public enum DurnWindowCapture {
    public struct Capture {
        public let image: CGImage?
        /// "window-server" | "view-cache" | "blank" | "none"
        public let source: String
        /// WindowServer 是否真的注册了这个窗口：只看能否按窗口号取到图，与像素内容无关。
        public let windowMapped: Bool

        public var isUsable: Bool {
            image != nil && (source == "window-server" || source == "view-cache")
        }
    }

    public static func capture(windowNumber: Int, contentView: NSView?) -> Capture {
        let serverImage = CGWindowListCreateImage(
            .null, .optionIncludingWindow, CGWindowID(windowNumber), []
        )
        let mapped = serverImage != nil
        if let image = serverImage, !isBlank(image) {
            return Capture(image: image, source: "window-server", windowMapped: mapped)
        }
        if let view = contentView,
           view.bounds.width > 1, view.bounds.height > 1,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            if let image = rep.cgImage, !isBlank(image) {
                return Capture(image: image, source: "view-cache", windowMapped: mapped)
            }
        }
        return Capture(
            image: serverImage,
            source: serverImage == nil ? "none" : "blank",
            windowMapped: mapped
        )
    }

    /// 采样网格判定：全透明、纯色、或几乎无可见像素都算空白。
    /// 用 `bytesPerRow` 而不是 `width * 4`，避免 CGContext 行对齐 padding 造成错位。
    public static func isBlank(_ image: CGImage) -> Bool {
        let width = image.width
        let height = image.height
        guard width > 1, height > 1 else { return true }
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = context.data else { return true }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let stride = context.bytesPerRow / 4
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var visible = 0
        var samples = 0
        var first: (UInt8, UInt8, UInt8, UInt8)?
        var varied = false
        for row in 0..<12 {
            for column in 0..<12 {
                let x = min(width - 1, (column * 2 + 1) * width / 24)
                let y = min(height - 1, (row * 2 + 1) * height / 24)
                let offset = (y * stride + x) * 4
                let r = pixels[offset]
                let g = pixels[offset + 1]
                let b = pixels[offset + 2]
                let a = pixels[offset + 3]
                samples += 1
                if a > 8 { visible += 1 }
                if let head = first {
                    if head.0 != r || head.1 != g || head.2 != b || head.3 != a { varied = true }
                } else {
                    first = (r, g, b, a)
                }
            }
        }
        guard samples > 0 else { return true }
        // 全透明 / 整块纯色 / 可见像素不足 2% 都不是有效视觉证据。
        return visible == 0 || !varied || visible * 50 < samples
    }

    @discardableResult
    public static func writePNG(_ image: CGImage?, to path: String) -> Bool {
        guard let image else { return false }
        // WindowServer 返回的 CGImage 可能带非常规像素格式；直接交给 ImageIO 编码
        // 在部分系统上会在 PNGWritePlugin 里触发 SIGBUS（实测 macOS 27.3）。
        // 先重绘到标准 8bit RGBA 位图再编码：内容仍是真实窗口像素，只是换了安全的容器。
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let context = CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let converted = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: converted)
                .representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
    }
}
