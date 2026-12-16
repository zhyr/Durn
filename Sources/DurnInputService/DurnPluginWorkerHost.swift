import Foundation
import DurnProtocol

/// helper 稳定性快照：崩溃 / 超时 / 取消 / 重启各计一次，供测试和诊断核对。
public struct DurnPluginWorkerDiagnostics: Codable, Equatable, Sendable {
    public var pluginID: String
    public var running: Bool
    public var state: DurnPluginRuntimePhase
    public var message: String
    public var crashes: Int
    public var timeouts: Int
    public var cancels: Int
    public var restarts: Int
    /// helper 往 stdout 写了超限数据（协议被污染）的次数。主进程只计数，不解析。
    public var outputOverflows: Int
    /// 主进程从 helper stdout 收到的累计字节数：用来判断超大输出到底有没有进主进程。
    public var stdoutBytes: Int64
}

/// 主进程侧的 helper 句柄：请求、超时、取消、崩溃捕获与自动重启。
/// UI 只看到 `DurnPluginRuntimeCenter` 的单向状态和请求返回值，不持有 helper 对象。
public final class DurnPluginWorkerHost: @unchecked Sendable {
    private static let sharedLock = NSLock()
    private static var sharedHosts: [DurnPluginRuntimeID: DurnPluginWorkerHost] = [:]

    /// 进程级共享 helper 句柄；UI 不持有它，只通过 RuntimeCenter 看状态。
    public static func shared(_ id: DurnPluginRuntimeID) -> DurnPluginWorkerHost {
        sharedLock.lock(); defer { sharedLock.unlock() }
        if let host = sharedHosts[id] { return host }
        let host = DurnPluginWorkerHost(pluginID: id)
        sharedHosts[id] = host
        return host
    }

    public let pluginID: DurnPluginRuntimeID

    private let lock = NSLock()
    private let executableURL: URL?
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var pendings: [String: Pending] = [:]
    private var ready = false
    private var shuttingDown = false
    private var disabled = false
    private var crashes = 0
    private var timeouts = 0
    private var cancels = 0
    private var restarts = 0
    private var outputOverflows = 0
    private var stdoutBytes: Int64 = 0
    private var restartScheduled = false
    /// 超时/取消时由主进程主动终止 helper；这次退出不能算作 helper 崩溃。
    private var terminatingForRequest = false
    /// helper 拉起的真实子进程（screencapture / whisper）。helper 被 kill -9 时
    /// 信号处理器来不及执行，主进程用它兜底强杀，保证取消不是「只停了个句柄」。
    private var childPID: Int32?
    /// 语音会话的流式订阅：helper 的 partial / level 以 `.progress` 回传，
    /// 必须按会话投递给调用方（只上报 RuntimeCenter 的话，调用方收不到中间结果）。
    private var voiceStreams: [String: (DurnPluginWorkerVoiceEvent) -> Void] = [:]

    // MARK: - 隔离边界自身的资源上限

    /// 单飞启动：并发首调必须复用同一次 spawn，否则会留下多份孤儿子进程，
    /// 且多份 stdout 交错写进同一个协议缓冲，请求会全部解析失败。
    private let startLock = NSLock()
    /// 协议单行上限与未成行缓冲上限。超过即认为 helper 已污染协议，主进程不再解析。
    private static let maxProtocolLineBytes = 4 * 1024 * 1024
    private static let maxProtocolBufferBytes = 8 * 1024 * 1024
    /// helper stderr 只留最后一段用于报错，避免日志把主进程内存撑大。
    private static let maxStderrBytes = 64 * 1024
    /// 连续崩溃次数上限：超过后停止自动重启，等下一次用户显式调用再试一次。
    private static let crashBreakerThreshold = 5
    private static let initialRestartDelay: TimeInterval = 0.3
    private static let maxRestartDelay: TimeInterval = 5
    private var consecutiveCrashes = 0
    private var restartDelay: TimeInterval = DurnPluginWorkerHost.initialRestartDelay
    /// 熔断：helper 连续崩溃后不再由后台计时器反复拉起。
    private var circuitOpen = false

    private final class Pending {
        let continuation: CheckedContinuation<DurnPluginWorkerResponse, Error>
        let op: DurnPluginWorkerOp
        var timeoutTask: Task<Void, Never>?
        private let lock = NSLock()
        private var finished = false

        init(_ continuation: CheckedContinuation<DurnPluginWorkerResponse, Error>,
             op: DurnPluginWorkerOp) {
            self.continuation = continuation
            self.op = op
        }

        func resume(_ result: Result<DurnPluginWorkerResponse, Error>) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            lock.unlock()
            timeoutTask?.cancel()
            switch result {
            case .success(let response): continuation.resume(returning: response)
            case .failure(let error): continuation.resume(throwing: error)
            }
        }
    }

    public init(pluginID: DurnPluginRuntimeID,
                executableURL: URL? = DurnPluginWorkerHost.defaultExecutableURL()) {
        self.pluginID = pluginID
        self.executableURL = executableURL
    }

    public static func defaultExecutableURL() -> URL? {
        if let raw = ProcessInfo.processInfo.environment["DURN_PLUGIN_WORKER"] {
            let url = URL(fileURLWithPath: raw)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        let argv0 = CommandLine.arguments.first ?? ""
        let directory = URL(fileURLWithPath: argv0).deletingLastPathComponent()
        let candidates = [
            directory.appendingPathComponent("durn-plugin-worker"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/durn-plugin-worker"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/durn-plugin-worker"),
        ]
        return candidates.first {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }

    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return process?.isRunning == true
    }

    public var crashCount: Int {
        lock.lock(); defer { lock.unlock() }
        return crashes
    }

    public var timeoutCount: Int {
        lock.lock(); defer { lock.unlock() }
        return timeouts
    }

    public var cancelCount: Int {
        lock.lock(); defer { lock.unlock() }
        return cancels
    }

    public var restartCount: Int {
        lock.lock(); defer { lock.unlock() }
        return restarts
    }

    public var outputOverflowCount: Int {
        lock.lock(); defer { lock.unlock() }
        return outputOverflows
    }

    public var stdoutByteCount: Int64 {
        lock.lock(); defer { lock.unlock() }
        return stdoutBytes
    }

    /// 进程内可查询的 helper 观测快照；计数只增不减，便于测试与诊断核对。
    public func diagnostics() -> DurnPluginWorkerDiagnostics {
        lock.lock()
        let running = process?.isRunning == true
        let crashes = self.crashes
        let timeouts = self.timeouts
        let cancels = self.cancels
        let restarts = self.restarts
        let overflows = self.outputOverflows
        let bytes = self.stdoutBytes
        lock.unlock()
        let health = DurnPluginRuntimeCenter.shared.health(pluginID)
        return DurnPluginWorkerDiagnostics(
            pluginID: pluginID.rawValue, running: running,
            state: health.state, message: health.message,
            crashes: crashes, timeouts: timeouts, cancels: cancels, restarts: restarts,
            outputOverflows: overflows, stdoutBytes: bytes)
    }

    /// 所有已创建 helper 句柄的快照；诊断进程没有启动插件时返回空数组。
    public static func diagnosticsAll() -> [DurnPluginWorkerDiagnostics] {
        sharedLock.lock()
        let hosts = Array(sharedHosts.values)
        sharedLock.unlock()
        return hosts.map { $0.diagnostics() }.sorted { $0.pluginID < $1.pluginID }
    }

    public func health() -> DurnPluginRuntimeReport {
        DurnPluginRuntimeCenter.shared.health(pluginID)
    }

    @discardableResult
    public func ping(timeout: TimeInterval = 3) async throws -> String {
        let response = try await request(
            DurnPluginWorkerRequest(op: .ping), timeout: timeout)
        return response.message ?? ""
    }

    public func requestScreenshot(_ payload: DurnPluginWorkerScreenshotPayload,
                                  timeout: TimeInterval = 20) async throws
        -> DurnPluginWorkerScreenshotResult {
        let response = try await request(
            DurnPluginWorkerRequest(op: .screenshot, screenshot: payload),
            timeout: timeout)
        guard let result = response.screenshot else {
            throw DurnPluginWorkerError.invalidResponse("缺少 screenshot 结果")
        }
        return result
    }

    public func startRecording(_ payload: DurnPluginWorkerRecordingStartPayload,
                               timeout: TimeInterval = 15) async throws
        -> DurnPluginWorkerRecordingResult {
        let response = try await request(
            DurnPluginWorkerRequest(op: .recordingStart, recording: payload),
            timeout: timeout)
        guard let result = response.recording else {
            throw DurnPluginWorkerError.invalidResponse("缺少 recording 结果")
        }
        return result
    }

    public func stopRecording(timeout: TimeInterval = 20) async throws
        -> DurnPluginWorkerRecordingResult {
        let response = try await request(
            DurnPluginWorkerRequest(op: .recordingStop), timeout: timeout)
        guard let result = response.recording else {
            throw DurnPluginWorkerError.invalidResponse("缺少 recording 结果")
        }
        return result
    }

    public func cancelRecording(timeout: TimeInterval = 12) async throws
        -> DurnPluginWorkerRecordingResult {
        let response = try await request(
            DurnPluginWorkerRequest(op: .recordingCancel), timeout: timeout)
        guard let result = response.recording else {
            throw DurnPluginWorkerError.invalidResponse("缺少 recording 结果")
        }
        return result
    }

    public func transcribe(_ payload: DurnPluginWorkerASRPayload,
                           timeout: TimeInterval = 130) async throws
        -> DurnPluginWorkerASRResult {
        let response = try await request(
            DurnPluginWorkerRequest(op: .asr, asr: payload), timeout: timeout)
        guard let result = response.asr else {
            throw DurnPluginWorkerError.invalidResponse("缺少 asr 结果")
        }
        return result
    }

    // MARK: - 语音（录音 + 设备端识别在 helper 内执行）

    /// 开始一段语音会话。返回的 started 事件代表麦克风与识别真的起来了；
    /// 之后 partial / level 通过 `onEvent` 流式到达，错误也走同一条通道。
    @discardableResult
    public func startVoice(_ payload: DurnPluginWorkerVoiceStartPayload,
                           sessionID: String,
                           onEvent: @escaping (DurnPluginWorkerVoiceEvent) -> Void,
                           timeout: TimeInterval = 20) async throws
        -> DurnPluginWorkerVoiceEvent {
        lock.lock()
        voiceStreams[sessionID] = onEvent
        lock.unlock()
        do {
            let response = try await request(
                DurnPluginWorkerRequest(id: sessionID, op: .voiceStart, voice: payload),
                timeout: timeout)
            guard let event = response.voice, event.kind == .started else {
                throw DurnPluginWorkerError.invalidResponse("缺少语音 started 事件")
            }
            return event
        } catch {
            removeVoiceStream(sessionID)
            throw error
        }
    }

    /// 停止录音并取回整段文本；helper 最多等 8s 让设备端识别收尾。
    public func stopVoice(sessionID: String,
                          timeout: TimeInterval = 12) async throws
        -> DurnPluginWorkerVoiceEvent {
        defer { removeVoiceStream(sessionID) }
        let response = try await request(
            DurnPluginWorkerRequest(op: .voiceStop, sessionID: sessionID), timeout: timeout)
        guard let event = response.voice, event.kind == .final || event.kind == .error else {
            throw DurnPluginWorkerError.invalidResponse("缺少语音 final 事件")
        }
        return event
    }

    /// 放弃本次输入：只发 voiceCancel 让 helper 自己关麦克风与识别任务，
    /// 不杀 helper（下一次听写还要用它），也不阻塞调用方。
    public func cancelVoice(sessionID: String) {
        removeVoiceStream(sessionID)
        guard isRunning else { return }
        let request = DurnPluginWorkerRequest(op: .voiceCancel, sessionID: sessionID)
        Task { [weak self] in
            _ = try? await self?.request(request, timeout: 5)
        }
    }

    private func removeVoiceStream(_ sessionID: String) {
        lock.lock()
        voiceStreams.removeValue(forKey: sessionID)
        lock.unlock()
    }

    /// helper 崩溃 / 被禁用时，正在听的会话必须立刻收到确定的失败，
    /// 否则主进程只能等超时，用户看到的是「悬浮条一直转」。
    private func failVoiceStreams(code: String, message: String) {
        lock.lock()
        let streams = voiceStreams
        voiceStreams.removeAll()
        lock.unlock()
        for (sessionID, handler) in streams {
            handler(DurnPluginWorkerVoiceEvent(
                kind: .error, sessionID: sessionID, isFinal: true,
                onDevice: false, code: code, message: message,
                emittedEpochMilliseconds: Double(Date().timeIntervalSince1970 * 1000)))
        }
    }

    private func deliverVoiceEvent(_ event: DurnPluginWorkerVoiceEvent) {
        lock.lock()
        let handler = voiceStreams[event.sessionID]
        lock.unlock()
        handler?(event)
    }

    /// 通用请求：可超时、可取消；helper 崩溃时立即失败，不阻塞调用线程。
    public func request(_ request: DurnPluginWorkerRequest,
                        timeout: TimeInterval = 20) async throws
        -> DurnPluginWorkerResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let pending = Pending(continuation, op: request.op)
                lock.lock()
                let isDisabled = disabled
                lock.unlock()
                guard !isDisabled else {
                    pending.resume(.failure(DurnPluginWorkerError.disabled))
                    return
                }
                do {
                    try ensureStarted()
                } catch {
                    pending.resume(.failure(error))
                    DurnPluginRuntimeCenter.shared.report(
                        pluginID, .failed, error.localizedDescription)
                    return
                }
                lock.lock()
                pendings[request.id] = pending
                let input = stdinPipe?.fileHandleForWriting
                shuttingDown = false
                lock.unlock()
                guard let input, let data = DurnPluginWorkerCodec.encode(request) else {
                    failPending(request.id, error: .invalidResponse("请求编码失败"))
                    return
                }
                do {
                    try input.write(contentsOf: data)
                } catch {
                    failPending(request.id, error: .launchFailed(error.localizedDescription))
                    return
                }
                DurnPluginRuntimeCenter.shared.report(pluginID, .running, "helper 执行中")
                pending.timeoutTask = Task { [weak self] in
                    guard let self else { return }
                    try? await Task.sleep(nanoseconds: UInt64(max(0.05, timeout) * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    self.timeout(request.id)
                }
                if Task.isCancelled {
                    cancelPending(request.id)
                }
            }
        } onCancel: {
            cancelPending(request.id)
        }
    }

    public func setEnabled(_ enabled: Bool) {
        lock.lock()
        disabled = !enabled
        lock.unlock()
        if !enabled { shutdown(reason: "插件已禁用") }
    }

    public func shutdown(reason: String) {
        lock.lock()
        shuttingDown = true
        let proc = process
        let pending = pendings
        pendings.removeAll()
        let child = childPID
        childPID = nil
        lock.unlock()
        for (_, item) in pending {
            item.resume(.failure(DurnPluginWorkerError.cancelled))
        }
        failVoiceStreams(code: "helperDisabled", message: reason)
        if let child, child > 0 { kill(child, SIGKILL) }
        proc?.terminate()
        DurnPluginRuntimeCenter.shared.report(pluginID, .disabled, reason)
    }

    /// 测试/诊断用：模拟 helper 被 kill -9，验证输入法主进程不崩、状态 failed、自动重启。
    public func killForDiagnostics() {
        lock.lock()
        let proc = process
        lock.unlock()
        guard let proc, proc.isRunning else { return }
        kill(proc.processIdentifier, SIGKILL)
    }

    private func ensureStarted() throws {
        // 单飞：并发首调只允许真的起一个 helper。拿不到启动权说明另一次启动卡住了，
        // 直接失败比在主线程上无界等待更安全。
        guard startLock.lock(before: Date().addingTimeInterval(3)) else {
            throw DurnPluginWorkerError.launchFailed("helper 启动等待超时")
        }
        defer { startLock.unlock() }
        lock.lock()
        if let process, process.isRunning {
            lock.unlock()
            return
        }
        // 熔断状态下只有「用户显式发起的新请求」会走到这里：放行一次半开重试，
        // 后台自动重启路径在 scheduleRestart 里被拦下，不会形成崩溃循环。
        if circuitOpen {
            circuitOpen = false
            consecutiveCrashes = 0
            restartDelay = Self.initialRestartDelay
        }
        guard let executableURL else {
            lock.unlock()
            throw DurnPluginWorkerError.executableMissing
        }
        let process = Process()
        process.executableURL = executableURL
        let input = Pipe()
        let output = Pipe()
        let errorPipe = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errorPipe
        stdoutBuffer.removeAll(keepingCapacity: false)
        stderrBuffer.removeAll(keepingCapacity: false)
        ready = false
        lock.unlock()

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consumeStdout(handle.availableData)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.lock.lock()
            self.stderrBuffer.append(data)
            // 只留最后一段：helper 的 stderr 不能成为主进程的第二条无界缓冲。
            if self.stderrBuffer.count > Self.maxStderrBytes {
                self.stderrBuffer.removeFirst(self.stderrBuffer.count - Self.maxStderrBytes)
            }
            self.lock.unlock()
        }
        process.terminationHandler = { [weak self] proc in
            self?.handleTermination(proc)
        }
        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            throw DurnPluginWorkerError.launchFailed(error.localizedDescription)
        }
        lock.lock()
        self.process = process
        stdinPipe = input
        lock.unlock()
        DurnPluginRuntimeCenter.shared.report(pluginID, .starting, "启动插件隔离进程")
    }

    private func consumeStdout(_ data: Data) {
        guard !data.isEmpty else { return }
        var lines: [Data] = []
        var overflowReason: String?
        lock.lock()
        stdoutBytes += Int64(data.count)
        // 只扫描「本次到达的字节」并增量拆行。旧实现在每次回调里对整个缓冲做
        // firstIndex(of: 0x0A) 全量扫描，没有换行的异常输出会退化成 O(n²)：
        // 48MB 单行输出足以把读循环拖到每秒 1MB 级，并持续占用 CPU。
        var rest = data[...]
        while !rest.isEmpty {
            guard let newline = rest.firstIndex(of: 0x0A) else {
                stdoutBuffer.append(contentsOf: rest)
                if stdoutBuffer.count > Self.maxProtocolBufferBytes {
                    overflowReason = "helper 未成行输出超过协议上限 "
                        + "\(Self.maxProtocolBufferBytes) 字节"
                }
                break
            }
            stdoutBuffer.append(contentsOf: rest[rest.startIndex..<newline])
            if stdoutBuffer.count > Self.maxProtocolLineBytes {
                overflowReason = "helper 单行输出超过协议上限 "
                    + "\(Self.maxProtocolLineBytes) 字节"
                break
            }
            if !stdoutBuffer.isEmpty { lines.append(stdoutBuffer) }
            stdoutBuffer = Data()
            rest = rest[rest.index(after: newline)...]
        }
        if overflowReason != nil {
            // 协议已被污染：立刻丢掉整块缓冲，不能在主进程里留着等它长大。
            stdoutBuffer = Data()
            lines.removeAll()
            outputOverflows += 1
            let count = outputOverflows
            let proc = process
            lock.unlock()
            DurnEventLog.record(
                "plugin worker output overflow plugin=\(pluginID.rawValue) count=\(count)")
            terminateForProtocolViolation(proc: proc, reason: overflowReason ?? "输出超限")
            return
        }
        lock.unlock()
        for line in lines {
            guard let response = DurnPluginWorkerCodec.decode(
                DurnPluginWorkerResponse.self, from: line) else { continue }
            handle(response)
        }
    }

    /// helper 输出污染协议：终止进程（含它拉起的子进程），把所有挂起请求判为无效结果。
    /// 这次退出是主进程主动终止，不能记成 helper 崩溃。
    private func terminateForProtocolViolation(proc: Process?, reason: String) {
        lock.lock()
        let pending = pendings
        pendings.removeAll()
        let child = childPID
        childPID = nil
        terminatingForRequest = proc?.isRunning == true
        lock.unlock()
        if let child, child > 0 { kill(child, SIGKILL) }
        proc?.terminate()
        for (_, item) in pending {
            item.resume(.failure(DurnPluginWorkerError.invalidResponse(reason)))
        }
        failVoiceStreams(code: "protocolViolation", message: reason)
        DurnPluginRuntimeCenter.shared.report(pluginID, .failed, reason)
    }

    private func handle(_ response: DurnPluginWorkerResponse) {
        if response.type == .ready {
            lock.lock(); ready = true; lock.unlock()
            if !hasPending() {
                DurnPluginRuntimeCenter.shared.report(pluginID, .idle, "插件隔离进程就绪")
            }
            return
        }
        if let event = response.voice, !event.sessionID.isEmpty {
            // 先投递流式事件，再让等待中的调用方继续：调用方看到的状态不会落后于事件。
            deliverVoiceEvent(event)
        }
        if response.type == .progress {
            if let pid = response.childPID, pid > 0 {
                lock.lock(); childPID = pid; lock.unlock()
            }
            // 语音的 partial / level 是高频流式事件（10Hz 级）：只投递给订阅者，
            // 不再逐条写进 RuntimeCenter，否则这些通知会变成主线程上的额外负担。
            if response.voice == nil {
                DurnPluginRuntimeCenter.shared.report(
                    pluginID, .running, response.message ?? "helper 执行中")
            }
            return
        }
        guard let id = response.id else { return }
        lock.lock()
        let pending = pendings.removeValue(forKey: id)
        if let pending {
            switch pending.op {
            case .recordingStart:
                if let pid = response.recording?.childPID, pid > 0 { childPID = pid }
            case .recordingStop, .recordingCancel, .asr:
                childPID = nil
            default:
                break
            }
        }
        lock.unlock()
        guard let pending else { return }
        switch response.type {
        case .result:
            // 真的完成过一次工作，才算 helper 健康：把崩溃计数与退避重置回起点。
            lock.lock()
            consecutiveCrashes = 0
            restartDelay = Self.initialRestartDelay
            lock.unlock()
            pending.resume(.success(response))
            // 语音 started 只是「麦克风起来了」，听写仍在进行：这时不能把插件状态改写成就绪。
            if response.voice?.kind != .started {
                DurnPluginRuntimeCenter.shared.report(pluginID, .idle, "helper 完成")
            }
        case .cancelled:
            pending.resume(.failure(DurnPluginWorkerError.cancelled))
            DurnPluginRuntimeCenter.shared.report(pluginID, .idle, "helper 已取消")
        case .error:
            let message = response.message ?? "helper 返回错误"
            // 语音能力拿不到（授权 / 设备端模型 / 输入设备）必须带上机器可读错误码，
            // 主进程据此降级到进程内实现，而不是把功能直接判死。
            if let code = response.voice?.code, !code.isEmpty {
                pending.resume(.failure(
                    DurnPluginWorkerError.voiceUnavailable(code: code, message: message)))
            } else {
                pending.resume(.failure(DurnPluginWorkerError.helperError(message)))
            }
            DurnPluginRuntimeCenter.shared.report(pluginID, .failed, message)
        case .ready, .progress:
            break
        }
    }

    private func hasPending() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !pendings.isEmpty
    }

    @discardableResult
    private func failPending(_ id: String, error: DurnPluginWorkerError,
                             killHelper: Bool = false) -> Bool {
        lock.lock()
        let pending = pendings.removeValue(forKey: id)
        let proc = process
        lock.unlock()
        guard let pending else { return false }
        pending.resume(.failure(error))
        if killHelper {
            // 标记这次退出是主进程主动终止（超时/取消），不是 helper 崩溃。
            lock.lock()
            terminatingForRequest = proc?.isRunning == true
            lock.unlock()
            proc?.terminate()
            killTrackedChild()
        }
        return true
    }

    private func killTrackedChild() {
        lock.lock()
        let pid = childPID
        childPID = nil
        lock.unlock()
        if let pid, pid > 0 { kill(pid, SIGKILL) }
    }

    private func timeout(_ id: String) {
        guard failPending(id, error: .timeout, killHelper: true) else { return }
        lock.lock(); timeouts += 1; let count = timeouts; lock.unlock()
        DurnEventLog.record("plugin worker timeout plugin=\(pluginID.rawValue) count=\(count)")
        DurnPluginRuntimeCenter.shared.report(pluginID, .failed, "插件请求超时，已终止 helper")
    }

    /// 按请求 ID 显式取消：会终止 helper 进程，确保后台工作真正停止。
    public func cancel(requestID: String) {
        cancelPending(requestID)
    }

    private func cancelPending(_ id: String) {
        guard failPending(id, error: .cancelled, killHelper: true) else { return }
        lock.lock(); cancels += 1; let count = cancels; lock.unlock()
        DurnEventLog.record("plugin worker cancel plugin=\(pluginID.rawValue) count=\(count)")
        DurnPluginRuntimeCenter.shared.report(pluginID, .idle, "插件请求已取消")
    }

    private func handleTermination(_ proc: Process) {
        lock.lock()
        let wasShuttingDown = shuttingDown
        let wasExpectedTermination = terminatingForRequest
        terminatingForRequest = false
        if process === proc { process = nil }
        stdinPipe = nil
        ready = false
        let pending = pendings
        pendings.removeAll()
        let child = childPID
        childPID = nil
        var crashCount: Int?
        var consecutive = 0
        if !wasShuttingDown && !wasExpectedTermination {
            crashes += 1
            crashCount = crashes
            consecutiveCrashes += 1
            consecutive = consecutiveCrashes
        }
        let stderr = String(data: stderrBuffer, encoding: .utf8) ?? ""
        stderrBuffer.removeAll(keepingCapacity: false)
        lock.unlock()

        // helper 已死：它拉起的 screencapture / whisper 不能继续写着文件假装还在工作。
        if let child, child > 0 { kill(child, SIGKILL) }
        let message = stderr.isEmpty
            ? "helper 退出（status \(proc.terminationStatus)）" : stderr
        for (_, item) in pending {
            item.resume(.failure(DurnPluginWorkerError.helperCrashed(message)))
        }
        // 正在听的语音会话必须立刻收到确定失败：否则用户只能看着悬浮条一直转。
        if wasShuttingDown {
            failVoiceStreams(code: "helperDisabled", message: "插件已禁用")
        } else {
            failVoiceStreams(code: "helperCrashed", message: message)
        }
        if let crashCount {
            DurnEventLog.record(
                "plugin worker crash plugin=\(pluginID.rawValue) count=\(crashCount) "
                + "consecutive=\(consecutive) status=\(proc.terminationStatus)")
        }
        guard !wasShuttingDown else { return }
        if !wasExpectedTermination {
            DurnPluginRuntimeCenter.shared.report(pluginID, .failed, message)
        }
        scheduleRestart()
    }

    private func scheduleRestart() {
        lock.lock()
        guard !shuttingDown, !restartScheduled, !disabled else { lock.unlock(); return }
        // 连续崩溃到阈值后熔断：不再由后台计时器反复拉起子进程。
        // 输入法进程里的插件崩溃不能变成「每 0.3s 起一次进程」的常驻开销。
        if circuitOpen || consecutiveCrashes >= Self.crashBreakerThreshold {
            circuitOpen = true
            let strikes = max(consecutiveCrashes, Self.crashBreakerThreshold)
            lock.unlock()
            DurnEventLog.record(
                "plugin worker circuit open plugin=\(pluginID.rawValue) crashes=\(strikes)")
            DurnPluginRuntimeCenter.shared.report(
                pluginID, .failed,
                "插件进程连续崩溃 \(strikes) 次，已停止自动重启；下次使用时会再试一次")
            return
        }
        let delay = restartDelay
        restartDelay = min(restartDelay * 2, Self.maxRestartDelay)
        restartScheduled = true
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.restartScheduled = false
            let shouldRestart = !self.shuttingDown && !self.disabled && !self.circuitOpen
            self.lock.unlock()
            guard shouldRestart else { return }
            do {
                try self.ensureStarted()
                self.lock.lock(); self.restarts += 1; let count = self.restarts; self.lock.unlock()
                DurnEventLog.record(
                    "plugin worker restart plugin=\(self.pluginID.rawValue) count=\(count)")
            } catch {
                DurnPluginRuntimeCenter.shared.report(
                    self.pluginID, .failed, "helper 自动重启失败：\(error.localizedDescription)")
            }
        }
    }
}
