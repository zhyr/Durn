import AppKit
import Foundation

/// 让子视图按「从上往下」布局，避免手写翻来翻去的 y 坐标。
private final class RecorderFlippedView: DSView {
    override var isFlipped: Bool { true }
}

/// 真实电平波形：数据只来自 AVAudioEngine 每帧 RMS，不画假波形。
private final class RecorderWaveformView: DSView {
    var levels: [Float] = [] { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard !levels.isEmpty else { return }
        let barWidth: CGFloat = 2
        let gap: CGFloat = 2
        let capacity = Int(bounds.width / (barWidth + gap))
        let recent = Array(levels.suffix(max(1, capacity)))
        let centerY = bounds.midY
        // 波形承载电平信息，取当前主题下 >= 3:1 的青色图形变体；
        // DSView 在主题变化时触发重绘，颜色不会停留在上一套主题。
        DS.current.teal.setFill()
        for (index, raw) in recent.enumerated() {
            let height = max(2, CGFloat(raw) * bounds.height * 0.9)
            let x = CGFloat(index) * (barWidth + gap)
            NSBezierPath(roundedRect: NSRect(x: x, y: centerY - height / 2,
                                             width: barWidth, height: height),
                         xRadius: 1, yRadius: 1).fill()
        }
    }
}

/// 录音笔窗口（K-028）。
///
/// 界面 1「准备」：真实检测麦克风权限、音频输入设备、本机中文转写模型、存储目录；
/// 界面 2「工作区」：真实笔记列表 + 实时电平 + 本机转写文本 + 计时 + 波形；
/// 结果区支持编辑、复制、发送（上屏到宿主）、清空。
///
/// 诚实边界：本机没有接入任何「AI 总结」模型，界面绝不生成总结内容；
/// `SFSpeechRecognizer` 强制 requiresOnDeviceRecognition，不启用在线识别、不上传音频。
public final class DurnRecorderWindowController: NSObject {
    public static let shared = DurnRecorderWindowController()

    private var window: NSWindow?

    /// K-041 诊断只读接口：验证 accessory 进程里窗口的真实呈现属性。
    var windowForDiagnostics: NSWindow? { window }
    private let preparePage = RecorderFlippedView()
    private let workspacePage = RecorderFlippedView()
    private let store = DurnRecorderStore()
    private let session = DurnRecorderSession()
    /// 跨设备同步落地录音笔记后刷新列表的观察者（主线程）。
    private var syncedNotesObserver: NSObjectProtocol?

    // 界面 1
    private let checklistLabels: [NSTextField] = (0..<4).map { _ in NSTextField(labelWithString: "") }
    private let checklistDots: [NSView] = (0..<4).map { _ in NSView() }
    private let prepareStatus = NSTextField(labelWithString: "")
    private let deviceLabel = NSTextField(labelWithString: "")

    // 界面 2
    private let notesStack = NSStackView()
    private let transcriptView: NSTextView = {
        let view = NSTextView()
        view.isEditable = true
        view.isRichText = false
        view.font = DS.Font.scaled(14)
        view.textColor = DS.current.text
        view.backgroundColor = DS.current.surface
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        return view
    }()
    private let orb = NSView()
    private let stageStatus = NSTextField(labelWithString: "等待开始录音")
    private let timerLabel = NSTextField(labelWithString: "00:00")
    private let waveform = RecorderWaveformView()
    private let clearButton = NSButton(title: "清空", target: nil, action: nil)
    private let stopButton = NSButton(title: "■", target: nil, action: nil)
    private let footerNote = NSTextField(labelWithString: "")

    private var capability = DurnRecorderCapability(
        microphoneStatus: "检测中", microphoneAuthorized: false,
        speechStatus: "检测中", speechAuthorized: false,
        inputDeviceNames: [], onDeviceASRAvailable: false,
        asrLocaleAvailable: false, storageWritable: false)
    private var notes: [DurnRecorderNote] = []
    private var selectedNoteID: String?
    private var activeNoteID: String?
    private var recordingStartedAt: Date?
    private var timer: Timer?
    private var levels: [Float] = []
    private var clearArmed = false
    private var lastTranscript = ""

    private override init() { super.init() }

    // MARK: - 窗口构建

    private func buildIfNeeded() {
        guard window == nil else { return }
        let width: CGFloat = 860
        let height: CGFloat = 500
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        panel.title = "启椟 Durn · 录音笔"
        panel.minSize = NSSize(width: 720, height: 420)
        panel.isReleasedWhenClosed = false
        panel.center()

        let root = RecorderFlippedView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        root.wantsLayer = true
        root.layer?.backgroundColor = DS.current.window.cgColor
        preparePage.frame = root.bounds
        workspacePage.frame = root.bounds
        root.addSubview(preparePage)
        root.addSubview(workspacePage)
        buildPrepare(width: width)
        buildWorkspace(width: width)
        panel.contentView = root
        window = panel
    }

    private func label(_ text: String, size: CGFloat = 12, bold: Bool = false,
                      color: NSColor? = nil) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = bold ? DS.Font.bold(size) : DS.Font.scaled(size)
        field.textColor = color ?? DS.current.text
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    private func actionButton(_ title: String, selector: Selector,
                             tint: NSColor? = nil) -> NSButton {
        let button = NSButton(title: title, target: self, action: selector)
        button.bezelStyle = .rounded
        button.font = DS.Font.scaled(12, weight: .medium)
        if let tint { button.contentTintColor = tint }
        return button
    }

    // MARK: 界面 1

    private func buildPrepare(width: CGFloat) {
        let page = preparePage
        let cx = width / 2

        let title = label("录音精准转写 · 本机语音识别", size: 16, bold: true)
        title.alignment = .center
        title.frame = NSRect(x: 20, y: 26, width: width - 40, height: 24)
        page.addSubview(title)

        let honest = label("AI 实时总结未接入模型，本窗口不生成总结内容；音频与文本只存本机", size: 11,
                          color: DS.current.textTertiary)
        honest.alignment = .center
        honest.frame = NSRect(x: 20, y: 54, width: width - 40, height: 18)
        page.addSubview(honest)

        let card = RecorderFlippedView(frame: NSRect(x: cx - 300, y: 88, width: 600, height: 138))
        card.wantsLayer = true
        card.layer?.cornerRadius = DS.Radius.medium
        card.layer?.backgroundColor = DS.current.surface.cgColor
        card.layer?.borderColor = DS.current.border.cgColor
        card.layer?.borderWidth = 1
        page.addSubview(card)

        for index in 0..<4 {
            let y = CGFloat(14 + index * 30)
            let dot = checklistDots[index]
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 5
            dot.frame = NSRect(x: 16, y: y + 5, width: 10, height: 10)
            card.addSubview(dot)
            let row = checklistLabels[index]
            row.font = DS.Font.scaled(12)
            row.frame = NSRect(x: 34, y: y, width: 548, height: 22)
            card.addSubview(row)
        }

        let inputFrame = RecorderFlippedView(frame: NSRect(x: cx - 270, y: 278, width: 540, height: 46))
        inputFrame.wantsLayer = true
        inputFrame.layer?.cornerRadius = 23
        inputFrame.layer?.backgroundColor = DS.current.brandSubtle.cgColor
        page.addSubview(inputFrame)
        let inputHint = label("现在开始说话，语音会实时转写为可编辑文字", size: 13,
                             color: DS.current.textSecondary)
        inputHint.frame = NSRect(x: 24, y: 12, width: 450, height: 22)
        inputFrame.addSubview(inputHint)

        let micButton = NSButton(title: "", target: self, action: #selector(startRecordingTapped))
        micButton.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "开始录音")
        micButton.bezelStyle = .circular
        micButton.wantsLayer = true
        micButton.layer?.backgroundColor = DS.current.recording.cgColor
        micButton.layer?.cornerRadius = 19
        micButton.contentTintColor = .white
        micButton.imageScaling = .scaleProportionallyUpOrDown
        micButton.frame = NSRect(x: cx + 232, y: 285, width: 38, height: 38)
        micButton.toolTip = "检测通过后开始录音；按住可拖动候选窗之外本窗口独立显示"
        page.addSubview(micButton)

        let bluePill = actionButton("  重新检测权限与设备", selector: #selector(recheckTapped))
        bluePill.frame = NSRect(x: cx - 130, y: 342, width: 200, height: 30)
        bluePill.contentTintColor = DS.current.brand
        page.addSubview(bluePill)

        let requestButton = actionButton("申请权限…", selector: #selector(requestAuthorizationTapped))
        requestButton.frame = NSRect(x: cx + 78, y: 342, width: 120, height: 30)
        page.addSubview(requestButton)

        deviceLabel.font = DS.Font.scaled(11)
        deviceLabel.textColor = DS.current.textTertiary
        deviceLabel.alignment = .center
        deviceLabel.frame = NSRect(x: 20, y: 384, width: width - 40, height: 18)
        page.addSubview(deviceLabel)

        prepareStatus.font = DS.Font.scaled(11)
        prepareStatus.textColor = DS.current.textSecondary
        prepareStatus.alignment = .center
        prepareStatus.frame = NSRect(x: 20, y: 414, width: width - 40, height: 34)
        prepareStatus.maximumNumberOfLines = 2
        page.addSubview(prepareStatus)

        // tint / textColor 都是颜色快照，主题变化必须重设，不能只依赖原生控件。
        page.themeStyle = { [weak self, weak bluePill] theme in
            bluePill?.contentTintColor = theme.brand
            self?.deviceLabel.textColor = theme.textTertiary
            self?.prepareStatus.textColor = theme.textSecondary
        }
        page.applyTheme()
    }

    // MARK: 界面 2

    private func buildWorkspace(width: CGFloat) {
        let page = workspacePage
        let sidebarWidth: CGFloat = 190
        let panelX = sidebarWidth + 24
        let panelWidth = width - panelX - 18
        let contentHeight: CGFloat = 440

        let sidebar = RecorderFlippedView(frame: NSRect(x: 14, y: 14, width: sidebarWidth, height: contentHeight))
        sidebar.wantsLayer = true
        sidebar.layer?.cornerRadius = DS.Radius.medium
        sidebar.layer?.borderColor = DS.current.borderStrong.cgColor
        sidebar.layer?.borderWidth = 1
        page.addSubview(sidebar)

        let listTitle = label("笔记列表", size: 12, bold: true)
        listTitle.frame = NSRect(x: 12, y: 10, width: sidebarWidth - 24, height: 20)
        sidebar.addSubview(listTitle)

        notesStack.orientation = .vertical
        notesStack.spacing = 6
        notesStack.alignment = .leading
        notesStack.frame = NSRect(x: 10, y: 36, width: sidebarWidth - 20, height: 330)
        sidebar.addSubview(notesStack)

        let newNote = NSButton(title: "", target: self, action: #selector(startRecordingTapped))
        newNote.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "新建录音")
        newNote.bezelStyle = .circular
        newNote.wantsLayer = true
        newNote.layer?.backgroundColor = DS.current.recording.cgColor
        newNote.layer?.cornerRadius = 19
        newNote.contentTintColor = .white
        newNote.frame = NSRect(x: sidebarWidth / 2 - 19, y: contentHeight - 56, width: 38, height: 38)
        sidebar.addSubview(newNote)

        let panel = RecorderFlippedView(frame: NSRect(x: panelX, y: 14, width: panelWidth, height: contentHeight))
        panel.wantsLayer = true
        panel.layer?.cornerRadius = DS.Radius.medium
        panel.layer?.backgroundColor = DS.current.surface.cgColor
        panel.layer?.borderColor = DS.current.border.cgColor
        panel.layer?.borderWidth = 1
        page.addSubview(panel)

        orb.wantsLayer = true
        orb.layer?.cornerRadius = 32
        orb.layer?.backgroundColor = DS.current.teal.withAlphaComponent(0.45).cgColor
        orb.frame = NSRect(x: panelWidth / 2 - 32, y: 18, width: 64, height: 64)
        panel.addSubview(orb)

        stageStatus.font = DS.Font.scaled(12, weight: .medium)
        stageStatus.alignment = .center
        stageStatus.textColor = DS.current.textSecondary
        stageStatus.frame = NSRect(x: 12, y: 90, width: panelWidth - 24, height: 20)
        panel.addSubview(stageStatus)

        let transcriptHeader = label("转写结果 · 可编辑 / 复制 / 发送 / 清空", size: 11,
                                   color: DS.current.textTertiary)
        transcriptHeader.frame = NSRect(x: 18, y: 112, width: panelWidth - 36, height: 18)
        panel.addSubview(transcriptHeader)

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 134, width: panelWidth - 32, height: 200))
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        scroll.wantsLayer = true
        scroll.layer?.borderColor = DS.current.border.cgColor
        scroll.layer?.cornerRadius = DS.Radius.small
        scroll.backgroundColor = DS.current.window
        transcriptView.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: 200)
        transcriptView.minSize = NSSize(width: 0, height: 200)
        transcriptView.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        transcriptView.textContainer?.widthTracksTextView = true
        transcriptView.delegate = self
        scroll.documentView = transcriptView
        panel.addSubview(scroll)

        let actions: [(String, Selector)] = [
            ("编辑", #selector(editTapped)),
            ("复制", #selector(copyTapped)),
            ("发送", #selector(sendTapped)),
            ("清空", #selector(clearTapped))
        ]
        let buttonWidth: CGFloat = 78
        let gap: CGFloat = 8
        let actionsX = panelWidth - 16 - (buttonWidth * 4 + gap * 3)
        for (index, entry) in actions.enumerated() {
            let button: NSButton
            if entry.0 == "清空" {
                clearButton.target = self
                clearButton.action = entry.1
                button = clearButton
            } else {
                button = actionButton(entry.0, selector: entry.1)
            }
            button.frame = NSRect(x: actionsX + CGFloat(index) * (buttonWidth + gap),
                                 y: 340, width: buttonWidth, height: 28)
            panel.addSubview(button)
        }

        let bar = RecorderFlippedView(frame: NSRect(x: 16, y: 378, width: panelWidth - 32, height: 34))
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 17
        bar.layer?.backgroundColor = DS.current.surfaceAlt.cgColor
        panel.addSubview(bar)

        timerLabel.font = DS.Font.digits(12, weight: .medium)
        timerLabel.textColor = DS.current.textSecondary
        timerLabel.frame = NSRect(x: 12, y: 8, width: 52, height: 18)
        bar.addSubview(timerLabel)

        waveform.frame = NSRect(x: 72, y: 4, width: bar.frame.width - 128, height: 26)
        bar.addSubview(waveform)

        stopButton.target = self
        stopButton.action = #selector(stopRecordingTapped)
        stopButton.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "停止录音")
        stopButton.bezelStyle = .circular
        stopButton.wantsLayer = true
        stopButton.layer?.backgroundColor = DS.current.recording.cgColor
        stopButton.layer?.cornerRadius = 12
        stopButton.contentTintColor = .white
        stopButton.frame = NSRect(x: bar.frame.width - 38, y: 5, width: 24, height: 24)
        bar.addSubview(stopButton)

        footerNote.font = DS.Font.scaled(10)
        footerNote.textColor = DS.current.textTertiary
        footerNote.alignment = .center
        footerNote.stringValue = "音频与转写文本只存本机 · 最小化或切到其他窗口不影响录音 · 发送只把文本上屏到当前输入框"
        footerNote.frame = NSRect(x: 18, y: 462, width: width - 36, height: 18)
        page.addSubview(footerNote)
    }

    // MARK: - 显示 / 状态

    public func show() {
        buildIfNeeded()
        if syncedNotesObserver == nil {
            syncedNotesObserver = NotificationCenter.default.addObserver(
                forName: DurnRecorderSyncBridge.didApplySyncedNotes, object: nil, queue: .main) { [weak self] _ in
                self?.reloadNotes()
            }
        }
        refreshCapability()
        reloadNotes()
        showPrepare()
        if let win = window { DurnWindowPresentation.present(win) }
    }

    /// 诊断专用：不启动录音，直接展示界面 2 的真实空状态（笔记来自本机磁盘），
    /// 用于验证「笔记列表 + 可编辑文本区 + 动作按钮 + 波形/计时条」确实渲染出来。
    /// 不注入任何假转写内容。
    public func showWorkspaceForDiagnostics() {
        buildIfNeeded()
        refreshCapability()
        reloadNotes()
        showWorkspace()
        stageStatus.stringValue = "未录音 · 可手动编辑文本；点左侧红色麦克风开始真实录音"
        timerLabel.stringValue = "00:00"
        waveform.levels = []
        if let win = window { DurnWindowPresentation.present(win) }
    }

    /// 诊断专用：窗口号，供 CGWindowListCreateImage 判定「真的映射到屏幕」。
    public var windowNumberForDiagnostics: Int { window?.windowNumber ?? -1 }

    /// 诊断专用：真实 contentView，供窗口被遮挡时改走视图缓存渲染截图。
    public var diagnosticsContentView: NSView? { window?.contentView }

    /// 诊断专用：当前真实检测到的系统能力。
    public func capabilityForDiagnostics() -> DurnRecorderCapability {
        refreshCapability()
        return capability
    }

    private func showPrepare() {
        preparePage.isHidden = false
        workspacePage.isHidden = true
    }

    private func showWorkspace() {
        preparePage.isHidden = true
        workspacePage.isHidden = false
    }

    private func refreshCapability() {
        capability = DurnRecorderEnvironment.probe(store: store)
        for (index, row) in capability.checklist.enumerated() where index < checklistLabels.count {
            let (name, ok, detail) = row
            checklistLabels[index].stringValue = "\(name)　\(ok ? "正常" : "异常")　\(detail)"
            checklistLabels[index].textColor = ok ? DS.current.text : DS.current.textTertiary
            let dot = checklistDots[index]
            dot.wantsLayer = true
            dot.layer?.backgroundColor = (ok ? DS.current.success : DS.current.warning).cgColor
        }
        deviceLabel.stringValue = capability.inputDeviceNames.isEmpty
            ? "输入设备：未检测到"
            : "输入设备：\(capability.inputDeviceNames.joined(separator: " · "))"
        if capability.canRecord {
            prepareStatus.stringValue = "可以开始录音。\(capability.transcriptionNotice)"
        } else {
            prepareStatus.stringValue = "暂不能录音：\(capability.blockingReason)。可点「申请权限…」或到系统设置开启后重新检测。"
        }
    }

    private func reloadNotes() {
        notes = store.load()
        for view in notesStack.views { notesStack.removeView(view) }
        if notes.isEmpty {
            let empty = label("还没有录音笔记", size: 11, color: DS.current.textTertiary)
            empty.frame = NSRect(x: 0, y: 0, width: 160, height: 20)
            notesStack.addView(empty, in: .top)
        }
        for note in notes.prefix(9) {
            let selected = note.id == selectedNoteID
            let button = NSButton(title: note.title, target: self, action: #selector(noteTapped(_:)))
            button.bezelStyle = .rounded
            button.alignment = .left
            button.font = DS.Font.scaled(11, weight: selected ? .semibold : .regular)
            button.wantsLayer = true
            button.layer?.backgroundColor = (selected ? DS.current.teal.withAlphaComponent(0.22) : NSColor.clear).cgColor
            button.toolTip = note.subtitle
            button.identifier = NSUserInterfaceItemIdentifier(note.id)
            button.frame = NSRect(x: 0, y: 0, width: 164, height: 30)
            notesStack.addView(button, in: .top)

            let sub = label(note.subtitle, size: 10, color: DS.current.textTertiary)
            sub.frame = NSRect(x: 0, y: 0, width: 164, height: 16)
            notesStack.addView(sub, in: .top)
        }
    }

    private func selectNote(_ id: String) {
        selectedNoteID = id
        guard let note = notes.first(where: { $0.id == id }) else { return }
        transcriptView.string = note.transcript
        lastTranscript = note.transcript
        stageStatus.stringValue = note.subtitle
        timerLabel.stringValue = Self.clock(note.duration)
        reloadNotes()
    }

    // MARK: - 动作（每个都有真实效果）

    @objc private func recheckTapped() { refreshCapability() }

    @objc private func requestAuthorizationTapped() {
        prepareStatus.stringValue = "正在向系统申请麦克风 / 语音识别授权…"
        DurnRecorderEnvironment.requestAuthorization(store: store) { [weak self] caps in
            guard let self = self else { return }
            self.capability = caps
            self.refreshCapability()
            self.notifyRecorder("录音权限已更新",
                                kind: caps.canRecord ? .success : .warning,
                                detail: caps.canRecord ? nil : caps.blockingReason)
        }
    }

    @objc private func startRecordingTapped() {
        refreshCapability()
        guard capability.canRecord else {
            prepareStatus.stringValue = "暂不能录音：\(capability.blockingReason)"
            notifyRecorder("暂不能录音", kind: .warning, detail: capability.blockingReason)
            return
        }
        let id = UUID().uuidString
        activeNoteID = id
        levels = []
        waveform.levels = []
        transcriptView.string = ""
        lastTranscript = ""
        clearArmed = false
        clearButton.title = "清空"
        stageStatus.stringValue = capability.canTranscribe ? "本机转写中…" : "录音中 · 本机转写模型未就绪，可手动编辑"
        showWorkspace()

        session.onLevel = { [weak self] level in
            guard let self = self else { return }
            self.levels.append(level)
            if self.levels.count > 160 { self.levels.removeFirst(self.levels.count - 160) }
            self.waveform.levels = self.levels
            let size = 44 + CGFloat(level) * 44
            let panelWidth = self.workspacePage.frame.width - 232
            self.orb.frame = NSRect(
                x: panelWidth / 2 - size / 2,
                y: 18 + (64 - size) / 2, width: size, height: size)
            self.orb.alphaValue = 0.45 + CGFloat(level) * 0.55
        }
        session.onTranscript = { [weak self] text, _ in
            guard let self = self, self.transcriptView.string != text else { return }
            self.transcriptView.string = text
            self.lastTranscript = text
        }
        session.onError = { [weak self] message in
            guard let self else { return }
            self.stageStatus.stringValue = message
            self.notifyRecorder("录音出错", kind: .error, detail: message)
            // 采集根本没起来（设备不响应 / 引擎启动失败）：结束「录音中」状态，
            // 给出确定的失败与重试入口，而不是留一个永远不会有结果的录音界面。
            if !self.session.isRunning {
                self.timer?.invalidate()
                self.timer = nil
                self.recordingStartedAt = nil
                self.prepareStatus.stringValue = message
                self.notifyRecorder("录音启动失败", kind: .error, detail: message)
                self.showPrepare()
            }
        }

        do {
            _ = try session.start(noteID: id, store: store, capability: capability)
            recordingStartedAt = Date()
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self = self, let start = self.recordingStartedAt else { return }
                self.timerLabel.stringValue = Self.clock(Date().timeIntervalSince(start))
            }
        } catch {
            stageStatus.stringValue = "录音启动失败：\(error.localizedDescription)"
            prepareStatus.stringValue = "录音启动失败：\(error.localizedDescription)"
            notifyRecorder("录音启动失败", kind: .error, detail: error.localizedDescription)
            showPrepare()
        }
    }

    @objc private func stopRecordingTapped() {
        guard session.isRunning else { return }
        let result = session.stop()
        timer?.invalidate()
        timer = nil
        recordingStartedAt = nil
        let note = DurnRecorderNote(
            id: activeNoteID ?? UUID().uuidString,
            title: "录音笔记 " + Self.shortTime(),
            duration: result.duration,
            audioFileName: result.audioFileName,
            transcript: result.transcript,
            asrStatus: result.asrStatus
        )
        notes = store.insert(note)
        selectedNoteID = note.id
        transcriptView.string = result.transcript
        lastTranscript = result.transcript
        timerLabel.stringValue = Self.clock(result.duration)
        stageStatus.stringValue = result.asrStatus == "onDevice"
            ? "录音完成 · 本机转写结果可编辑"
            : "录音完成 · 本机转写未就绪，文本可手动编辑"
        notifyRecorder("录音完成", kind: .success,
                       detail: result.asrStatus == "onDevice" ? "本机转写结果可编辑" : "转写未就绪，文本可手动编辑")
        reloadNotes()
    }

    @objc private func noteTapped(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        selectNote(id)
    }

    @objc private func editTapped() {
        window?.makeFirstResponder(transcriptView)
        stageStatus.stringValue = "已进入编辑状态，改动会自动保存到本机笔记"
    }

    @objc private func copyTapped() {
        let text = transcriptView.string
        guard !text.isEmpty else {
            stageStatus.stringValue = "没有可复制的文本"
            notifyRecorder("没有可复制的文本", kind: .warning)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        stageStatus.stringValue = "已复制 \(text.count) 个字符到剪贴板"
        notifyRecorder("已复制 \(text.count) 个字符到剪贴板", kind: .success)
    }

    @objc private func sendTapped() {
        let text = transcriptView.string
        guard !text.isEmpty else {
            stageStatus.stringValue = "没有可发送的文本"
            notifyRecorder("没有可发送的文本", kind: .warning)
            return
        }
        persistTranscriptIfNeeded()
        // 只把文本交给正在输入的 IMK 控制器上屏，不执行任何 Prompt / Agent / 网络动作。
        NotificationCenter.default.post(
            name: DurnRecorderActions.sendTextNotification,
            object: nil,
            userInfo: [DurnRecorderActions.textKey: text]
        )
        stageStatus.stringValue = "已发送到当前输入框，\(text.count) 个字符"
        notifyRecorder("已发送到当前输入框", kind: .success, detail: "\(text.count) 个字符")
    }

    private func notifyRecorder(_ title: String, kind: DurnNotice.Kind, detail: String? = nil) {
        DurnNoticeCenter.shared.show(DurnNotice(kind: kind, title: title,
                                                detail: detail, source: "recorder"))
    }

    @objc private func clearTapped() {
        if !clearArmed {
            guard !transcriptView.string.isEmpty else {
                stageStatus.stringValue = "文本已经是空的"
                notifyRecorder("文本已经是空的", kind: .info)
                return
            }
            clearArmed = true
            clearButton.title = "确认清空？"
            stageStatus.stringValue = "再次点击「确认清空？」才会真正清空当前笔记文本"
            return
        }
        clearArmed = false
        clearButton.title = "清空"
        transcriptView.string = ""
        lastTranscript = ""
        if let id = selectedNoteID {
            notes = store.clearTranscript(id: id)
            reloadNotes()
        }
        stageStatus.stringValue = "已清空当前笔记文本"
        notifyRecorder("已清空当前笔记文本", kind: .success)
    }

    /// 编辑 / 发送前把当前文本落盘，保证「编辑修改」是持久的真动作。
    private func persistTranscriptIfNeeded() {
        let text = transcriptView.string
        guard text != lastTranscript else { return }
        lastTranscript = text
        let id = selectedNoteID ?? activeNoteID
        guard let id else { return }
        notes = store.setTranscript(id: id, text: text)
    }

    // MARK: - 工具

    private static func clock(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func shortTime() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date())
    }
}

extension DurnRecorderWindowController: NSTextViewDelegate {
    public func textDidChange(_ notification: Notification) {
        persistTranscriptIfNeeded()
    }
}
