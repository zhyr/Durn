import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision
import DurnProtocol

// K-034：截图 / 标注 / 录屏核心。
// 算法语义移植自 vendor/socorin（Apache-2.0，Copyright 2026 Socorin）：
//   capture.rs  区域/全屏两种模式、显示器几何、本地 PNG 优先
//   macos.rs    CGPreflightScreenCaptureAccess 权限预检、AppTranslocation/磁盘镜像导致权限无法授予
//   record.rs   系统 screencapture -v 录制、一次只录一个、停止后落盘
//   editor/*    箭头/矩形/椭圆/直线/文字/高亮/自由绘制/编号/像素化九种标注
// 全部改成 Swift/AppKit 原生实现，不引入 Tauri/WebView/Rust 运行时；
// socorin 的 share.rs / update.rs / updater 插件 / socorin.com 域名白名单一律不移植（完全本地）。

// MARK: - 路径与常量

public struct DurnCapturePaths: Equatable {
    public let root: String

    public init(root: String) { self.root = root }

    public static func applicationSupport() -> DurnCapturePaths {
        let base = ("~/Library/Application Support/Durn" as NSString).expandingTildeInPath
        return DurnCapturePaths(root: base + "/capture")
    }

    /// K-039：读用户保存目录后的真实路径。诊断传隔离 root 时自动落在隔离目录，
    /// 不碰用户真机配置。配置文件损坏 / 缺失时回退到默认目录，不丢已有文件。
    public static func resolved(root: String? = nil) -> DurnCapturePaths {
        DurnCapturePaths(root: DurnCaptureSaveSettingsStore.load(root: root).root)
    }

    public var screenshots: String { root + "/screenshots" }
    public var recordings: String { root + "/recordings" }
    public var translations: String { root + "/translations" }
    public var llmConfig: String { root + "/llm-config.json" }

    @discardableResult
    public func ensureDirectories() -> Bool {
        do {
            for dir in [root, screenshots, recordings, translations] {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
            return FileManager.default.isWritableFile(atPath: root)
        } catch { return false }
    }
}

public enum DurnCaptureConfig {
    public static let ocrLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP"]
    public static let defaultLLMEndpoint = "http://localhost:11434/v1/chat/completions"
    public static let defaultLLMModel = "qwen3.5"
    /// 本机思考型模型（qwen3.5）实测单次翻译约 31s，30s 会把真实成功误判成超时。
    public static let llmTimeoutSeconds: TimeInterval = 90
    public static let screenRecorderPath = "/usr/sbin/screencapture"
    /// 像素化强度：把区域缩到 1/N 再放大，与 socorin 的 pixelate 语义一致。
    public static let pixelateScale: CGFloat = 12
}

public enum DurnCaptureMode: String, Codable, Equatable, CaseIterable {
    case region
    case fullscreen

    public var displayName: String {
        switch self {
        case .region: return "区域"
        case .fullscreen: return "全屏"
        }
    }
}

public struct DurnCaptureRect: Codable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public init(_ rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.size.width, height: rect.size.height)
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

public struct DurnCapturePoint: Codable, Equatable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

// MARK: - 权限与环境

private enum DurnScreenCaptureSymbols {
    /// macOS 没有把这两个函数暴露成 Swift API，用 dlsym 调 CoreGraphics 的 C 符号，
    /// 与 socorin macos.rs 的 extern "C" 声明完全同源。
    private typealias BoolFn = @convention(c) () -> Bool

    private static func symbol(_ name: String) -> BoolFn? {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let raw = dlsym(handle, name) else { return nil }
        return unsafeBitCast(raw, to: BoolFn.self)
    }

    static func preflight() -> Bool { symbol("CGPreflightScreenCaptureAccess")?() ?? false }
    static func request() -> Bool { symbol("CGRequestScreenCaptureAccess")?() ?? false }
}

public struct DurnCaptureCapability: Codable, Equatable {
    public var screenCaptureAuthorized: Bool
    public var screenRecorderAvailable: Bool
    public var screenRecorderPath: String
    public var ocrAvailable: Bool
    public var storageWritable: Bool
    public var installIssue: String?
    public var displayCount: Int
    public var note: String

    public var canScreenshot: Bool { screenCaptureAuthorized && storageWritable }
    public var canRecord: Bool { screenCaptureAuthorized && screenRecorderAvailable && storageWritable }
}

public enum DurnCaptureEnvironment {    /// 移植 socorin：从磁盘镜像 / Gatekeeper 临时副本运行时，macOS 不会弹出屏幕录制授权，
    /// 必须明确告诉用户把 app 装到 /Library/Input Methods 或 /Applications，不能假装是权限问题。
    public static func installIssue(for executablePath: String = Bundle.main.executablePath ?? "") -> String? {
        if executablePath.contains("/AppTranslocation/") { return "translocated" }
        if executablePath.hasPrefix("/Volumes/") { return "disk-image" }
        return nil
    }

    public static func installIssueMessage(_ issue: String?) -> String {
        switch issue {
        case .some("translocated"):
            return "当前从 Gatekeeper 临时副本运行，macOS 无法授予屏幕录制权限；请把 Durn 装到 /Library/Input Methods 后重新登录。"
        case .some("disk-image"):
            return "当前从磁盘镜像/外置卷运行，macOS 无法授予屏幕录制权限；请把 Durn.app 拖入 /Applications 后再打开。"
        default:
            return ""
        }
    }

    public static func displayCount() -> Int {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return 1 }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return 1 }
        return max(Int(count), 1)
    }

    public static func snapshot(paths: DurnCapturePaths = .applicationSupport()) -> DurnCaptureCapability {
        let recorder = FileManager.default.isExecutableFile(atPath: DurnCaptureConfig.screenRecorderPath)
        let writable = paths.ensureDirectories()
        let issue = installIssue()
        let authorized = DurnScreenCaptureSymbols.preflight()
        var note = "截图 / 录屏 / OCR / 翻译全部在本机完成；文件默认只存本机，不上传任何内容。"
        if let message = installIssueMessage(issue) as String?, !message.isEmpty {
            note = message
        } else if !authorized {
            note = "屏幕录制权限未授予：点「申请权限…」后在系统设置里允许 Durn，再回到本窗口。"
        }
        return DurnCaptureCapability(
            screenCaptureAuthorized: authorized,
            screenRecorderAvailable: recorder,
            screenRecorderPath: DurnCaptureConfig.screenRecorderPath,
            ocrAvailable: true,
            storageWritable: writable,
            installIssue: issue,
            displayCount: displayCount(),
            note: note)
    }

    @discardableResult
    public static func requestScreenCaptureAccess() -> Bool {
        DurnScreenCaptureSymbols.request()
    }
}

// MARK: - 屏幕几何与框选区域换算

/// 单块屏幕的几何信息。抽成纯数据结构后，坐标换算可以在没有窗口服务器的环境里单测。
public struct DurnScreenGeometry: Equatable {
    /// AppKit 全局坐标（左下原点，单位：点）。
    public var frame: CGRect
    public var backingScaleFactor: CGFloat
    public var displayID: UInt32

    public init(frame: CGRect, backingScaleFactor: CGFloat, displayID: UInt32) {
        self.frame = frame
        self.backingScaleFactor = backingScaleFactor
        self.displayID = displayID
    }
}

/// 框选结果最终要交给 helper 的抓屏参数：抓哪块屏幕、裁剪哪块像素矩形。
public struct DurnRegionCaptureTarget: Equatable {
    public var displayID: UInt32
    /// CGDisplayCreateImage 的像素坐标（左上原点，已乘 Retina 缩放）。
    public var pixelRect: CGRect
    public var screenFrame: CGRect

    public init(displayID: UInt32, pixelRect: CGRect, screenFrame: CGRect) {
        self.displayID = displayID
        self.pixelRect = pixelRect
        self.screenFrame = screenFrame
    }
}

public enum DurnCaptureRegion {
    /// 至少一半的选区落在同一块屏幕上才允许抓屏，跨屏框选如实失败。
    public static let minimumCoverage: CGFloat = 0.5

    /// AppKit 全局点坐标 → 目标屏幕 + 该屏幕内的像素坐标。
    /// 与 `DurnCaptureCenter.pixelRect` 的区别：这里能处理外接屏（非主屏）与不同缩放比。
    public static func target(appKitRect: CGRect,
                              screens: [DurnScreenGeometry]) -> DurnRegionCaptureTarget? {
        guard appKitRect.width > 1, appKitRect.height > 1, !screens.isEmpty else { return nil }
        let area = appKitRect.width * appKitRect.height
        var best: (screen: DurnScreenGeometry, rect: CGRect, coverage: CGFloat)?
        for screen in screens {
            let clipped = appKitRect.intersection(screen.frame)
            guard !clipped.isNull, clipped.width > 1, clipped.height > 1 else { continue }
            let coverage = (clipped.width * clipped.height) / area
            if best == nil || coverage > best!.coverage {
                best = (screen, clipped, coverage)
            }
        }
        guard let best, best.coverage >= minimumCoverage else { return nil }
        let scale = max(best.screen.backingScaleFactor, 1)
        let rect = best.rect
        let pixel = CGRect(x: (rect.minX - best.screen.frame.minX) * scale,
                           y: (best.screen.frame.maxY - rect.maxY) * scale,
                           width: rect.width * scale,
                           height: rect.height * scale)
        guard pixel.width > 1, pixel.height > 1 else { return nil }
        return DurnRegionCaptureTarget(displayID: best.screen.displayID,
                                       pixelRect: pixel, screenFrame: best.screen.frame)
    }

    /// 生产入口：读取当前所有在线屏幕。
    public static func currentScreens() -> [DurnScreenGeometry] {
        NSScreen.screens.map { screen in
            let displayID = (screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                ?? CGMainDisplayID()
            return DurnScreenGeometry(frame: screen.frame,
                                      backingScaleFactor: screen.backingScaleFactor,
                                      displayID: displayID)
        }
    }

    public static func target(appKitRect: CGRect) -> DurnRegionCaptureTarget? {
        target(appKitRect: appKitRect, screens: currentScreens())
    }
}

// MARK: - 截图

public enum DurnScreenCapture {
    /// 真实抓屏：CGDisplayCreateImage 需要屏幕录制权限，未授权时返回 nil，
    /// 绝不返回一张空白图冒充截图。
    public static func captureDisplay(_ displayID: CGDirectDisplayID = CGMainDisplayID()) -> CGImage? {
        guard DurnScreenCaptureSymbols.preflight() else { return nil }
        return CGDisplayCreateImage(displayID)
    }

    public static func crop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let clipped = rect.intersection(bounds)
        guard clipped.width > 1, clipped.height > 1 else { return nil }
        return image.cropping(to: clipped)
    }

    @discardableResult
    public static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }

    public static func loadPNG(atPath path: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(
            URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    public static func timestampedURL(directory: String, prefix: String, extension ext: String) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(prefix)-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(6)).\(ext)"
        return URL(fileURLWithPath: directory).appendingPathComponent(name)
    }
}

// MARK: - OCR

public enum DurnCaptureOCR {
    public struct Result: Equatable {
        public var lines: [String]
        public var text: String { lines.joined(separator: "\n") }
        public init(lines: [String]) { self.lines = lines }
    }

    /// Vision 真识别；识别不到就是空，绝不回填输入或伪造文本。
    public static func recognize(_ image: CGImage,
                                 languages: [String] = DurnCaptureConfig.ocrLanguages) -> Result {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return Result(lines: [])
        }
        // 与 helper 同一排序口径：先按行（从上到下），同一行再按左到右。
        // 多行 / 中英混排时不能按 Vision 返回顺序直接拼，否则译文会串行。
        let observations = (request.results ?? []).sorted { lhs, rhs in
            let ly = lhs.boundingBox.midY
            let ry = rhs.boundingBox.midY
            if abs(ly - ry) > 0.01 { return ly > ry }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }
        let lines = observations.compactMap { observation in
            observation.topCandidates(1).first?.string
        }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return Result(lines: lines)
    }
}

// MARK: - 标注

public enum DurnAnnotationKind: String, Codable, Equatable, CaseIterable {
    case rectangle, ellipse, line, arrow, text, highlight, freehand, numbered, pixelate

    public var displayName: String {
        switch self {
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .line: return "直线"
        case .arrow: return "箭头"
        case .text: return "文字"
        case .highlight: return "高亮"
        case .freehand: return "画笔"
        case .numbered: return "编号"
        case .pixelate: return "打码"
        }
    }
}

public struct DurnAnnotation: Codable, Equatable, Identifiable {
    public var id: String
    public var kind: DurnAnnotationKind
    public var rect: DurnCaptureRect
    public var points: [DurnCapturePoint]
    public var text: String
    public var number: Int

    public init(id: String = UUID().uuidString, kind: DurnAnnotationKind,
                rect: DurnCaptureRect, points: [DurnCapturePoint] = [],
                text: String = "", number: Int = 1) {
        self.id = id
        self.kind = kind
        self.rect = rect
        self.points = points
        self.text = text
        self.number = number
    }

    public var idValue: String { id }
}

public enum DurnAnnotationRenderer {
    /// 把标注真正烧进图片像素，导出 PNG；空标注返回原图（不制造假差异）。
    public static func render(image: CGImage, annotations: [DurnAnnotation]) -> CGImage? {
        guard !annotations.isEmpty else { return image }
        let width = image.width
        let height = image.height
        guard let context = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // AppKit/Quartz 默认原点在左下；标注坐标来自 flipped 视图（左上原点），逐条翻转 y。
        for item in annotations {
            let flipped = CGRect(x: item.rect.x, y: Double(height) - item.rect.y - item.rect.height,
                                 width: item.rect.width, height: item.rect.height)
            draw(item, in: flipped, context: context, canvasHeight: height)
        }
        return context.makeImage()
    }

    private static func draw(_ item: DurnAnnotation, in rect: CGRect,
                             context: CGContext, canvasHeight: Int) {
        switch item.kind {
        case .pixelate:
            // 与 socorin 的 pixelate 同语义：区域内降采样后再放大，插值关闭。
            guard rect.width > 2, rect.height > 2,
                  let cropped = context.makeImage()?.cropping(to: rect.integral) else { return }
            let scale = DurnCaptureConfig.pixelateScale
            let smallW = max(1, Int(rect.width / scale))
            let smallH = max(1, Int(rect.height / scale))
            guard let small = CGContext(data: nil, width: smallW, height: smallH,
                                        bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            small.interpolationQuality = .none
            small.draw(cropped, in: CGRect(x: 0, y: 0, width: smallW, height: smallH))
            guard let pixellated = small.makeImage() else { return }
            context.interpolationQuality = .none
            context.draw(pixellated, in: rect.integral)
            context.interpolationQuality = .default

        case .rectangle:
            context.setStrokeColor(DS.ExportInk.stroke.cgColor)
            context.setLineWidth(3)
            context.stroke(rect)

        case .ellipse:
            // 与 socorin Shapes.tsx 的 ellipse 同语义：拖拽矩形内切椭圆。
            context.setStrokeColor(DS.ExportInk.stroke.cgColor)
            context.setLineWidth(3)
            context.strokeEllipse(in: rect)

        case .line:
            // 与 socorin Shapes.tsx 的 line 同语义：起点到终点的直线，无箭头。
            context.setStrokeColor(DS.ExportInk.stroke.cgColor)
            context.setLineWidth(3)
            context.beginPath()
            context.move(to: CGPoint(x: rect.minX, y: rect.minY))
            context.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            context.strokePath()

        case .highlight:
            context.setFillColor(DS.ExportInk.highlight.cgColor)
            context.fill(rect)

        case .arrow:
            context.setStrokeColor(DS.ExportInk.stroke.cgColor)
            context.setLineWidth(3)
            context.beginPath()
            context.move(to: CGPoint(x: rect.minX, y: rect.minY))
            context.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            context.strokePath()
            let angle = atan2(rect.height, rect.width)
            let head: CGFloat = 12
            for delta in [angle + .pi * 0.82, angle - .pi * 0.82] {
                context.beginPath()
                context.move(to: CGPoint(x: rect.maxX, y: rect.maxY))
                context.addLine(to: CGPoint(x: rect.maxX + cos(delta) * head,
                                           y: rect.maxY + sin(delta) * head))
                context.strokePath()
            }

        case .freehand:
            guard item.points.count > 1 else { return }
            context.setStrokeColor(DS.ExportInk.stroke.cgColor)
            context.setLineWidth(3)
            context.beginPath()
            let first = item.points[0]
            context.move(to: CGPoint(x: first.x, y: Double(canvasHeight) - first.y))
            for point in item.points.dropFirst() {
                context.addLine(to: CGPoint(x: point.x, y: Double(canvasHeight) - point.y))
            }
            context.strokePath()

        case .text, .numbered:
            let label = item.kind == .numbered ? "\(item.number)" : item.text
            guard !label.isEmpty else { return }
            let nsString = label as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 18),
                .foregroundColor: DS.ExportInk.labelText,
                .backgroundColor: DS.ExportInk.labelBackground
            ]
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            nsString.draw(at: CGPoint(x: rect.minX, y: rect.minY), withAttributes: attributes)
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

// MARK: - 录屏

public final class DurnRecordingSession {
    public private(set) var isRecording = false
    /// 已发出 SIGINT、正在等待系统进程退出并封装 MOV。
    /// 状态与 isRecording 分开：录制尚未真正结束前，新按键不能误触发「开始录屏」。
    public private(set) var isStopping = false
    public private(set) var outputURL: URL?
    public private(set) var startedAt: Date?
    /// screencapture 的真实 stdout / stderr。落盘失败时必须能看到系统说了什么，
    /// 不能只报「没有文件」这种没有诊断价值的空话。
    public private(set) var lastDiagnostic = ""
    /// K-039：收尾的真实过程事实（进程是否优雅退出、系统输出、最终字节数）。
    /// 显示器休眠时 `screencapture -v` 会停在 CFRunLoop 等 mach_msg，SIGINT 不生效，
    /// 此时必须把「已强制终止」如实告诉用户，不能只显示一句「没有文件」。
    public private(set) var stopDetail = ""
    private var process: Process?
    /// K-039：系统 screencapture 的 stdout / stderr 改写到本机临时文件。
    /// 之前用 Pipe + readDataToEndOfFile()，SIGINT 后若有子进程仍持有管道写端，
    /// 该调用会无限阻塞（实测 --diagnose-capture 卡 8~17 分钟）。文件读取没有 EOF 等待，
    /// 既能拿到完整真实 stderr，也不会把输入法进程挂住。
    private var outputHandle: FileHandle?
    private var errorHandle: FileHandle?
    private var outputLogPath = ""
    private var errorLogPath = ""
    /// 生产固定用系统 screencapture；单测可注入一段忽略 SIGINT 的桩进程，
    /// 验证「await 停止时不阻塞调用线程」而不依赖真实屏幕录制权限。
    private let recorderPath: String
    private let preflight: () -> Bool
    /// 生产路径把 screencapture 的启动 / 等待 / 强杀全部交给隔离 helper；
    /// 测试注入自定义 recorderPath 时仍走进程内实现，便于无权限环境验证等待语义。
    private let usesWorker: Bool
    /// helper 上报的 screencapture 子进程 PID，取消时可兜底强杀。
    private var workerChildPID: Int32?

    public init(recorderPath: String = DurnCaptureConfig.screenRecorderPath,
                preflight: (() -> Bool)? = nil) {
        self.recorderPath = recorderPath
        self.preflight = preflight ?? { DurnScreenCaptureSymbols.preflight() }
        self.usesWorker = recorderPath == DurnCaptureConfig.screenRecorderPath
    }

    /// 参数构造与 socorin record.rs 同源：系统 screencapture -v，可选 -R 区域与 -g 麦克风。
    public static func arguments(output: URL, rect: CGRect?, includeAudio: Bool) -> [String] {
        var args = ["-v"]
        if let rect, rect.width > 1, rect.height > 1 {
            args.append(String(format: "-R%.0f,%.0f,%.0f,%.0f",
                               rect.origin.x, rect.origin.y, rect.width, rect.height))
        }
        if includeAudio { args.append("-g") }
        args.append(output.path)
        return args
    }

    public func start(rect: CGRect?, includeAudio: Bool, directory: String) async throws -> URL {
        guard !isRecording, !isStopping else { throw DurnRecordingError.alreadyRecording }
        lastDiagnostic = ""
        stopDetail = ""
        let url = DurnScreenCapture.timestampedURL(directory: directory, prefix: "record", extension: "mov")
        if usesWorker {
            let workerRect = rect.map {
                DurnPluginWorkerRect(x: Int($0.origin.x), y: Int($0.origin.y),
                                     width: Int($0.size.width), height: Int($0.size.height))
            }
            do {
                let result = try await DurnPluginWorkerHost.shared(.screenRecording)
                    .startRecording(DurnPluginWorkerRecordingStartPayload(
                        outputPath: url.path, rect: workerRect, includeAudio: includeAudio))
                workerChildPID = result.childPID
                outputURL = url
                startedAt = Date()
                isRecording = true
                return url
            } catch {
                throw Self.recordingError(from: error)
            }
        }
        guard FileManager.default.isExecutableFile(atPath: recorderPath) else {
            throw DurnRecordingError.recorderMissing
        }
        guard preflight() else { throw DurnRecordingError.permissionDenied }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: recorderPath)
        task.arguments = Self.arguments(output: url, rect: rect, includeAudio: includeAudio)
        let token = UUID().uuidString
        let outPath = NSTemporaryDirectory() + "durn-record-\(token).stdout"
        let errPath = NSTemporaryDirectory() + "durn-record-\(token).stderr"
        guard FileManager.default.createFile(atPath: outPath, contents: nil),
              FileManager.default.createFile(atPath: errPath, contents: nil),
              let outHandle = FileHandle(forWritingAtPath: outPath),
              let errHandle = FileHandle(forWritingAtPath: errPath) else {
            throw DurnRecordingError.launchFailed("无法创建录屏诊断日志文件")
        }
        task.standardOutput = outHandle
        task.standardError = errHandle
        outputHandle = outHandle
        errorHandle = errHandle
        outputLogPath = outPath
        errorLogPath = errPath
        do {
            try task.run()
        } catch {
            outHandle.closeFile()
            errHandle.closeFile()
            outputHandle = nil
            errorHandle = nil
            try? FileManager.default.removeItem(atPath: outPath)
            try? FileManager.default.removeItem(atPath: errPath)
            outputLogPath = ""
            errorLogPath = ""
            throw DurnRecordingError.launchFailed(error.localizedDescription)
        }
        process = task
        outputURL = url
        startedAt = Date()
        isRecording = true
        return url
    }

    /// SIGINT 让 screencapture 结束并封装 MOV；返回真实文件状态，不假装成功。
    /// 全程 `async`：进程退出等待用 `Task.sleep` 让出执行权，日志读取与系统临时
    /// MOV 恢复放到 detached 任务，调用线程（IMK 主线程）在停止期间保持可响应。
    @discardableResult
    @MainActor
    public func stop() async -> (url: URL?, exists: Bool, bytes: Int64) {
        guard isRecording, !isStopping else { return (outputURL, false, 0) }
        isStopping = true
        if usesWorker {
            let url = outputURL
            do {
                let result = try await DurnPluginWorkerHost.shared(.screenRecording).stopRecording()
                workerChildPID = nil
                lastDiagnostic = result.diagnostic
                if let path = result.path { outputURL = URL(fileURLWithPath: path) }
                isRecording = false
                isStopping = false
                let systemOutput = lastDiagnostic.isEmpty
                    ? "系统未输出任何 stdout/stderr" : lastDiagnostic
                stopDetail = result.forcedTermination
                    ? "SIGINT 后 8s screencapture 仍未退出，已强制终止；\(systemOutput)；最终 MOV \(result.bytes) 字节"
                    : "SIGINT 后 screencapture 已退出；\(systemOutput)；最终 MOV \(result.bytes) 字节"
                return (outputURL, result.exists, result.bytes)
            } catch {
                // helper 崩溃 / 超时：它拉起的 screencapture 已被强杀，最终文件状态以磁盘为准。
                workerChildPID = nil
                lastDiagnostic = error.localizedDescription
                isRecording = false
                isStopping = false
                stopDetail = "录屏 helper 停止失败：\(error.localizedDescription)"
                let bytes = url.map(Self.fileBytes) ?? 0
                return (url, bytes > 0, bytes)
            }
        }
        let task = process
        let url = outputURL
        let started = startedAt
        let outPath = outputLogPath
        let errPath = errorLogPath
        task?.interrupt()
        let exited = await Self.waitForExit(task, timeout: 8)
        let forcedTermination = !exited
        if forcedTermination {
            // SIGTERM 后仍给系统 1s 收尾；依旧不阻塞调用线程。
            task?.terminate()
            _ = await Self.waitForExit(task, timeout: 1)
        }
        process = nil
        // 关闭自己持有的写端后直接读文件：没有 EOF 等待，也不会占用主线程。
        outputHandle?.closeFile()
        errorHandle?.closeFile()
        outputHandle = nil
        errorHandle = nil
        outputLogPath = ""
        errorLogPath = ""
        // 日志读取 + 3s 有界恢复窗口可能包含大文件复制，放到 detach 的任务执行。
        let finalized = await Task.detached(priority: .userInitiated) {
            await Self.finalize(url: url, startedAt: started,
                                outPath: outPath, errPath: errPath)
        }.value
        lastDiagnostic = finalized.diagnostic
        isRecording = false
        isStopping = false
        // 如实写收尾事实：显示器休眠 / 无 GUI 录制会话时，系统进程会忽略 SIGINT
        // 并停在事件循环里，这里必须明确写出「已强制终止」，绝不伪装成录屏成功。
        let systemOutput = lastDiagnostic.isEmpty
            ? "系统未输出任何 stdout/stderr" : lastDiagnostic
        stopDetail = forcedTermination
            ? "SIGINT 后 8s 进程仍未退出，已发送 SIGTERM 强制终止；\(systemOutput)；最终 MOV \(finalized.bytes) 字节"
            : "SIGINT 后进程已退出；\(systemOutput)；最终 MOV \(finalized.bytes) 字节"
        return (url, finalized.bytes > 0, finalized.bytes)
    }

    /// 取消录屏：终止系统进程，并且**删除**本次尚未完成的文件。
    /// 与 stop() 的区别是「用户明确不要这次结果」，因此绝不留下一个看起来成功的 MOV。
    /// 同样异步等待进程退出，文件删除在后台执行，不阻塞菜单 / 快捷键主线程。
    @discardableResult
    @MainActor
    public func cancel() async -> Bool {
        guard isRecording, !isStopping else { return false }
        isStopping = true
        if usesWorker {
            let url = outputURL
            do {
                _ = try await DurnPluginWorkerHost.shared(.screenRecording).cancelRecording()
            } catch {
                // helper 已崩溃时 cancel 请求没有接收者；主进程仍要兜底强杀已知子进程并删除文件。
                lastDiagnostic = error.localizedDescription
                if let pid = workerChildPID { kill(pid, SIGKILL) }
            }
            workerChildPID = nil
            if let url {
                await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: url)
                }.value
            }
            outputURL = nil
            isRecording = false
            isStopping = false
            stopDetail = "用户取消录屏：已终止并删除本次文件"
            lastDiagnostic = ""
            return true
        }
        let task = process
        let url = outputURL
        let outPath = outputLogPath
        let errPath = errorLogPath
        task?.interrupt()
        let exited = await Self.waitForExit(task, timeout: 5)
        if !exited {
            task?.terminate()
            _ = await Self.waitForExit(task, timeout: 1)
        }
        process = nil
        outputHandle?.closeFile()
        errorHandle?.closeFile()
        outputHandle = nil
        errorHandle = nil
        outputLogPath = ""
        errorLogPath = ""
        await Task.detached(priority: .utility) {
            if !outPath.isEmpty { try? FileManager.default.removeItem(atPath: outPath) }
            if !errPath.isEmpty { try? FileManager.default.removeItem(atPath: errPath) }
            if let url { try? FileManager.default.removeItem(at: url) }
        }.value
        outputURL = nil
        isRecording = false
        isStopping = false
        stopDetail = "用户取消录屏：已终止并删除本次文件"
        lastDiagnostic = ""
        return true
    }

    private static func fileBytes(_ url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func recordingError(from error: Error) -> DurnRecordingError {
        guard let worker = error as? DurnPluginWorkerError else {
            return .launchFailed(error.localizedDescription)
        }
        switch worker {
        case .executableMissing:
            return .helperUnavailable("缺少 durn-plugin-worker；请重新安装 Durn")
        case .disabled:
            return .helperUnavailable("录屏插件已禁用")
        default:
            return .launchFailed(worker.localizedDescription)
        }
    }

    /// 非阻塞等待进程退出：轮询间隔只让出当前任务，不 Sleep 调用线程。
    private static func waitForExit(_ task: Process?, timeout: TimeInterval) async -> Bool {        guard let task else { return true }
        let deadline = Date().addingTimeInterval(timeout)
        while task.isRunning, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return !task.isRunning
    }

    /// 读 screencapture 的真实 stdout/stderr，并在最终路径为空时尝试恢复系统
    /// 临时 MOV。整个函数在后台任务执行，3s 恢复窗口使用 async sleep。
    private static func finalize(url: URL?, startedAt: Date?,
                                 outPath: String, errPath: String) async
        -> (diagnostic: String, bytes: Int64) {
        let outData = outPath.isEmpty ? Data()
            : ((try? Data(contentsOf: URL(fileURLWithPath: outPath))) ?? Data())
        let errData = errPath.isEmpty ? Data()
            : ((try? Data(contentsOf: URL(fileURLWithPath: errPath))) ?? Data())
        let diagnostic = [outData, errData]
            .compactMap { String(data: $0, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
        let attributes = url.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
        var bytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        // macOS 26 的 screencapture -v 先把 MOV 写到系统 ScreenRecordings 目录，
        // 再「移动」到目标路径。沙箱 / TCC 只允许复制、不允许删除或改名时，
        // 系统会输出 "Failed to save to final location" 并留下真实 MOV。
        // 封装是异步的：给 3s 有界窗口反复检查，既不把「还没写完」误判成永久失败，
        // 也不会像旧 Pipe + readDataToEndOfFile() 那样无限等待。
        if bytes == 0, let url, let startedAt {
            let settleDeadline = Date().addingTimeInterval(3)
            while bytes == 0 && Date() < settleDeadline {
                bytes = recoverRecording(into: url, since: startedAt)
                if bytes == 0 { try? await Task.sleep(nanoseconds: 250_000_000) }
            }
        }
        if !outPath.isEmpty { try? FileManager.default.removeItem(atPath: outPath) }
        if !errPath.isEmpty { try? FileManager.default.removeItem(atPath: errPath) }
        return (diagnostic, bytes)
    }

    private static func recoverRecording(into url: URL, since: Date) -> Int64 {
        let directory = NSHomeDirectory()
            + "/Library/Group Containers/group.com.apple.screencapture/ScreenRecordings"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return 0 }
        let threshold = since.addingTimeInterval(-2)
        var best: (path: String, date: Date)?
        for name in names where name.hasSuffix(".mov") && !name.contains(" Trim") {
            let path = directory + "/" + name
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let modified = attributes[.modificationDate] as? Date,
                  modified >= threshold,
                  let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0 else { continue }
            if best == nil || modified > best!.date { best = (path, modified) }
        }
        guard let candidate = best else { return 0 }
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        do {
            try FileManager.default.copyItem(atPath: candidate.path, toPath: url.path)
        } catch { return 0 }
        let copied = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (copied?[.size] as? NSNumber)?.int64Value ?? 0
    }
}

public enum DurnRecordingError: Error, Equatable, CustomStringConvertible {
    case alreadyRecording
    case recorderMissing
    case permissionDenied
    case helperUnavailable(String)
    case launchFailed(String)

    public var description: String {
        switch self {
        case .alreadyRecording: return "已经在录制中"
        case .recorderMissing: return "缺少系统 /usr/sbin/screencapture"
        case .permissionDenied: return "屏幕录制权限未授予"
        case .helperUnavailable(let message): return "录屏隔离进程不可用：\(message)"
        case .launchFailed(let message): return "录屏启动失败：\(message)"
        }
    }
}
