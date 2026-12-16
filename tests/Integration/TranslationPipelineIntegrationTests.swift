import AppKit
import CoreGraphics
import Foundation
import DurnInputService
import DurnProtocol

// 2026-12 截图翻译方向的真实链路集成回归：
//   ① 真实 Vision OCR：英文 / 中文 / 空白三种图；
//   ② 真实系统翻译可用性查询与诚实结果（语言包缺失不伪装成功）；
//   ③ 真实 helper：输入 PNG + 框选矩形 → 只 OCR 框住区域，并真实落盘 PNG。

private func pipelineRunAsync(timeout: TimeInterval = 20,
                              _ body: @escaping () async -> Void) throws {
    var finished = false
    Task {
        await body()
        finished = true
    }
    let deadline = Date().addingTimeInterval(timeout)
    while !finished && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    try expect(finished, "异步链路未在 \(timeout)s 内完成")
}

private func pipelineTextImage(_ text: String, width: Int, height: Int) -> CGImage? {
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    (text as NSString).draw(at: CGPoint(x: 40, y: max(40, height / 2 - 20)),
                            withAttributes: [.font: NSFont.boldSystemFont(ofSize: 42),
                                             .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()
}

private func pipelineRegionImage() -> CGImage? {
    guard let context = CGContext(
        data: nil, width: 1200, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 1200, height: 600))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    ("LEFT AREA" as NSString).draw(at: CGPoint(x: 60, y: 260), withAttributes: [
        .font: NSFont.boldSystemFont(ofSize: 48), .foregroundColor: NSColor.black])
    ("RIGHT AREA" as NSString).draw(at: CGPoint(x: 760, y: 260), withAttributes: [
        .font: NSFont.boldSystemFont(ofSize: 48), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()
}

let translationPipelineIntegrationSuite = TestSuite(name: "Integration.TranslationPipeline", cases: [
    TestCase(name: "vision_ocr_handles_english_chinese_and_blank") {
        guard let english = pipelineTextImage("Screenshot translation works", width: 1000, height: 220),
              let chinese = pipelineTextImage("截图翻译应当识别中文", width: 900, height: 220),
              let blank = pipelineTextImage("", width: 600, height: 220) else {
            throw AssertionFailure(message: "测试图生成失败", file: #filePath, line: #line)
        }
        let englishResult = DurnCaptureOCR.recognize(english)
        try expect(englishResult.text.lowercased().contains("screenshot"),
                   "英文 OCR 失败：\(englishResult.text)")
        let chineseResult = DurnCaptureOCR.recognize(chinese)
        try expect(chineseResult.text.contains("截图") || chineseResult.text.contains("中文"),
                   "中文 OCR 失败：\(chineseResult.text)")
        let blankResult = DurnCaptureOCR.recognize(blank)
        try expect(blankResult.lines.isEmpty, "空白图不能识别出文字：\(blankResult.text)")

        // 空结果 / 英文结果都必须经过可用性判定，绝不把空串送进翻译。
        try expect(DurnOCRSanity.evaluate(blankResult.lines).rejected,
                   "空白图必须被判定为没有可翻译文字")
        try expect(!DurnOCRSanity.evaluate(englishResult.lines).rejected,
                   "英文识别结果应可翻译")
    },

    TestCase(name: "system_translation_reports_real_availability") {
        var status = DurnSystemTranslationStatus.unknown
        var outcome: DurnTranslationOutcome?
        try pipelineRunAsync(timeout: 20) {
            status = await DurnTranslationProviders.systemStatus(for: "Good morning")
            outcome = await DurnTranslationProviders.appleTranslate("Good morning")
        }
        guard let outcome else {
            try expect(false, "系统翻译必须返回真实结果")
            return
        }
        switch status {
        case .ready:
            // 语言包就绪：要么真实译文，要么真实失败原因；不能两个都空。
            try expect(outcome.isSuccess ? !outcome.translated.isEmpty : !outcome.detail.isEmpty,
                       "系统翻译就绪时结果必须诚实：\(outcome)")
        case .needsDownload, .unsupported, .requiresNewerOS, .unknown:
            try expect(!outcome.isSuccess,
                       "语言包未就绪时绝不能返回成功：\(outcome)")
            try expect(!outcome.detail.isEmpty, "失败必须带可读原因")
        }
    },

    TestCase(name: "helper_crop_only_recognizes_selected_region") {
        let root = NSTemporaryDirectory() + "durn-region-integration-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        guard DurnPluginWorkerHost.defaultExecutableURL() != nil else {
            // 没构建 helper 时如实跳过（不伪装通过）。
            print("SKIP  helper 未构建，跳过区域裁剪集成验证")
            return
        }
        guard let image = pipelineRegionImage() else {
            throw AssertionFailure(message: "区域测试图生成失败", file: #filePath, line: #line)
        }
        let source = root + "/source.png"
        let output = root + "/cropped.png"
        try expect(DurnScreenCapture.writePNG(image, to: URL(fileURLWithPath: source)),
                   "源图必须真实写盘")
        var result: DurnPluginWorkerScreenshotResult?
        try pipelineRunAsync(timeout: 40) {
            result = try? await DurnPluginWorkerHost.shared(.translation)
                .requestScreenshot(DurnPluginWorkerScreenshotPayload(
                    outputPath: output,
                    inputPath: source,
                    rect: DurnPluginWorkerRect(x: 600, y: 0, width: 600, height: 600),
                    runOCR: true), timeout: 30)
        }
        guard let result else {
            try expect(false, "helper 区域裁剪请求必须返回结果")
            return
        }
        try expectEqual(result.width, 600, "裁剪宽度")
        try expectEqual(result.height, 600, "裁剪高度")
        let text = result.ocrLines.joined(separator: " ").uppercased()
        try expect(text.contains("RIGHT"), "必须识别框住的右半部分：\(text)")
        try expect(!text.contains("LEFT"), "框外内容不能进入 OCR：\(text)")
        let attrs = try? FileManager.default.attributesOfItem(atPath: output)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        try expect(bytes > 0, "裁剪后的 PNG 必须真实落盘")
    }
])
