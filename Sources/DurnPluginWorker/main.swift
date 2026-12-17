import Foundation
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Vision
import DurnProtocol

// Durn 插件 helper：抓屏 / OCR / 录屏 / 本地 ASR 推理都在本进程内执行。
// 主进程通过 JSON Lines 调用；helper 崩溃不会带走输入法主进程。
// 取消由主进程终止本进程实现，因此这里的阻塞工作会随进程消失而真正终止；
// 本进程退出前会在信号处理器里强杀自己拉起的 screencapture / whisper 子进程。

// MARK: - 协议输出
/// 语音的 partial / level 来自音频线程与识别回调线程，可能与主循环同时写 stdout。
/// JSON Lines 必须整行原子写出，否则主进程会读到两行拼接后的坏 JSON。
private let writeLock = NSLock()

private func write(_ response: DurnPluginWorkerResponse) {
    guard let data = DurnPluginWorkerCodec.encode(response) else { return }
    writeLock.lock()
    defer { writeLock.unlock() }
    FileHandle.standardOutput.write(data)
}

private func writeProgress(id: String, _ message: String, childPID: Int32? = nil) {
    write(DurnPluginWorkerResponse(id: id, type: .progress,
                                   message: message, childPID: childPID))
}

private func sendError(id: String, _ message: String) {
    write(DurnPluginWorkerResponse(id: id, type: .error, message: message))
}

private func loadImage(path: String) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else {
        return nil
    }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

private func captureDisplay(_ displayID: CGDirectDisplayID? = nil) -> CGImage? {
    guard CGPreflightScreenCaptureAccess() else { return nil }
    return CGDisplayCreateImage(displayID ?? CGMainDisplayID())
}

private func writePNG(_ image: CGImage, to path: String) -> Bool {
    let url = URL(fileURLWithPath: path)
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL, "public.png" as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination)
}

private func recognizeText(in image: CGImage, languages: [String]) -> [String] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    if !languages.isEmpty { request.recognitionLanguages = languages }
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    do {
        try handler.perform([request])
    } catch {
        return []
    }
    let observations = (request.results ?? []).sorted { lhs, rhs in
        let ly = lhs.boundingBox.midY
        let ry = rhs.boundingBox.midY
        if abs(ly - ry) > 0.01 { return ly > ry }
        return lhs.boundingBox.minX < rhs.boundingBox.minX
    }
    return observations.compactMap { $0.topCandidates(1).first?.string }
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
}

private func handleScreenshot(id: String,
                              payload: DurnPluginWorkerScreenshotPayload) {
    let started = Date()
    var image: CGImage?
    if let inputPath = payload.inputPath, !inputPath.isEmpty {
        writeProgress(id: id, "读取图片")
        image = loadImage(path: inputPath)
    } else {
        writeProgress(id: id, "抓屏")
        image = captureDisplay(payload.displayID.map { CGDirectDisplayID($0) })
    }
    guard var captured = image else {
        sendError(id: id, "屏幕录制权限未授予、抓屏失败或图片无法读取")
        return
    }
    // 区域框选必须真的裁剪：旧实现对「抓屏后裁剪」也要求 inputPath 非空，
    // 结果框选区域被静默忽略、整屏 OCR。这里只按 rect 是否存在决定是否裁剪。
    if let rect = payload.rect {
        let bounds = CGRect(x: 0, y: 0, width: captured.width, height: captured.height)
        let clipped = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
            .intersection(bounds)
        guard clipped.width > 1, clipped.height > 1,
              let cropped = captured.cropping(to: clipped) else {
            sendError(id: id, "选区无效或超出屏幕范围")
            return
        }
        captured = cropped
    }
    var path: String?
    if let outputPath = payload.outputPath, !outputPath.isEmpty {
        writeProgress(id: id, "写入 PNG")
        let directory = URL(fileURLWithPath: outputPath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard writePNG(captured, to: outputPath) else {
            sendError(id: id, "PNG 写入失败：\(outputPath)")
            return
        }
        path = outputPath
    }
    var lines: [String] = []
    if payload.runOCR {
        writeProgress(id: id, "Vision OCR")
        lines = recognizeText(in: captured, languages: payload.languages)
    }
    let result = DurnPluginWorkerScreenshotResult(
        path: path, width: captured.width, height: captured.height,
        ocrText: lines.joined(separator: "\n"), ocrLines: lines,
        durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000))
    write(DurnPluginWorkerResponse(id: id, type: .result, screenshot: result))
}

// MARK: - 子进程与信号清理
/// 信号处理器只能读这个全局 PID；helper 收到 SIGTERM / SIGINT 时先强杀子进程再退出。
/// 这样主机取消请求、helper 崩溃前都能保证 screencapture / whisper 不会变成孤儿进程。
private var childPIDForSignal: Int32 = 0
/// 当前正在录制的 screencapture 会话。
private var activeRecording: WorkerRecording?

private struct WorkerRecording {
    var process: Process
    var outputURL: URL
    var startedAt: Date
    var outPath: String
    var errPath: String
    var outHandle: FileHandle?
    var errHandle: FileHandle?
}

private func installSignalHandlers() {
    signal(SIGPIPE, SIG_IGN)
    for sig in [SIGTERM, SIGINT, SIGHUP] {
        signal(sig, { _ in
            let pid = childPIDForSignal
            if pid > 0 { kill(pid, SIGKILL) }
            _exit(0)
        })
    }
}

private func killChildForExit() {
    let pid = childPIDForSignal
    childPIDForSignal = 0
    if pid > 0 { kill(pid, SIGKILL) }
}

private func waitForExit(_ process: Process, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.05)
    }
    return !process.isRunning
}

private func makeLogPaths() -> (stdout: String, stderr: String) {
    let token = UUID().uuidString
    return (NSTemporaryDirectory() + "durn-worker-\(token).stdout",
            NSTemporaryDirectory() + "durn-worker-\(token).stderr")
}

private func readLog(_ path: String) -> String {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return "" }
    return String(data: data, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}

private func removeLogs(_ paths: (stdout: String, stderr: String)) {
    try? FileManager.default.removeItem(atPath: paths.stdout)
    try? FileManager.default.removeItem(atPath: paths.stderr)
}

// MARK: - 录屏

private func recordingArguments(outputPath: String,
                                rect: DurnPluginWorkerRect?,
                                includeAudio: Bool) -> [String] {
    var args = ["-v"]
    if let rect, rect.width > 1, rect.height > 1 {
        args.append("-R\(rect.x),\(rect.y),\(rect.width),\(rect.height)")
    }
    if includeAudio { args.append("-g") }
    args.append(outputPath)
    return args
}

private func startRecording(id: String, payload: DurnPluginWorkerRecordingStartPayload) {
    let started = Date()
    guard activeRecording == nil else {
        sendError(id: id, "已经在录制中")
        return
    }
    let recorder = payload.recorderPath ?? "/usr/sbin/screencapture"
    guard FileManager.default.isExecutableFile(atPath: recorder) else {
        sendError(id: id, "缺少系统录屏程序：\(recorder)；Durn 无法开始录屏")
        return
    }
    // 生产路径必须先确认屏幕录制权限；权限属于 Durn 这个责任进程（helper 与主进程同签名）。
    // 测试注入的桩进程不依赖真实 TCC，跳过预检。
    if payload.recorderPath == nil, !CGPreflightScreenCaptureAccess() {
        sendError(id: id,
                  "屏幕录制权限未授予：请到「系统设置 → 隐私与安全性 → 屏幕录制」允许 Durn 后重试")
        return
    }
    let outputURL = URL(fileURLWithPath: payload.outputPath)
    try? FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    let logs = makeLogPaths()
    guard FileManager.default.createFile(atPath: logs.stdout, contents: nil),
          FileManager.default.createFile(atPath: logs.stderr, contents: nil),
          let outHandle = FileHandle(forWritingAtPath: logs.stdout),
          let errHandle = FileHandle(forWritingAtPath: logs.stderr) else {
        sendError(id: id, "无法创建录屏诊断日志文件")
        return
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: recorder)
    process.arguments = recordingArguments(outputPath: outputURL.path,
                                           rect: payload.rect,
                                           includeAudio: payload.includeAudio)
    process.standardOutput = outHandle
    process.standardError = errHandle
    do {
        try process.run()
    } catch {
        outHandle.closeFile()
        errHandle.closeFile()
        removeLogs(logs)
        sendError(id: id, "录屏启动失败：\(error.localizedDescription)")
        return
    }
    let pid = process.processIdentifier
    childPIDForSignal = pid
    activeRecording = WorkerRecording(process: process, outputURL: outputURL,
                                      startedAt: started, outPath: logs.stdout,
                                      errPath: logs.stderr, outHandle: outHandle,
                                      errHandle: errHandle)
    write(DurnPluginWorkerResponse(
        id: id, type: .result,
        recording: DurnPluginWorkerRecordingResult(
            path: outputURL.path, exists: false, bytes: 0,
            childPID: pid, diagnostic: "",
            forcedTermination: false,
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000))))
}

private func stopRecording(id: String, cancel: Bool) {
    guard let recording = activeRecording else {
        if cancel {
            write(DurnPluginWorkerResponse(
                id: id, type: .result,
                recording: DurnPluginWorkerRecordingResult(
                    path: nil, exists: false, bytes: 0,
                    diagnostic: "当前没有正在进行的录屏")))
        } else {
            sendError(id: id, "当前没有正在进行的录屏")
        }
        return
    }
    let started = Date()
    recording.process.interrupt()
    let exited = waitForExit(recording.process, timeout: cancel ? 5 : 8)
    let forced = !exited
    if forced {
        recording.process.terminate()
        _ = waitForExit(recording.process, timeout: 1)
        if recording.process.isRunning {
            kill(recording.process.processIdentifier, SIGKILL)
        }
    }
    childPIDForSignal = 0
    activeRecording = nil
    recording.outHandle?.closeFile()
    recording.errHandle?.closeFile()

    if cancel {
        try? FileManager.default.removeItem(atPath: recording.outPath)
        try? FileManager.default.removeItem(atPath: recording.errPath)
        try? FileManager.default.removeItem(at: recording.outputURL)
        write(DurnPluginWorkerResponse(
            id: id, type: .result,
            recording: DurnPluginWorkerRecordingResult(
                path: nil, exists: false, bytes: 0,
                diagnostic: "用户取消录屏：已终止并删除本次文件",
                forcedTermination: forced,
                durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000))))
        return
    }

    let finalized = finalizeRecording(url: recording.outputURL,
                                      startedAt: recording.startedAt,
                                      outPath: recording.outPath,
                                      errPath: recording.errPath)
    write(DurnPluginWorkerResponse(
        id: id, type: .result,
        recording: DurnPluginWorkerRecordingResult(
            path: recording.outputURL.path,
            exists: finalized.bytes > 0,
            bytes: finalized.bytes,
            diagnostic: finalized.diagnostic,
            forcedTermination: forced,
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000))))
}

/// 读 screencapture 的真实 stdout/stderr，并在最终路径为空时尝试恢复系统临时 MOV。
/// 与主进程旧实现语义一致；现在这段等待发生在 helper，不再占用输入法主线程。
private func finalizeRecording(url: URL, startedAt: Date,
                               outPath: String, errPath: String)
    -> (diagnostic: String, bytes: Int64) {
    let diagnostic = [readLog(outPath), readLog(errPath)]
        .filter { !$0.isEmpty }
        .joined(separator: " | ")
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    var bytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    if bytes == 0 {
        let settleDeadline = Date().addingTimeInterval(3)
        while bytes == 0 && Date() < settleDeadline {
            bytes = recoverRecording(into: url, since: startedAt)
            if bytes == 0 { Thread.sleep(forTimeInterval: 0.25) }
        }
    }
    try? FileManager.default.removeItem(atPath: outPath)
    try? FileManager.default.removeItem(atPath: errPath)
    return (diagnostic, bytes)
}

private func recoverRecording(into url: URL, since: Date) -> Int64 {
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

// MARK: - 本地 ASR（whisper 推理）

private func transcribe(id: String, payload: DurnPluginWorkerASRPayload) {
    let started = Date()
    let fileManager = FileManager.default
    guard fileManager.isExecutableFile(atPath: payload.binaryPath) else {
        sendError(id: id, "本地模型不可执行：\(payload.binaryPath)")
        return
    }
    guard fileManager.fileExists(atPath: payload.modelPath) else {
        sendError(id: id, "本地模型文件不存在：\(payload.modelPath)")
        return
    }
    guard fileManager.fileExists(atPath: payload.audioPath) else {
        sendError(id: id, "录音文件不存在：\(payload.audioPath)")
        return
    }
    let logs = makeLogPaths()
    guard fileManager.createFile(atPath: logs.stdout, contents: nil),
          fileManager.createFile(atPath: logs.stderr, contents: nil),
          let outHandle = FileHandle(forWritingAtPath: logs.stdout),
          let errHandle = FileHandle(forWritingAtPath: logs.stderr) else {
        sendError(id: id, "无法创建 ASR 诊断日志文件")
        return
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: payload.binaryPath)
    process.arguments = [
        "-m", payload.modelPath, "-f", payload.audioPath, "-l", payload.language,
        "--no-timestamps", "-otxt", "-of", payload.outputPrefix,
    ]
    // 关键：whisper 的进度日志绝不能写进 helper 的 stdout，否则会破坏 JSON Lines 协议。
    process.standardOutput = outHandle
    process.standardError = errHandle
    do {
        try process.run()
    } catch {
        outHandle.closeFile()
        errHandle.closeFile()
        removeLogs(logs)
        sendError(id: id, "本地模型启动失败：\(error.localizedDescription)")
        return
    }
    let pid = process.processIdentifier
    childPIDForSignal = pid
    writeProgress(id: id, "本地模型推理中", childPID: pid)
    let exited = waitForExit(process, timeout: 120)
    if !exited {
        process.terminate()
        _ = waitForExit(process, timeout: 1)
        if process.isRunning { kill(pid, SIGKILL) }
        childPIDForSignal = 0
        outHandle.closeFile()
        errHandle.closeFile()
        let diagnostic = readLog(logs.stderr)
        removeLogs(logs)
        sendError(id: id, "本地模型推理超时（120s）未退出，已强制终止；\(diagnostic.prefix(180))")
        return
    }
    childPIDForSignal = 0
    outHandle.closeFile()
    errHandle.closeFile()
    let diagnostic = readLog(logs.stderr)
    removeLogs(logs)
    guard process.terminationStatus == 0 else {
        sendError(id: id,
                  "本地模型推理失败，exit \(process.terminationStatus)：\(diagnostic.prefix(180))")
        return
    }
    let text = (try? String(contentsOfFile: payload.outputPrefix + ".txt",
                            encoding: .utf8)) ?? ""
    write(DurnPluginWorkerResponse(
        id: id, type: .result,
        asr: DurnPluginWorkerASRResult(
            text: text, exitStatus: process.terminationStatus,
            diagnostic: diagnostic, childPID: pid,
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000))))
}

// MARK: - 语音（录音 + 设备端识别）

/// 当前活跃的语音会话；键是会话 id（= voiceStart 的请求 id）。
/// 语音的启动与停止都不阻塞主循环，否则识别期间连「停止 / 取消」都读不进来。
private let voiceLock = NSLock()
private var voiceSessions: [String: WorkerVoiceSession] = [:]

private func startVoice(id: String, payload: DurnPluginWorkerVoiceStartPayload) {
    let session = WorkerVoiceSession(sessionID: id, payload: payload, send: write)
    voiceLock.lock()
    let stale = voiceSessions.updateValue(session, forKey: id)
    voiceLock.unlock()
    // 同一会话 id 重复开始：先把旧会话收干净，避免两只麦克风同时开着。
    stale?.stop(stopRequestID: id, cancel: true)
    session.start()
}

private func stopVoice(id: String, sessionID: String?, cancel: Bool) {
    let target = sessionID ?? id
    voiceLock.lock()
    let session = voiceSessions.removeValue(forKey: target)
    voiceLock.unlock()
    guard let session else {
        // 没有会话也要如实回一条结果：不能让「停止了一个不存在的会话」看起来像成功收尾。
        write(DurnPluginWorkerResponse(
            id: id, type: .result, message: "当前没有正在进行的语音会话",
            voice: DurnPluginWorkerVoiceEvent(
                kind: .stopped, sessionID: target, isFinal: true,
                code: "noActiveSession", message: "当前没有正在进行的语音会话",
                emittedEpochMilliseconds: Double(Date().timeIntervalSince1970 * 1000))))
        return
    }
    session.stop(stopRequestID: id, cancel: cancel)
}

// MARK: - 主循环

installSignalHandlers()
// 仅诊断：`--voice-selftest` 只报告识别器真实的回调队列 / 可用性，不启动麦克风。
if CommandLine.arguments.contains("--voice-selftest") {
    if let data = try? JSONSerialization.data(
        withJSONObject: WorkerVoiceSession.selftestReport(), options: [.sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
    }
    exit(0)
}
// 仅诊断：`--voice-file-selftest=<path>` 用真实录好的音频文件走设备端识别，
// 不启动麦克风；用来把「模型 / 权限不可用」与「采不到音频」明确分开。
if let argument = CommandLine.arguments.first(where: {
    $0.hasPrefix("--voice-file-selftest=")
}) {
    let path = String(argument.dropFirst("--voice-file-selftest=".count))
    let report = WorkerVoiceSession.fileSelftestReport(path: path)
    if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
    }
    exit((report["ok"] as? Bool) == true ? 0 : 1)
}
write(DurnPluginWorkerResponse(type: .ready))

while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty, let data = line.data(using: .utf8),
          let request = DurnPluginWorkerCodec.decode(DurnPluginWorkerRequest.self, from: data) else {
        continue
    }
    switch request.op {
    case .ping:
        write(DurnPluginWorkerResponse(id: request.id, type: .result, message: "pong"))
    case .testSleep:
        let milliseconds = max(0, request.sleepMilliseconds ?? 1000)
        writeProgress(id: request.id, "sleeping")
        Thread.sleep(forTimeInterval: Double(milliseconds) / 1000)
        write(DurnPluginWorkerResponse(id: request.id, type: .result, message: "slept"))
    case .screenshot:
        guard let payload = request.screenshot else {
            sendError(id: request.id, "缺少 screenshot payload")
            continue
        }
        handleScreenshot(id: request.id, payload: payload)
    case .recordingStart:
        guard let payload = request.recording else {
            sendError(id: request.id, "缺少 recording payload")
            continue
        }
        startRecording(id: request.id, payload: payload)
    case .recordingStop:
        stopRecording(id: request.id, cancel: false)
    case .recordingCancel:
        stopRecording(id: request.id, cancel: true)
    case .asr:
        guard let payload = request.asr else {
            sendError(id: request.id, "缺少 asr payload")
            continue
        }
        transcribe(id: request.id, payload: payload)
    case .voiceStart:
        guard let payload = request.voice else {
            sendError(id: request.id, "缺少 voice payload")
            continue
        }
        startVoice(id: request.id, payload: payload)
    case .voiceStop:
        stopVoice(id: request.id, sessionID: request.sessionID, cancel: false)
    case .voiceCancel:
        stopVoice(id: request.id, sessionID: request.sessionID, cancel: true)
    }
}

// stdin 关闭 = 主进程已退出；不允许把子进程留成孤儿。
killChildForExit()
