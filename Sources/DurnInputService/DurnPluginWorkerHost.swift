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
    private var restartScheduled = false
    /// 超时/取消时由主进程主动终止 helper；这次退出不能算作 helper 崩溃。
    private var terminatingForRequest = false
    /// helper 拉起的真实子进程（screencapture / whisper）。helper 被 kill -9 时
    /// 信号处理器来不及执行，主进程用它兜底强杀，保证取消不是「只停了个句柄」。
    private var childPID: Int32?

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

    /// 进程内可查询的 helper 观测快照；计数只增不减，便于测试与诊断核对。
    public func diagnostics() -> DurnPluginWorkerDiagnostics {
        lock.lock()
        let running = process?.isRunning == true
        let crashes = self.crashes
        let timeouts = self.timeouts
        let cancels = self.cancels
        let restarts = self.restarts
        lock.unlock()
        let health = DurnPluginRuntimeCenter.shared.health(pluginID)
        return DurnPluginWorkerDiagnostics(
            pluginID: pluginID.rawValue, running: running,
            state: health.state, message: health.message,
            crashes: crashes, timeouts: timeouts, cancels: cancels, restarts: restarts)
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
        lock.lock()
        if let process, process.isRunning {
            lock.unlock()
            return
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
        stdoutBuffer.removeAll(keepingCapacity: true)
        stderrBuffer.removeAll(keepingCapacity: true)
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
        lock.lock()
        stdoutBuffer.append(data)
        var lines: [Data] = []
        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer.prefix(upTo: newline)
            stdoutBuffer.removeSubrange(...newline)
            if !line.isEmpty { lines.append(Data(line)) }
        }
        lock.unlock()
        for line in lines {
            guard let response = DurnPluginWorkerCodec.decode(
                DurnPluginWorkerResponse.self, from: line) else { continue }
            handle(response)
        }
    }

    private func handle(_ response: DurnPluginWorkerResponse) {
        if response.type == .ready {
            lock.lock(); ready = true; lock.unlock()
            if !hasPending() {
                DurnPluginRuntimeCenter.shared.report(pluginID, .idle, "插件隔离进程就绪")
            }
            return
        }
        if response.type == .progress {
            if let pid = response.childPID, pid > 0 {
                lock.lock(); childPID = pid; lock.unlock()
            }
            DurnPluginRuntimeCenter.shared.report(
                pluginID, .running, response.message ?? "helper 执行中")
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
            pending.resume(.success(response))
            DurnPluginRuntimeCenter.shared.report(pluginID, .idle, "helper 完成")
        case .cancelled:
            pending.resume(.failure(DurnPluginWorkerError.cancelled))
            DurnPluginRuntimeCenter.shared.report(pluginID, .idle, "helper 已取消")
        case .error:
            let message = response.message ?? "helper 返回错误"
            pending.resume(.failure(DurnPluginWorkerError.helperError(message)))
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
        if !wasShuttingDown && !wasExpectedTermination {
            crashes += 1
            crashCount = crashes
        }
        let stderr = String(data: stderrBuffer, encoding: .utf8) ?? ""
        stderrBuffer.removeAll(keepingCapacity: true)
        lock.unlock()

        // helper 已死：它拉起的 screencapture / whisper 不能继续写着文件假装还在工作。
        if let child, child > 0 { kill(child, SIGKILL) }
        let message = stderr.isEmpty
            ? "helper 退出（status \(proc.terminationStatus)）" : stderr
        for (_, item) in pending {
            item.resume(.failure(DurnPluginWorkerError.helperCrashed(message)))
        }
        if let crashCount {
            DurnEventLog.record(
                "plugin worker crash plugin=\(pluginID.rawValue) count=\(crashCount) "
                + "status=\(proc.terminationStatus)")
        }
        guard !wasShuttingDown else { return }
        if !wasExpectedTermination {
            DurnPluginRuntimeCenter.shared.report(pluginID, .failed, message)
        }
        scheduleRestart()
    }

    private func scheduleRestart() {
        lock.lock()
        guard !shuttingDown, !restartScheduled else { lock.unlock(); return }
        restartScheduled = true
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.restartScheduled = false
            let shouldRestart = !self.shuttingDown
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
