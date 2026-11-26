// 从 readme 声明的原始设计图生成合规的 macOS 输入法图标资源。
//
// 素材来源（docs/readme.txt:18-20）：
//   /Users/zhyr/work/Durn/docs/启椟Durn.png        → 本机 $REPO/docs/启椟Durn.png
//   /Users/zhyr/work/Durn/docs/启椟Durn icon.png   → 本机 $REPO/docs/启椟Durn icon.png
// 两张都是 1536×1536 白底设计图（黑色卷轴 + 白色书法「启」字 + 右下 AI 水印），
// 直接塞给 HIToolbox 会按原始尺寸绘制、盖住菜单栏与输入源列表。
// 本脚本只做「裁出图标主体 → 缩放 → 去白底」，不重新绘制任何图形。
//
//   - DurnMenuIcon.pdf：18×18pt 单色模板。白色（含镂空的「启」字）转透明，
//     黑色主体按灰度转 alpha；系统菜单栏会按模板用前景色着色。
//   - Durn.icns / Durn.png：从大图裁切的原始配色版本，保留白底与白字。
//
// 方向修正（用户 2026-11-26 指出）：裁切出的图形必须再做一次垂直翻转 180°，
// 否则「启」字是倒立的。原因是 CGContext(data:) 的默认原点在左下角，而本脚本的
// Bitmap.bytes 以左上角为原点；image(from:) 直接 makeImage() 会把行序解释反，
// 净效果等于把设计图上下翻了一面。这里在像素层面显式翻回来，不做任何重绘。
//
// 用法：make-icons <output-dir> <docs-dir>
import AppKit
import CoreGraphics
import Foundation
import ImageIO

// MARK: - 像素工具

struct Bitmap {
    let width: Int
    let height: Int
    var bytes: [UInt8]   // RGBA, 非预乘，左上角为原点
}

func loadBitmap(_ url: URL) throws -> Bitmap {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw NSError(domain: "durn.icons", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "cannot read \(url.path)"])
    }
    let width = image.width
    let height = image.height
    let count = width * height * 4
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
    buffer.initialize(repeating: 0, count: count)
    defer { buffer.deallocate() }
    guard let context = CGContext(
        data: buffer, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else {
        throw NSError(domain: "durn.icons", code: 2, userInfo: [NSLocalizedDescriptionKey: "cannot create bitmap context"])
    }
    // 翻转到左上角原点，保证 bbox 与原图视觉坐标一致。
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return Bitmap(width: width, height: height,
                  bytes: Array(UnsafeBufferPointer(start: buffer, count: count)))
}

func image(from bitmap: Bitmap) -> CGImage {
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bitmap.bytes.count)
    bitmap.bytes.withUnsafeBufferPointer { source in
        buffer.initialize(from: source.baseAddress!, count: source.count)
    }
    // 脚本是一次性工具，CGImage 与 context 共享这块内存，故意不释放以便 makeImage() 后仍有效。
    let context = CGContext(
        data: buffer, width: bitmap.width, height: bitmap.height,
        bitsPerComponent: 8, bytesPerRow: bitmap.width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    return context.makeImage()!
}

/// 自动检测黑色卷轴主体的包围盒，并裁成正方形（含 8% 呼吸空间）。
/// 右下角的「豆包 AI 生成」水印区域被显式排除，避免把水印当成图标内容。
func croppedSubject(_ bitmap: Bitmap) -> Bitmap {
    var minX = bitmap.width, minY = bitmap.height, maxX = 0, maxY = 0
    for y in 0..<bitmap.height {
        for x in 0..<bitmap.width {
            if x > bitmap.width * 3 / 4 && y > bitmap.height * 17 / 20 { continue }
            let offset = (y * bitmap.width + x) * 4
            let r = Int(bitmap.bytes[offset])
            let g = Int(bitmap.bytes[offset + 1])
            let b = Int(bitmap.bytes[offset + 2])
            let luminance = (r * 2126 + g * 7152 + b * 722) / 10000
            if luminance < 90 {
                minX = min(minX, x); minY = min(minY, y)
                maxX = max(maxX, x); maxY = max(maxY, y)
            }
        }
    }
    guard maxX > minX, maxY > minY else {
        fatalError("[durn-icons] no dark subject found in design image")
    }
    let centerX = (minX + maxX) / 2
    let centerY = (minY + maxY) / 2
    let side = Int(ceil(Double(max(maxX - minX, maxY - minY)) * 1.08))
    var originX = centerX - side / 2
    var originY = centerY - side / 2
    originX = max(0, min(originX, bitmap.width - side))
    originY = max(0, min(originY, bitmap.height - side))

    var output = Bitmap(width: side, height: side, bytes: [UInt8](repeating: 255, count: side * side * 4))
    for y in 0..<side {
        let sourceRow = (originY + y) * bitmap.width
        let targetRow = y * side
        for x in 0..<side {
            let src = (sourceRow + originX + x) * 4
            let dst = (targetRow + x) * 4
            output.bytes[dst] = bitmap.bytes[src]
            output.bytes[dst + 1] = bitmap.bytes[src + 1]
            output.bytes[dst + 2] = bitmap.bytes[src + 2]
            output.bytes[dst + 3] = 255
        }
    }
    return output
}

/// 垂直翻转 180°（上下翻面）：在像素层面反转行序。
///
/// `image(from:)` 用 CGContext(data:) 把 bytes 包装成 CGImage；该上下文默认原点在
/// 左下角，会把「第 0 行」当成图像最底行，于是裁切结果整体上下颠倒（「启」字倒立、
/// 卷轴圆轴从右上/左下变成左上/右下）。提前把行序反转即可让最终资源与原设计图
/// 方向一致，白色「启」字正向可见。注意：改 CGContext 的 CTM 在这里无效，
/// 因为 makeImage() 只是打包已有像素，变换只影响后续 draw。
func flippedVertically(_ source: Bitmap) -> Bitmap {
    var output = source
    let rowBytes = source.width * 4
    for y in 0..<source.height {
        let src = (source.height - 1 - y) * rowBytes
        let dst = y * rowBytes
        for i in 0..<rowBytes {
            output.bytes[dst + i] = source.bytes[src + i]
        }
    }
    return output
}

/// 单色模板：白底与白色「启」字 → 透明，黑色主体 → 不透明，灰边 → 半透明（抗锯齿）。
/// 系统按 alpha 着色，因此颜色统一写黑；深浅菜单栏都能保持镂空字的可读性。
func templateBitmap(_ source: Bitmap) -> Bitmap {
    var output = source
    for offset in stride(from: 0, to: source.bytes.count, by: 4) {
        let r = Int(source.bytes[offset])
        let g = Int(source.bytes[offset + 1])
        let b = Int(source.bytes[offset + 2])
        let luminance = (r * 2126 + g * 7152 + b * 722) / 10000
        output.bytes[offset] = 0
        output.bytes[offset + 1] = 0
        output.bytes[offset + 2] = 0
        output.bytes[offset + 3] = UInt8(max(0, min(255, 255 - luminance)))
    }
    return output
}

func resized(_ source: CGImage, pixels: Int) -> CGImage {
    let context = CGContext(
        data: nil, width: pixels, height: pixels,
        bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.interpolationQuality = .high
    context.draw(source, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return context.makeImage()!
}

func writePNG(_ source: CGImage, pixels: Int, to url: URL) throws {
    let representation = NSBitmapImageRep(cgImage: resized(source, pixels: pixels))
    guard let data = representation.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "durn.icons", code: 3, userInfo: [NSLocalizedDescriptionKey: "png encode failed"])
    }
    try data.write(to: url)
}

func writeMenuPDF(_ template: CGImage, to url: URL) throws {
    var box = CGRect(x: 0, y: 0, width: 18, height: 18)
    guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else {
        throw NSError(domain: "durn.icons", code: 4, userInfo: [NSLocalizedDescriptionKey: "cannot create PDF context"])
    }
    // 不调用 context.clear()：PDF 后端会把 clear 写成整页实心矩形，
    // 又会把菜单栏 / 输入源列表盖成一块色板。PDF 页面默认透明。
    context.beginPDFPage(nil)
    // 10× 分辨率嵌入，18pt 显示时依然锐利。
    let retina = resized(template, pixels: 180)
    context.draw(retina, in: box)
    context.endPDFPage()
    context.closePDF()
}

// MARK: - 主流程

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write("usage: make-icons <output-dir> <docs-dir>\n".data(using: .utf8)!)
    exit(2)
}
let output = URL(fileURLWithPath: arguments[1], isDirectory: true)
let docs = URL(fileURLWithPath: arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

// 菜单模板取「icon」版（主体小、留白多）；app 图标取大图版（细节更清晰）。
// 两者都先裁切、再垂直翻转 180°，保证「启」字正向可见。
let menuDesign = try loadBitmap(docs.appendingPathComponent("启椟Durn icon.png"))
let appDesign = try loadBitmap(docs.appendingPathComponent("启椟Durn.png"))
let menuTemplate = image(from: templateBitmap(flippedVertically(croppedSubject(menuDesign))))
let appIcon = image(from: flippedVertically(croppedSubject(appDesign)))

try writeMenuPDF(menuTemplate, to: output.appendingPathComponent("DurnMenuIcon.pdf"))
try writePNG(appIcon, pixels: 32, to: output.appendingPathComponent("Durn.png"))

let iconset = output.appendingPathComponent("Durn.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png")
]
for (pixels, name) in sizes {
    try writePNG(appIcon, pixels: pixels, to: iconset.appendingPathComponent(name))
}
print("[durn-icons] cropped from readme design images -> template pdf + png/iconset at \(output.path)")
