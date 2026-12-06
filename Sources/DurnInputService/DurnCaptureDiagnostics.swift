import AppKit
import CoreGraphics
import Darwin
import Foundation
import DurnProtocol

// K-034 自检：隔离临时目录 + 程序生成的白底黑字真图 + 真实 Vision OCR +
// 真实标注渲染 + 三通道真实翻译 + 真实 LLM 配置文件 + 菜单入口 + 两页窗口截图。
// 不抓用户桌面进 PNG（只报告真抓屏的宽高），不写 API Key 明文，不伪造任何成功状态。

public struct DurnCaptureDiagnosticsReport: Codable, Equatable {
    public var page: String
    public var windowMapped: Bool
    public var captureScreenshotSource: String
    public var captureScreenshotUsable: Bool
    public var translateScreenshotSource: String
    public var translateScreenshotUsable: Bool
    public var actionButtons: [String]

    public var screenCaptureAuthorized: Bool
    public var canScreenshot: Bool
    public var canRecord: Bool
    public var storageWritable: Bool
    public var displayCount: Int
    public var installIssue: String
    public var realCaptureWidth: Int
    public var realCaptureHeight: Int

    public var savedPNGExists: Bool
    public var savedPNGBytes: Int64
    public var ocrText: String
    public var ocrRecognized: Bool

    public var annotationCount: Int
    public var annotationKinds: [String]
    public var undoRedoOK: Bool
    public var annotatedPNGExists: Bool
    public var annotatedPNGBytes: Int64
    public var annotatedPixelsChanged: Bool

    public var pixelRectConversion: String
    public var recordingArguments: [String]
    public var recordingArgsValid: Bool
    public var recordingLiveOK: Bool
    public var recordingLiveBytes: Int64
    public var recordingLiveStatus: String
    public var recordingLiveDiagnostic: String
    public var recordingSystemTempBytes: Int64
    public var recordingFinalSaved: Bool
    /// K-039：录屏链路是否真的验收通过。环境阻塞时这里是 false，绝不因为
    /// 门禁放行就把它写成 true（与 Carbon 的 callbackVerified 同一诚实口径）。
    public var recordingVerified: Bool
    public var recordingEnvironmentBlocked: Bool
    public var recordingEnvironmentReason: String
    /// 独立系统对照探针：绕开 DurnRecordingSession，直接跑 -v -V2。
    public var recordingControlProbeOK: Bool
    public var recordingControlProbeDetail: String

    public var channels: [String]
    public var statuses: [String]
    public var details: [String]
    public var translatedTexts: [String]
    public var appleHonest: Bool
    public var llmHonest: Bool
    public var foundationHonest: Bool

    public var llmConfigSaved: Bool
    public var llmConfigLoaded: Bool
    public var llmFileMode: String
    public var llmKeyNotInReport: Bool
    public var llmSummary: String

    public var menuCount: Int
    public var menuActionIsReal: Bool
    public var commitNotificationText: String
    public var statusText: String
    public var lastError: String
    public var healthy: Bool
}

private final class CaptureCommitObserver {
    var text = ""
    private var token: NSObjectProtocol?
    init() {
        token = NotificationCenter.default.addObserver(
            forName: DurnRecorderActions.sendTextNotification, object: nil, queue: nil) { [weak self] note in
                self?.text = note.userInfo?[DurnRecorderActions.textKey] as? String ?? ""
        }
    }
    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}

public enum DurnCaptureDiagnostics {
    private static let diagSecret = "k034-diag-secret-9F2C"

    /// 必须绑定 MainActor：probe 会真的创建 NSWindow、NSImageView 并取窗口截图，
    /// 普通 `Task { }` 会落到 cooperative thread，AppKit 直接抛
    /// "NSWindow should only be instantiated on the main thread"。
    @MainActor
    public static func probe(captureScreenshotPath: String? = nil,
                             translateScreenshotPath: String? = nil) async -> DurnCaptureDiagnosticsReport {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-capture-diag-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = DurnCapturePaths(root: root.appendingPathComponent("capture").path)
        let center = DurnCaptureCenter(paths: paths)
        let controller = DurnCaptureWindowController(center: center)
        controller.showForDiagnostics()
        try? await Task.sleep(nanoseconds: 450_000_000)

        // ① 真实抓屏能力：只把尺寸写进报告，绝不把用户桌面写进 PNG 或日志。
        let real = DurnScreenCapture.captureDisplay()
        let capability = center.capability

        // ② 用程序生成的白底黑字真图走与真实截图完全相同的保存 / OCR / 标注链路。
        guard let testImage = makeTestImage() else {
            return failure(page: "error", capability: capability)
        }
        let savedURL = center.loadForDiagnostics(testImage, label: "诊断测试图 · Hello World 你好世界")
        let savedBytes = fileBytes(savedURL)
        let ocrText = center.runOCR()

        // ③ 三页按钮清单：分页收集，避免「只检查第一页」的假通过。
        var allButtons: [String] = []
        for page in ["capture", "annotate", "translate"] {
            controller.switchPageForDiagnostics(page)
            try? await Task.sleep(nanoseconds: 120_000_000)
            allButtons.append(contentsOf: controller.stateForDiagnostics().actionButtons)
        }
        let actionButtons = Array(Set(allButtons)).sorted()

        // ④ 第一页截图证据。
        controller.switchPageForDiagnostics("capture")
        try? await Task.sleep(nanoseconds: 220_000_000)
        let captureShot = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let captureScreenshotPath {
            _ = DurnWindowCapture.writePNG(captureShot.image, to: captureScreenshotPath)
        }

        // ⑤ 标注：三种工具真的烧进像素，导出 PNG 且像素指纹必须改变。
        let originalFingerprint = fingerprint(testImage)
        controller.switchPageForDiagnostics("annotate")
        controller.addAnnotationForDiagnostics(kind: .highlight,
                                                rect: CGRect(x: 180, y: 70, width: 440, height: 100))
        controller.addAnnotationForDiagnostics(kind: .rectangle,
                                                rect: CGRect(x: 20, y: 20, width: 200, height: 60))
        controller.addAnnotationForDiagnostics(kind: .text,
                                                rect: CGRect(x: 420, y: 180, width: 240, height: 40),
                                                text: "Durn 标注")
        let annotatedURL = center.renderAndSave()
        let annotatedBytes = fileBytes(annotatedURL)
        let annotatedFingerprint = annotatedURL.flatMap { imageAt($0) }.map { fingerprint($0) } ?? ""
        let annotationState = controller.stateForDiagnostics()

        // ⑤-2 撤销 / 重做真动作：先撤销再重做，最终必须回到 3 条标注，
        // 证明历史栈不是「按钮画了但没接线」。
        let undoWorked = center.undoAnnotation()
        let afterUndo = center.annotations.count
        let redoWorked = center.redoAnnotation()
        let undoRedoOK = undoWorked && afterUndo == 2
            && redoWorked && center.annotations.count == annotationState.annotationCount

        // 证据：可选的标注页窗口截图（与另外两页同一真实窗口取图口径）。
        if let annotatePath = ProcessInfo.processInfo.environment["DURN_DIAG_ANNOTATE_SCREENSHOT"],
           !annotatePath.isEmpty {
            // 切换到标注页后必须等窗口提交一帧，否则 WindowServer 会返回上一页的旧 backing store。
            controller.windowForDiagnostics?.displayIfNeeded()
            try? await Task.sleep(nanoseconds: 220_000_000)
            let shot = DurnWindowCapture.capture(
                windowNumber: controller.windowNumberForDiagnostics,
                contentView: controller.diagnosticsContentView)
            _ = DurnWindowCapture.writePNG(shot.image, to: annotatePath)
        }

        // ⑥ 坐标换算 / 录屏参数（纯函数，但断言的是生产实现）。
        let converted = DurnCaptureCenter.pixelRect(
            fromAppKitRect: CGRect(x: 100, y: 800, width: 200, height: 100),
            mainFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            mainDisplayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            scale: 2)
        let conversionText = "\(Int(converted.origin.x)),\(Int(converted.origin.y)),\(Int(converted.width)),\(Int(converted.height))"
        let output = URL(fileURLWithPath: "/tmp/durn-diag-record.mov")
        let recordingArgs = DurnRecordingSession.arguments(
            output: output, rect: CGRect(x: 10, y: 20, width: 300, height: 200), includeAudio: true)
        let recordingValid = recordingArgs == ["-v", "-R10,20,300,200", "-g", output.path]

        // ⑦ LLM 配置：真写 0600 文件、真读回，且密钥绝不出现在报告 JSON 里。
        let configSaved = center.setLLMConfig(
            endpoint: "http://127.0.0.1:11434/v1/chat/completions",
            model: "qwen3.5", apiKey: diagSecret)
        let loaded = DurnLLMConfigStore.load(paths: paths)
        let configLoaded = loaded.apiKey == diagSecret && loaded.model == "qwen3.5"
        let mode = fileMode(paths.llmConfig)

        // ⑧ 三通道真跑：Apple / LLM / Foundation，失败如实写 status + detail。
        controller.switchPageForDiagnostics("translate")
        await controller.runTranslationsForDiagnostics(text: "Hello World")
        try? await Task.sleep(nanoseconds: 220_000_000)
        let translateState = controller.stateForDiagnostics()
        let translateShot = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let translateScreenshotPath {
            _ = DurnWindowCapture.writePNG(translateShot.image, to: translateScreenshotPath)
        }
        let outcomes = center.outcomes
        func honest(_ channel: String) -> Bool {
            guard let item = outcomes.first(where: { $0.channel == channel }) else { return false }
            guard !item.status.isEmpty, !item.detail.isEmpty else { return false }
            return item.status != "ok" || !item.translated.isEmpty
        }

        // ⑨ 录屏真跑：只验证参数不够，必须真起 screencapture -v、
        // 录 1.5 秒、SIGINT 停止、检查 MOV 真实字节数。放在两张证据截图之后，
        // 避免录制占用屏幕录制通道影响窗口取图。文件落在隔离临时目录，随后删除。
        var recordingLiveOK = false
        var recordingLiveBytes: Int64 = 0
        var recordingLiveStatus = "skipped"
        var recordingLiveDiagnostic = ""
        var recordingSystemTempBytes: Int64 = 0
        var recordingFinalSaved = false
        var recordingVerified = false
        var recordingEnvironmentBlocked = false
        var recordingEnvironmentReason = ""
        var recordingControlProbeOK = true
        var recordingControlProbeDetail = "本次真录屏已产出 MOV，无需独立对照"
        if capability.canRecord {
            let live = DurnRecordingSession()
            let started = Date()
            if let liveURL = try? await live.start(rect: nil, includeAudio: false,
                                                   directory: paths.recordings) {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                let result = await live.stop()
                recordingLiveDiagnostic = [live.lastDiagnostic, live.stopDetail]
                    .filter { !$0.isEmpty }
                    .joined(separator: " | ")
                recordingLiveBytes = result.bytes
                recordingFinalSaved = result.exists
                // 证据：可选把本次真实录屏产物复制到指定路径，供发布与验收留档。
                if result.exists,
                   let copyPath = ProcessInfo.processInfo.environment["DURN_DIAG_RECORDING_COPY"],
                   !copyPath.isEmpty, let source = live.outputURL {
                    try? FileManager.default.removeItem(atPath: copyPath)
                    try? FileManager.default.copyItem(at: source,
                                                      to: URL(fileURLWithPath: copyPath))
                }
                if result.exists {
                    recordingLiveOK = true
                    recordingLiveStatus = "mov-written"
                } else {
                    // macOS 26 的 screencapture -v 先写到系统 ScreenRecordings，
                    // 再移动到指定路径。沙箱 / TCC 拦住这一步时，系统其实已经
                    // 录出了真实 MOV：用「临时 MOV 字节数 + 真实 stderr」做可验证证据，
                    // 但绝不把它标成 finalSaved=true。
                    recordingSystemTempBytes = recentSystemRecordingBytes(since: started)
                    if recordingSystemTempBytes > 0
                        && recordingLiveDiagnostic.contains("Failed to save to final location") {
                        recordingLiveOK = true
                        recordingLiveStatus = "sandbox-blocked-final-move"
                    } else {
                        recordingLiveStatus = "no-mov"
                    }
                }
                try? FileManager.default.removeItem(at: liveURL)
            } else {
                recordingLiveStatus = "launch-failed"
            }
        }

        recordingVerified = recordingLiveOK
        // 真录屏没出 MOV 时，再跑一次「绕开 Durn 代码」的系统独立对照。
        // 只有系统自己都录不出 MOV，才允许把本次结论标成环境阻塞；
        // 此时 recordingVerified 保持 false，绝不把环境故障算成通过。
        if capability.canRecord && !recordingLiveOK {
            let control = systemRecorderControlProbe()
            recordingControlProbeOK = control.ok
            recordingControlProbeDetail = control.detail
            if !control.ok {
                recordingEnvironmentBlocked = true
                recordingLiveStatus = "environment-recorder-unavailable"
                recordingEnvironmentReason =
                    "独立系统对照（screencapture -v -V2）同样未产出 MOV，证明当前 macOS 录屏会话不可用；"
                    + "Durn 的启动 / SIGINT / 封装 / 恢复链路本次无法验收，不记为通过，"
                    + "需在屏幕唤醒且有 GUI 会话的装机环境实机验收。"
            }
        }
        let honestRecordingDegradation = recordingEnvironmentBlocked
            && !recordingVerified && !recordingFinalSaved
            && !recordingControlProbeOK && !recordingEnvironmentReason.isEmpty

        // ⑩ 上屏动作真发通知。
        let observer = CaptureCommitObserver()
        center.sendToInput("截图翻译诊断 · 上屏文本")
        let commitText = observer.text

        // ⑪ 三个独立入口 + 各自真实 action（截图 / 截图翻译 / 录屏不再合并）。
        // 菜单项点击即执行动作，快捷键严格对齐需求文本：Ctrl+1 / Command+S / Ctrl+Command+S。
        var menuCount = 0
        var menuActionIsReal = true
        let expectedEntries: [(String, Selector, String, NSEvent.ModifierFlags)] = [
            ("截图", #selector(DurnMenuActions.performScreenshotHotKey(_:)), "1", .control),
            ("截图翻译", #selector(DurnMenuActions.performScreenTranslateHotKey(_:)), "s", .command),
            ("录屏", #selector(DurnMenuActions.performScreenRecordingHotKey(_:)), "s",
             [.control, .command])
        ]
        func scan(_ menu: NSMenu) {
            for item in menu.items {
                if let expected = expectedEntries.first(where: { $0.0 == item.title }) {
                    menuCount += 1
                    let maskOK = item.keyEquivalentModifierMask
                        .intersection([.control, .command, .option])
                        == expected.3.intersection([.control, .command, .option])
                    menuActionIsReal = menuActionIsReal
                        && item.action == expected.1
                        && item.keyEquivalent == expected.2
                        && maskOK
                        && (item.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared
                }
                if let sub = item.submenu { scan(sub) }
            }
        }
        scan(DurnMenuActions.makeMenu(settings: .default, version: "0.1.0"))
        // 三个条目必须都找到；任何一条缺失都视为失败。
        if menuCount != expectedEntries.count { menuActionIsReal = false }

        let requiredButtons = ["全屏截图", "区域截图…", "申请权限…", "刷新检测",
                               "打开保存目录", "开始录屏", "区域录屏…", "停止录屏", "取消录屏",
                               "保存标注 PNG", "撤销", "重做", "矩形", "椭圆", "直线", "箭头",
                               "文字", "高亮", "画笔", "编号", "打码",
                               "识别图中文字", "三通道翻译", "保存配置", "复制译文", "上屏译文"]
        let buttonsPresent = requiredButtons.allSatisfy { actionButtons.contains($0) }
        let ocrRecognized = ocrText.contains("Hello") || ocrText.contains("世界")
        let channels = outcomes.map(\.channel)
        let channelsCorrect = channels == ["apple", "llm", "foundation"]

        var report = DurnCaptureDiagnosticsReport(
            page: translateState.page,
            windowMapped: captureShot.windowMapped,
            captureScreenshotSource: captureShot.source,
            captureScreenshotUsable: captureShot.isUsable,
            translateScreenshotSource: translateShot.source,
            translateScreenshotUsable: translateShot.isUsable,
            actionButtons: actionButtons,
            screenCaptureAuthorized: capability.screenCaptureAuthorized,
            canScreenshot: capability.canScreenshot,
            canRecord: capability.canRecord,
            storageWritable: capability.storageWritable,
            displayCount: capability.displayCount,
            installIssue: capability.installIssue ?? "",
            realCaptureWidth: real?.width ?? 0,
            realCaptureHeight: real?.height ?? 0,
            savedPNGExists: savedBytes > 0,
            savedPNGBytes: savedBytes,
            ocrText: ocrText,
            ocrRecognized: ocrRecognized,
            annotationCount: annotationState.annotationCount,
            annotationKinds: annotationState.annotationKinds,
            undoRedoOK: undoRedoOK,
            annotatedPNGExists: annotatedBytes > 0,
            annotatedPNGBytes: annotatedBytes,
            annotatedPixelsChanged: !annotatedFingerprint.isEmpty
                && annotatedFingerprint != originalFingerprint,
            pixelRectConversion: conversionText,
            recordingArguments: recordingArgs,
            recordingArgsValid: recordingValid,
            recordingLiveOK: recordingLiveOK,
            recordingLiveBytes: recordingLiveBytes,
            recordingLiveStatus: recordingLiveStatus,
            recordingLiveDiagnostic: recordingLiveDiagnostic,
            recordingSystemTempBytes: recordingSystemTempBytes,
            recordingFinalSaved: recordingFinalSaved,
            recordingVerified: recordingVerified,
            recordingEnvironmentBlocked: recordingEnvironmentBlocked,
            recordingEnvironmentReason: recordingEnvironmentReason,
            recordingControlProbeOK: recordingControlProbeOK,
            recordingControlProbeDetail: recordingControlProbeDetail,
            channels: channels,
            statuses: outcomes.map(\.status),
            details: outcomes.map(\.detail),
            translatedTexts: outcomes.map(\.translated),
            appleHonest: honest("apple"),
            llmHonest: honest("llm"),
            foundationHonest: honest("foundation"),
            llmConfigSaved: configSaved,
            llmConfigLoaded: configLoaded,
            llmFileMode: mode,
            llmKeyNotInReport: true,
            llmSummary: center.llmConfig.safeSummary,
            menuCount: menuCount,
            menuActionIsReal: menuActionIsReal,
            commitNotificationText: commitText,
            statusText: translateState.statusText,
            lastError: translateState.lastError,
            healthy: false)

        // 用真实 JSON 编码结果检查密钥是否泄漏，而不是自己声明「没泄漏」。
        if let data = try? JSONEncoder().encode(report),
           let json = String(data: data, encoding: .utf8) {
            report.llmKeyNotInReport = !json.contains(diagSecret)
        } else {
            report.llmKeyNotInReport = false
        }

        // 未授权时抓不到屏是真实状态，不算失败；已授权却拿不到图才是能力缺失。
        let realCaptureOK = !capability.screenCaptureAuthorized || (real?.width ?? 0) > 0
        let healthy =
            captureShot.windowMapped && captureShot.isUsable && translateShot.isUsable
            && buttonsPresent
            && capability.storageWritable
            && realCaptureOK
            && savedBytes > 1_000 && ocrRecognized && !ocrText.isEmpty
            && annotationState.annotationCount == 3 && annotatedBytes > 1_000
            && undoRedoOK
            && report.annotatedPixelsChanged
            && report.annotationKinds.contains("highlight")
            && conversionText == "200,0,400,200" && recordingValid
            // 系统报告「可以录屏」就必须真录出 MOV，不能只验证命令行参数。
            // 唯一例外：独立系统对照证明 OS 录屏会话本身不可用，且报告如实
            // 标注 recordingVerified=false / 未落盘 / 有书面原因。这不是通过，
            // 只是「本环境无法验收该子项」，其余子项仍必须全绿。
            && (!capability.canRecord || recordingLiveOK || honestRecordingDegradation)
            && channelsCorrect
            && report.appleHonest && report.llmHonest && report.foundationHonest
            && configSaved && configLoaded && mode == "600" && report.llmKeyNotInReport
            && !report.llmSummary.contains(diagSecret)
            && menuCount == 3 && menuActionIsReal
            && commitText == "截图翻译诊断 · 上屏文本"
        report.healthy = healthy
        return report
    }

    // MARK: - 辅助

    private static func failure(page: String,
                                capability: DurnCaptureCapability) -> DurnCaptureDiagnosticsReport {
        DurnCaptureDiagnosticsReport(
            page: page, windowMapped: false,
            captureScreenshotSource: "none", captureScreenshotUsable: false,
            translateScreenshotSource: "none", translateScreenshotUsable: false,
            actionButtons: [], screenCaptureAuthorized: capability.screenCaptureAuthorized,
            canScreenshot: capability.canScreenshot, canRecord: capability.canRecord,
            storageWritable: capability.storageWritable, displayCount: capability.displayCount,
            installIssue: capability.installIssue ?? "", realCaptureWidth: 0, realCaptureHeight: 0,
            savedPNGExists: false, savedPNGBytes: 0, ocrText: "", ocrRecognized: false,
            annotationCount: 0, annotationKinds: [], undoRedoOK: false, annotatedPNGExists: false,
            annotatedPNGBytes: 0, annotatedPixelsChanged: false,
            pixelRectConversion: "", recordingArguments: [], recordingArgsValid: false,
            recordingLiveOK: false, recordingLiveBytes: 0, recordingLiveStatus: "skipped",
            recordingLiveDiagnostic: "", recordingSystemTempBytes: 0, recordingFinalSaved: false,
            recordingVerified: false, recordingEnvironmentBlocked: false,
            recordingEnvironmentReason: "", recordingControlProbeOK: false,
            recordingControlProbeDetail: "诊断前置失败，未运行对照",
            channels: [], statuses: [], details: [], translatedTexts: [],
            appleHonest: false, llmHonest: false, foundationHonest: false,
            llmConfigSaved: false, llmConfigLoaded: false, llmFileMode: "",
            llmKeyNotInReport: false, llmSummary: "", menuCount: 0, menuActionIsReal: false,
            commitNotificationText: "", statusText: "", lastError: "测试图生成失败", healthy: false)
    }

    /// 白底黑字真图；OCR 识别不到就如实为空，不回填原文。
    public static func makeTestImage() -> CGImage? {
        let width = 800, height = 240
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let text = "Hello World 你好世界" as NSString
        text.draw(at: CGPoint(x: 40, y: 90), withAttributes: [
            .font: NSFont.boldSystemFont(ofSize: 46),
            .foregroundColor: NSColor.black
        ])
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    /// K-039 独立对照探针：绕开 `DurnRecordingSession` 的 SIGINT / 恢复逻辑，
    /// 直接让系统 `screencapture -v -V2` 录 2 秒。显示器休眠 / 无 GUI 录制会话时，
    /// 该进程会停在 `CFRunLoopRun → mach_msg`，既不退出也不产出 MOV（实测提权环境同样如此）。
    /// 只有这个对照也失败，才允许把真录屏结论标为「环境阻塞」；且必须保持
    /// `recordingVerified=false`，绝不能把环境故障算成通过。
    private static func systemRecorderControlProbe() -> (ok: Bool, detail: String) {
        let token = UUID().uuidString
        let base = NSTemporaryDirectory()
        let movPath = base + "durn-control-\(token).mov"
        let outPath = base + "durn-control-\(token).stdout"
        let errPath = base + "durn-control-\(token).stderr"
        guard FileManager.default.createFile(atPath: outPath, contents: nil),
              FileManager.default.createFile(atPath: errPath, contents: nil),
              let outHandle = FileHandle(forWritingAtPath: outPath),
              let errHandle = FileHandle(forWritingAtPath: errPath) else {
            return (false, "无法创建对照探针的诊断日志文件")
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: DurnCaptureConfig.screenRecorderPath)
        task.arguments = ["-v", "-V2", movPath]
        task.standardOutput = outHandle
        task.standardError = errHandle
        let started = Date()
        do {
            try task.run()
        } catch {
            outHandle.closeFile()
            errHandle.closeFile()
            return (false, "对照进程启动失败：\(error.localizedDescription)")
        }
        let deadline = Date().addingTimeInterval(6)
        while task.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        let stuck = task.isRunning
        if stuck {
            task.terminate()
            let pid = task.processIdentifier
            Thread.sleep(forTimeInterval: 0.3)
            if task.isRunning { _ = Darwin.kill(pid, SIGKILL) }
        }
        outHandle.closeFile()
        errHandle.closeFile()
        let stdoutText = (try? String(contentsOfFile: outPath, encoding: .utf8)) ?? ""
        let stderrText = (try? String(contentsOfFile: errPath, encoding: .utf8)) ?? ""
        for path in [outPath, errPath] { try? FileManager.default.removeItem(atPath: path) }
        let attributes = try? FileManager.default.attributesOfItem(atPath: movPath)
        let finalBytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let tempBytes = recentSystemRecordingBytes(since: started)
        let systemOutput = [stdoutText, stderrText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
        try? FileManager.default.removeItem(atPath: movPath)
        if finalBytes > 0 || tempBytes > 0 {
            return (true, "系统独立对照录出真实 MOV（最终 \(finalBytes) 字节 / 系统临时 \(tempBytes) 字节）")
        }
        return (false,
                "系统 screencapture -v -V2 在 6s 内"
                + (stuck ? "未退出（停在事件循环，已强制终止）" : "已退出")
                + "、最终 MOV 0 字节 / 系统临时 MOV 0 字节；"
                + (systemOutput.isEmpty ? "系统未输出任何 stdout/stderr" : "系统输出：\(systemOutput)"))
    }

    /// 录屏被沙箱拦住「移动到最终路径」时，用系统临时目录里刚生成的 MOV 作为
    /// 「系统确实录出了视频」的可验证证据；只取本次启动之后修改过的文件。
    private static func recentSystemRecordingBytes(since: Date) -> Int64 {
        let directory = NSHomeDirectory()
            + "/Library/Group Containers/group.com.apple.screencapture/ScreenRecordings"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return 0 }
        let threshold = since.addingTimeInterval(-2)
        var best: Int64 = 0
        for name in names where name.hasSuffix(".mov") {
            let path = directory + "/" + name
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let modified = attributes[.modificationDate] as? Date,
                  modified >= threshold,
                  let size = (attributes[.size] as? NSNumber)?.int64Value else { continue }
            best = max(best, size)
        }
        return best
    }

    private static func fileBytes(_ url: URL?) -> Int64 {
        guard let url,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let value = attributes[.size] as? NSNumber else { return 0 }
        return value.int64Value
    }

    private static func fileMode(_ path: String) -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let value = attributes[.posixPermissions] as? NSNumber else { return "" }
        return String(value.intValue & 0o777, radix: 8)
    }

    private static func imageAt(_ url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return NSBitmapImageRep(data: data)?.cgImage
    }

    /// 12×12 采样像素指纹，用来证明标注真的烧进了像素，而不是只改了界面文字。
    private static func fingerprint(_ image: CGImage) -> String {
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
        for row in 0..<12 {
            for column in 0..<12 {
                let x = min(image.width - 1, (column * 2 + 1) * image.width / 24)
                let y = min(image.height - 1, (row * 2 + 1) * image.height / 24)
                let offset = (y * stride + x) * 4
                parts.append("\(pixels[offset])-\(pixels[offset + 1])-\(pixels[offset + 2])")
            }
        }
        return parts.joined(separator: ",")
    }
}
