import AppKit
import CoreGraphics
import Foundation

// K-040 图标自检：用户指定 docs/黑色图标.png → 浅色、docs/白色图标.png → 深色。
// 逐项验证「两张源图真的进包」「浅深两套资源真的不同」「深色那套真的是白色前景」
// 「18×18pt 菜单模板合规」「关于页真的按主题换图」，并产出真窗口截图。
// 不做任何重绘，也不把「文件存在」当成「界面上真的换了」。

public struct DurnIconDiagnosticsReport: Codable, Equatable {
    public var lightSourcePath: String
    public var darkSourcePath: String
    public var lightSourceBytes: Int64
    public var darkSourceBytes: Int64
    public var lightSourceSize: String
    public var darkSourceSize: String

    public var menuIconBytes: Int64
    public var menuIconDarkBytes: Int64
    public var menuIconPointSize: String
    public var menuIconsDiffer: Bool

    public var brandLightBytes: Int64
    public var brandDarkBytes: Int64
    public var brandLightFingerprint: String
    public var brandDarkFingerprint: String
    public var brandImagesDiffer: Bool
    public var brandLightMeanLuma: Int
    public var brandDarkMeanLuma: Int
    public var darkBrandIsLighter: Bool

    public var icnsBytes: Int64
    public var pngPreviewBytes: Int64
    public var aboutBrandVisible: Bool
    public var aboutBrandFollowsTheme: Bool
    public var aboutBrandSwitchesWithTheme: Bool
    public var aboutMentionsBothSources: Bool
    public var windowMapped: Bool
    public var screenshotSource: String
    public var screenshotUsable: Bool
    public var screenshotBytes: Int64
    public var healthy: Bool
}

public enum DurnIconDiagnostics {
    @MainActor
    public static func probe(screenshotPath: String? = nil) async -> DurnIconDiagnosticsReport {
        let root = ProcessInfo.processInfo.environment["DURN_PROJECT_ROOT"] ?? ""
        let lightSource = root + "/docs/黑色图标.png"
        let darkSource = root + "/docs/白色图标.png"
        let lightSize = imageSize(lightSource)
        let darkSize = imageSize(darkSource)

        func bytes(_ name: String, _ ext: String) -> Int64 {
            guard let url = DurnBrandIcon.url(forResource: name, extension: ext) else { return 0 }
            return fileSize(url.path)
        }
        let menuBytes = bytes(DurnBrandIcon.menuIconName, "pdf")
        let menuDarkBytes = bytes(DurnBrandIcon.menuIconDarkName, "pdf")
        let brandLightBytes = bytes(DurnBrandIcon.lightResourceName, "png")
        let brandDarkBytes = bytes(DurnBrandIcon.darkResourceName, "png")
        let icnsBytes = bytes("Durn", "icns")
        let previewBytes = bytes("Durn", "png")

        var menuPointSize = "none"
        if let url = DurnBrandIcon.url(forResource: DurnBrandIcon.menuIconName, extension: "pdf"),
           let document = CGPDFDocument(url as CFURL),
           let page = document.page(at: 1) {
            let box = page.getBoxRect(.mediaBox)
            menuPointSize = "\(Int(box.width))x\(Int(box.height))pt"
        }
        // 两套模板必须真的来自不同设计稿：直接比较 PDF 字节，避免「改名同一份」蒙混。
        var menuIconsDiffer = false
        if let a = DurnBrandIcon.url(forResource: DurnBrandIcon.menuIconName, extension: "pdf"),
           let b = DurnBrandIcon.url(forResource: DurnBrandIcon.menuIconDarkName, extension: "pdf"),
           let da = try? Data(contentsOf: a), let db = try? Data(contentsOf: b) {
            menuIconsDiffer = da != db && !da.isEmpty && !db.isEmpty
        }

        let lightImage = DurnBrandIcon.image(isDark: false)
        let darkImage = DurnBrandIcon.image(isDark: true)
        let lightFP = DurnBrandIcon.fingerprint(lightImage)
        let darkFP = DurnBrandIcon.fingerprint(darkImage)
        let lightLuma = meanLuma(lightFP)
        let darkLuma = meanLuma(darkFP)

        let window = DurnSettingsWindowController.shared
        window.show(tab: .about)
        try? await Task.sleep(nanoseconds: 450_000_000)
        let state = window.stateForDiagnostics()

        var screenshotSource = "none"
        var screenshotUsable = false
        var screenshotBytes: Int64 = 0
        var windowMapped = state.windowMapped
        if let path = screenshotPath {
            let shot = DurnWindowCapture.capture(windowNumber: state.windowNumber,
                                                contentView: window.window?.contentView)
            windowMapped = shot.windowMapped
            screenshotSource = shot.source
            screenshotUsable = shot.isUsable
            if shot.isUsable {
                _ = DurnWindowCapture.writePNG(shot.image, to: path)
                screenshotBytes = fileSize(path)
            }
        }

        let report = DurnIconDiagnosticsReport(
            lightSourcePath: lightSource,
            darkSourcePath: darkSource,
            lightSourceBytes: fileSize(lightSource),
            darkSourceBytes: fileSize(darkSource),
            lightSourceSize: lightSize,
            darkSourceSize: darkSize,
            menuIconBytes: menuBytes,
            menuIconDarkBytes: menuDarkBytes,
            menuIconPointSize: menuPointSize,
            menuIconsDiffer: menuIconsDiffer,
            brandLightBytes: brandLightBytes,
            brandDarkBytes: brandDarkBytes,
            brandLightFingerprint: lightFP,
            brandDarkFingerprint: darkFP,
            brandImagesDiffer: !lightFP.isEmpty && !darkFP.isEmpty && lightFP != darkFP,
            brandLightMeanLuma: lightLuma,
            brandDarkMeanLuma: darkLuma,
            darkBrandIsLighter: darkLuma > lightLuma + 60,
            icnsBytes: icnsBytes,
            pngPreviewBytes: previewBytes,
            aboutBrandVisible: state.brandVisible,
            aboutBrandFollowsTheme: state.brandFollowsTheme,
            aboutBrandSwitchesWithTheme: state.brandSwitchesWithTheme,
            aboutMentionsBothSources: state.aboutIconNoteText.contains("黑色图标")
                && state.aboutIconNoteText.contains("白色图标"),
            windowMapped: windowMapped,
            screenshotSource: screenshotSource,
            screenshotUsable: screenshotUsable,
            screenshotBytes: screenshotBytes,
            healthy: false)
        var result = report
        result.healthy = report.lightSourceBytes > 0 && report.darkSourceBytes > 0
            && lightSize == "1536x1536" && darkSize == "1536x1536"
            && menuBytes > 0 && menuDarkBytes > 0 && menuPointSize == "18x18pt"
            && menuIconsDiffer
            && brandLightBytes > 0 && brandDarkBytes > 0
            && report.brandImagesDiffer && report.darkBrandIsLighter
            && icnsBytes > 0 && previewBytes > 0
            && report.aboutBrandVisible && report.aboutBrandFollowsTheme
            && report.aboutBrandSwitchesWithTheme && report.aboutMentionsBothSources
            && windowMapped && screenshotUsable && screenshotBytes > 2_048
        return result
    }

    private static func fileSize(_ path: String) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let value = attributes[.size] as? NSNumber else { return 0 }
        return value.int64Value
    }

    private static func imageSize(_ path: String) -> String {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int else { return "none" }
        return "\(width)x\(height)"
    }

    /// 指纹里每个像素是 8 个十六进制字符 RRGGBBAA。
    /// CGContext 是 premultipliedLast：半透明边缘的 RGB 已被 alpha 压暗，
    /// 直接求均值会把「白色前景」误判成灰（实测 132）。这里按 alpha 反预乘还原
    /// 真实前景色，只统计可见像素，再求亮度。
    private static func meanLuma(_ fingerprint: String) -> Int {
        let chars = Array(fingerprint)
        guard chars.count >= 8 else { return 0 }
        var sum = 0
        var count = 0
        for index in stride(from: 0, to: chars.count, by: 8) {
            guard index + 7 < chars.count,
                  let r = byte(chars, index), let g = byte(chars, index + 2),
                  let b = byte(chars, index + 4), let a = byte(chars, index + 6),
                  a > 64 else { continue }
            let scale = 255.0 / Double(max(1, Int(a)))
            let ur = min(255, Int(Double(r) * scale))
            let ug = min(255, Int(Double(g) * scale))
            let ub = min(255, Int(Double(b) * scale))
            sum += (ur * 2126 + ug * 7152 + ub * 722) / 10000
            count += 1
        }
        return count == 0 ? 0 : sum / count
    }

    private static func byte(_ chars: [Character], _ index: Int) -> UInt8? {
        UInt8(String(chars[index]) + String(chars[index + 1]), radix: 16)
    }
}
