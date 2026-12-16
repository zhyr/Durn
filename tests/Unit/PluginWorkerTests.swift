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

private final class WorkerVoiceEventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [DurnPluginWorkerVoiceEvent] = []

    func append(_ event: DurnPluginWorkerVoiceEvent) {
        lock.lock(); events.append(event); lock.unlock()
    }

    var partialCount: Int {
        lock.lock(); defer { lock.unlock() }
        return events.filter { $0.kind == .partial }.count
    }

    var levelCount: Int {
        lock.lock(); defer { lock.unlock() }
        return events.filter { $0.kind == .level }.count
    }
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

    TestCase(name: "concurrent_first_requests_spawn_single_helper") {
        let root = NSTemporaryDirectory() + "/durn-worker-race-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let marker = root + "/spawn.log"
        let stub = root + "/echo-helper.sh"
        try writeStub(stub, """
        #!/bin/bash
        echo spawn >> "\(marker)"
        printf '{"type":"ready"}\\n'
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/.*"id":"\\([^"]*\\)".*/\\1/p')
          printf '{"id":"%s","type":"result","message":"pong"}\\n' "$id"
        done
        """)
        let host = DurnPluginWorkerHost(pluginID: .screenshot,
                                        executableURL: URL(fileURLWithPath: stub))
        defer { host.shutdown(reason: "test end") }

        let box = WorkerAsyncBox<[Bool]>()
        Task {
            let replies = await withTaskGroup(of: Bool.self) { group -> [Bool] in
                for _ in 0..<6 {
                    group.addTask {
                        do {
                            _ = try await host.ping(timeout: 8)
                            return true
                        } catch { return false }
                    }
                }
                var values: [Bool] = []
                for await ok in group { values.append(ok) }
                return values
            }
            box.value = replies
            box.done = true
        }
        try expect(pumpUntil(15) { box.done }, "6 个并发首调必须全部返回")
        try expectEqual(box.value?.filter { $0 }.count ?? 0, 6)
        // 旧实现会为每个并发首调各起一个 helper：孤儿子进程 + stdout 互相污染。
        let spawns = ((try? String(contentsOfFile: marker, encoding: .utf8)) ?? "")
            .split(separator: "\n").count
        try expectEqual(spawns, 1, "并发首调只允许起 1 个 helper，实际 \(spawns)")
    },

    TestCase(name: "oversized_output_is_rejected_at_protocol_limit") {
        let logPath = makeEventLogPath("overflow")
        let root = NSTemporaryDirectory() + "/durn-worker-overflow-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let stub = root + "/oversized-helper.pl"
        try writeStub(stub, """
        #!/usr/bin/perl
        use strict; use warnings;
        $| = 1;
        print "{\\"type\\":\\"ready\\"}\\n";
        print "A" x (48 * 1024 * 1024);
        sleep 60;
        """)
        let host = DurnPluginWorkerHost(pluginID: .screenshot,
                                        executableURL: URL(fileURLWithPath: stub))
        defer { host.shutdown(reason: "test end") }
        let started = Date()
        let result = awaitWorker({
            try await host.request(DurnPluginWorkerRequest(op: .testSleep,
                                                          sleepMilliseconds: 100),
                                   timeout: 12)
        }, timeout: 20)
        let elapsed = Date().timeIntervalSince(started)
        guard case .failure(let error) = result else {
            try expect(false, "超大输出必须失败，不能当成正常结果")
            return
        }
        try expectEqual(error as? DurnPluginWorkerError,
                        DurnPluginWorkerError.invalidResponse(
                            "helper 未成行输出超过协议上限 8388608 字节"))
        // 关键：必须在协议层立刻拒绝，而不是等 12s 超时。
        try expect(elapsed < 6, "超大输出必须被立即拒绝，实际 \(elapsed)s")
        try expectEqual(host.outputOverflowCount, 1)
        try expectEqual(host.crashCount, 0, "协议污染是主进程主动终止，不得记成 helper 崩溃")
        try expect(pumpUntil(4) { host.health().state == .idle },
                   "协议污染终止后应自动重启并恢复 idle")
        try expect(readEventLog(logPath).contains("plugin worker output overflow"),
                   "事件日志必须留下输出超限记录")
    },

    TestCase(name: "crash_loop_opens_circuit_and_stops_restarting") {
        let root = NSTemporaryDirectory() + "/durn-worker-loop-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let marker = root + "/spawn.log"
        let stub = root + "/silent-helper.sh"
        try writeStub(stub, """
        #!/bin/bash
        echo spawn >> "\(marker)"
        printf '{"type":"ready"}\\n'
        sleep 60
        """)
        let host = DurnPluginWorkerHost(pluginID: .screenshot,
                                        executableURL: URL(fileURLWithPath: stub))
        defer { host.shutdown(reason: "test end") }
        // 桩不应答，因此用一条挂着的 ping 把 helper 拉起来；之后只靠「崩溃 → 自动重启」推进。
        let kick = Task { try? await host.ping(timeout: 30) }
        defer { kick.cancel() }
        // 连杀 5 次：每次崩溃都会触发一次带退避的自动重启，第 5 次后必须熔断。
        for round in 1...5 {
            try expect(pumpUntil(12) { host.isRunning }, "第 \(round) 轮必须拉起 helper")
            host.killForDiagnostics()
            try expect(pumpUntil(12) { host.crashCount >= round },
                       "第 \(round) 轮必须记录一次崩溃")
        }
        try expect(pumpUntil(12) {
            host.health().message.contains("停止自动重启")
        }, "连续崩溃到阈值后必须熔断并如实上报")
        let spawnsAfterCircuit = ((try? String(contentsOfFile: marker, encoding: .utf8)) ?? "")
            .split(separator: "\n").count
        // 熔断后不能再由后台计时器拉起：给足 2 秒观察窗口，启动次数不得再增长。
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let spawnsLater = ((try? String(contentsOfFile: marker, encoding: .utf8)) ?? "")
            .split(separator: "\n").count
        try expectEqual(spawnsLater, spawnsAfterCircuit,
                        "熔断后不得继续重启，实际 \(spawnsAfterCircuit) → \(spawnsLater)")
        try expect(!host.isRunning, "熔断后 helper 不应处于运行状态")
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
    },

    TestCase(name: "voice_stream_events_reach_caller_and_stop_returns_final") {
        let root = NSTemporaryDirectory() + "/durn-worker-voice-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let stub = root + "/voice-helper.pl"
        try writeStub(stub, """
        #!/usr/bin/perl
        use strict; use warnings;
        use Time::HiRes qw(sleep time);
        $| = 1;
        print '{"type":"ready"}', "\\n";
        my $session = "";
        while (my $line = <STDIN>) {
          my ($id) = $line =~ /"id":"([^"]+)"/;
          next unless defined $id;
          if ($line =~ /"op":"voiceStart"/) {
            $session = $id;
            print '{"id":"' . $id . '","type":"result","voice":{"kind":"started","sessionID":"' . $id . '","onDevice":true}}', "\\n";
            for (my $i = 1; $i <= 10; $i++) {
              sleep(0.1);
              print '{"id":"' . $session . '","type":"progress","voice":{"kind":"partial","sessionID":"' . $session . '","text":"第' . $i . '段","emittedEpochMilliseconds":' . int(time() * 1000) . '}}', "\\n";
            }
          } elsif ($line =~ /"op":"voiceStop"/) {
            print '{"id":"' . $id . '","type":"result","voice":{"kind":"final","sessionID":"' . $session . '","text":"测试整段文本","isFinal":true}}', "\\n";
          } elsif ($line =~ /"op":"voiceCancel"/) {
            print '{"id":"' . $id . '","type":"result","voice":{"kind":"stopped","sessionID":"' . $session . '","isFinal":true}}', "\\n";
          } else {
            print '{"id":"' . $id . '","type":"result","message":"pong"}', "\\n";
          }
        }
        """)
        let host = DurnPluginWorkerHost(pluginID: .voiceInput,
                                        executableURL: URL(fileURLWithPath: stub))
        defer { host.shutdown(reason: "test end") }
        let box = WorkerVoiceEventBox()
        let sessionID = "test-voice-" + UUID().uuidString
        let start = awaitWorker({
            try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(audioPath: root + "/voice.caf"),
                sessionID: sessionID,
                onEvent: { box.append($0) },
                timeout: 10)
        }, timeout: 15)
        switch start {
        case .failure(let error): throw error
        case .success(let event): try expectEqual(event.kind, .started)
        }
        // 中间结果必须真的从另一个进程流回调用方，而不是等 stop 才一次性给全文。
        try expect(pumpUntil(8) { box.partialCount >= 10 },
                   "跨进程 partial 必须实时到达，实际 \(box.partialCount)")
        let stop = awaitWorker({ try await host.stopVoice(sessionID: sessionID, timeout: 15) },
                               timeout: 20)
        switch stop {
        case .failure(let error): throw error
        case .success(let event):
            try expectEqual(event.kind, .final)
            try expectEqual(event.text, "测试整段文本")
        }
    },

    TestCase(name: "voice_event_decodes_with_missing_optional_fields") {
        // 桩 helper / 后续版本新增字段时，缺省字段不能被判成协议损坏。
        let line = Data(#"{"kind":"partial","text":"你好"}"#.utf8)
        guard let event = DurnPluginWorkerCodec.decode(
            DurnPluginWorkerVoiceEvent.self, from: line) else {
            try expect(false, "缺少可选字段的语音事件必须仍可解码")
            return
        }
        try expectEqual(event.kind, .partial)
        try expectEqual(event.text, "你好")
        try expect(event.onDevice, "缺省 onDevice 必须按设备端处理")
        try expectEqual(event.sessionID, "")
    },

    TestCase(name: "voice_start_payload_transcribe_defaults_and_encodes") {
        // 老 payload 没有 transcribe 字段时按「要识别」解码，不能反向改变已有语义。
        let legacy = Data(#"{"audioPath":"/tmp/a.caf","locale":"zh-CN"}"#.utf8)
        guard let decoded = DurnPluginWorkerCodec.decode(
            DurnPluginWorkerVoiceStartPayload.self, from: legacy) else {
            try expect(false, "缺 transcribe 的 voice payload 必须仍可解码")
            return
        }
        try expect(decoded.transcribe, "缺省 transcribe 必须为 true")
        try expect(decoded.requiresOnDevice, "缺省 requiresOnDevice 必须为 true")

        // 只录音意图必须真的写进协议行：helper 依据它跳过识别器与识别授权。
        let payload = DurnPluginWorkerVoiceStartPayload(
            audioPath: "/tmp/a.wav", requiresOnDevice: false, transcribe: false)
        let data = try JSONEncoder().encode(DurnPluginWorkerRequest(op: .voiceStart, voice: payload))
        let text = String(decoding: data, as: UTF8.self)
        try expect(text.contains(#""transcribe":false"#),
                   "只录音的 voiceStart 必须显式编码 transcribe:false，实际 \(text)")
    },

    TestCase(name: "voice_record_only_stop_returns_empty_text_and_duration") {
        let root = NSTemporaryDirectory() + "/durn-worker-record-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let stub = root + "/record-helper.pl"
        // 桩只在收到 transcribe:false 时启动：验证主进程确实把「只录音」传到了 helper。
        try writeStub(stub, """
        #!/usr/bin/perl
        use strict; use warnings;
        use Time::HiRes qw(sleep time);
        $| = 1;
        print '{"type":"ready"}', "\\n";
        my $session = "";
        while (my $line = <STDIN>) {
          my ($id) = $line =~ /"id":"([^"]+)"/;
          next unless defined $id;
          if ($line =~ /"op":"voiceStart"/) {
            unless ($line =~ /"transcribe":false/) {
              print '{"id":"' . $id . '","type":"error","message":"missing transcribe:false"}', "\\n";
              next;
            }
            $session = $id;
            print '{"id":"' . $id . '","type":"result","voice":{"kind":"started","sessionID":"' . $id . '","onDevice":false}}', "\\n";
            for (my $i = 1; $i <= 5; $i++) {
              sleep(0.05);
              print '{"id":"' . $session . '","type":"progress","voice":{"kind":"level","sessionID":"' . $session . '","level":0.5,"onDevice":false}}', "\\n";
            }
          } elsif ($line =~ /"op":"voiceStop"/) {
            print '{"id":"' . $id . '","type":"result","voice":{"kind":"final","sessionID":"' . $session . '","text":"","isFinal":true,"onDevice":false,"durationMilliseconds":1234}}', "\\n";
          } elsif ($line =~ /"op":"voiceCancel"/) {
            print '{"id":"' . $id . '","type":"result","voice":{"kind":"stopped","sessionID":"' . $session . '","isFinal":true}}', "\\n";
          } else {
            print '{"id":"' . $id . '","type":"result","message":"pong"}', "\\n";
          }
        }
        """)
        let host = DurnPluginWorkerHost(pluginID: .voiceInput,
                                        executableURL: URL(fileURLWithPath: stub))
        defer { host.shutdown(reason: "test end") }
        let box = WorkerVoiceEventBox()
        let sessionID = "test-record-" + UUID().uuidString
        let start = awaitWorker({
            try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(
                    audioPath: root + "/record.wav",
                    requiresOnDevice: false, transcribe: false),
                sessionID: sessionID,
                onEvent: { box.append($0) },
                timeout: 10)
        }, timeout: 15)
        switch start {
        case .failure(let error): throw error
        case .success(let event):
            try expectEqual(event.kind, .started)
            try expect(!event.onDevice, "只录音不应声称用了设备端识别")
        }
        // 只录音也必须有真实电平，否则悬浮条会变成一条死线。
        try expect(pumpUntil(5) { box.levelCount >= 5 },
                   "纯录音的 level 事件必须到达，实际 \(box.levelCount)")
        let stop = awaitWorker({ try await host.stopVoice(sessionID: sessionID, timeout: 15) },
                               timeout: 20)
        switch stop {
        case .failure(let error): throw error
        case .success(let event):
            try expectEqual(event.kind, .final)
            try expectEqual(event.text ?? "", "", "只录音模式不能产出任何转写文本")
            try expectEqual(event.durationMilliseconds, 1234, "录音时长必须原样回传")
        }
    },

    // 识别回调不能落在主队列：helper 主线程一直阻塞读 stdin，主队列永不执行。
    // 0.1.30 的现场就是「helper 起来了、一条 partial 都没有、停止只能等超时」。
    TestCase(name: "voice_recognizer_callbacks_avoid_main_queue") {
        guard let url = DurnPluginWorkerHost.defaultExecutableURL() else {
            throw AssertionFailure(message: "durn-plugin-worker 未构建；test-unit.sh 应产出 helper",
                                   file: #file, line: #line)
        }
        let process = Process()
        process.executableURL = url
        process.arguments = ["--voice-selftest"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let report = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw AssertionFailure(message: "语音自检必须输出 JSON，实际：\(text)",
                                   file: #file, line: #line)
        }
        try expectEqual(report["callbackQueueIsMain"] as? Bool, false,
                        "识别回调必须落在独立队列，不能依赖被阻塞的主队列")
        try expectEqual(report["callbackQueueName"] as? String,
                        "com.durn.worker.voice.result")
    }
])
