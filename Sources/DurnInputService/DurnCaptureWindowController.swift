import AppKit
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

// K-034：截图 / 标注 / 截图翻译 / 录屏的 AppKit 窗口。
// 三页共用同一个 DurnCaptureCenter；每个按钮都调用 Center 的真实动作，
// 没有「只改界面文字」的占位实现。诊断注入隔离目录后走完全相同的链路。

/// 页面容器使用 AppKit 默认（非翻转）坐标系：布局里所有 y 都从窗口底部算。
/// K-028 已踩过 flipped 容器 + 从上往下 frame 导致整页倒置的坑，这里统一口径。
/// 只有真正需要「左上原点」的图像画布 DurnAnnotationCanvas 才 isFlipped = true。
private final class CapturePageView: NSView {}

/// 三个独立操作对应的直达页：截图 / 截图翻译 / 录屏。
/// 菜单与快捷键各自绑定一个 section，不再合并成单一入口。
public enum DurnCaptureSection: String {
    case screenshot
    case translate
    case recording
}

public struct DurnCaptureWindowState: Codable, Equatable {
    public var page: String
    public var windowTitle: String
    public var actionButtons: [String]
    public var capabilityText: String
    public var screenCaptureAuthorized: Bool
    public var canScreenshot: Bool
    public var canRecord: Bool
    public var mode: String
    public var includeAudio: Bool
    public var imageLabel: String
    public var hasImage: Bool
    public var imagePixelSize: String
    public var annotationCount: Int
    public var annotationKinds: [String]
    public var lastSavedFile: String
    public var ocrText: String
    public var translationChannels: [String]
    public var translationStatuses: [String]
    public var translationDetails: [String]
    public var translatedTexts: [String]
    public var llmSummary: String
    public var llmEndpoint: String
    public var llmModel: String
    public var recordingState: String
    public var recordingBytes: Int64
    public var statusText: String
    public var lastError: String
}

private final class DurnAnnotationCanvas: NSView {
    var image: NSImage?
    var activeKind: DurnAnnotationKind = .rectangle
    var onDrawRect: ((CGRect) -> Void)?
    private var start: NSPoint?
    private var current: NSPoint?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        DS.current.surfaceAlt.setFill()
        bounds.fill()
        if let image {
            // 视图是 flipped（左上原点），必须 respectFlipped，否则预览图会上下颠倒，
            // 与标注坐标（同样左上原点）错位。导出 PNG 由 CGContext 单独翻转。
            image.draw(in: fittedRect, from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
        } else {
            let hint = "尚未截图 · 先到「截图 / 录屏」页抓一张图" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: DS.current.textSecondary
            ]
            let size = hint.size(withAttributes: attributes)
            hint.draw(at: NSPoint(x: bounds.midX - size.width / 2,
                                  y: bounds.midY - size.height / 2),
                      withAttributes: attributes)
        }
        if let start, let current {
            let rect = DurnRegionSelector.normalizedRect(from: start, to: current)
            DS.ExportInk.stroke.setStroke()
            let path = NSBezierPath(rect: rect)
            path.lineWidth = 2
            path.stroke()
        }
    }

    /// 等比缩放后的图片区域：预览与点击换算必须共用同一份几何，避免拉伸变形。
    private var fittedRect: CGRect {
        guard let image, image.size.width > 0, image.size.height > 0,
              bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// 视图坐标 → 图像像素坐标。canvas 是 flipped（左上原点），与标注渲染口径一致。
    private func imageRect(_ viewRect: CGRect) -> CGRect {
        guard let image, image.size.width > 0, image.size.height > 0 else { return .zero }
        let target = fittedRect
        guard target.width > 0, target.height > 0 else { return .zero }
        let sx = image.size.width / target.width
        let sy = image.size.height / target.height
        // 限制在图片内，避免在留白处拖拽产生越界标注。
        let x = max(0, min(target.width, viewRect.minX - target.minX))
        let y = max(0, min(target.height, viewRect.minY - target.minY))
        let w = max(0, min(target.width - x, viewRect.width))
        let h = max(0, min(target.height - y, viewRect.height))
        return CGRect(x: x * sx, y: y * sy, width: w * sx, height: h * sy)
    }

    override func mouseDown(with event: NSEvent) {
        guard image != nil else { return }
        start = convert(event.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard start != nil else { return }
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start, let current else { return }
        let viewRect = DurnRegionSelector.normalizedRect(from: start, to: current)
        self.start = nil
        self.current = nil
        needsDisplay = true
        let rect = imageRect(viewRect)
        guard rect.width > 3, rect.height > 3 else { return }
        onDrawRect?(rect)
    }
}

public final class DurnCaptureWindowController: NSObject {
    public static let shared = DurnCaptureWindowController()

    private static let width: CGFloat = 940
    // K-039：加高 60pt，在录屏区与预览区之间腾出一行「保存到本地」真动作按钮。
    private static let height: CGFloat = 760

    private var window: NSWindow?

    /// K-041 诊断只读接口：验证 accessory 进程里窗口的真实呈现属性。
    var windowForDiagnostics: NSWindow? { window }
    private let center: DurnCaptureCenter
    private var currentPage = "capture"
    private var observers: [NSObjectProtocol] = []

    private let capturePage = CapturePageView()
    private let annotatePage = CapturePageView()
    private let translatePage = CapturePageView()

    private let capabilityLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let imageInfoLabel = NSTextField(labelWithString: "")
    private let recordingLabel = NSTextField(labelWithString: "")
    private let saveDirectoryLabel = NSTextField(labelWithString: "")
    private let canvas = DurnAnnotationCanvas()
    private let annotationTextField = NSTextField()
    private let ocrTextView = NSTextView()
    private let resultTextViews: [NSTextView] = [NSTextView(), NSTextView(), NSTextView()]
    private let resultStatusLabels: [NSTextField] = [NSTextField(labelWithString: ""),
                                                     NSTextField(labelWithString: ""),
                                                     NSTextField(labelWithString: "")]
    private let endpointField = NSTextField()
    private let modelField = NSTextField()
    private let apiKeyField = NSSecureTextField()
    private let microphoneButton = NSButton(checkboxWithTitle: "录屏包含麦克风", target: nil, action: nil)
    private var activeKind: DurnAnnotationKind = .rectangle

    private var buttons: [NSButton] = []

    public init(center: DurnCaptureCenter) {
        self.center = center
        super.init()
        installObservers()
    }

    private override init() {
        // K-039：与快捷键动作共用同一份 Center 状态，避免两套 isRecording / lastSavedURL。
        self.center = DurnCaptureCenter.shared
        super.init()
        installObservers()
    }

    /// 快捷键在后台完成截图 / 录屏后，已打开的窗口也要立刻显示真实路径与字节数。
    private func installObservers() {
        observers.append(NotificationCenter.default.addObserver(
            forName: DurnCaptureActions.didUpdateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.window?.isVisible == true else { return }
            self.render()
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: - 控件工厂

    private func label(_ text: String, size: CGFloat = 12,
                       color: NSColor? = nil, bold: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = bold ? DS.Font.bold(size) : DS.Font.scaled(size)
        field.textColor = color ?? DS.current.text
        field.lineBreakMode = .byWordWrapping
        return field
    }

    private func button(_ title: String, action: Selector,
                        x: CGFloat, y: CGFloat, width: CGFloat,
                        page: NSView, tip: String? = nil) {
        let item = NSButton(title: title, target: self, action: action)
        item.frame = NSRect(x: x, y: y, width: width, height: 28)
        item.bezelStyle = .rounded
        item.font = DS.Font.scaled(12)
        item.toolTip = tip
        page.addSubview(item)
        buttons.append(item)
    }

    private func box(_ rect: NSRect, in page: NSView) -> NSView {
        let view = CapturePageView(frame: rect)
        view.wantsLayer = true
        view.layer?.backgroundColor = DS.current.surface.cgColor
        view.layer?.borderColor = DS.current.border.cgColor
        view.layer?.borderWidth = 1
        view.layer?.cornerRadius = DS.Radius.medium
        page.addSubview(view)
        return view
    }

    // MARK: - 窗口构建

    private func buildIfNeeded() {
        guard window == nil else { return }
        let w = Self.width, h = Self.height
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                             styleMask: [.titled, .closable, .miniaturizable],
                             backing: .buffered, defer: false)
        panel.title = "启椟 Durn · 截图 / 翻译 / 录屏"
        panel.isReleasedWhenClosed = false
        panel.center()
        for page in [capturePage, annotatePage, translatePage] {
            page.frame = NSRect(x: 0, y: 0, width: w, height: h)
            page.wantsLayer = true
            page.layer?.backgroundColor = DS.current.window.cgColor
        }
        buildTabBar(width: w, height: h)
        buildCapturePage(width: w, height: h)
        buildAnnotatePage(width: w, height: h)
        buildTranslatePage(width: w, height: h)
        panel.contentView = capturePage
        window = panel
    }

    private func buildTabBar(width: CGFloat, height: CGFloat) {
        let titles = ["截图 / 录屏", "标注", "截图翻译"]
        let selectors = [#selector(showCapturePage(_:)), #selector(showAnnotatePage(_:)),
                         #selector(showTranslatePage(_:))]
        // 三页都要有完整的三个 tab，否则从「标注」页就回不到「截图 / 录屏」页。
        for page in [capturePage, annotatePage, translatePage] {
            for (index, title) in titles.enumerated() {
                let tab = NSButton(title: title, target: self, action: selectors[index])
                tab.frame = NSRect(x: 24 + CGFloat(index) * 132, y: height - 44, width: 124, height: 28)
                tab.bezelStyle = .rounded
                tab.font = DS.Font.scaled(12)
                tab.toolTip = "切换到\(title)页"
                page.addSubview(tab)
                buttons.append(tab)
            }
        }
    }

    private func buildCapturePage(width: CGFloat, height: CGFloat) {
        let page = capturePage
        let title = label("截图 / 截图标注 / 录屏", size: 17, bold: true)
        title.frame = NSRect(x: 24, y: height - 82, width: 500, height: 26)
        page.addSubview(title)

        _ = box(NSRect(x: 24, y: height - 226, width: width - 48, height: 132), in: page)
        capabilityLabel.font = DS.Font.scaled(12)
        capabilityLabel.textColor = DS.current.text
        capabilityLabel.lineBreakMode = .byWordWrapping
        capabilityLabel.frame = NSRect(x: 40, y: height - 216, width: width - 80, height: 112)
        page.addSubview(capabilityLabel)

        let modeTitle = label("截图方式", size: 12, color: DS.current.textSecondary)
        modeTitle.frame = NSRect(x: 24, y: height - 262, width: 90, height: 20)
        page.addSubview(modeTitle)

        button("全屏截图", action: #selector(captureFullscreen(_:)),
               x: 112, y: height - 268, width: 108, page: page,
               tip: "CGDisplayCreateImage 真抓屏并保存 PNG 到本机")
        button("区域截图…", action: #selector(captureRegion(_:)),
               x: 228, y: height - 268, width: 108, page: page,
               tip: "透明 overlay 拖拽选区，Esc 取消；裁剪真实抓屏像素")
        button("申请权限…", action: #selector(requestPermission(_:)),
               x: 344, y: height - 268, width: 108, page: page,
               tip: "CGRequestScreenCaptureAccess 真申请系统屏幕录制权限")
        button("刷新检测", action: #selector(refreshEnvironment(_:)),
               x: 460, y: height - 268, width: 96, page: page)
        button("打开保存目录", action: #selector(revealFolder(_:)),
               x: 564, y: height - 268, width: 124, page: page,
               tip: "打开 ~/Library/Application Support/Durn/capture/screenshots")
        button("清空当前", action: #selector(clearAll(_:)),
               x: 696, y: height - 268, width: 100, page: page)

        _ = box(NSRect(x: 24, y: height - 392, width: width - 48, height: 108), in: page)
        let recordTitle = label("录屏", size: 13, bold: true)
        // 非翻转坐标系里 y 越大越靠上：标题必须在按钮上方（K-028 同款坑）。
        recordTitle.frame = NSRect(x: 40, y: height - 314, width: 400, height: 22)
        page.addSubview(recordTitle)
        button("开始录屏", action: #selector(startRecording(_:)),
               x: 40, y: height - 358, width: 100, page: page,
               tip: "全屏开始录制，文件自动保存到本机")
        button("区域录屏…", action: #selector(startRegionRecording(_:)),
               x: 146, y: height - 358, width: 108, page: page,
               tip: "透明 overlay 拖拽选区，Esc 取消；只录制所选区域")
        button("停止录屏", action: #selector(stopRecording(_:)),
               x: 260, y: height - 358, width: 100, page: page,
               tip: "发送 SIGINT 让系统封装 MOV，并检查文件真实字节数")
        button("取消录屏", action: #selector(cancelRecording(_:)),
               x: 366, y: height - 358, width: 96, page: page,
               tip: "终止录制并删除本次文件，不产出“看起来成功”的视频")
        microphoneButton.target = self
        microphoneButton.action = #selector(toggleMicrophone(_:))
        microphoneButton.frame = NSRect(x: 472, y: height - 354, width: 164, height: 24)
        microphoneButton.font = DS.Font.scaled(12)
        page.addSubview(microphoneButton)
        recordingLabel.font = DS.Font.scaled(11)
        recordingLabel.textColor = DS.current.textSecondary
        recordingLabel.frame = NSRect(x: 644, y: height - 354, width: width - 668, height: 24)
        page.addSubview(recordingLabel)

        // K-039：录屏框底部 = height-392（368），预览框顶部 = 288，中间这一行
        // 全部是「保存文件结果到本地」的真动作，不是只显示路径的说明文字。
        button("保存截图为…", action: #selector(saveScreenshotAs(_:)),
               x: 24, y: 312, width: 130, page: page,
               tip: "把当前截图另存为你指定的本地文件，复制后校验字节数")
        button("保存录屏为…", action: #selector(saveRecordingAs(_:)),
               x: 162, y: 312, width: 130, page: page,
               tip: "用系统保存面板把最近一次录屏的 MOV 另存为本地文件")
        button("在 Finder 显示", action: #selector(revealLastFile(_:)),
               x: 300, y: 312, width: 130, page: page,
               tip: "从本机输出账本里找出最近一个真实存在的文件并在 Finder 中选中")
        button("选择保存目录…", action: #selector(chooseSaveDirectory(_:)),
               x: 438, y: 312, width: 150, page: page,
               tip: "选择截图 / 录屏的默认保存目录，写入本机 JSON；已有文件不搬家")
        saveDirectoryLabel.font = DS.Font.scaled(10)
        saveDirectoryLabel.textColor = DS.current.textTertiary
        saveDirectoryLabel.lineBreakMode = .byTruncatingMiddle
        saveDirectoryLabel.frame = NSRect(x: 596, y: 316, width: width - 620, height: 20)
        page.addSubview(saveDirectoryLabel)

        _ = box(NSRect(x: 24, y: 78, width: width - 48, height: 210), in: page)
        let previewTitle = label("当前截图预览", size: 13, bold: true)
        previewTitle.frame = NSRect(x: 40, y: 258, width: 300, height: 22)
        page.addSubview(previewTitle)
        let preview = NSImageView(frame: NSRect(x: 40, y: 94, width: width - 80, height: 158))
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.wantsLayer = true
        preview.layer?.backgroundColor = DS.current.surfaceAlt.cgColor
        preview.layer?.cornerRadius = DS.Radius.small
        preview.tag = 9101
        page.addSubview(preview)
        imageInfoLabel.font = DS.Font.scaled(11)
        imageInfoLabel.textColor = DS.current.textTertiary
        imageInfoLabel.frame = NSRect(x: 350, y: 258, width: width - 390, height: 20)
        page.addSubview(imageInfoLabel)

        statusLabel.font = DS.Font.scaled(11)
        statusLabel.textColor = DS.current.textSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.frame = NSRect(x: 24, y: 46, width: width - 48, height: 22)
        page.addSubview(statusLabel)

        let note = label("Apache-2.0 上游 socorin：只移植区域选择 / 标注 / 录屏语义，剥离上传、更新与在线域名。",
                         size: 10, color: DS.current.textTertiary)
        note.frame = NSRect(x: 24, y: 16, width: width - 48, height: 20)
        page.addSubview(note)
    }

    private func buildAnnotatePage(width: CGFloat, height: CGFloat) {
        let page = annotatePage
        let title = label("标注", size: 17, bold: true)
        title.frame = NSRect(x: 24, y: height - 82, width: 620, height: 26)
        page.addSubview(title)

        var x: CGFloat = 24
        for kind in DurnAnnotationKind.allCases {
            let item = NSButton(title: kind.displayName, target: self,
                                action: #selector(selectTool(_:)))
            item.frame = NSRect(x: x, y: height - 118, width: 82, height: 26)
            item.bezelStyle = .rounded
            item.font = DS.Font.scaled(11)
            item.tag = DurnAnnotationKind.allCases.firstIndex(of: kind) ?? 0
            item.toolTip = "选择\(kind.displayName)工具后在图上拖拽"
            page.addSubview(item)
            buttons.append(item)
            x += 88
        }

        annotationTextField.frame = NSRect(x: 24, y: height - 158, width: 300, height: 26)
        annotationTextField.placeholderString = "文字或编号标注的内容，编号可留空"
        annotationTextField.font = DS.Font.scaled(11)
        page.addSubview(annotationTextField)

        button("清空标注", action: #selector(clearAnnotations(_:)),
               x: 336, y: height - 158, width: 100, page: page)
        button("保存标注 PNG", action: #selector(saveAnnotated(_:)),
               x: 444, y: height - 158, width: 128, page: page,
               tip: "把九种标注渲染进像素并另存新 PNG")
        button("复制图片", action: #selector(copyImage(_:)),
               x: 580, y: height - 158, width: 96, page: page)
        button("上屏 OCR 文字", action: #selector(sendOCR(_:)),
               x: 684, y: height - 158, width: 124, page: page)

        // 撤销 / 重做：与 socorin useHistory.ts 的语义一致，只作用于本机标注列表。
        button("撤销", action: #selector(undoAnnotation(_:)),
               x: 24, y: height - 188, width: 88, page: page,
               tip: "撤销最近一条标注")
        button("重做", action: #selector(redoAnnotation(_:)),
               x: 120, y: height - 188, width: 88, page: page,
               tip: "恢复刚刚撤销的标注")

        _ = box(NSRect(x: 24, y: 78, width: width - 48, height: height - 262), in: page)
        canvas.frame = NSRect(x: 34, y: 88, width: width - 68, height: height - 282)
        canvas.wantsLayer = true
        canvas.onDrawRect = { [weak self] rect in
            guard let self else { return }
            _ = self.center.addAnnotation(kind: self.activeKind, rect: rect,
                                          text: self.annotationTextField.stringValue)
            self.render()
        }
        page.addSubview(canvas)

        statusLabel.frame = NSRect(x: 24, y: 46, width: width - 48, height: 22)
        let mirror = label("", size: 11, color: DS.current.textSecondary)
        mirror.tag = 9102
        mirror.frame = NSRect(x: 24, y: 46, width: width - 48, height: 22)
        page.addSubview(mirror)
        let note = label("每次拖拽都会生成一条真实标注；导出时按翻转后的 CG 坐标烧进图片，不是叠一层假 UI。",
                         size: 10, color: DS.current.textTertiary)
        note.frame = NSRect(x: 24, y: 16, width: width - 48, height: 20)
        page.addSubview(note)
    }

    private func buildTranslatePage(width: CGFloat, height: CGFloat) {
        let page = translatePage
        let title = label("截图翻译：OCR → 系统翻译 / LLM API / Apple 端侧模型", size: 16, bold: true)
        title.frame = NSRect(x: 24, y: height - 82, width: width - 48, height: 26)
        page.addSubview(title)

        button("识别图中文字", action: #selector(runOCR(_:)),
               x: 24, y: height - 118, width: 124, page: page,
               tip: "Apple Vision VNRecognizeTextRequest，识别不到就是空")
        button("三通道翻译", action: #selector(runTranslations(_:)),
               x: 156, y: height - 118, width: 116, page: page,
               tip: "真跑三个通道，失败如实显示原因，不伪造译文")
        button("复制原文", action: #selector(copyOCR(_:)),
               x: 280, y: height - 118, width: 96, page: page)
        button("清空", action: #selector(clearTranslation(_:)),
               x: 384, y: height - 118, width: 76, page: page)

        let ocrTitle = label("OCR 原文，可手动修改后再翻译", size: 12, bold: true)
        ocrTitle.frame = NSRect(x: 24, y: height - 158, width: 400, height: 20)
        page.addSubview(ocrTitle)
        configureTextView(ocrTextView, editable: true)
        let ocrScroll = scroll(for: ocrTextView,
                               frame: NSRect(x: 24, y: height - 268, width: width - 48, height: 104))
        page.addSubview(ocrScroll)

        let cardWidth = (width - 48 - 24) / 3
        for index in 0..<3 {
            let x = 24 + CGFloat(index) * (cardWidth + 12)
            let cardY: CGFloat = 168
            // 卡片 168..420，与上方 OCR 区域 432..536 不重叠。
            _ = box(NSRect(x: x, y: cardY, width: cardWidth, height: 252), in: page)
            let channel = DurnTranslationChannel.allCases[index]
            let head = label(channel.displayName, size: 12, bold: true)
            head.frame = NSRect(x: x + 12, y: 398, width: cardWidth - 24, height: 18)
            page.addSubview(head)
            let status = resultStatusLabels[index]
            status.font = DS.Font.scaled(10)
            status.textColor = DS.current.textSecondary
            status.lineBreakMode = .byWordWrapping
            status.frame = NSRect(x: x + 12, y: 352, width: cardWidth - 24, height: 42)
            page.addSubview(status)
            configureTextView(resultTextViews[index], editable: true)
            let body = scroll(for: resultTextViews[index],
                              frame: NSRect(x: x + 12, y: 226,
                                            width: cardWidth - 24, height: 120))
            page.addSubview(body)
            // 三张卡片各有一对可见可用的「复制 / 上屏」按钮，作用于对应通道的真实译文。
            button("复制译文", action: #selector(copyResult(_:)),
                   x: x + 12, y: 184, width: 84, page: page)
            buttons.last?.tag = index
            button("上屏译文", action: #selector(sendResult(_:)),
                   x: x + 102, y: 184, width: 84, page: page)
            buttons.last?.tag = index
        }

        let configTitle = label("LLM API 配置，保存在本机，权限 0600，密钥不写日志", size: 12, bold: true)
        configTitle.frame = NSRect(x: 24, y: 140, width: 560, height: 20)
        page.addSubview(configTitle)
        for (field, placeholder, x, w) in [
            (endpointField, "端点，如 http://localhost:11434/v1/chat/completions", 24, CGFloat(400)),
            (modelField, "模型，如 qwen3.5", 436, CGFloat(160)),
            (apiKeyField, "API Key，留空表示不修改", 608, CGFloat(width - 632))
        ] as [(NSTextField, String, CGFloat, CGFloat)] {
            field.frame = NSRect(x: x, y: 108, width: w, height: 26)
            field.placeholderString = placeholder
            field.font = DS.Font.scaled(11)
            page.addSubview(field)
        }
        button("保存配置", action: #selector(saveLLMConfig(_:)),
               x: 24, y: 72, width: 100, page: page)

        let mirror = label("", size: 11, color: DS.current.textSecondary)
        mirror.tag = 9102
        mirror.frame = NSRect(x: 24, y: 46, width: width - 48, height: 22)
        page.addSubview(mirror)
        let note = label("本机没有系统翻译语言包 / Apple Intelligence 设备不合格 / LLM 未配置时，会分别显示真实原因。",
                         size: 10, color: DS.current.textTertiary)
        note.frame = NSRect(x: 24, y: 16, width: width - 48, height: 20)
        page.addSubview(note)
    }

    private func configureTextView(_ view: NSTextView, editable: Bool) {
        view.isEditable = editable
        view.isSelectable = true
        view.font = DS.Font.scaled(12)
        view.textColor = DS.current.text
        view.backgroundColor = DS.current.window
        view.isRichText = false
    }

    private func scroll(for view: NSTextView, frame: NSRect) -> NSScrollView {
        let scroll = NSScrollView(frame: frame)
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = DS.Radius.small
        scroll.layer?.borderColor = DS.current.border.cgColor
        scroll.documentView = view
        view.frame = NSRect(origin: .zero, size: frame.size)
        view.autoresizingMask = [.width]
        return scroll
    }

    // MARK: - 展示与刷新

    public func show() {
        buildIfNeeded()
        center.refreshCapability()
        render()
        if let win = window { DurnWindowPresentation.present(win) }
    }

    /// 从菜单 / 快捷键直达某一操作页。截图与录屏同属 capture 页（录屏区在该页下半部），
    /// 截图翻译打开 translate 页；打开后仍由用户点真实动作按钮，绝不静默截屏。
    public func show(section: DurnCaptureSection) {
        buildIfNeeded()
        center.refreshCapability()
        switch section {
        case .screenshot, .recording:
            switchPage("capture", view: capturePage)
        case .translate:
            switchPage("translate", view: translatePage)
        }
        if let win = window { DurnWindowPresentation.present(win) }
        DurnEventLog.record("capture window section = \(section.rawValue)")
    }

    public func showForDiagnostics() {
        buildIfNeeded()
        _ = center.refreshCapability()
        render()
        window?.makeKeyAndOrderFront(nil)
    }

    public var windowNumberForDiagnostics: Int { window?.windowNumber ?? -1 }
    public var diagnosticsContentView: NSView? { window?.contentView }

    private func render() {
        let state = center
        let text = "屏幕录制权限：\(state.capability.screenCaptureAuthorized ? "已授予" : "未授予") · "
            + "系统录屏工具：\(state.capability.screenRecorderAvailable ? "可用" : "缺失") · "
            + "Vision OCR：\(state.capability.ocrAvailable ? "可用" : "不可用") · "
            + "本机存储：\(state.capability.storageWritable ? "可写" : "不可写") · "
            + "显示器：\(state.capability.displayCount) 台\n"
            + state.capability.note + "\n"
            + "保存目录：\(state.paths.root)，只写本机，不上传任何内容"
        capabilityLabel.stringValue = text
        saveDirectoryLabel.stringValue = "默认保存目录：\(state.paths.root)"
        imageInfoLabel.stringValue = state.imageLabel
        recordingLabel.stringValue = state.recording.isStopping
            ? "● 正在停止并封装 MOV…"
            : (state.recording.isRecording
               ? "● 录制中 · \(state.lastRecordingURL?.lastPathComponent ?? "")"
               : (state.lastRecordingBytes > 0
                  ? "上次录制文件 \(state.lastRecordingBytes) 字节"
                  : "未开始录制"))

        if let image = state.displayImage {
            let size = NSSize(width: image.width, height: image.height)
            canvas.image = NSImage(cgImage: image, size: size)
            if let preview = capturePage.viewWithTag(9101) as? NSImageView {
                preview.image = NSImage(cgImage: image, size: size)
            }
        } else {
            canvas.image = nil
            if let preview = capturePage.viewWithTag(9101) as? NSImageView {
                preview.image = nil
            }
        }
        canvas.needsDisplay = true

        for page in [capturePage, annotatePage, translatePage] {
            if let mirror = page.viewWithTag(9102) as? NSTextField {
                mirror.stringValue = state.statusText + (state.lastError.isEmpty ? "" : " · " + state.lastError)
            }
        }
        statusLabel.stringValue = state.statusText + (state.lastError.isEmpty ? "" : " · " + state.lastError)

        ocrTextView.string = state.ocrText
        for index in 0..<3 {
            let outcome = index < state.outcomes.count ? state.outcomes[index] : nil
            resultStatusLabels[index].stringValue = outcome.map { "状态：\($0.status)\n\($0.detail)" }
                ?? "尚未翻译 · 点「三通道翻译」真跑"
            resultTextViews[index].string = outcome?.translated ?? ""
        }
        endpointField.stringValue = state.llmConfig.endpoint
        modelField.stringValue = state.llmConfig.model
        apiKeyField.stringValue = ""
        microphoneButton.state = state.includeAudio ? .on : .off
    }

    private func switchPage(_ name: String, view: NSView) {
        currentPage = name
        window?.contentView = view
        render()
    }

    // MARK: - 真实动作

    @objc private func showCapturePage(_ sender: Any?) { switchPage("capture", view: capturePage) }
    @objc private func showAnnotatePage(_ sender: Any?) { switchPage("annotate", view: annotatePage) }
    @objc private func showTranslatePage(_ sender: Any?) { switchPage("translate", view: translatePage) }

    @objc private func refreshEnvironment(_ sender: Any?) {
        _ = center.refreshCapability()
        render()
    }

    @objc private func requestPermission(_ sender: Any?) {
        _ = center.requestPermission()
        render()
        notifyCaptureResult()
    }

    @objc private func captureFullscreen(_ sender: Any?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.center.captureAsync()
            self.render()
            self.notifyCaptureResult()
        }
    }

    @objc private func captureRegion(_ sender: Any?) {
        DurnRegionSelector.shared.select { [weak self] rect in
            guard let self else { return }
            guard let rect else {
                self.center.noteEmptyResult("区域截图")
                self.render()
                self.notifyCaptureResult()
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.center.captureRegionAsync(appKitRect: rect)
                self.render()
                self.notifyCaptureResult()
            }
        }
    }

    @objc private func revealFolder(_ sender: Any?) { center.revealScreenshots(); render() }
    @objc private func clearAll(_ sender: Any?) { center.clearAll(); render(); notifyCaptureResult() }

    // MARK: - K-039 保存文件结果到本地（系统面板 + 真复制 + 真校验）

    @objc private func saveScreenshotAs(_ sender: Any?) {
        guard center.lastSavedURL != nil else {
            center.noteEmptyResult("当前截图")
            render()
            notifyCaptureResult()
            return
        }
        let panel = NSSavePanel()
        panel.title = "把当前截图保存到本地"
        panel.nameFieldStringValue = "Durn-截图.png"
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = center.saveCurrentImage(to: url)
        render()
        notifyCaptureResult()
    }

    @objc private func saveRecordingAs(_ sender: Any?) {
        guard center.lastRecordingURL != nil else {
            center.noteEmptyResult("最近一次录屏")
            render()
            notifyCaptureResult()
            return
        }
        let panel = NSSavePanel()
        panel.title = "把录屏保存到本地"
        panel.nameFieldStringValue = "Durn-录屏.mov"
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = center.saveLastRecording(to: url)
        render()
        notifyCaptureResult()
    }

    @objc private func revealLastFile(_ sender: Any?) {
        center.revealLastFile()
        render()
    }

    @objc private func chooseSaveDirectory(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.title = "选择截图与录屏的默认保存目录"
        panel.prompt = "设为保存目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = center.setSaveRoot(url.path)
        render()
        notifyCaptureResult()
    }

    @objc private func toggleMicrophone(_ sender: NSButton) {
        center.setIncludeAudio(sender.state == .on)
        render()
    }

    @objc private func startRecording(_ sender: Any?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.center.startRecording()
            self.render()
            self.notifyCaptureResult()
        }
    }

    @objc private func startRegionRecording(_ sender: Any?) {
        DurnRegionSelector.shared.select { [weak self] rect in
            guard let self else { return }
            if let rect {
                Task { @MainActor in
                    _ = await self.center.startRecording(appKitRect: rect)
                    self.render()
                    self.notifyCaptureResult()
                }
            } else {
                self.center.noteEmptyResult("区域录屏")
                self.render()
                self.notifyCaptureResult()
            }
        }
    }

    @objc private func stopRecording(_ sender: Any?) {
        guard !center.recording.isStopping else { return }
        // 停止要等系统进程封装 MOV，改为后台等待；窗口在停止期间仍可拖动 / 重绘。
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.center.stopRecording()
            self.render()
            self.notifyCaptureResult()
        }
    }

    @objc private func cancelRecording(_ sender: Any?) {
        guard !center.recording.isStopping else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.center.cancelRecording()
            self.render()
            self.notifyCaptureResult()
        }
    }

    @objc private func selectTool(_ sender: NSButton) {
        let kinds = DurnAnnotationKind.allCases
        guard kinds.indices.contains(sender.tag) else { return }
        activeKind = kinds[sender.tag]
        canvas.activeKind = activeKind
        center.statusForSelection(activeKind.displayName)
        render()
    }

    @objc private func clearAnnotations(_ sender: Any?) { center.clearAnnotations(); render(); notifyCaptureResult() }
    @objc private func undoAnnotation(_ sender: Any?) { _ = center.undoAnnotation(); render() }
    @objc private func redoAnnotation(_ sender: Any?) { _ = center.redoAnnotation(); render() }
    @objc private func saveAnnotated(_ sender: Any?) { _ = center.renderAndSave(); render(); notifyCaptureResult() }
    @objc private func copyImage(_ sender: Any?) { _ = center.copyImageToPasteboard(); render(); notifyCaptureResult() }

    @objc private func runOCR(_ sender: Any?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.center.runOCRAsync()
            self.render()
            self.notifyCaptureResult()
        }
    }

    /// 截图 / OCR / 翻译 / 上屏的显式结果进入全局提示；纯渲染刷新不弹提示。
    private func notifyCaptureResult() {
        let message = center.lastError.isEmpty
            ? center.statusText
            : "\(center.statusText) · \(center.lastError)"
        guard !message.isEmpty else { return }
        DurnNoticeCenter.shared.show(DurnNotice(kind: .inferred(from: message),
                                                title: message, source: "capture"))
    }

    @objc private func runTranslations(_ sender: Any?) {
        let text = ocrTextView.string
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.center.runTranslations(text: text)
            self.render()
            self.notifyCaptureResult()
        }
    }

    @objc private func copyOCR(_ sender: Any?) {
        guard !ocrTextView.string.isEmpty else {
            center.noteEmptyResult("OCR 原文")
            render()
            notifyCaptureResult()
            return
        }
        _ = center.copyToPasteboard(ocrTextView.string)
        render()
        notifyCaptureResult()
    }

    @objc private func copyResult(_ sender: NSButton) {
        guard center.outcomes.indices.contains(sender.tag) else { return }
        let outcome = center.outcomes[sender.tag]
        guard outcome.isSuccess else {
            center.noteEmptyResult(outcome.channel)
            render()
            notifyCaptureResult()
            return
        }
        _ = center.copyToPasteboard(outcome.translated)
        render()
        notifyCaptureResult()
    }

    @objc private func sendResult(_ sender: NSButton) {
        guard center.outcomes.indices.contains(sender.tag) else { return }
        let outcome = center.outcomes[sender.tag]
        guard outcome.isSuccess else {
            center.noteEmptyResult(outcome.channel)
            render()
            notifyCaptureResult()
            return
        }
        center.sendToInput(outcome.translated)
        render()
        notifyCaptureResult()
    }

    @objc private func sendOCR(_ sender: Any?) {
        guard !ocrTextView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            center.noteEmptyResult("OCR 原文")
            render()
            notifyCaptureResult()
            return
        }
        center.sendToInput(ocrTextView.string)
        render()
        notifyCaptureResult()
    }

    @objc private func clearTranslation(_ sender: Any?) {
        center.clearTranslationResults()
        render()
    }

    @objc private func saveLLMConfig(_ sender: Any?) {
        _ = center.setLLMConfig(endpoint: endpointField.stringValue,
                                model: modelField.stringValue,
                                apiKey: apiKeyField.stringValue)
        render()
    }

    // MARK: - 诊断入口（与真实按钮走同一条链路）

    public func switchPageForDiagnostics(_ page: String) {
        switch page {
        case "annotate": switchPage("annotate", view: annotatePage)
        case "translate": switchPage("translate", view: translatePage)
        default: switchPage("capture", view: capturePage)
        }
    }

    public func addAnnotationForDiagnostics(kind: DurnAnnotationKind, rect: CGRect, text: String = "") {
        activeKind = kind
        canvas.activeKind = kind
        canvas.onDrawRect?(rect)
    }

    @MainActor
    public func runOCRForDiagnostics() async {
        _ = await center.runOCRAsync()
        render()
    }

    /// 诊断也是全异步：主线程不阻塞，Apple Translation / FoundationModels 若 hop 回
    /// MainActor 才不会与 semaphore 互相等待。调用的仍是 UI 同一条 runTranslations。
    /// K-039：必须显式 @MainActor。非隔离的 async 方法会 hop 到 cooperative 线程，
    /// await 回来后在这里调 render() 就会从后台线程改 NSTextView，与主线程
    /// TextKit 2 布局互锁（实测 --diagnose-capture 卡死在 objc_sync_enter）。
    @MainActor
    public func runTranslationsForDiagnostics(text: String? = nil) async {
        _ = await center.runTranslations(text: text)
        render()
    }

    public func saveLLMConfigForDiagnostics(endpoint: String, model: String, apiKey: String) {
        _ = center.setLLMConfig(endpoint: endpoint, model: model, apiKey: apiKey)
        render()
    }

    public func stateForDiagnostics() -> DurnCaptureWindowState {
        let page = currentPage == "capture" ? capturePage
            : currentPage == "annotate" ? annotatePage : translatePage
        var titles: [String] = []
        func collect(_ view: NSView) {
            for subview in view.subviews {
                if let button = subview as? NSButton, button.target === self,
                   !button.title.isEmpty, !button.isHidden {
                    titles.append(button.title)
                }
                collect(subview)
            }
        }
        collect(page)
        let state = center
        let imageSize = state.currentImage.map { "\($0.width)×\($0.height)" } ?? ""
        return DurnCaptureWindowState(
            page: currentPage,
            windowTitle: window?.title ?? "",
            actionButtons: Array(Set(titles)).sorted(),
            capabilityText: capabilityLabel.stringValue,
            screenCaptureAuthorized: state.capability.screenCaptureAuthorized,
            canScreenshot: state.capability.canScreenshot,
            canRecord: state.capability.canRecord,
            mode: state.mode.rawValue,
            includeAudio: state.includeAudio,
            imageLabel: state.imageLabel,
            hasImage: state.currentImage != nil,
            imagePixelSize: imageSize,
            annotationCount: state.annotations.count,
            annotationKinds: state.annotations.map(\.kind.rawValue),
            lastSavedFile: state.lastSavedURL?.lastPathComponent ?? "",
            ocrText: state.ocrText,
            translationChannels: state.outcomes.map(\.channel),
            translationStatuses: state.outcomes.map(\.status),
            translationDetails: state.outcomes.map(\.detail),
            translatedTexts: state.outcomes.map(\.translated),
            llmSummary: state.llmConfig.safeSummary,
            llmEndpoint: state.llmConfig.endpoint,
            llmModel: state.llmConfig.model,
            recordingState: state.recording.isRecording ? "recording" : "idle",
            recordingBytes: state.lastRecordingBytes,
            statusText: state.statusText,
            lastError: state.lastError)
    }
}
