import AppKit
import CoreGraphics
import Foundation
import DurnProtocol

// K-034：截图 / 标注 / OCR / 翻译 / 录屏的唯一状态真源。
// UI 只调用这里的动作；诊断与单测也直接调用同一套动作，不存在「界面能点、逻辑没做」的假实现。
// 所有图片/文本只落本机 DurnCapturePaths，不上传、不写进日志。

public final class DurnCaptureCenter {
    /// K-039：用户可以改保存目录，因此路径是可变状态（仍只由 Center 自己改）。
    public private(set) var paths: DurnCapturePaths

    /// 快捷键动作与窗口共用同一个实例，避免「窗口里刚录完、快捷键又起一个 Center」
    /// 造成两份互相看不见的 isRecording 状态。
    public static let shared = DurnCaptureCenter(paths: .resolved())

    public private(set) var capability: DurnCaptureCapability
    public private(set) var mode: DurnCaptureMode = .fullscreen
    public private(set) var currentImage: CGImage?
    public private(set) var imageLabel = "尚未截图"
    public private(set) var annotations: [DurnAnnotation] = []
    /// 撤销栈：只记录「被撤销掉、还能重做」的标注，新增标注会清空它。
    public private(set) var undoneAnnotations: [DurnAnnotation] = []
    public private(set) var lastSavedURL: URL?
    public private(set) var ocrText = ""
    public private(set) var outcomes: [DurnTranslationOutcome] = []
    public private(set) var llmConfig: DurnLLMConfig
    public private(set) var includeAudio = false
    public private(set) var lastRecordingURL: URL?
    public private(set) var lastRecordingBytes: Int64 = 0
    public private(set) var recordingDiagnostic = ""
    public private(set) var statusText = "就绪 · 图片、录屏与译文只保存在本机"
    public private(set) var lastError = ""

    public let recording = DurnRecordingSession()
    private var configObserver: NSObjectProtocol?
    private let screenCapturer: () -> CGImage?
    private let ocrRunner: (CGImage) -> DurnCaptureOCR.Result
    /// 单测注入抓屏实现时跳过真实 TCC 预检，避免测试机未授权导致无法验证异步边界。
    private let bypassPermissionCheck: Bool

    public init(paths: DurnCapturePaths = .applicationSupport(),
                screenCapture: (() -> CGImage?)? = nil,
                ocr: ((CGImage) -> DurnCaptureOCR.Result)? = nil) {
        self.paths = paths
        self.capability = DurnCaptureEnvironment.snapshot(paths: paths)
        self.llmConfig = DurnLLMConfigStore.load(paths: paths)
        self.screenCapturer = screenCapture ?? { DurnScreenCapture.captureDisplay() }
        self.ocrRunner = ocr ?? { DurnCaptureOCR.recognize($0) }
        self.bypassPermissionCheck = screenCapture != nil
        // K-036：统一 AI 配置窗口保存后，K-034 三通道必须立刻读到新配置，
        // 不能还用启动时的缓存，否则「改了配置不生效」就是假实现。
        configObserver = NotificationCenter.default.addObserver(
            forName: DurnAIConfigActions.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.llmConfig = DurnLLMConfigStore.load(paths: self.paths)
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    // MARK: - 环境与权限

    @discardableResult
    public func refreshCapability() -> DurnCaptureCapability {
        capability = DurnCaptureEnvironment.snapshot(paths: paths)
        return capability
    }

    @discardableResult
    public func requestPermission() -> Bool {
        let granted = DurnCaptureEnvironment.requestScreenCaptureAccess()
        _ = refreshCapability()
        statusText = granted
            ? "已申请屏幕录制权限；如系统设置里仍未允许，请打开后回到本窗口"
            : "系统未弹出授权，可能已授权、已拒绝，或当前运行位置不允许授权"
        if !granted, let issue = capability.installIssue, !issue.isEmpty {
            lastError = DurnCaptureEnvironment.installIssueMessage(issue)
        }
        return granted
    }

    public func setMode(_ value: DurnCaptureMode) {
        mode = value
        statusText = "截图模式：\(value.displayName)"
    }

    public func setIncludeAudio(_ value: Bool) {
        includeAudio = value
        statusText = value ? "录屏将包含麦克风声音" : "录屏不包含声音"
    }

    // MARK: - 截图

    /// 真抓屏。rect 是「图像像素坐标」；nil 表示整屏。
    /// 未授权、CGDisplayCreateImage 返回 nil、或写盘失败都如实报错，绝不产出占位图。
    @discardableResult
    public func capture(rectInPixels: CGRect? = nil) -> URL? {
        lastError = ""
        guard capability.canScreenshot else {
            lastError = capability.note
            statusText = "截图失败：\(lastError)"
            return nil
        }
        guard let full = DurnScreenCapture.captureDisplay() else {
            lastError = "屏幕录制权限未授予或系统拒绝抓屏"
            statusText = "截图失败：\(lastError)"
            return nil
        }
        let image: CGImage?
        if let rectInPixels {
            image = DurnScreenCapture.crop(full, to: rectInPixels)
            imageLabel = "区域截图 · \(Int(rectInPixels.width))×\(Int(rectInPixels.height)) px"
        } else {
            image = full
            imageLabel = "全屏截图 · \(full.width)×\(full.height) px"
        }
        guard let image else {
            lastError = "选区无效或超出屏幕范围"
            statusText = "截图失败：\(lastError)"
            return nil
        }
        return store(image, label: imageLabel)
    }

    /// AppKit 全局点坐标（左下原点）→ CGDisplayCreateImage 的像素坐标（左上原点）。
    /// 主屏 frame 可能是负值（外接显示器摆在主屏左侧），必须逐项换算；Retina 还要乘 backingScaleFactor。
    public static func pixelRect(fromAppKitRect rect: CGRect,
                                 mainFrame: CGRect = NSScreen.main?.frame ?? .zero,
                                 mainDisplayBounds: CGRect = CGDisplayBounds(CGMainDisplayID()),
                                 scale: CGFloat = NSScreen.main?.backingScaleFactor ?? 1) -> CGRect {
        let x = (rect.minX - mainFrame.minX) + mainDisplayBounds.minX
        let y = (mainFrame.maxY - rect.maxY) + mainDisplayBounds.minY
        return CGRect(x: x * scale, y: y * scale,
                      width: rect.width * scale, height: rect.height * scale)
    }

    @discardableResult
    public func captureRegion(appKitRect: CGRect) -> URL? {
        capture(rectInPixels: Self.pixelRect(fromAppKitRect: appKitRect))
    }

    /// 异步截图：CGDisplayCreateImage / 裁剪 / PNG 编码全部在后台队列，
    /// 完成后回主线程更新窗口状态。窗口在抓屏期间仍可拖动、切页和响应输入。
    @discardableResult
    @MainActor
    public func captureAsync(rectInPixels: CGRect? = nil) async -> URL? {
        lastError = ""
        if !bypassPermissionCheck {
            guard capability.canScreenshot else {
                lastError = capability.note
                statusText = "截图失败：\(lastError)"
                return nil
            }
            return await captureViaWorker(rectInPixels: rectInPixels)
        }
        let capturer = screenCapturer
        let captured: CGImage? = (try? await DurnPluginRuntimeCenter.shared.perform(.screenshot) {
            capturer()
        }) ?? nil
        guard let full = captured else {
            lastError = "屏幕录制权限未授予或系统拒绝抓屏"
            statusText = "截图失败：\(lastError)"
            return nil
        }
        let image: CGImage?
        let label: String
        if let rectInPixels {
            image = (try? await DurnPluginRuntimeCenter.shared.perform(.screenshot) {
                DurnScreenCapture.crop(full, to: rectInPixels)
            }) ?? nil
            label = "区域截图 · \(Int(rectInPixels.width))×\(Int(rectInPixels.height)) px"
        } else {
            image = full
            label = "全屏截图 · \(full.width)×\(full.height) px"
        }
        guard let image else {
            lastError = "选区无效或超出屏幕范围"
            statusText = "截图失败：\(lastError)"
            return nil
        }
        return await persistAsync(image, label: label)
    }

    @discardableResult
    @MainActor
    private func captureViaWorker(rectInPixels: CGRect?) async -> URL? {
        guard paths.ensureDirectories() else {
            lastError = "本机保存目录不可写：\(paths.screenshots)"
            statusText = "保存失败：\(lastError)"
            return nil
        }
        let url = DurnScreenCapture.timestampedURL(directory: paths.screenshots,
                                                   prefix: "shot", extension: "png")
        let rect = rectInPixels.map {
            DurnPluginWorkerRect(x: Int($0.origin.x), y: Int($0.origin.y),
                                 width: Int($0.width), height: Int($0.height))
        }
        let payload = DurnPluginWorkerScreenshotPayload(
            outputPath: url.path, rect: rect, runOCR: false)
        do {
            let result = try await DurnPluginWorkerHost.shared(.screenshot)
                .requestScreenshot(payload, timeout: 15)
            let loaded: CGImage?
            if let path = result.path {
                loaded = await Task.detached(priority: .userInitiated) {
                    DurnScreenCapture.loadPNG(atPath: path)
                }.value
            } else {
                loaded = nil
            }
            guard let image = loaded else {
                lastError = "helper 未返回可读取的 PNG"
                statusText = "截图失败：\(lastError)"
                return nil
            }
            let label = rectInPixels == nil
                ? "全屏截图 · \(result.width)×\(result.height) px"
                : "区域截图 · \(result.width)×\(result.height) px"
            return adopt(image, label: label, url: url)
        } catch {
            lastError = error.localizedDescription
            statusText = "截图失败：\(lastError)"
            return nil
        }
    }

    @discardableResult
    @MainActor
    public func captureRegionAsync(appKitRect: CGRect) async -> URL? {
        await captureAsync(rectInPixels: Self.pixelRect(fromAppKitRect: appKitRect))
    }

    /// AppKit 全局点坐标 → 系统 screencapture -R 的屏幕点坐标（左上原点，不乘 Retina 缩放）。
    /// 区域录屏必须与区域截图分开换算：-R 收的是点，CGDisplayCreateImage 收的是像素。
    public static func screenRect(fromAppKitRect rect: CGRect,
                                  mainFrame: CGRect = NSScreen.main?.frame ?? .zero,
                                  mainDisplayBounds: CGRect = CGDisplayBounds(CGMainDisplayID())) -> CGRect {
        let x = (rect.minX - mainFrame.minX) + mainDisplayBounds.minX
        let y = (mainFrame.maxY - rect.maxY) + mainDisplayBounds.minY
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    /// 诊断注入程序生成的测试图，走与真实截图完全相同的落盘 / OCR / 标注链路。
    @discardableResult
    public func loadForDiagnostics(_ image: CGImage, label: String) -> URL? {
        currentImage = image
        imageLabel = label
        annotations = []
        undoneAnnotations = []
        ocrText = ""
        outcomes = []
        lastError = ""
        return store(image, label: label)
    }

    @discardableResult
    private func store(_ image: CGImage, label: String) -> URL? {
        guard paths.ensureDirectories() else {
            lastError = "本机保存目录不可写：\(paths.screenshots)"
            statusText = "保存失败：\(lastError)"
            return nil
        }
        let url = DurnScreenCapture.timestampedURL(directory: paths.screenshots,
                                                   prefix: "shot", extension: "png")
        guard DurnScreenCapture.writePNG(image, to: url) else {
            lastError = "PNG 写入失败：\(url.lastPathComponent)"
            statusText = "保存失败：\(lastError)"
            return nil
        }
        return adopt(image, label: label, url: url)
    }

    /// 后台完成 PNG 编码后，回主线程把结果写进唯一状态源。
    @MainActor
    private func persistAsync(_ image: CGImage, label: String) async -> URL? {
        guard paths.ensureDirectories() else {
            lastError = "本机保存目录不可写：\(paths.screenshots)"
            statusText = "保存失败：\(lastError)"
            return nil
        }
        let url = DurnScreenCapture.timestampedURL(directory: paths.screenshots,
                                                   prefix: "shot", extension: "png")
        let written = (try? await DurnPluginRuntimeCenter.shared.perform(.screenshot) {
            DurnScreenCapture.writePNG(image, to: url)
        }) ?? false
        guard written else {
            lastError = "PNG 写入失败：\(url.lastPathComponent)"
            statusText = "保存失败：\(lastError)"
            return nil
        }
        return adopt(image, label: label, url: url)
    }

    private func adopt(_ image: CGImage, label: String, url: URL) -> URL? {
        currentImage = image
        imageLabel = label
        annotations = []
        undoneAnnotations = []
        ocrText = ""
        outcomes = []
        lastSavedURL = url
        // K-039：截图（含快捷键触发）必须留下可查的本机落盘记录，
        // 字节数取真实 stat，不把「写函数返回 true」直接当成成功。
        recordOutput(action: "screenshot", url: url,
                     note: "自动保存到本机截图目录")
        let bytes = DurnCaptureOutputStore.fileSize(url.path)
        statusText = bytes > 0
            ? "已保存 \(url.lastPathComponent)，\(bytes) 字节 → \(paths.screenshots)"
            : "保存失败：\(url.lastPathComponent) 文件为空"
        if bytes == 0 {
            lastError = "PNG 落盘后文件为 0 字节"
            return nil
        }
        return url
    }

    /// 输出账本的唯一写入口。文件不存在 / 0 字节也如实记一条 ok=false，
    /// 绝不因为「调用了写函数」就记成功。
    @discardableResult
    private func recordOutput(action: String, url: URL?, ok: Bool? = nil,
                              note: String) -> DurnCaptureOutputRecord {
        let path = url?.path ?? ""
        let bytes = DurnCaptureOutputStore.fileSize(path)
        let succeeded = ok ?? (bytes > 0)
        let record = DurnCaptureOutputRecord(
            action: action, path: path, bytes: bytes,
            ok: succeeded,
            note: succeeded ? note : (note + " · 文件不存在或为 0 字节"))
        _ = DurnCaptureOutputStore.append(record, paths: paths)
        NotificationCenter.default.post(name: DurnCaptureActions.didUpdateNotification,
                                        object: nil)
        return record
    }

    // MARK: - 标注

    @discardableResult
    public func addAnnotation(kind: DurnAnnotationKind, rect: CGRect,
                              text: String = "", number: Int? = nil) -> DurnAnnotation {
        let nextNumber = number ?? annotations.filter { $0.kind == .numbered }.count + 1
        let item = DurnAnnotation(kind: kind, rect: DurnCaptureRect(rect),
                                  text: text, number: nextNumber)
        annotations.append(item)
        // 新标注产生后，旧的「重做」分支必须作废，否则重做会把已被覆盖的历史塞回来。
        undoneAnnotations = []
        statusText = "已添加\(kind.displayName)标注 · 共 \(annotations.count) 个"
        return item
    }

    public var canUndoAnnotation: Bool { !annotations.isEmpty }
    public var canRedoAnnotation: Bool { !undoneAnnotations.isEmpty }

    /// 撤销最近一条标注：移入重做栈，像素导出仍以当前 annotations 为准。
    @discardableResult
    public func undoAnnotation() -> Bool {
        guard let last = annotations.popLast() else {
            statusText = "没有可撤销的标注"
            return false
        }
        undoneAnnotations.append(last)
        statusText = "已撤销\(last.kind.displayName)标注 · 剩余 \(annotations.count) 个"
        return true
    }

    /// 重做最近一次撤销：按撤销的逆序恢复。
    @discardableResult
    public func redoAnnotation() -> Bool {
        guard let item = undoneAnnotations.popLast() else {
            statusText = "没有可重做的标注"
            return false
        }
        annotations.append(item)
        statusText = "已重做\(item.kind.displayName)标注 · 共 \(annotations.count) 个"
        return true
    }

    public func clearAnnotations() {
        annotations = []
        undoneAnnotations = []
        statusText = "已清空标注，原图不变"
    }

    /// 把标注真正烧进像素并另存 PNG；原图与标注列表保留，用户可以继续编辑 / 再次导出。
    /// 不走 store()：store 会在换图时清空标注与译文，导出复用它会把编辑态一起清掉。
    @discardableResult
    public func renderAndSave() -> URL? {
        guard let currentImage else {
            lastError = "还没有截图"
            statusText = "标注保存失败：\(lastError)"
            return nil
        }
        guard !annotations.isEmpty else {
            lastError = "没有标注可保存"
            statusText = "标注保存失败：\(lastError)"
            return nil
        }
        guard let rendered = DurnAnnotationRenderer.render(image: currentImage,
                                                           annotations: annotations) else {
            lastError = "标注渲染失败，CGContext 无法创建"
            statusText = "标注保存失败：\(lastError)"
            return nil
        }
        guard paths.ensureDirectories() else {
            lastError = "本机保存目录不可写"
            statusText = "标注保存失败：\(lastError)"
            return nil
        }
        let url = DurnScreenCapture.timestampedURL(directory: paths.screenshots,
                                                   prefix: "annotated", extension: "png")
        guard DurnScreenCapture.writePNG(rendered, to: url) else {
            lastError = "PNG 写入失败：\(url.lastPathComponent)"
            statusText = "标注保存失败：\(lastError)"
            return nil
        }
        lastSavedURL = url
        recordOutput(action: "annotated", url: url, note: "标注图导出")
        statusText = "已导出标注图 \(url.lastPathComponent)，保留原图与 \(annotations.count) 条标注"
        lastError = ""
        return url
    }

    // MARK: - OCR 与翻译

    @discardableResult
    public func runOCR() -> String {
        guard let currentImage else {
            ocrText = ""
            lastError = "还没有截图，无法识别文字"
            statusText = "OCR：\(lastError)"
            return ""
        }
        let result = ocrRunner(currentImage)
        ocrText = result.text
        statusText = result.lines.isEmpty
            ? "OCR 完成：这张图里没有识别到文字，不会填充占位内容"
            : "OCR 完成：识别到 \(result.lines.count) 行文字"
        lastError = ""
        return ocrText
    }

    /// 异步 OCR：Vision 识别放到后台，完成后再回主线程更新右栏与状态。
    @discardableResult
    @MainActor
    public func runOCRAsync() async -> String {
        guard let currentImage else {
            ocrText = ""
            lastError = "还没有截图，无法识别文字"
            statusText = "OCR：\(lastError)"
            return ""
        }
        if !bypassPermissionCheck, let path = lastSavedURL?.path {
            statusText = "OCR 识别中…"
            do {
                let result = try await DurnPluginWorkerHost.shared(.screenshot)
                    .requestScreenshot(
                        DurnPluginWorkerScreenshotPayload(inputPath: path, runOCR: true),
                        timeout: 30)
                ocrText = result.ocrText
                statusText = result.ocrLines.isEmpty
                    ? "OCR 完成：这张图里没有识别到文字，不会填充占位内容"
                    : "OCR 完成：识别到 \(result.ocrLines.count) 行文字"
                lastError = ""
                return ocrText
            } catch {
                lastError = error.localizedDescription
                statusText = "OCR 失败：\(lastError)"
                return ""
            }
        }
        let recognizer = ocrRunner
        statusText = "OCR 识别中…"
        let result = (try? await DurnPluginRuntimeCenter.shared.perform(.translation) {
            recognizer(currentImage)
        }) ?? DurnCaptureOCR.Result(lines: [])
        ocrText = result.text
        statusText = result.lines.isEmpty
            ? "OCR 完成：这张图里没有识别到文字，不会填充占位内容"
            : "OCR 完成：识别到 \(result.lines.count) 行文字"
        lastError = ""
        return ocrText
    }

    @discardableResult
    public func runTranslations(text: String? = nil) async -> [DurnTranslationOutcome] {
        let source = text ?? ocrText
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            outcomes = []
            lastError = "没有可翻译的文字：先截图并做 OCR，或手动输入原文"
            statusText = "翻译：\(lastError)"
            return outcomes
        }
        outcomes = await DurnTranslationProviders.translateAll(source, config: llmConfig)
        let success = outcomes.filter(\.isSuccess).count
        statusText = "三通道翻译完成：\(success)/3 成功，其余为真实失败原因"
        lastError = ""
        return outcomes
    }

    /// 某个通道没有译文时，「复制 / 上屏」必须给出明确反馈，不能点了没反应。
    public func noteEmptyResult(_ channel: String) {
        lastError = "「\(channel)」通道没有译文可复制 / 上屏；真实原因见卡片状态"
        statusText = lastError
    }

    public func clearTranslationResults() {
        outcomes = []
        statusText = "已清空三通道译文，OCR 原文保留"
        lastError = ""
    }

    public func statusForSelection(_ tool: String) {
        statusText = "当前标注工具：\(tool) · 在图片上拖拽即可添加真实标注"
    }

    @discardableResult
    public func setLLMConfig(endpoint: String, model: String, apiKey: String) -> Bool {
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEndpoint.isEmpty, !trimmedModel.isEmpty else {
            lastError = "端点与模型都不能为空"
            statusText = "LLM 配置：\(lastError)"
            return false
        }
        // 保留用户已填的密钥：界面里的密码框为空表示「不修改」，不是「清空密钥」。
        let key = apiKey.isEmpty ? llmConfig.apiKey : apiKey
        let value = DurnLLMConfig(endpoint: trimmedEndpoint, model: trimmedModel, apiKey: key)
        guard DurnLLMConfigStore.save(value, paths: paths) else {
            lastError = "LLM 配置写入失败，本机文件不可写"
            statusText = "LLM 配置：\(lastError)"
            return false
        }
        llmConfig = value
        statusText = "LLM 配置已保存到本机，权限 0600：\(value.safeSummary)"
        lastError = ""
        return true
    }

    // MARK: - 录屏

    @discardableResult
    public func startRecording(appKitRect: CGRect? = nil) async -> URL? {
        lastError = ""
        guard capability.canRecord else {
            lastError = capability.note
            statusText = "录屏失败：\(lastError)"
            return nil
        }
        do {
            let screenRect = appKitRect.map { Self.screenRect(fromAppKitRect: $0) }
            let url = try await recording.start(rect: screenRect, includeAudio: includeAudio,
                                                directory: paths.recordings)
            lastRecordingURL = url
            lastRecordingBytes = 0
            statusText = "录制中 → \(url.lastPathComponent)，再点一次停止"
            DurnPluginRuntimeCenter.shared.report(.screenRecording, .running, "录屏进行中")
            return url
        } catch let error as DurnRecordingError {
            lastError = error.description
            statusText = "录屏失败：\(lastError)"
            DurnPluginRuntimeCenter.shared.report(.screenRecording, .failed, lastError)
            return nil
        } catch {
            lastError = error.localizedDescription
            statusText = "录屏失败：\(lastError)"
            DurnPluginRuntimeCenter.shared.report(.screenRecording, .failed, lastError)
            return nil
        }
    }

    @discardableResult
    @MainActor
    public func stopRecording() async -> (exists: Bool, bytes: Int64) {
        DurnPluginRuntimeCenter.shared.report(.screenRecording, .stopping, "正在停止并封装 MOV")
        let result = await recording.stop()
        // K-039：系统 stdout/stderr 常常为空（显示器休眠时尤其如此），把录屏会话的
        // 真实收尾事实并进诊断，用户在窗口里能看到「为什么没有 MOV」，而不是空话。
        recordingDiagnostic = [recording.lastDiagnostic, recording.stopDetail]
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
        lastRecordingURL = result.url
        lastRecordingBytes = result.bytes
        statusText = result.exists
            ? "录制完成：\(result.url?.lastPathComponent ?? "") · \(result.bytes) 字节 · 本机"
            : "录制结束，最终路径没有有效文件：\(result.url?.lastPathComponent ?? "无输出")"
        if !result.exists {
            lastError = recordingDiagnostic.isEmpty
                ? "录制文件不存在或为 0 字节"
                : "录制文件不存在或为 0 字节 · 系统输出：\(recordingDiagnostic)"
        }
        // K-039：录屏的文件结果必须能在本地查到；失败也记 ok=false 与真实原因。
        recordOutput(action: "screenRecording", url: result.url,
                     ok: result.exists,
                     note: result.exists
                        ? "录屏停止并封装 MOV"
                        : "录屏停止后最终路径无有效文件：\(recordingDiagnostic)")
        DurnPluginRuntimeCenter.shared.report(
            .screenRecording,
            result.exists ? .idle : .failed,
            result.exists ? "录屏完成" : (lastError.isEmpty ? "录屏失败" : lastError))
        return (result.exists, result.bytes)
    }

    /// 取消录屏：不保存任何文件，并在输出账本里如实记一条 ok=false。
    @discardableResult
    @MainActor
    public func cancelRecording() async -> Bool {
        guard recording.isRecording, !recording.isStopping else {
            lastError = "当前没有正在进行的录屏"
            statusText = "取消录屏：\(lastError)"
            return false
        }
        DurnPluginRuntimeCenter.shared.report(.screenRecording, .stopping, "正在取消录屏")
        let cancelled = await recording.cancel()
        lastRecordingURL = nil
        lastRecordingBytes = 0
        recordingDiagnostic = recording.stopDetail
        statusText = "已取消本次录屏，未保存任何文件"
        lastError = ""
        recordOutput(action: "screenRecording", url: nil, ok: false,
                     note: "用户取消录屏，不保留文件")
        DurnPluginRuntimeCenter.shared.report(.screenRecording, .idle, "录屏已取消")
        return cancelled
    }

    // MARK: - 输出动作

    @discardableResult
    public func copyToPasteboard(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        let ok = NSPasteboard.general.setString(text, forType: .string)
        statusText = ok ? "已复制到剪贴板" : "复制失败：系统剪贴板不可用"
        return ok
    }

    @discardableResult
    public func copyImageToPasteboard() -> Bool {
        guard let currentImage else { return false }
        NSPasteboard.general.clearContents()
        let ok = NSPasteboard.general.writeObjects([NSImage(cgImage: currentImage,
                                                            size: NSSize(width: currentImage.width,
                                                                         height: currentImage.height))])
        statusText = ok ? "已复制图片到剪贴板" : "图片复制失败"
        return ok
    }

    public func sendToInput(_ text: String) {
        guard !text.isEmpty else { return }
        NotificationCenter.default.post(name: DurnRecorderActions.sendTextNotification,
                                        object: nil,
                                        userInfo: [DurnRecorderActions.textKey: text])
        statusText = "已发送 \(text.count) 字到当前输入框"
    }

    public func revealScreenshots() {
        let url = URL(fileURLWithPath: paths.screenshots, isDirectory: true)
        _ = paths.ensureDirectories()
        NSWorkspace.shared.open(url)
        statusText = "已打开本机保存目录"
    }

    // MARK: - K-039 本地文件保存（配置 / 另存为 / Finder）

    /// 用户选择的新保存根目录。真写本机 JSON、真建目录、真重载配置与能力；
    /// 已有文件不搬家、不删除，避免「改了目录就找不到旧截图」。
    /// `configurationRoot` 只给单测 / 诊断注入隔离目录，生产传 nil 写用户真实配置。
    @discardableResult
    public func setSaveRoot(_ raw: String, configurationRoot: String? = nil) -> Bool {
        guard let normalized = DurnCaptureSaveSettingsStore.normalized(raw) else {
            lastError = "保存目录不能为空"
            statusText = "保存目录设置失败：\(lastError)"
            return false
        }
        let candidate = DurnCapturePaths(root: normalized)
        guard candidate.ensureDirectories() else {
            lastError = "目录不可写或无法创建：\(normalized)"
            statusText = "保存目录设置失败：\(lastError)"
            return false
        }
        guard DurnCaptureSaveSettingsStore.save(
            DurnCaptureSaveSettings(root: normalized), root: configurationRoot) else {
            lastError = "保存目录配置写入失败：\(DurnCaptureSaveSettingsStore.configPath(root: configurationRoot))"
            statusText = "保存目录设置失败：\(lastError)"
            return false
        }
        paths = candidate
        llmConfig = DurnLLMConfigStore.load(paths: paths)
        _ = refreshCapability()
        statusText = "保存目录已改为 \(normalized)，已有文件不会被移动或删除"
        lastError = ""
        NotificationCenter.default.post(name: DurnCaptureActions.didUpdateNotification,
                                        object: nil)
        return true
    }

    /// 把文件真复制到用户指定的路径。不修改源文件；目标同名时先移除再复制，
    /// 与 NSSavePanel 的覆盖语义一致。字节数取真实 stat，0 字节算失败。
    public static func exportFile(from source: URL, to destination: URL) -> DurnCaptureFileExport {
        guard FileManager.default.fileExists(atPath: source.path),
              DurnCaptureOutputStore.fileSize(source.path) > 0 else {
            return .failure("源文件不存在或为 0 字节：\(source.lastPathComponent)")
        }
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            return .failure("复制失败：\(error.localizedDescription)")
        }
        let bytes = DurnCaptureOutputStore.fileSize(destination.path)
        guard bytes > 0 else { return .failure("目标文件为 0 字节：\(destination.lastPathComponent)") }
        return DurnCaptureFileExport(ok: true, path: destination.path, bytes: bytes,
                                     note: "已从 \(source.lastPathComponent) 另存")
    }

    @discardableResult
    public func saveCurrentImage(to destination: URL) -> DurnCaptureFileExport {
        guard let source = lastSavedURL else { return .failure("还没有截图可另存") }
        return export(source: source, to: destination, action: "exportScreenshot")
    }

    @discardableResult
    public func saveLastRecording(to destination: URL) -> DurnCaptureFileExport {
        guard let source = lastRecordingURL else { return .failure("还没有录屏文件可另存") }
        return export(source: source, to: destination, action: "exportRecording")
    }

    private func export(source: URL, to destination: URL,
                        action: String) -> DurnCaptureFileExport {
        let result = Self.exportFile(from: source, to: destination)
        if result.ok {
            recordOutput(action: action, url: destination, note: result.note)
            statusText = "已另存 \(destination.lastPathComponent)，\(result.bytes) 字节 → \(destination.path)"
            lastError = ""
        } else {
            lastError = result.note
            statusText = "另存失败：\(result.note)"
        }
        return result
    }

    /// 单测 / 诊断只注入「最近一次录屏文件的真实路径」，用于验证另存为链路。
    /// 它不改动 isRecording，也不伪造录屏成功；文件必须由调用方先真实写到磁盘。
    public func injectRecordingURLForDiagnostics(_ url: URL) {
        lastRecordingURL = url
        lastRecordingBytes = DurnCaptureOutputStore.fileSize(url.path)
    }

    /// 从输出账本里找最近一个真实存在的本地文件，在 Finder 中选中它。
    public func revealLastFile() {
        guard let record = DurnCaptureOutputStore.load(paths).last(where: {
            $0.ok && !$0.path.isEmpty && FileManager.default.fileExists(atPath: $0.path)
        }) else {
            lastError = "还没有已保存的本地截图或录屏文件"
            statusText = lastError
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)])
        statusText = "已在 Finder 中显示 \(record.path)，\(record.bytes) 字节"
        lastError = ""
    }

    public func clearAll() {
        currentImage = nil
        imageLabel = "尚未截图"
        annotations = []
        undoneAnnotations = []
        ocrText = ""
        outcomes = []
        lastError = ""
        statusText = "已清空当前截图与译文，本机已保存的文件不会被删除"
    }

    public var displayImage: CGImage? {
        guard let currentImage else { return nil }
        return DurnAnnotationRenderer.render(image: currentImage, annotations: annotations)
            ?? currentImage
    }
}
