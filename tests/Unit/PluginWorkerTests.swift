import Foundation
import CoreGraphics
import Darwin
import DurnInputService
import DurnProtocol

private final class WorkerAsyncBox<T> {
    var value: T?
    var error: Error?
    var done = false
}

private func awaitWorker<T>(_ body: @escaping () async throws -> T,
                            timeout: TimeInterval = 8) -> Result<T, Error> {
    let box = WorkerAsyncBox<T>()
    Task {
        do { box.value = try await body() }
        catch { box.error = error }
        box.done = true
    }
    let deadline = Date().addingTimeInterval(timeout)
    while !box.done && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    if let error = box.error { return .failure(error) }
    guard let value = box.value else {
        return .failure(DurnPluginWorkerError.timeout)
    }
    return .success(value)
}

private func pumpUntil(_ timeout: TimeInterval = 3,
                       _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    return condition()
}

private func makeWorkerHost(_ id: DurnPluginRuntimeID = .screenshot) throws -> DurnPluginWorkerHost {
    guard let url = DurnPluginWorkerHost.defaultExecutableURL() else {
        try expect(false, "durn-plugin-worker 未构建；test-unit.sh 应产出 helper")
        throw DurnPluginWorkerError.executableMissing
    }
    return DurnPluginWorkerHost(pluginID: id, executableURL: url)
}

private func writeStub(_ path: String, _ body: String) throws {
    try body.write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: path)
}

private func processAlive(_ pid: Int32) -> Bool {
    kill(pid, 0) == 0
}

/// 每个用例独立事件日志，避免用户真实日志与其他用例互相污染计数。
private func makeEventLogPath(_ name: String) -> String {
    let path = NSTemporaryDirectory() + "/durn-worker-\(name)-\(UUID().uuidString).log"
    setenv("DURN_EVENT_LOG_PATH", path, 1)
    return path
}

private func readEventLog(_ path: String) -> String {
    (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}

private func logCount(_ text: String, _ needle: String) -> Int {
    text.components(separatedBy: needle).count - 1
}

private func expectStableLog(_ path: String,
                             crashes: Int, timeouts: Int, cancels: Int) throws {
    let text = readEventLog(path)
    try expectEqual(logCount(text, "plugin worker crash"), crashes)
    try expectEqual(logCount(text, "plugin worker timeout"), timeouts)
    try expectEqual(logCount(text, "plugin worker cancel"), cancels)
}

let pluginWorkerSuite = TestSuite(name: "PluginWorker", cases: [
    TestCase(name: "screenshot_op_really_runs_in_helper_process") {
        let host = try makeWorkerHost()
        defer { host.shutdown(reason: "test end") }
        let root = NSTemporaryDirectory() + "/durn-worker-shot-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        guard let context = CGContext(data: nil, width: 24, height: 12,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else {
            try expect(false, "无法创建测试图片")
            return
        }
        let input = root + "/input.png"
        let output = root + "/output.png"
        try expect(DurnScreenCapture.writePNG(image, to: URL(fileURLWithPath: input)),
                   "测试图片必须真实落盘")
        let result = try awaitWorker {
            try await host.requestScreenshot(
                DurnPluginWorkerScreenshotPayload(
                    outputPath: output, inputPath: input, runOCR: false))
        }
        switch result {
        case .failure(let error):
            try expect(false, "helper 截图请求失败：\(error.localizedDescription)")
        case .success(let shot):
            try expectEqual(shot.width, 24)
            try expectEqual(shot.height, 12)
            try expectEqual(shot.path, output)
            try expect(FileManager.default.fileExists(atPath: output),
                       "helper 必须写出真实 PNG")
        }
    },

    TestCase(name: "kill9_helper_fails_pending_and_auto_restarts_to_idle") {
        let logPath = makeEventLogPath("crash")
        let host = try makeWorkerHost()
        defer { host.shutdown(reason: "test end") }
        guard case .success = awaitWorker({ try await host.ping() }) else {
            try expect(false, "helper 首次启动必须能 ping")
            return
        }
        try expectEqual(host.crashCount, 0)
        try expectEqual(host.timeoutCount, 0)
        try expectEqual(host.cancelCount, 0)
        try expectStableLog(logPath, crashes: 0, timeouts: 0, cancels: 0)

        var sleepError: Error?
        var sleepDone = false
        Task {
            do {
                _ = try await host.request(
                    DurnPluginWorkerRequest(op: .testSleep, sleepMilliseconds: 5000),
                    timeout: 10)
            } catch { sleepError = error }
            sleepDone = true
        }
        try expect(pumpUntil { host.isRunning }, "helper 必须处于运行状态")
        host.killForDiagnostics()
        try expect(pumpUntil { sleepDone }, "kill -9 后挂起请求必须立即失败")
        try expect(sleepError != nil, "kill -9 后请求不得假装成功")
        try expect(host.crashCount >= 1, "必须记录 helper 崩溃次数")
        try expect(pumpUntil { host.health().state == .failed },
                   "helper 崩溃后必须上报 failed")
        try expect(pumpUntil(4) { host.health().state == .idle },
                   "自动重启后必须恢复 idle")
        try expectEqual(host.crashCount, 1)
        try expectEqual(host.timeoutCount, 0)
        try expectEqual(host.cancelCount, 0)
        try expect(host.restartCount >= 1, "自动重启必须计数")
        try expectStableLog(logPath, crashes: 1, timeouts: 0, cancels: 0)
        guard case .success(let pong) = awaitWorker({ try await host.ping() }) else {
            try expect(false, "自动重启后 ping 必须成功")
            return
        }
        try expectEqual(pong, "pong")
    },

    TestCase(name: "hung_helper_times_out_without_blocking_caller") {
        let logPath = makeEventLogPath("timeout")
        let host = try makeWorkerHost()
        defer { host.shutdown(reason: "test end") }
        _ = awaitWorker { try await host.ping() }

        var ticks = 0
        var timeoutError: Error?
        var done = false
        let started = Date()
        Task {
            do {
                _ = try await host.request(
                    DurnPluginWorkerRequest(op: .testSleep, sleepMilliseconds: 5000),
                    timeout: 0.4)
            } catch { timeoutError = error }
            done = true
        }
        let deadline = Date().addingTimeInterval(5)
        while !done && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            ticks += 1
        }
        let elapsed = Date().timeIntervalSince(started)
        try expect(done, "超时请求必须返回")
        try expect(timeoutError is DurnPluginWorkerError, "超时必须抛插件错误")
        try expectEqual(timeoutError as? DurnPluginWorkerError,
                        DurnPluginWorkerError.timeout)
        try expect(elapsed < 3, "超时不应把调用线程挂住，实际 \(elapsed)s")
        try expect(ticks >= 5, "等待 helper 期间主线程必须可运行，实际 tick=\(ticks)")
        try expect(pumpUntil(4) { host.health().state == .idle },
                   "超时终止 helper 后应自动重启并恢复 idle")
        try expectEqual(host.timeoutCount, 1)
        try expectEqual(host.crashCount, 0, "超时主动终止不得记成 helper 崩溃")
        try expectEqual(host.cancelCount, 0)
        try expectStableLog(logPath, crashes: 0, timeouts: 1, cancels: 0)
    },

    TestCase(name: "cancel_request_really_terminates_background_work") {
        let logPath = makeEventLogPath("cancel")
        let host = try makeWorkerHost()
        defer { host.shutdown(reason: "test end") }
        _ = awaitWorker { try await host.ping() }

        let box = WorkerAsyncBox<String>()
        let task = Task {
            do {
                _ = try await host.request(
                    DurnPluginWorkerRequest(op: .testSleep, sleepMilliseconds: 5000),
                    timeout: 10)
                box.value = "completed"
            } catch { box.error = error }
            box.done = true
        }
        try expect(pumpUntil { host.isRunning }, "helper 必须先启动")
        task.cancel()
        try expect(pumpUntil(4) { box.done }, "取消后请求必须返回")
        try expect(box.value == nil, "取消不得假装完成")
        try expectEqual(box.error as? DurnPluginWorkerError,
                        DurnPluginWorkerError.cancelled)
        try expect(pumpUntil { !host.isRunning }, "取消必须真正终止 helper 进程")
        try expect(pumpUntil(4) { host.health().state == .idle },
                   "取消后自动重启应恢复 idle")
        try expectEqual(host.cancelCount, 1)
        try expectEqual(host.crashCount, 0, "取消主动终止不得记成 helper 崩溃")
        try expectEqual(host.timeoutCount, 0)
        try expectStableLog(logPath, crashes: 0, timeouts: 0, cancels: 1)
    },

    TestCase(name: "recording_cancel_really_stops_recorder_child") {
        let host = try makeWorkerHost(.screenRecording)
        defer { host.shutdown(reason: "test end") }
        let root = NSTemporaryDirectory() + "/durn-worker-rec-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let script = root + "/slow-recorder.sh"
        let marker = root + "/recorder.pid"
        let output = root + "/out.mov"
        // 忽略 SIGINT 的桩：模拟 screencapture 在封装 MOV 时不立即响应停止。
        try writeStub(script, """
        #!/bin/bash
        echo $$ > "\(marker)"
        trap '' INT
        while true; do sleep 1; done
        """)
        let startResult = try awaitWorker({
            try await host.startRecording(DurnPluginWorkerRecordingStartPayload(
                outputPath: output, includeAudio: false, recorderPath: script))
        }, timeout: 10)
        let started: DurnPluginWorkerRecordingResult
        switch startResult {
        case .failure(let error): throw error
        case .success(let value): started = value
        }
        guard let childPID = started.childPID, childPID > 0 else {
            try expect(false, "helper 必须返回真实的 screencapture 子进程 PID")
            return
        }
        try expect(pumpUntil { FileManager.default.fileExists(atPath: marker) },
                   "录屏子进程必须真实启动")
        try Data([0x01, 0x02, 0x03]).write(to: URL(fileURLWithPath: output))

        let cancelResult = try awaitWorker({ try await host.cancelRecording() }, timeout: 15)
        switch cancelResult {
        case .failure(let error): throw error
        case .success(let value):
            try expect(!value.exists, "取消后不得留下看起来成功的 MOV")
            try expectEqual(value.bytes, 0)
        }
        try expect(!FileManager.default.fileExists(atPath: output),
                   "取消必须删除本次输出文件")
        try expect(pumpUntil(4) { !processAlive(childPID) },
                   "取消必须真正终止 screencapture 子进程")
    },

    TestCase(name: "helper_crash_kills_recording_child") {
        let host = try makeWorkerHost(.screenRecording)
        defer { host.shutdown(reason: "test end") }
        let root = NSTemporaryDirectory() + "/durn-worker-crash-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let script = root + "/slow-recorder.sh"
        let marker = root + "/recorder.pid"
        try writeStub(script, """
        #!/bin/bash
        echo $$ > "\(marker)"
        trap '' INT
        while true; do sleep 1; done
        """)
        let startResult = try awaitWorker({
            try await host.startRecording(DurnPluginWorkerRecordingStartPayload(
                outputPath: root + "/crash.mov", includeAudio: false,
                recorderPath: script))
        }, timeout: 10)
        let started: DurnPluginWorkerRecordingResult
        switch startResult {
        case .failure(let error): throw error
        case .success(let value): started = value
        }
        guard let childPID = started.childPID, childPID > 0 else {
            try expect(false, "helper 必须返回真实的 screencapture 子进程 PID")
            return
        }
        try expect(pumpUntil { FileManager.default.fileExists(atPath: marker) },
                   "录屏子进程必须真实启动")
        host.killForDiagnostics()
        // kill -9 时 helper 的 SIGTERM 清理来不及执行，必须由主进程按 childPID 兜底强杀。
        try expect(pumpUntil(4) { !processAlive(childPID) },
                   "helper 崩溃后主进程必须强杀遗留的 screencapture")
        try expect(host.crashCount >= 1, "必须记录 helper 崩溃次数")
        try expect(pumpUntil(4) { host.health().state == .idle },
                   "崩溃后自动重启应恢复 idle")
    },

    TestCase(name: "asr_cancel_terminates_whisper_child") {
        let host = try makeWorkerHost(.voiceInput)
        defer { host.shutdown(reason: "test end") }
        let root = NSTemporaryDirectory() + "/durn-worker-asr-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let binary = root + "/slow-whisper.sh"
        let marker = root + "/whisper.pid"
        let model = root + "/model.bin"
        let audio = root + "/audio.wav"
        try writeStub(binary, """
        #!/bin/bash
        echo $$ > "\(marker)"
        sleep 30
        """)
        FileManager.default.createFile(atPath: model, contents: Data())
        FileManager.default.createFile(atPath: audio, contents: Data())
        let request = DurnPluginWorkerRequest(
            op: .asr,
            asr: DurnPluginWorkerASRPayload(
                binaryPath: binary, modelPath: model,
                audioPath: audio, outputPrefix: root + "/out", language: "zh"))
        let box = WorkerAsyncBox<DurnPluginWorkerResponse>()
        let task = Task {
            do { box.value = try await host.request(request, timeout: 120) }
            catch { box.error = error }
            box.done = true
        }
        try expect(pumpUntil(4) { FileManager.default.fileExists(atPath: marker) },
                   "whisper 子进程必须真实启动")
        let rawPID = (try? String(contentsOfFile: marker, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let whisperPID = Int32(rawPID), whisperPID > 0 else {
            try expect(false, "必须读到 whisper 真实 PID")
            return
        }
        task.cancel()
        try expect(pumpUntil(4) { box.done }, "取消后 ASR 请求必须返回")
        try expectEqual(box.error as? DurnPluginWorkerError, DurnPluginWorkerError.cancelled)
        try expect(pumpUntil(4) { !processAlive(whisperPID) },
                   "取消必须真正终止 whisper 子进程")
    }
])
