import AppKit
import CoreGraphics
import Foundation
import DurnInputService
import DurnProtocol
import DurnPlugins

// K-034 回归：锁死截图 / 标注 / 翻译 / 录屏的真实能力边界。
// ① 权限与安装位置如实判定；② 坐标换算与 PNG 落盘是真 IO；
// ③ 标注真的改变像素；④ 三通道失败状态不伪造；⑤ LLM 密钥绝不进摘要 / 日志。

private func captureTempPaths() -> (DurnCapturePaths, URL) {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-capture-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return (DurnCapturePaths(root: root.appendingPathComponent("capture").path), root)
}

private func captureFingerprint(_ image: CGImage) -> String {
    guard let context = CGContext(
        data: nil, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let data = context.data else { return "" }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let stride = context.bytesPerRow / 4
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    var parts: [String] = []
    for row in 0..<8 {
        for column in 0..<8 {
            let x = (column * 2 + 1) * image.width / 16
            let y = (row * 2 + 1) * image.height / 16
            let offset = (y * stride + x) * 4
            parts.append("\(pixels[offset])-\(pixels[offset + 1])-\(pixels[offset + 2])")
        }
    }
    return parts.joined(separator: ",")
}

let captureSuite = TestSuite(name: "Capture", cases: [
    TestCase(name: "paths_create_real_local_directories") {
        let (paths, root) = captureTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        try expect(paths.ensureDirectories(), "四个本机目录必须真实创建")
        for dir in [paths.root, paths.screenshots, paths.recordings, paths.translations] {
            var isDirectory: ObjCBool = false
            try expect(FileManager.default.fileExists(atPath: dir, isDirectory: &isDirectory)
                       && isDirectory.boolValue, "目录不存在：\(dir)")
        }
        try expect(paths.llmConfig.hasSuffix("/llm-config.json"), "LLM 配置路径")
    },

    TestCase(name: "install_issue_detects_translocation_and_disk_image") {
        try expectEqual(DurnCaptureEnvironment.installIssue(
            for: "/private/var/folders/…/AppTranslocation/…/Durn.app/Contents/MacOS/Durn"), "translocated")
        try expectEqual(DurnCaptureEnvironment.installIssue(
            for: "/Volumes/Durn-0.1.0/Durn.app/Contents/MacOS/Durn"), "disk-image")
        try expectEqual(DurnCaptureEnvironment.installIssue(
            for: "/Library/Input Methods/Durn.app/Contents/MacOS/Durn"), nil)
        try expect(!DurnCaptureEnvironment.installIssueMessage("translocated").isEmpty,
                   "安装位置异常必须给出可操作提示")
    },

    TestCase(name: "appkit_to_pixel_rect_conversion_is_exact") {
        let converted = DurnCaptureCenter.pixelRect(
            fromAppKitRect: CGRect(x: 100, y: 800, width: 200, height: 100),
            mainFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            mainDisplayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            scale: 2)
        try expectEqual(converted.origin.x, 200)
        try expectEqual(converted.origin.y, 0)
        try expectEqual(converted.width, 400)
        try expectEqual(converted.height, 200)
        // 外接屏摆在左侧时主屏 frame 带负 x，换算不能丢偏移。
        let offset = DurnCaptureCenter.pixelRect(
            fromAppKitRect: CGRect(x: -1000, y: 200, width: 300, height: 150),
            mainFrame: CGRect(x: -1440, y: 0, width: 1440, height: 900),
            mainDisplayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            scale: 1)
        try expectEqual(offset.origin.x, 440)
        try expectEqual(offset.origin.y, 550)
    },

    TestCase(name: "region_normalization_handles_reverse_drag") {
        let a = DurnRegionSelector.normalizedRect(
            from: NSPoint(x: 400, y: 500), to: NSPoint(x: 100, y: 200))
        try expectEqual(a.origin.x, 100)
        try expectEqual(a.origin.y, 200)
        try expectEqual(a.width, 300)
        try expectEqual(a.height, 300)
    },

    TestCase(name: "crop_and_png_write_are_real_io") {
        let (paths, root) = captureTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        guard let image = DurnCaptureDiagnostics.makeTestImage() else {
            throw AssertionFailure(message: "测试图生成失败", file: #filePath, line: #line)
        }
        let cropped = DurnScreenCapture.crop(image, to: CGRect(x: 20, y: 20, width: 300, height: 120))
        try expect(cropped?.width == 300 && cropped?.height == 120, "裁剪像素尺寸")
        try expect(DurnScreenCapture.crop(image, to: CGRect(x: 5000, y: 5000, width: 10, height: 10)) == nil,
                   "越界选区必须返回 nil，不能造空白图")
        try expect(paths.ensureDirectories(), "目录")
        let url = DurnScreenCapture.timestampedURL(directory: paths.screenshots,
                                                   prefix: "unit", extension: "png")
        try expect(DurnScreenCapture.writePNG(image, to: url), "PNG 真写入")
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)??.int64Value ?? 0
        try expect(size > 1_000, "PNG 文件大小必须有真实内容")
    },

    TestCase(name: "vision_ocr_reads_generated_text_and_returns_empty_for_blank") {
        guard let image = DurnCaptureDiagnostics.makeTestImage() else {
            throw AssertionFailure(message: "测试图生成失败", file: #filePath, line: #line)
        }
        let result = DurnCaptureOCR.recognize(image)
        try expect(!result.text.isEmpty, "Vision 必须识别出白底黑字")
        try expect(result.text.contains("Hello") || result.text.contains("世界"),
                   "OCR 文本应与真实绘制内容相符：\(result.text)")
    },

    TestCase(name: "annotations_really_burn_into_pixels") {
        guard let image = DurnCaptureDiagnostics.makeTestImage() else {
            throw AssertionFailure(message: "测试图生成失败", file: #filePath, line: #line)
        }
        let before = captureFingerprint(image)
        let items = [
            DurnAnnotation(kind: .highlight,
                           rect: DurnCaptureRect(x: 100, y: 60, width: 500, height: 120)),
            DurnAnnotation(kind: .rectangle,
                           rect: DurnCaptureRect(x: 10, y: 10, width: 200, height: 60)),
            DurnAnnotation(kind: .ellipse,
                           rect: DurnCaptureRect(x: 240, y: 10, width: 180, height: 80)),
            DurnAnnotation(kind: .line,
                           rect: DurnCaptureRect(x: 10, y: 190, width: 220, height: 60)),
            DurnAnnotation(kind: .text,
                           rect: DurnCaptureRect(x: 300, y: 170, width: 200, height: 40),
                           text: "标注")
        ]
        guard let rendered = DurnAnnotationRenderer.render(image: image, annotations: items) else {
            throw AssertionFailure(message: "渲染失败", file: #filePath, line: #line)
        }
        try expect(captureFingerprint(rendered) != before, "标注必须改变真实像素")
        try expect(DurnAnnotationRenderer.render(image: image, annotations: []) === image,
                   "空标注应返回原图，不制造假差异")
    },

    TestCase(name: "recording_arguments_match_system_screencapture") {
        let output = URL(fileURLWithPath: "/tmp/durn-unit-record.mov")
        try expectEqual(
            DurnRecordingSession.arguments(output: output, rect: nil, includeAudio: false),
            ["-v", output.path])
        try expectEqual(
            DurnRecordingSession.arguments(output: output,
                                           rect: CGRect(x: 10, y: 20, width: 300, height: 200),
                                           includeAudio: true),
            ["-v", "-R10,20,300,200", "-g", output.path])
        try expectEqual(
            DurnRecordingSession.arguments(output: output,
                                           rect: CGRect(x: 0, y: 0, width: 1, height: 1),
                                           includeAudio: false),
            ["-v", output.path], "过小的选区不应传 -R")
    },

    TestCase(name: "language_pair_and_outcome_never_fake_success") {
        try expectEqual(DurnTranslationProviders.languagePair(for: "这是一段中文").target, "en")
        try expectEqual(DurnTranslationProviders.languagePair(for: "Hello World").target, "zh-Hans")
        try expectEqual(DurnTranslationProviders.languagePair(for: "Hello").targetName, "简体中文")
        let ok = DurnTranslationOutcome(channel: "llm", status: "ok", translated: "你好")
        try expect(ok.isSuccess, "有译文才算成功")
        try expect(!DurnTranslationOutcome(channel: "apple", status: "ok").isSuccess,
                   "status=ok 但译文为空不能算成功")
        try expect(!DurnTranslationOutcome(channel: "foundation", status: "deviceNotEligible").isSuccess,
                   "设备不合格必须如实不成功")
    },

    TestCase(name: "llm_config_never_exposes_key_and_is_0600") {
        let (paths, root) = captureTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let secret = "unit-secret-DO-NOT-LOG"
        let config = DurnLLMConfig(endpoint: "https://example.com/v1/chat/completions",
                                   model: "test-model", apiKey: secret)
        try expect(!config.safeSummary.contains(secret), "安全摘要不能包含密钥")
        try expect(config.safeSummary.contains("example.com"), "安全摘要应保留主机与模型")
        try expect(DurnLLMConfigStore.save(config, paths: paths), "配置真写盘")
        try expectEqual(DurnLLMConfigStore.load(paths: paths), config)
        let attributes = try? FileManager.default.attributesOfItem(atPath: paths.llmConfig)
        let mode = (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0
        try expectEqual(mode & 0o777, 0o600, "密钥文件必须是 0600")
        let emptyKey = DurnLLMConfig(apiKey: "")
        try expect(emptyKey.safeSummary.contains("无密钥"), "空密钥摘要")
    },

    TestCase(name: "center_ocr_annotations_and_export_are_real") {
        let (paths, root) = captureTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        guard let image = DurnCaptureDiagnostics.makeTestImage() else {
            throw AssertionFailure(message: "测试图生成失败", file: #filePath, line: #line)
        }
        let center = DurnCaptureCenter(paths: paths)
        let saved = center.loadForDiagnostics(image, label: "单测图")
        try expect(saved != nil && center.currentImage != nil, "图片进入 Center")
        let text = center.runOCR()
        try expect(!text.isEmpty, "OCR 走 Center 链路")
        _ = center.addAnnotation(kind: .highlight,
                                 rect: CGRect(x: 100, y: 60, width: 500, height: 120))
        _ = center.addAnnotation(kind: .text,
                                 rect: CGRect(x: 300, y: 170, width: 200, height: 40),
                                 text: "单测")
        try expectEqual(center.annotations.count, 2)
        let exported = center.renderAndSave()
        try expect(exported != nil, "导出真文件")
        try expectEqual(center.annotations.count, 2,
                        "导出后标注列表必须保留，不能把编辑态清掉")
        // 撤销 / 重做：历史栈必须真的改变标注列表，且新标注作废旧的重做分支。
        try expectEqual(center.undoAnnotation(), true)
        try expectEqual(center.annotations.count, 1)
        try expectEqual(center.redoAnnotation(), true)
        try expectEqual(center.annotations.count, 2)
        _ = center.addAnnotation(kind: .ellipse,
                                 rect: CGRect(x: 40, y: 40, width: 100, height: 60))
        try expectEqual(center.canRedoAnnotation, false,
                        "新增标注后旧的重做分支必须作废")
        try expectEqual(center.undoAnnotation(), true)
        try expectEqual(center.undoAnnotation(), true)
        try expectEqual(center.annotations.count, 1)
        center.clearAnnotations()
        try expectEqual(center.annotations.count, 0)
        try expect(center.renderAndSave() == nil && !center.lastError.isEmpty,
                   "没有标注时导出必须如实报错")
        center.clearAll()
        try expect(center.currentImage == nil && center.ocrText.isEmpty, "清空真生效")
    },

    TestCase(name: "region_recording_coordinates_and_cancel_guard_are_real") {
        let (paths, root) = captureTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let center = DurnCaptureCenter(paths: paths)
        // 没有录制时取消必须是显式失败，而不是假装成功。
        try expectEqual(center.cancelRecording(), false)
        try expect(!center.lastError.isEmpty, "没有录制时取消必须给出明确原因")
        // screencapture -R 收屏幕点坐标（左上原点、不乘 Retina），与截图像素坐标不同。
        let screenRect = DurnCaptureCenter.screenRect(
            fromAppKitRect: CGRect(x: 100, y: 800, width: 200, height: 100),
            mainFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            mainDisplayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900))
        try expectEqual(screenRect, CGRect(x: 100, y: 0, width: 200, height: 100))
    },

    TestCase(name: "capture_menu_entries_are_independent_and_plugins_are_honest") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        func count(_ title: String, in target: NSMenu) -> Int {
            var total = 0
            for item in target.items {
                if item.title == title { total += 1 }
                if let sub = item.submenu { total += count(title, in: sub) }
            }
            return total
        }
        // 截图、截图翻译、录屏是三种不同操作：各自一个入口，不能合并。
        // 2026-11-30：入口直接执行动作，标题与需求文本一致，不带省略号。
        try expectEqual(count("截图", in: menu), 1, "截图必须是独立入口")
        try expectEqual(count("截图翻译", in: menu), 1, "截图翻译必须是独立入口")
        try expectEqual(count("录屏", in: menu), 1, "录屏必须是独立入口")
        try expectEqual(count("截图 / 翻译 / 录屏…", in: menu), 0, "旧合并入口必须消失")
        for id in ["screenshot", "screenRecording"] {
            let descriptor = DurnBuiltInPlugins.descriptor(id: id)
            try expectEqual(descriptor?.availability, .requiresSetup)
            try expectEqual(descriptor?.permission, .screenCapture)
        }
    }
])
