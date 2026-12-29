import AppKit
import AVFoundation
import Foundation
import DurnCore
import DurnProtocol

// MARK: - 通知契约

/// 听写模式的进程内契约：一次「按快捷键」= 一次听写。
/// 控制器只负责把三段内容接起来：
///   · preview → 写进宿主的 marked text（还没确认，用户能看见但不会落到文本里）；
///   · insert  → 在光标处真实上屏（一个 insertText，⌘Z 一步撤销）；
///   · finished → 收起悬浮条并给出结果提示。
public enum DurnVoiceInputActions {
    /// 按一次开始听写；已经在听写时再按一次 = 结束并上屏。
    public static let toggleNotification = Notification.Name("com.durn.voiceInput.toggle")
    /// 请求结束并上屏（回车 / 点悬浮条上的「完成」）。
    public static let finishNotification = Notification.Name("com.durn.voiceInput.finish")
    /// 取消本次听写：丢弃还没上屏的内容（Esc / 点「取消」）。
    public static let exitNotification = Notification.Name("com.durn.voiceInput.exit")
    /// 状态变化：只刷新悬浮条，不重建视图树。
    public static let stateDidChangeNotification = Notification.Name("com.durn.voiceInput.stateDidChange")
    /// 实时转译：控制器据此原地更新 marked text，绝不反复清空再写入。
    public static let previewNotification = Notification.Name("com.durn.voiceInput.preview")
    /// 已确认文本：控制器在光标处插入一次。
    public static let insertNotification = Notification.Name("com.durn.voiceInput.insert")
    /// 一次听写收尾：成功插入了几字，或者失败原因。
    public static let finishedNotification = Notification.Name("com.durn.voiceInput.finished")

    public static let textKey = "text"
    public static let insertedCountKey = "count"
    public static let emptyKey = "empty"
}

// MARK: - 失败与恢复

/// 面向用户的失败说明：标题说「发生了什么」，detail 说「现在该怎么办」。
/// 不允许出现 ASR / 兜底 / 模型推理 / 插件 这类只有开发者看得懂的说法。
public struct DurnVoiceFailure: Equatable {
    public enum Remedy: Equatable {
        case none
        case openMicrophoneSettings
        case copyInstallCommand
    }

    public var title: String
    public var detail: String
    public var remedy: Remedy

    public init(title: String, detail: String, remedy: Remedy = .none) {
        self.title = title
        self.detail = detail
        self.remedy = remedy
    }

    /// 日志 / 诊断里的一行摘要。
    public var message: String { detail.isEmpty ? title : "\(title)：\(detail)" }
}

// MARK: - 悬浮条状态

/// 听写悬浮条要显示的全部内容。会话负责算状态与文案，视图只负责画。
public struct DurnVoiceHUDState: Equatable {
    public enum Phase: String, Codable, Equatable {
        /// 正在申请麦克风权限，还没开始听。
        case requesting
        case listening
        /// 已停止录音，正在等识别结果。
        case transcribing
        case failed
        case idle
    }

    public var phase: Phase
    public var title: String
    public var detail: String
    public var hint: String
    public var actionTitle: String
    public var elapsed: TimeInterval
    public var level: Float
    /// 波形只在真正录音时出现；等待转写 / 出错时换成静态圆点。
    public var showsWaveform: Bool
    /// 「完成」按钮可点；错误态的按钮只是关闭。
    public var canFinish: Bool

    public init(phase: Phase, title: String, detail: String, hint: String,
                actionTitle: String, elapsed: TimeInterval = 0, level: Float = 0,
                showsWaveform: Bool = false, canFinish: Bool = false) {
        self.phase = phase
        self.title = title
        self.detail = detail
        self.hint = hint
        self.actionTitle = actionTitle
        self.elapsed = elapsed
        self.level = level
        self.showsWaveform = showsWaveform
        self.canFinish = canFinish
    }
}

// MARK: - 统一文案

/// 语音输入的全部用户可见文案集中在这里，改文案只改这一处。
/// 口径：说清楚「这个键会做什么、现在是什么状态」，不写内部实现和版本对比。
public enum DurnVoiceCopy {
    public static let requestingTitle = "正在申请麦克风权限"
    public static let requestingDetail = "在系统弹窗里选「允许」就开始听写"
    public static let requestingHint = "Esc 取消"

    public static let listeningTitle = "正在听写"
    public static let listeningPlaceholder = "说话就好，文字会出现在光标处"
    public static let listeningHint = "再按 ⌃⌥V 结束 · Esc 取消"
    /// 本机离线识别的整段出字方式：先说清楚，避免用户以为没反应。
    public static let listeningHintLocal = "再按 ⌃⌥V 结束 · 本机识别，出字会慢一点"
    public static let stopAction = "完成"

    public static let transcribingTitle = "正在把刚才的话变成文字"
    public static let transcribingDetail = "稍等一下，好了会自动上屏"
    public static let transcribingHint = "Esc 取消这次听写"
    public static let cancelAction = "取消"

    public static let closeAction = "关闭"
    public static let failedHint = "Esc 关闭"

    public static let microphoneDeniedTitle = "麦克风没有授权"
    public static let microphoneDeniedDetail =
        "到「系统设置 › 隐私与安全性 › 麦克风」打开 Durn，再按 ⌃⌥V 重试"
    public static let noMicrophoneTitle = "没有找到麦克风"
    public static let noMicrophoneDetail = "接上麦克风后，再按 ⌃⌥V 开始听写"
    public static let noEngineTitle = "这台 Mac 暂时没法把语音变成文字"
    public static let noEngineDetail = "系统听写不可用，本地识别也没安装；可以先直接打字"
    public static let engineStartFailedTitle = "没能开始听写"
    public static let unrecognizedTitle = "这次没听清"
    public static let unrecognizedDetail = "再按 ⌃⌥V 说一次"
    public static let emptyResultTitle = "没有听到内容"
    public static let emptyResultDetail = "再说一次，声音大一点"

    /// 停止后迟迟拿不到结果：必须有确定终点，不能让悬浮条一直停在「正在把刚才的话变成文字」。
    public static let recognitionTimeoutTitle = "这次没有拿到文字"
    public static let recognitionTimeoutDetail =
        "识别没有按时返回，录音已保存；再按 ⌃⌥V 说一次"

    public static let cancelledTitle = "已取消听写"
    public static let cancelledDetail = "刚才说的话没有上屏"

    public static func insertedTitle(_ count: Int) -> String { "已插入 \(count) 个字" }
    public static let insertedDetail = "⌘Z 可撤销 · 内容已存进录音笔 · 再按 ⌃⌥V 接着说"

    /// 诊断与回归据此判断文案是否仍是「开发者口吻」。
    public static let forbiddenTerms = [
        "ASR", "composer", "插件", "兜底", "模型", "后端", "设备端", "转译", "会话"
    ]

    public static var allUserFacing: [String] {
        [
            requestingTitle, requestingDetail, requestingHint,
            listeningTitle, listeningPlaceholder, listeningHint, listeningHintLocal,
            stopAction,
            transcribingTitle, transcribingDetail, transcribingHint, cancelAction,
            closeAction, failedHint,
            microphoneDeniedTitle, microphoneDeniedDetail,
            noMicrophoneTitle, noMicrophoneDetail,
            noEngineTitle, noEngineDetail, engineStartFailedTitle,
            unrecognizedTitle, unrecognizedDetail,
            emptyResultTitle, emptyResultDetail,
            recognitionTimeoutTitle, recognitionTimeoutDetail,
            cancelledTitle, cancelledDetail,
            insertedTitle(12), insertedDetail
        ]
    }
}

// MARK: - 会话

/// 一次「按 ⌃⌥V 开始听写」= 一次会话。
///
/// 真源约定：
///  · `previewText` 是还没确认的整句转译，控制器写进宿主 marked text；
///  · 停止录音后只上屏一次，一次 insertText → ⌘Z 可整段撤销，不会与后续识别互相覆盖；
///  · 每次听写都会在录音笔里留一条可回查的记录，但不要求用户先建笔记；
///  · 系统听写优先；系统不可用时走本机离线识别；都没有时明确告知并拒绝假装成功。
public final class DurnVoiceInputSession {
    public static let shared = DurnVoiceInputSession()

    public private(set) var isActive = false
    public private(set) var isRecording = false
    /// 已发出停止、正在等待识别收尾（本机离线识别可能推理数秒）。
    public private(set) var isStopping = false
    /// 还没确认的实时转译，用于宿主里的 marked text 预览。
    public private(set) var previewText = ""
    public private(set) var level: Float = 0
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var errorMessage = ""
    public private(set) var asrStatus = ""
    /// 这一次听写为什么没成；成功时为空。
    public private(set) var failure: DurnVoiceFailure?
    /// 这一次听写实际上屏了多少字。
    public private(set) var lastInsertedCount = 0
    /// 这一次实际上屏的文本；只在内存里留到下一次听写，供诊断核对。
    public private(set) var lastInsertedText = ""
    /// 这一次录音 / 识别实际在哪执行："helper" / "in-process" / "starting"；诊断读取。
    public private(set) var recordingPath = ""
    public private(set) var resolution: DurnASRRouter.Resolution

    /// 诊断 / 集成测试注入点：为 nil 时使用真实设备、真实权限与真实识别后端。
    public var capabilityOverride: DurnRecorderCapability?
    public var resolutionOverride: DurnASRRouter.Resolution?
    public var backendFactory: ((DurnASRRouter.Resolution) -> DurnASRBackend)?
    /// 听写记录写入哪个录音笔目录；测试注入临时目录，避免污染用户数据。
    public var recorderStore = DurnRecorderStore()
    /// 领域热词词典：内置术语 + 本机用户热词。只恢复「已知术语的标准写法」，
    /// 不猜测未知 camelCase / snake_case 的大小写，也不翻译、不扩写。
    public var termLexicon = DurnVoiceTermLexicon.default
    /// 用户热词文件位置；nil 时用 `~/Library/Application Support/Durn/voice-hotwords.txt`。
    /// 诊断与测试注入临时文件，避免读写真实用户数据。
    public var hotwordURL: URL?
    /// 停止后等待识别结果的上限。超时必须有确定终点，不能无限停留在等待态；
    /// 诊断与集成测试可注入更短的值，生产默认 8s（helper 自己 2.5s 内必回 final）。
    public var stopTimeout: TimeInterval = 8

    private var backend: DurnASRBackend?
    private var timer: Timer?
    private var recordingStartedAt: Date?
    /// 系统听写的 partial 是「整段全文」；这里保留单调合并后的全文。
    private var fullHypothesis = ""
    /// 诊断：当前预览文本（只显示在悬浮条，不写进宿主 marked text）。
    public var previewTextForDiagnostics: String { previewText }
    private var engineKind: DurnASREngineKind = .streamingIncremental
    /// 每次退出递增，用于丢弃旧 stop 任务 / 回调的迟到结果。
    private var sessionGeneration = 0
    private var didRequestAuthorization = false
    private var isFinishing = false
    private var audioFileName = ""
    private var lastDuration: TimeInterval = 0
    private var lastPostedPreview = ""
    /// 一次听写只写一条历史：收尾路径可能因为超时 / 错误各走一遍，靠它去重。
    private var didSaveHistory = false

    private init() {
        resolution = DurnASRRouter.resolve()
    }

    // MARK: - 会话生命周期

    public func enter() {
        guard !isActive else { return }
        isActive = true
        previewText = ""
        errorMessage = ""
        asrStatus = ""
        failure = nil
        lastInsertedCount = 0
        lastInsertedText = ""
        recordingPath = ""
        isFinishing = false
        lastPostedPreview = ""
        didSaveHistory = false
        refreshResolution()
        // 每次开始听写都重新读一次本机热词：用户改完文件立刻生效，无需重启输入法。
        termLexicon = DurnVoiceHotwordStore.load(url: hotwordURL)
        notify()
    }

    /// 取消 / 退出：丢掉还没上屏的内容，不产生任何提示（由调用方决定怎么说）。
    public func exitVoiceMode() {
        let backend = self.backend
        let wasBusy = isRecording || isStopping
        sessionGeneration &+= 1
        isActive = false
        isRecording = false
        isStopping = false
        isFinishing = false
        timer?.invalidate()
        timer = nil
        previewText = ""
        level = 0
        elapsed = 0
        self.backend = nil
        // 退出是「丢弃本次输入」：停止麦克风，并真正取消正在进行的离线推理。
        // 绝不阻塞菜单 / 面板主线程，也不把迟到的转写结果写进下一次会话。
        if wasBusy {
            Task { @MainActor in backend?.cancel() }
        }
        postPreview("")
        DurnPluginRuntimeCenter.shared.report(.voiceInput, .idle, "听写已结束")
        notify()
    }

    public func refreshResolution() {
        resolution = resolutionOverride ?? DurnASRRouter.resolve()
        notify()
    }

    // MARK: - 录音

    public func startRecording() {
        guard isActive, !isRecording, !isStopping else { return }
        refreshResolution()
        failure = nil
        errorMessage = ""
        fullHypothesis = ""
        previewText = ""
        lastInsertedCount = 0
        lastInsertedText = ""
        recordingPath = ""
        asrStatus = "starting"
        recordingStartedAt = Date()
        elapsed = 0
        audioFileName = ""
        didSaveHistory = false

        let caps = capabilityOverride ?? DurnRecorderEnvironment.probe(store: recorderStore)
        // ① 没有任何识别能力时不做「只录音但什么也不上屏」的假动作。
        guard resolution.route != "unavailable" else {
            fail(DurnVoiceFailure(title: DurnVoiceCopy.noEngineTitle,
                                  detail: DurnVoiceCopy.noEngineDetail,
                                  remedy: .copyInstallCommand))
            return
        }
        // ② 麦克风：未决定时真的申请一次；被拒绝时直接说清楚去哪打开。
        if !caps.microphoneAuthorized {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            if status == .notDetermined, !didRequestAuthorization, capabilityOverride == nil {
                didRequestAuthorization = true
                asrStatus = "requesting"
                notify()
                DurnRecorderEnvironment.requestAuthorization(store: recorderStore) { [weak self] updated in
                    guard let self, self.isActive else { return }
                    if updated.microphoneAuthorized {
                        self.startRecording()
                    } else {
                        self.fail(DurnVoiceFailure(title: DurnVoiceCopy.microphoneDeniedTitle,
                                                   detail: DurnVoiceCopy.microphoneDeniedDetail,
                                                   remedy: .openMicrophoneSettings))
                    }
                }
                return
            }
            fail(DurnVoiceFailure(title: DurnVoiceCopy.microphoneDeniedTitle,
                                  detail: DurnVoiceCopy.microphoneDeniedDetail,
                                  remedy: .openMicrophoneSettings))
            return
        }
        // ③ 有权限但没有任何输入设备。
        guard caps.hasInputDevice else {
            fail(DurnVoiceFailure(title: DurnVoiceCopy.noMicrophoneTitle,
                                  detail: DurnVoiceCopy.noMicrophoneDetail))
            return
        }

        let selected: DurnASRBackend
        if let backendFactory {
            selected = backendFactory(resolution)
        } else if resolution.route == "system" {
            // 系统听写的录音与设备端识别都放在 `.voiceInput` helper 里执行；
            // helper 拿不到麦克风 / 识别授权时它自己回退进程内，功能不会消失。
            selected = DurnVoiceHelperBackend(store: recorderStore)
        } else {
            selected = DurnLocalASRBackend()
        }
        engineKind = resolution.route == "system" ? .streamingIncremental : .localOfflineLine
        backend = selected
        // 领域热词只作为识别器的召回提示；空列表时保持系统默认行为。
        selected.setContextualStrings(termLexicon.contextualStrings())
        // 这一轮会话的身份：异步回调必须带上它回来，旧会话的迟到结果一律丢弃。
        // 只检查 isActive 不够——取消后立刻开始的新会话也是 active。
        let generation = sessionGeneration

        let noteID = "voice-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))"
        do {
            let url = try selected.start(
                noteID: noteID,
                onPartial: { [weak self] text in
                    self?.handlePartial(text, generation: generation)
                },
                onFinal: { [weak self] text in
                    self?.handleFinal(text, generation: generation)
                },
                onError: { [weak self] message in
                    self?.handleEngineError(message, generation: generation)
                },
                onLevel: { [weak self] value in
                    guard let self, self.isCurrentSession(generation) else { return }
                    self.level = value
                    self.notify()
                }
            )
            audioFileName = url.path.hasPrefix(recorderStore.rootURL.path)
                ? url.lastPathComponent : ""
            isRecording = true
            asrStatus = "recording"
            DurnPluginRuntimeCenter.shared.report(.voiceInput, .running, "正在听写")
            startTimer()
        } catch {
            errorMessage = error.localizedDescription
            asrStatus = "error"
            backend = nil
            DurnPluginRuntimeCenter.shared.report(.voiceInput, .failed,
                                                  error.localizedDescription)
            fail(DurnVoiceFailure(title: DurnVoiceCopy.engineStartFailedTitle,
                                  detail: error.localizedDescription))
        }
        notify()
    }

    /// 结束并上屏。调用方（控制器）拿到返回值后负责收起悬浮条与给提示。
    @MainActor
    public func finish() async {
        guard isActive, !isFinishing else { return }
        // 绑定这次收尾属于哪一轮会话：await 期间用户可能取消并开始了新一轮，
        // 旧收尾绝不能把新会话判成空结果、更不能替新会话发 finished。
        let generation = sessionGeneration
        isFinishing = true
        defer { isFinishing = false }
        if isRecording { await stopRecording() }
        // 等待识别期间用户可能已取消 / 宿主切走 / 已开始新会话。
        guard generation == sessionGeneration, isActive else { return }
        let count = lastInsertedCount
        let empty = count == 0
        if empty, failure == nil {
            failure = DurnVoiceFailure(title: DurnVoiceCopy.emptyResultTitle,
                                       detail: DurnVoiceCopy.emptyResultDetail)
        }
        if empty, let failure, failure.remedy == .copyInstallCommand {
            DurnVoiceCopyInstaller.copyInstallCommand()
        }
        postFinished(count: count, empty: empty)
        notify()
    }

    @MainActor
    public func stopRecording() async {
        guard isRecording, let backend else { return }
        let generation = sessionGeneration
        isRecording = false
        isStopping = true
        timer?.invalidate()
        timer = nil
        level = 0
        lastDuration = elapsed
        asrStatus = "stopping"
        DurnPluginRuntimeCenter.shared.report(.voiceInput, .stopping, "正在把刚才的话变成文字")
        notify()
        let outcome = await stopWithDeadline(backend)
        // 等待期间用户可能取消；旧任务不得再污染新会话状态。
        guard generation == sessionGeneration else { return }
        isStopping = false
        if let helper = backend as? DurnVoiceHelperBackend {
            recordingPath = helper.recognitionPath
        } else {
            recordingPath = backend is DurnSystemASRBackend ? "in-process" : backend.identifier
        }
        self.backend = nil
        guard isActive else { notify(); return }
        let timedOut = outcome == nil
        if timedOut {
            // 到点仍没有结果：取消后端，给确定的失败与提示，绝不停在「正在把刚才的话变成文字」。
            backend.cancel()
            DurnEventLog.record(
                "voice dictation stop timed out after \(Int(stopTimeout))s; cancelled backend")
            errorMessage = DurnVoiceCopy.recognitionTimeoutDetail
        }
        let result = outcome ?? ("", "error")
        DurnPluginRuntimeCenter.shared.report(
            .voiceInput,
            result.asrStatus.hasPrefix("localFailed") || result.asrStatus == "error"
                ? .failed : .idle,
            result.asrStatus)
        asrStatus = result.asrStatus

        // 整段确认一次：系统听写取「预览里最完整的全文」与停止返回文本的单调合并，
        // 离线识别用整段结果。两段都保留，绝不因为一段更短而丢掉已经说过的字。
        let raw: String
        if engineKind == .localOfflineLine {
            raw = result.transcript
        } else {
            raw = DurnASRStreamMerger.pickMonotonicPartial(fullHypothesis, result.transcript)
        }
        let cleaned = DurnASRTextSanitizer.sanitize(raw, engine: engineKind)
        // 术语正规化：只把词典里已经声明过的写法恢复成标准形态。
        // 不在预览阶段改写（避免边说边跳），只在最终上屏前做一次。
        let normalized = termLexicon.normalize(cleaned.text)
        if !normalized.replacements.isEmpty {
            DurnEventLog.record(
                "voice terms normalized count=\(normalized.replacements.count)")
        }
        previewText = ""
        postPreview("")

        guard !normalized.text.isEmpty else {
            failure = timedOut
                ? DurnVoiceFailure(title: DurnVoiceCopy.recognitionTimeoutTitle,
                                   detail: DurnVoiceCopy.recognitionTimeoutDetail)
                : resultFailure(result.asrStatus)
            lastInsertedCount = 0
            notify()
            return
        }
        lastInsertedCount = normalized.text.count
        lastInsertedText = normalized.text
        insertCleanedText(normalized.text)
        saveHistory(normalized.text, status: result.asrStatus)
        DurnPluginRuntimeCenter.shared.report(.voiceInput, .idle, "听写完成")
        notify()
    }

    /// 用「后端 stop」与「硬超时」竞速：谁先到谁决定结果。
    /// 后端一直不返回时也必须在 `stopTimeout` 内回到调用方，HUD 才能收尾。
    @MainActor
    private func stopWithDeadline(_ backend: DurnASRBackend)
        async -> (transcript: String, asrStatus: String)? {
        let race = DurnVoiceStopRace()
        let deadline = stopTimeout
        DispatchQueue.main.asyncAfter(deadline: .now() + deadline) {
            if race.finish(nil) {
                DurnEventLog.record(
                    "voice dictation stop deadline reached after \(Int(deadline))s")
            }
        }
        return await withCheckedContinuation { continuation in
            race.install(continuation)
            Task { @MainActor in
                let result = await backend.stop()
                race.finish(result)
            }
        }
    }

    // MARK: - 宿主上屏 / 历史

    private func insertCleanedText(_ text: String) {
        NotificationCenter.default.post(
            name: DurnVoiceInputActions.insertNotification,
            object: nil,
            userInfo: [DurnVoiceInputActions.textKey: text])
    }

    private func saveHistory(_ text: String, status: String) {
        guard !didSaveHistory else { return }
        didSaveHistory = true
        let noteStatus: String
        switch status {
        case "onDevice": noteStatus = "onDevice"
        case "localOnDevice": noteStatus = "onDevice"
        case "localFailed", "localEmpty", "localCancelled": noteStatus = "partial"
        case "localUnavailable", "unavailable": noteStatus = "unavailable"
        default: noteStatus = "manual"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        let title = "语音输入 · \(formatter.string(from: Date()))"
        recorderStore.insert(DurnRecorderNote(
            title: title,
            duration: lastDuration,
            audioFileName: audioFileName,
            transcript: text,
            asrStatus: noteStatus))
        DurnEventLog.record("voice dictation saved to recorder history")
    }

    private func resultFailure(_ status: String) -> DurnVoiceFailure {
        switch status {
        case "localUnavailable":
            return DurnVoiceFailure(title: DurnVoiceCopy.noEngineTitle,
                                    detail: DurnVoiceCopy.noEngineDetail,
                                    remedy: .copyInstallCommand)
        case "localEmpty":
            return DurnVoiceFailure(title: DurnVoiceCopy.unrecognizedTitle,
                                    detail: errorMessage.isEmpty
                                        ? DurnVoiceCopy.unrecognizedDetail : errorMessage)
        case "localFailed", "error":
            return DurnVoiceFailure(title: DurnVoiceCopy.unrecognizedTitle,
                                    detail: errorMessage.isEmpty
                                        ? DurnVoiceCopy.unrecognizedDetail : errorMessage)
        default:
            return DurnVoiceFailure(title: DurnVoiceCopy.emptyResultTitle,
                                    detail: DurnVoiceCopy.emptyResultDetail)
        }
    }

    // MARK: - 状态

    public var hudState: DurnVoiceHUDState {
        if asrStatus == "requesting", !isRecording, !isStopping {
            return DurnVoiceHUDState(
                phase: .requesting,
                title: DurnVoiceCopy.requestingTitle,
                detail: DurnVoiceCopy.requestingDetail,
                hint: DurnVoiceCopy.requestingHint,
                actionTitle: DurnVoiceCopy.cancelAction)
        }
        if let failure, !isRecording, !isStopping {
            return DurnVoiceHUDState(
                phase: .failed,
                title: failure.title,
                detail: failure.detail,
                hint: DurnVoiceCopy.failedHint,
                actionTitle: DurnVoiceCopy.closeAction)
        }
        if isStopping {
            return DurnVoiceHUDState(
                phase: .transcribing,
                title: DurnVoiceCopy.transcribingTitle,
                detail: previewText.isEmpty ? DurnVoiceCopy.transcribingDetail : previewText,
                hint: DurnVoiceCopy.transcribingHint,
                actionTitle: DurnVoiceCopy.cancelAction,
                elapsed: elapsed,
                level: 0,
                showsWaveform: false)
        }
        if isRecording {
            let hint = resolution.route == "local-fallback"
                ? DurnVoiceCopy.listeningHintLocal : DurnVoiceCopy.listeningHint
            return DurnVoiceHUDState(
                phase: .listening,
                title: DurnVoiceCopy.listeningTitle,
                detail: previewText.isEmpty ? DurnVoiceCopy.listeningPlaceholder : previewText,
                hint: hint,
                actionTitle: DurnVoiceCopy.stopAction,
                elapsed: elapsed,
                level: level,
                showsWaveform: true,
                canFinish: true)
        }
        return DurnVoiceHUDState(
            phase: .idle,
            title: DurnVoiceCopy.listeningTitle,
            detail: DurnVoiceCopy.listeningPlaceholder,
            hint: DurnVoiceCopy.listeningHint,
            actionTitle: DurnVoiceCopy.stopAction,
            canFinish: false)
    }

    // MARK: - 流式结果处理

    /// 回调是否仍属于当前会话：旧 generation / 已退出 / 新一轮会话一律不算。
    private func isCurrentSession(_ generation: Int) -> Bool {
        generation == sessionGeneration && isActive
    }

    private func handlePartial(_ hypothesis: String, generation: Int) {
        guard isCurrentSession(generation), !isStopping else { return }
        let folded = DurnASRStreamMerger.pickMonotonicPartial(fullHypothesis, hypothesis)
        guard folded != fullHypothesis else { return }
        fullHypothesis = folded
        previewText = folded
        postPreview(folded)
        notify()
    }

    private func handleFinal(_ text: String, generation: Int) {
        guard isCurrentSession(generation), !isStopping else { return }
        fullHypothesis = DurnASRStreamMerger.pickMonotonicPartial(fullHypothesis, text)
        previewText = fullHypothesis
        postPreview(fullHypothesis)
        notify()
    }

    private func handleEngineError(_ message: String, generation: Int) {
        guard isCurrentSession(generation) else { return }
        errorMessage = message
        asrStatus = "error"
        // 采集搭建失败（设备不响应 / 引擎起不来）：不能再挂着一个没有音频的「录音中」，
        // 否则用户看不到任何结果，只能看到悬浮条一直停在等待态。
        let stalledAtStart = isRecording && previewText.isEmpty && level <= 0.001
        if stalledAtStart {
            isRecording = false
            isStopping = false
            timer?.invalidate()
            timer = nil
            let backend = self.backend
            if let helper = backend as? DurnVoiceHelperBackend {
                recordingPath = helper.recognitionPath
            } else if let backend {
                recordingPath = backend is DurnSystemASRBackend
                    ? "in-process" : backend.identifier
            }
            self.backend = nil
            Task { @MainActor in backend?.cancel() }
            DurnPluginRuntimeCenter.shared.report(.voiceInput, .failed, message)
            fail(DurnVoiceFailure(title: DurnVoiceCopy.engineStartFailedTitle, detail: message))
            notify()
            // 悬浮条不能停在「正在听写」：走一次正常收尾，让控制器收起并给提示。
            Task { @MainActor [weak self] in
                guard let self, self.isCurrentSession(generation) else { return }
                await self.finish()
            }
            return
        }
        notify()
    }

    /// 预览只在内容真的变化时才发；宿主写入侧的节流由控制器负责，
    /// 这里不再丢更新，避免「说完了预览还停在上一句」。
    private func postPreview(_ text: String, force: Bool = false) {
        guard force || text != lastPostedPreview else { return }
        lastPostedPreview = text
        NotificationCenter.default.post(
            name: DurnVoiceInputActions.previewNotification,
            object: nil,
            userInfo: [DurnVoiceInputActions.textKey: text])
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self = self, self.isRecording else { return }
            self.elapsed = Date().timeIntervalSince(self.recordingStartedAt ?? Date())
            self.notify()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func fail(_ failure: DurnVoiceFailure) {
        self.failure = failure
        asrStatus = "error"
        backend = nil
        isRecording = false
        isStopping = false
        timer?.invalidate()
        timer = nil
        DurnPluginRuntimeCenter.shared.report(.voiceInput, .failed, failure.message)
        if failure.remedy == .copyInstallCommand {
            DurnVoiceCopyInstaller.copyInstallCommand()
        }
        postFinished(count: 0, empty: true)
        notify()
    }

    private func postFinished(count: Int, empty: Bool) {
        NotificationCenter.default.post(
            name: DurnVoiceInputActions.finishedNotification,
            object: nil,
            userInfo: [
                DurnVoiceInputActions.insertedCountKey: count,
                DurnVoiceInputActions.emptyKey: empty
            ])
    }

    private func notify() {
        NotificationCenter.default.post(name: DurnVoiceInputActions.stateDidChangeNotification,
                                        object: nil)
    }
}

// MARK: - 停止竞速

/// 「后端收尾」与「硬超时」只允许一个结果生效。
private final class DurnVoiceStopRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(transcript: String, asrStatus: String)?, Never>?
    private var finished = false

    func install(_ continuation: CheckedContinuation<(transcript: String, asrStatus: String)?, Never>) {
        lock.lock()
        if finished {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    /// 首个结果生效；返回 true 表示这次调用真的交付了结果。
    @discardableResult
    func finish(_ value: (transcript: String, asrStatus: String)?) -> Bool {
        lock.lock()
        guard !finished else { lock.unlock(); return false }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
        return true
    }
}

// MARK: - 安装入口

enum DurnVoiceCopyInstaller {
    /// 本机识别模型不随包分发；这里只把真实的安装脚本命令放进剪贴板，绝不假装已经装好。
    static func copyInstallCommand() {
        let script = Bundle.main.path(forResource: "install-local-asr", ofType: "sh")
        let command = script.map { "bash \"\($0)\"" } ?? "bash scripts/install-local-asr.sh"
        NSPasteboard.general.clearContents()
        _ = NSPasteboard.general.setString(command, forType: .string)
        DurnEventLog.record("local asr install command copied")
    }
}
