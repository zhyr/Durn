import AppKit
import ApplicationServices
import Foundation

// 「选中文字直译」与「框选抓屏 + OCR」在同一段文字上的真机对照：
// 前台必须有另一个应用（脚本里的选区测试窗口）选中一段文字。
// 两条路径都调用真实的系统翻译，耗时是读文字 / 抓屏 + OCR + 翻译的完整墙钟时间。

public struct DurnAXTranslationReport: Codable, Equatable {
    public var healthy: Bool
    public var axTrusted: Bool
    public var frontmostApp: String
    public var selectedText: String
    public var selectedChars: Int
    public var iterations: Int
    public var axP50Ms: Int
    public var axP95Ms: Int
    public var ocrP50Ms: Int
    public var ocrP95Ms: Int
    public var axTranslated: String
    public var ocrTranslated: String
    public var ocrTextMatched: Bool
    public var savedMsPerCall: Int
    public var savedPercent: Int
    public var regionLabel: String
    public var lastError: String

    static func failure(_ message: String, trusted: Bool, app: String,
                        selected: String = "") -> DurnAXTranslationReport {
        DurnAXTranslationReport(
            healthy: false, axTrusted: trusted, frontmostApp: app,
            selectedText: selected, selectedChars: selected.count, iterations: 0,
            axP50Ms: 0, axP95Ms: 0, ocrP50Ms: 0, ocrP95Ms: 0,
            axTranslated: "", ocrTranslated: "", ocrTextMatched: false,
            savedMsPerCall: 0, savedPercent: 0, regionLabel: "", lastError: message)
    }
}

public enum DurnAXTranslationDiagnostics {
    public static func probe(iterations: Int = 15) async -> DurnAXTranslationReport {
        let trusted = AXIsProcessTrusted()
        // 共享桌面上常有别的窗口抢焦点；DURN_DIAG_AX_PID 只给自动化把选区窗口钉成宿主。
        let forcedPID = ProcessInfo.processInfo.environment["DURN_DIAG_AX_PID"]
            .flatMap { pid_t($0) }
        let front = forcedPID.flatMap { NSRunningApplication(processIdentifier: $0) }
            ?? NSWorkspace.shared.frontmostApplication
        let appName = front?.localizedName ?? "unknown"
        guard trusted else {
            return .failure("没有辅助功能权限", trusted: false, app: appName)
        }
        guard let app = front, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return .failure("前台没有其它应用；请先打开选中文字的测试窗口", trusted: true, app: appName)
        }

        let firstRead = DurnAXSelectionProbe.read(frontmostPID: app.processIdentifier, trusted: true)
        guard case let .text(selected, _) = firstRead else {
            return .failure("前台应用没有选中文字：\(firstRead.note)", trusted: true, app: appName)
        }
        let text = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return .failure("前台应用的选中文字为空", trusted: true, app: appName)
        }

        // 抓屏取测试窗口本身（窗口抓取），避开共享桌面上其它窗口的遮挡；
        // OCR 与翻译仍是真实实现，比较的是「抓屏 + OCR + 翻译」的完整耗时。
        guard let windowNumber = windowNumber(pid: app.processIdentifier) else {
            return .failure("拿不到前台文字窗口", trusted: true, app: appName, selected: text)
        }
        let warmCapture = DurnWindowCapture.capture(windowNumber: Int(windowNumber), contentView: nil)
        guard let warmImage = warmCapture.image else {
            return .failure("抓屏预热失败", trusted: true, app: appName, selected: text)
        }
        let regionLabel = "窗口抓取 \(warmImage.width)×\(warmImage.height) 像素"

        // 两条路径各预热一次：吸收 Vision 首次编译，只比较稳定态。
        _ = await DurnTranslationProviders.appleTranslate(text)
        _ = DurnCaptureOCR.recognize(warmImage)

        var axTimes: [Int] = []
        var ocrTimes: [Int] = []
        var axTranslated = ""
        var ocrTranslated = ""
        var matched = true
        for index in 0..<max(3, iterations) {
            let axStart = Date()
            let read = DurnAXSelectionProbe.read(frontmostPID: app.processIdentifier, trusted: true)
            guard case let .text(axText, _) = read else {
                return .failure("第 \(index + 1) 次读取选中文字失败：\(read.note)",
                                trusted: true, app: appName, selected: text)
            }
            let axOutcome = await DurnTranslationProviders.appleTranslate(axText)
            axTimes.append(Int(Date().timeIntervalSince(axStart) * 1000))
            if index == 0 { axTranslated = axOutcome.translated }

            let ocrStart = Date()
            let capture = DurnWindowCapture.capture(windowNumber: Int(windowNumber), contentView: nil)
            let ocrText = capture.image.map { DurnCaptureOCR.recognize($0).text } ?? ""
            let ocrOutcome = await DurnTranslationProviders.appleTranslate(ocrText)
            ocrTimes.append(Int(Date().timeIntervalSince(ocrStart) * 1000))
            if index == 0 {
                ocrTranslated = ocrOutcome.translated
                matched = normalized(ocrText).contains(normalized(text))
            }
        }

        let axP50 = percentile(axTimes, 0.5)
        let axP95 = percentile(axTimes, 0.95)
        let ocrP50 = percentile(ocrTimes, 0.5)
        let ocrP95 = percentile(ocrTimes, 0.95)
        let saved = max(0, ocrP50 - axP50)
        let percent = ocrP50 > 0 ? Int((Double(saved) / Double(ocrP50) * 100).rounded()) : 0
        let healthy = axP50 > 0 && ocrP50 > 0 && !axTranslated.isEmpty && !ocrTranslated.isEmpty

        return DurnAXTranslationReport(
            healthy: healthy, axTrusted: true, frontmostApp: appName,
            selectedText: text, selectedChars: text.count, iterations: axTimes.count,
            axP50Ms: axP50, axP95Ms: axP95, ocrP50Ms: ocrP50, ocrP95Ms: ocrP95,
            axTranslated: axTranslated, ocrTranslated: ocrTranslated,
            ocrTextMatched: matched, savedMsPerCall: saved, savedPercent: percent,
            regionLabel: regionLabel, lastError: healthy ? "" : "有一步没有拿到结果")
    }

    // MARK: - 窗口抓取

    /// 抓测试窗口本身的编号：共享桌面上其它窗口可能盖住它，按窗口抓取更稳。
    /// 同一个进程可能有多个窗口（含辅助小窗），取面积最大的那个。
    private static func windowNumber(pid: pid_t) -> CGWindowID? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        var best: (number: CGWindowID, area: Double)?
        for entry in list {
            guard (entry[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  let number = entry[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any] else { continue }
            let width = bounds["Width"] as? Double ?? 0
            let height = bounds["Height"] as? Double ?? 0
            let area = width * height
            if area > (best?.area ?? 0) { best = (number, area) }
        }
        return best?.number
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .lowercased()
    }

    private static func percentile(_ values: [Int], _ p: Double) -> Int {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[index]
    }
}
