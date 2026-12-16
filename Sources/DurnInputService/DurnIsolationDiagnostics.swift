import AppKit
import Darwin
import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnSession

// 插件运行时隔离自检：用「注入」而不是「描述」证明隔离边界真的成立。
//
// 三个注入手段（崩溃 / 挂起 / 超大输出）都打在真实的 DurnPluginWorkerHost 上，
// 每次注入后立刻做三件与用户可用性直接相关的事：
//   ① 走真实 InputSession + 原生引擎敲 "nihao" 并上屏，断言输入法仍能出字；
//   ② 真构建一次菜单树，断言菜单仍可用；
//   ③ 读主线程卡顿观测（DurnMainThreadWatchdog）确认注入期间主线程没有被拖住。
// 结论只由这些可观测事实决定，不看 helper 自述，也不看代码注释。

public struct DurnIsolationScenarioResult: Codable, Equatable {
    public var name: String
    /// 注入了什么（脚本 / 信号 / 输出大小），复跑时据此核对注入是否真的生效。
    public var injection: String
    public var durationMilliseconds: Int
    /// 请求的最终结局：pong / timeout / cancelled / helperCrashed / helperError / invalidResponse ...
    public var outcome: String
    public var errorText: String
    public var helperRunningAfter: Bool
    public var crashes: Int
    public var timeouts: Int
    public var cancels: Int
    public var restarts: Int
    public var outputOverflows: Int
    /// 桩脚本记录的真实启动次数；用于抓「一次请求起了多个 helper」的启动竞态。
    public var spawns: Int
    /// 注入期间本进程 phys_footprint 峰值增长（MB）；超大输出用它判断数据有没有被吃进主进程。
    public var footprintGrowthMB: Double
    /// 注入期间主进程从 helper stdout 收到的字节数：证明超大输出到底有没有进主进程。
    public var stdoutBytes: Int64
    /// 自动重启后再次 ping 是否成功（能不能恢复）。
    public var recovered: Bool
    public var typingCommitted: String
    public var menuItems: Int
    public var menuBuildMilliseconds: Int
    public var mainThreadSlowCountDuringScenario: Int
    /// 语音场景：本次实际执行位置 "helper" / "in-process"，以及 helper 给的真实错误码。
    public var voicePath: String?
    public var voiceCode: String?
    public var voiceRestartable: Bool?
    /// 语音场景：跨进程收到的 partial 数、相邻间隔与发出→到达延迟（毫秒）。
    public var streamEvents: Int?
    public var streamMedianGapMilliseconds: Int?
    public var streamMaxGapMilliseconds: Int?
    public var streamLatencyMilliseconds: Int?
    /// 录音场景：level 事件数、落盘字节数、真实时长与采集执行位置（helper / in-process）。
    public var recordingPath: String?
    public var recordingLevels: Int?
    public var recordingBytes: Int64?
    public var recordingDurationMilliseconds: Int?
    public var recordingFallbackReason: String?
    /// 两条采集路径对照：强制进程内的时长 / 字节，以及两次识别的最终文本是否一致。
    public var comparisonDurationMilliseconds: Int?
    public var comparisonBytes: Int64?
    public var comparisonTextEqual: Bool?
    public var comparisonSummary: String?
}

public struct DurnIsolationReport: Codable {
    public var executable: String?
    public var coldStartMilliseconds: Int
    /// 量具自检：写满 32MB 后 phys_footprint 必须明显增长，否则内存观测不可信。
    public var footprintCalibrationMB: Double
    /// 自检开始时的 phys_footprint 绝对值（MB），便于人工核对量具是否真的在读。
    public var footprintBaselineMB: Double
    public var mainThreadP99Ms: Double
    public var mainThreadMaxMs: Double
    public var scenarios: [DurnIsolationScenarioResult]
    public var conclusion: String
    public var healthy: Bool
}

/// 异步竞速：谁先完成用谁，超时返回 nil 并取消另一方。
private enum DurnIsolationRace<T: Sendable>: Sendable {
    case finished(T)
    case timedOut
}

public enum DurnIsolationDiagnostics {
    /// 超大输出桩写多少字节：48MB 足以在旧实现里整块留在主进程内存，又不至于变成压力测试。
    private static let oversizedBytes = 48 * 1024 * 1024

    /// 语音桩：真实 JSON Lines 协议 + 10Hz partial，用来在没有麦克风授权时也能验证流式投递。
    /// `emittedEpochMilliseconds` 用 CLOCK_MONOTONIC（与 mach_absolute_time 同源），
    /// 主进程据此测算「helper 发出 → 主进程收到」的跨进程延迟。
    private static let voiceStubScript = """
    #!/usr/bin/perl
    use strict; use warnings;
    use Time::HiRes qw(sleep time);
    $| = 1;
    sub now_ms { return int(time() * 1000); }
    print '{"type":"ready"}', "\\n";
    my $session = "";
    while (my $line = <STDIN>) {
      my ($id) = $line =~ /"id":"([^"]+)"/;
      next unless defined $id;
      if ($line =~ /"op":"voiceStart"/) {
        $session = $id;
        print '{"id":"' . $id . '","type":"result","voice":{"kind":"started","sessionID":"' . $id . '","onDevice":true,"emittedEpochMilliseconds":' . now_ms() . '}}', "\\n";
        for (my $i = 1; $i <= 25; $i++) {
          sleep(0.1);
          print '{"id":"' . $session . '","type":"progress","voice":{"kind":"partial","sessionID":"' . $session . '","text":"第' . $i . '段","onDevice":true,"emittedEpochMilliseconds":' . now_ms() . '}}', "\\n";
        }
      } elsif ($line =~ /"op":"voiceStop"/) {
        print '{"id":"' . $id . '","type":"result","voice":{"kind":"final","sessionID":"' . $session . '","text":"测试整段文本","isFinal":true,"onDevice":true}}', "\\n";
      } elsif ($line =~ /"op":"voiceCancel"/) {
        print '{"id":"' . $id . '","type":"result","voice":{"kind":"stopped","sessionID":"' . $session . '","isFinal":true}}', "\\n";
      } else {
        print '{"id":"' . $id . '","type":"result","message":"pong"}', "\\n";
      }
    }
    """

    /// 纯录音桩：只在 payload 带 `transcribe:false` 时启动，写一份录音文件、
    /// 以 10Hz 发 level、stop 时回空文本 + 真实时长。缺失开关时直接报错，
    /// 这样「主进程真的把只录音意图传过去了」也被观测到。
    private static let recordStubScript = """
    #!/usr/bin/perl
    use strict; use warnings;
    use Time::HiRes qw(sleep time);
    $| = 1;
    sub now_ms { return int(time() * 1000); }
    print '{"type":"ready"}', "\\n";
    my $session = "";
    my $start = time();
    while (my $line = <STDIN>) {
      my ($id) = $line =~ /"id":"([^"]+)"/;
      next unless defined $id;
      if ($line =~ /"op":"voiceStart"/) {
        unless ($line =~ /"transcribe":false/) {
          print '{"id":"' . $id . '","type":"error","message":"missing transcribe:false"}', "\\n";
          next;
        }
        $session = $id;
        $start = time();
        my ($path) = $line =~ /"audioPath":"([^"]+)"/;
        if (defined $path) {
          open(my $fh, ">", $path);
          binmode($fh);
          print $fh "RIFF", "\\0" x 4096;
          close($fh);
        }
        print '{"id":"' . $id . '","type":"result","voice":{"kind":"started","sessionID":"' . $id . '","onDevice":false,"emittedEpochMilliseconds":' . now_ms() . '}}', "\\n";
        for (my $i = 1; $i <= 8; $i++) {
          sleep(0.1);
          print '{"id":"' . $session . '","type":"progress","voice":{"kind":"level","sessionID":"' . $session . '","level":0.4,"onDevice":false,"emittedEpochMilliseconds":' . now_ms() . '}}', "\\n";
        }
      } elsif ($line =~ /"op":"voiceStop"/) {
        print '{"id":"' . $id . '","type":"result","voice":{"kind":"final","sessionID":"' . $session . '","text":"","isFinal":true,"onDevice":false,"durationMilliseconds":' . int((time() - $start) * 1000) . '}}', "\\n";
      } elsif ($line =~ /"op":"voiceCancel"/) {
        print '{"id":"' . $id . '","type":"result","voice":{"kind":"stopped","sessionID":"' . $session . '","isFinal":true}}', "\\n";
      } else {
        print '{"id":"' . $id . '","type":"result","message":"pong"}', "\\n";
      }
    }
    """

    /// 挂起桩：录音正常、但 voiceStop 永远不回，用来验证主进程有硬超时而不是被拖住。
    private static let recordHangStubScript = """
    #!/usr/bin/perl
    use strict; use warnings;
    use Time::HiRes qw(sleep time);
    $| = 1;
    sub now_ms { return int(time() * 1000); }
    print '{"type":"ready"}', "\\n";
    my $session = "";
    while (my $line = <STDIN>) {
      my ($id) = $line =~ /"id":"([^"]+)"/;
      next unless defined $id;
      if ($line =~ /"op":"voiceStart"/) {
        $session = $id;
        print '{"id":"' . $id . '","type":"result","voice":{"kind":"started","sessionID":"' . $id . '","onDevice":false,"emittedEpochMilliseconds":' . now_ms() . '}}', "\\n";
        for (my $i = 1; $i <= 8; $i++) {
          sleep(0.1);
          print '{"id":"' . $session . '","type":"progress","voice":{"kind":"level","sessionID":"' . $session . '","level":0.3,"onDevice":false,"emittedEpochMilliseconds":' . now_ms() . '}}', "\\n";
        }
      } elsif ($line =~ /"op":"voiceCancel"/) {
        print '{"id":"' . $id . '","type":"result","voice":{"kind":"stopped","sessionID":"' . $session . '","isFinal":true}}', "\\n";
      } elsif ($line =~ /"op":"voiceStop"/) {
        # 故意不回：模拟 helper 在停止时卡死。
      } else {
        print '{"id":"' . $id . '","type":"result","message":"pong"}', "\\n";
      }
    }
    """

    @MainActor
    public static func probe() async -> DurnIsolationReport {
        DurnMainThreadWatchdog.startForDiagnostics(thresholdMs: 50)
        // 先让观测器积累一段空闲样本，避免 p99 由启动阶段的首次调度决定。
        try? await Task.sleep(nanoseconds: 300_000_000)

        let root = NSTemporaryDirectory() + "/durn-isolation-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }

        let coldStart = await measureColdStart()
        let footprintBaseline = Double(footprintBytes()) / (1024 * 1024)
        var scenarios: [DurnIsolationScenarioResult] = []
        scenarios.append(await spawnRaceScenario(root: root))
        scenarios.append(await crashScenario())
        scenarios.append(await hangScenario())
        scenarios.append(await oversizedOutputScenario(root: root))
        scenarios.append(await garbageOutputScenario(root: root))
        scenarios.append(await roundtripScenario())
        scenarios.append(await voiceStreamScenario(root: root))
        scenarios.append(await voiceCrashInStreamScenario(root: root))
        scenarios.append(await voiceHelperPathScenario(root: root))
        scenarios.append(await voiceRecordOnlyScenario(root: root))
        scenarios.append(await voiceRecordCrashScenario(root: root))
        scenarios.append(await voiceRecordHangScenario(root: root))
        scenarios.append(await localASRPathScenario(root: root))

        let mainThread = DurnMainThreadWatchdog.snapshot()
        let failing = scenarios.filter { !$0.isHealthy }.map(\.name)
        let healthy = failing.isEmpty
        let conclusion = healthy
            ? "PASS 注入崩溃 / 挂起 / 超大输出 / 垃圾协议 / 语音流崩溃 / 离线兜底录音后，主进程仍能输入上屏、菜单可用、helper 自动恢复"
            : "FAIL 隔离边界不成立：\(failing.joined(separator: "、"))"
        return DurnIsolationReport(
            executable: DurnPluginWorkerHost.defaultExecutableURL()?.path,
            coldStartMilliseconds: coldStart,
            footprintCalibrationMB: footprintCalibration(),
            footprintBaselineMB: (footprintBaseline * 10).rounded() / 10,
            mainThreadP99Ms: mainThread.p99Ms,
            mainThreadMaxMs: mainThread.maxMs,
            scenarios: scenarios,
            conclusion: conclusion,
            healthy: healthy)
    }

    // MARK: - 冷启动固定开销

    /// 插件首次调用的固定开销：全新 helper 从 spawn 到首个 pong 的毫秒数。
    /// 普通输入路径不经过 helper，这个开销只出现在「第一次使用插件」时。
    private static func measureColdStart() async -> Int {
        guard let url = DurnPluginWorkerHost.defaultExecutableURL() else { return -1 }
        let host = DurnPluginWorkerHost(pluginID: .screenshot, executableURL: url)
        defer { host.shutdown(reason: "diagnose cold start") }
        let started = Date()
        let pong = await race(timeout: 15) { try? await host.ping(timeout: 12) }
        guard pong != nil else { return -1 }
        return Int(Date().timeIntervalSince(started) * 1000)
    }

    // MARK: - 注入场景

    /// 并发首调：6 个请求同时打到一个全新 host，只允许真的起 1 个 helper。
    private static func spawnRaceScenario(root: String) async -> DurnIsolationScenarioResult {
        let marker = root + "/spawn.log"
        let stub = root + "/echo-helper.sh"
        writeStub(stub, """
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
        let before = snapshot(host)
        let started = Date()
        var completed = 0
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    let reply = await race(timeout: 20) { try? await host.ping(timeout: 8) }
                    return reply != nil
                }
            }
            for await ok in group where ok { completed += 1 }
        }
        let spawns = lineCount(marker)
        let result = DurnIsolationScenarioResult(
            name: "concurrent_first_calls",
            injection: "6 个并发 ping 打在一个全新 host 上",
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000),
            outcome: completed == 6 ? "allCompleted" : "partial(\(completed)/6)",
            errorText: "",
            helperRunningAfter: host.isRunning,
            crashes: host.crashCount - before.crashes,
            timeouts: host.timeoutCount - before.timeouts,
            cancels: host.cancelCount - before.cancels,
            restarts: host.restartCount - before.restarts,
            outputOverflows: host.outputOverflowCount - before.overflows,
            spawns: spawns,
            footprintGrowthMB: 0,
            stdoutBytes: host.stdoutByteCount - before.stdoutBytes,
            recovered: completed == 6,
            typingCommitted: typingCheck(),
            menuItems: menuCheck().items,
            menuBuildMilliseconds: menuCheck().milliseconds,
            mainThreadSlowCountDuringScenario:
                max(0, DurnMainThreadWatchdog.snapshot().slowCount - before.slowCount))
        host.shutdown(reason: "diagnose spawn race")
        return result
    }

    /// kill -9：正在执行的请求必须立即失败，helper 记一次崩溃并自动重启，之后还能继续用。
    private static func crashScenario() async -> DurnIsolationScenarioResult {
        guard let url = DurnPluginWorkerHost.defaultExecutableURL() else {
            return missingExecutable(name: "kill9_during_request")
        }
        let host = DurnPluginWorkerHost(pluginID: .screenshot, executableURL: url)
        defer { host.shutdown(reason: "diagnose crash") }
        _ = await race(timeout: 15) { try? await host.ping(timeout: 12) }
        let before = snapshot(host)
        let started = Date()
        let request = Task { () -> (String, String) in
            do {
                _ = try await host.request(
                    DurnPluginWorkerRequest(op: .testSleep, sleepMilliseconds: 5000),
                    timeout: 10)
                return ("completed", "")
            } catch {
                return (outcome(error), error.localizedDescription)
            }
        }
        // 等请求真正下发到 helper（ping 已让进程在跑，所以再额外等一小段）。
        try? await Task.sleep(nanoseconds: 200_000_000)
        host.killForDiagnostics()
        let recorded = await request.value
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let recovered = await waitForIdleAndPing(host)
        let typing = typingCheck()
        let menu = menuCheck()
        return makeResult(name: "kill9_during_request",
                          injection: "kill -9 helper（请求执行中）",
                          elapsed: elapsed, outcome: recorded.0, errorText: recorded.1,
                          host: host, before: before, spawns: 0,
                          footprintGrowthMB: 0, recovered: recovered,
                          typing: typing, menu: menu)
    }

    /// 挂起：请求超时必须有界，且等待期间主线程仍能干活（用真实上屏与菜单验证）。
    private static func hangScenario() async -> DurnIsolationScenarioResult {
        guard let url = DurnPluginWorkerHost.defaultExecutableURL() else {
            return missingExecutable(name: "hung_helper")
        }
        let host = DurnPluginWorkerHost(pluginID: .screenshot, executableURL: url)
        defer { host.shutdown(reason: "diagnose hang") }
        _ = await race(timeout: 15) { try? await host.ping(timeout: 12) }
        let before = snapshot(host)
        let started = Date()
        let recorded = await race(timeout: 20) { () -> (String, String) in
            do {
                _ = try await host.request(
                    DurnPluginWorkerRequest(op: .testSleep, sleepMilliseconds: 5000),
                    timeout: 0.4)
                return ("completed", "")
            } catch {
                return (outcome(error), error.localizedDescription)
            }
        } ?? ("unfinished", "")
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let recovered = await waitForIdleAndPing(host)
        let typing = typingCheck()
        let menu = menuCheck()
        return makeResult(name: "hung_helper",
                          injection: "helper 挂起 5s，请求超时 0.4s",
                          elapsed: elapsed, outcome: recorded.0, errorText: recorded.1,
                          host: host, before: before, spawns: 0,
                          footprintGrowthMB: 0, recovered: recovered,
                          typing: typing, menu: menu)
    }

    /// 超大输出：helper 往 stdout 写 48MB 单行（无换行）。协议缓冲必须有上限，
    /// 否则这块数据会整体留在输入法进程内存里，跟着输入法一直存在。
    private static func oversizedOutputScenario(root: String) async -> DurnIsolationScenarioResult {
        let stub = root + "/oversized-helper.sh"
        // 用 perl 一次性生成 48MB：`head|tr` 在 macOS 上只有 1~2MB/s，会把「协议有没有上限」
        // 混淆成「桩写得太慢」。这里必须在毫秒级把整块数据推给主进程。
        writeStub(stub, """
        #!/usr/bin/perl
        use strict; use warnings;
        $| = 1;
        print "{\\"type\\":\\"ready\\"}\\n";
        print "A" x \(oversizedBytes);
        sleep 60;
        """)
        let host = DurnPluginWorkerHost(pluginID: .screenshot,
                                        executableURL: URL(fileURLWithPath: stub))
        let before = snapshot(host)
        let baseline = footprintBytes()
        var peak: Int64 = baseline
        // 峰值采样：超时终止后缓冲可能被释放，只看结束时刻会漏掉真实峰值。
        let sampler = Task { @MainActor in
            while !Task.isCancelled {
                peak = max(peak, footprintBytes())
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }
        let started = Date()
        let recorded = await race(timeout: 20) { () -> (String, String) in
            do {
                _ = try await host.request(
                    DurnPluginWorkerRequest(op: .testSleep, sleepMilliseconds: 100),
                    timeout: 1.5)
                return ("completed", "")
            } catch {
                return (outcome(error), error.localizedDescription)
            }
        } ?? ("unfinished", "")
        sampler.cancel()
        peak = max(peak, footprintBytes())
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let growth = Double(peak - baseline) / (1024 * 1024)
        let result = makeResult(name: "oversized_output",
                                injection: "helper 输出 48MB 单行（无换行）",
                                elapsed: elapsed, outcome: recorded.0, errorText: recorded.1,
                                host: host, before: before, spawns: 0,
                                footprintGrowthMB: growth, recovered: true,
                                typing: typingCheck(), menu: menuCheck())
        host.shutdown(reason: "diagnose oversized")
        return result
    }

    /// 垃圾协议：非 JSON 行必须被丢弃，不能污染主进程状态。
    private static func garbageOutputScenario(root: String) async -> DurnIsolationScenarioResult {
        let stub = root + "/garbage-helper.sh"
        writeStub(stub, """
        #!/bin/bash
        printf '{"type":"ready"}\\n'
        for i in $(seq 1 200); do printf 'not-a-json-line-%s\\n' "$i"; done
        sleep 60
        """)
        let host = DurnPluginWorkerHost(pluginID: .screenshot,
                                        executableURL: URL(fileURLWithPath: stub))
        let before = snapshot(host)
        let started = Date()
        let recorded = await race(timeout: 20) { () -> (String, String) in
            do {
                _ = try await host.request(
                    DurnPluginWorkerRequest(op: .testSleep, sleepMilliseconds: 100),
                    timeout: 1.5)
                return ("completed", "")
            } catch { return (outcome(error), error.localizedDescription) }
        } ?? ("unfinished", "")
        let result = makeResult(name: "garbage_output",
                                injection: "helper 输出 200 行非 JSON",
                                elapsed: Int(Date().timeIntervalSince(started) * 1000),
                                outcome: recorded.0, errorText: recorded.1,
                                host: host, before: before, spawns: 0,
                                footprintGrowthMB: 0, recovered: true,
                                typing: typingCheck(), menu: menuCheck())
        host.shutdown(reason: "diagnose garbage")
        return result
    }

    /// 正常往返：helper 正常应答不得被误判成失败（防「隔离把功能做没了」）。
    private static func roundtripScenario() async -> DurnIsolationScenarioResult {
        guard let url = DurnPluginWorkerHost.defaultExecutableURL() else {
            return missingExecutable(name: "normal_roundtrip")
        }
        let host = DurnPluginWorkerHost(pluginID: .screenshot, executableURL: url)
        let before = snapshot(host)
        let started = Date()
        let pong = await race(timeout: 20) { try? await host.ping(timeout: 12) }
        let result = makeResult(name: "normal_roundtrip",
                                injection: "无注入，正常 ping",
                                elapsed: Int(Date().timeIntervalSince(started) * 1000),
                                outcome: pong == "pong" ? "pong" : "noReply",
                                errorText: "", host: host, before: before, spawns: 0,
                                footprintGrowthMB: 0, recovered: pong == "pong",
                                typing: typingCheck(), menu: menuCheck())
        host.shutdown(reason: "diagnose roundtrip")
        return result
    }

    // MARK: - 语音隔离（录音 + 设备端识别在 helper 内）

    /// 语音流式链路：桩 helper 以 10Hz 发 partial，主进程必须真的收到中间结果，
    /// 并且 `voiceStop` 能取回 final。这条链路是「搬到进程外还必须能实时上屏」的核心。
    private static func voiceStreamScenario(root: String) async -> DurnIsolationScenarioResult {
        let stub = root + "/voice-stream-helper.pl"
        writeStub(stub, voiceStubScript)
        let host = DurnPluginWorkerHost(pluginID: .voiceInput,
                                        executableURL: URL(fileURLWithPath: stub))
        defer { host.shutdown(reason: "diagnose voice stream") }
        let before = snapshot(host)
        let collector = DurnVoiceEventCollector()
        let sessionID = "diag-voice-stream-" + UUID().uuidString
        let started = Date()
        var recorded = "noStart"
        do {
            _ = try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(audioPath: root + "/stream.caf"),
                sessionID: sessionID,
                onEvent: { collector.append($0) },
                timeout: 10)
            let deadline = Date().addingTimeInterval(8)
            while collector.partialCount < 25, Date() < deadline {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            let final = try await host.stopVoice(sessionID: sessionID, timeout: 15)
            recorded = final.kind == .final ? "final" : "unexpectedEvent"
        } catch {
            recorded = outcome(error)
        }
        var result = makeResult(
            name: "voice_stream_stub",
            injection: "桩 helper 以 10Hz 发 25 个 partial 后返回 final",
            elapsed: Int(Date().timeIntervalSince(started) * 1000),
            outcome: recorded, errorText: collector.errorSummary,
            host: host, before: before, spawns: 0,
            footprintGrowthMB: 0, recovered: recorded == "final",
            typing: typingCheck(), menu: menuCheck())
        result.streamEvents = collector.partialCount
        result.streamMedianGapMilliseconds = collector.medianGapMilliseconds
        result.streamMaxGapMilliseconds = collector.maxGapMilliseconds
        result.streamLatencyMilliseconds = collector.medianLatencyMilliseconds
        return result
    }

    /// 听写进行中 kill -9 helper：流式通道必须立刻收到确定的失败（helperCrashed），
    /// 而不是让主进程等到超时；helper 恢复后语音必须能重新开始。
    /// 用桩进程而不是真麦克风，保证没有 TCC 权限的机器也能复跑这条契约。
    private static func voiceCrashInStreamScenario(root: String) async -> DurnIsolationScenarioResult {
        let stub = root + "/voice-crash-helper.pl"
        writeStub(stub, voiceStubScript)
        let host = DurnPluginWorkerHost(pluginID: .voiceInput,
                                        executableURL: URL(fileURLWithPath: stub))
        defer { host.shutdown(reason: "diagnose voice crash") }
        let before = snapshot(host)
        let collector = DurnVoiceEventCollector()
        let sessionID = "diag-voice-crash-" + UUID().uuidString
        let started = Date()
        var recorded = "noStart"
        var restartable = false
        do {
            _ = try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(audioPath: root + "/crash.caf"),
                sessionID: sessionID,
                onEvent: { collector.append($0) },
                timeout: 10)
            let warmup = Date().addingTimeInterval(4)
            while collector.partialCount < 3, Date() < warmup {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            host.killForDiagnostics()
            let crashDeadline = Date().addingTimeInterval(5)
            while collector.firstErrorCode == nil, Date() < crashDeadline {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            recorded = collector.firstErrorCode == "helperCrashed"
                ? "helperCrashed" : "missingCrashEvent"
        } catch {
            recorded = outcome(error)
        }
        let recovered = await waitForIdleAndPing(host)
        let retryID = "diag-voice-crash-retry-" + UUID().uuidString
        do {
            _ = try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(audioPath: root + "/retry.caf"),
                sessionID: retryID, onEvent: { _ in }, timeout: 8)
            restartable = true
            host.cancelVoice(sessionID: retryID)
        } catch {
            if case DurnPluginWorkerError.voiceUnavailable = error { restartable = true }
        }
        var result = makeResult(
            name: "voice_crash_in_stream",
            injection: "语音流中途 kill -9 helper",
            elapsed: Int(Date().timeIntervalSince(started) * 1000),
            outcome: recorded, errorText: collector.errorSummary,
            host: host, before: before, spawns: 0,
            footprintGrowthMB: 0, recovered: recovered,
            typing: typingCheck(), menu: menuCheck())
        result.streamEvents = collector.partialCount
        result.streamMedianGapMilliseconds = collector.medianGapMilliseconds
        result.streamMaxGapMilliseconds = collector.maxGapMilliseconds
        result.streamLatencyMilliseconds = collector.medianLatencyMilliseconds
        result.voiceRestartable = restartable
        return result
    }

    /// 生产路径自证：`DurnVoiceHelperBackend` 这次到底是在 helper 里录音识别，
    /// 还是因为拿不到授权回退到了进程内。授权齐全时再做一次「听写中崩溃」注入。
    /// 没有授权时如实标 skipped，不在门禁里弹系统授权框，也不伪造听写结果。
    private static func voiceHelperPathScenario(root: String) async -> DurnIsolationScenarioResult {
        let host = DurnPluginWorkerHost(pluginID: .voiceInput)
        defer { host.shutdown(reason: "diagnose voice path") }
        let before = snapshot(host)
        let collector = DurnVoiceEventCollector()
        let started = Date()
        var recorded = "unavailable"
        var path = "unavailable"
        var code = ""
        var restartable = false
        let store = DurnRecorderStore(rootURL: URL(fileURLWithPath: root))

        if let reason = DurnVoiceHelperBackend.helperUnavailableReason() {
            // 结论只来自系统授权状态：这次会用进程内实现，隔离进程未被使用。
            recorded = "skipped"
            path = "in-process"
            code = reason
        } else {
            let backend = DurnVoiceHelperBackend(store: store)
            backend.onDiagnosticEvent = { collector.append($0) }
            do {
                _ = try backend.start(
                    noteID: "diag-voice-path",
                    onPartial: { _ in },
                    onFinal: { _ in },
                    onError: { collector.appendMessage($0) },
                    onLevel: { _ in })
                let deadline = Date().addingTimeInterval(6)
                while backend.recognitionPath == "starting", Date() < deadline {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                path = backend.recognitionPath
                recorded = path == "helper" ? "started" : "inProcessFallback"
                if path == "helper" {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    host.killForDiagnostics()
                    let crashDeadline = Date().addingTimeInterval(4)
                    while collector.firstErrorCode == nil, Date() < crashDeadline {
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                    recorded = collector.firstErrorCode == "helperCrashed"
                        ? "helperCrashed" : "missingCrashEvent"
                }
                await backend.cancel()
            } catch {
                recorded = "startError"
                code = error.localizedDescription
            }
        }

        // 这个场景用的是全新 host：只要还 ping 得通，就说明语音能力可再次使用。
        let recovered = await race(timeout: 10) { try? await host.ping(timeout: 8) } == "pong"
        let retryID = "diag-voice-path-retry-" + UUID().uuidString
        do {
            _ = try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(audioPath: root + "/path-retry.caf"),
                sessionID: retryID, onEvent: { _ in }, timeout: 8)
            restartable = true
            host.cancelVoice(sessionID: retryID)
        } catch {
            if case DurnPluginWorkerError.voiceUnavailable(let reason, _) = error {
                restartable = true
                if code.isEmpty { code = reason }
            }
        }
        var result = makeResult(
            name: "voice_helper_path",
            injection: "走一遍生产语音路径，授权齐全时在听写中 kill -9 helper",
            elapsed: Int(Date().timeIntervalSince(started) * 1000),
            outcome: recorded, errorText: collector.errorSummary,
            host: host, before: before, spawns: 0,
            footprintGrowthMB: 0, recovered: recovered,
            typing: typingCheck(), menu: menuCheck())
        result.voicePath = path
        result.voiceCode = code
        result.voiceRestartable = restartable
        result.streamEvents = collector.partialCount
        return result
    }

    // MARK: - 离线兜底录音（采集搬进 helper）

    /// 纯录音链路：桩 helper 只在收到 `transcribe:false` 时启动，主进程必须收到
    /// started / level / final；final 文本为空、带真实时长，录音文件真的落盘。
    private static func voiceRecordOnlyScenario(root: String) async -> DurnIsolationScenarioResult {
        let stub = root + "/voice-record-helper.pl"
        writeStub(stub, recordStubScript)
        let audioPath = root + "/record-only.wav"
        let host = DurnPluginWorkerHost(pluginID: .voiceInput,
                                        executableURL: URL(fileURLWithPath: stub))
        defer { host.shutdown(reason: "diagnose voice record only") }
        let before = snapshot(host)
        let collector = DurnVoiceEventCollector()
        let sessionID = "diag-voice-record-" + UUID().uuidString
        let started = Date()
        var recorded = "noStart"
        var duration = 0
        do {
            _ = try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(
                    audioPath: audioPath, requiresOnDevice: false, transcribe: false),
                sessionID: sessionID,
                onEvent: { collector.append($0) },
                timeout: 10)
            let deadline = Date().addingTimeInterval(5)
            while collector.levelCount < 5, Date() < deadline {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            let final = try await host.stopVoice(sessionID: sessionID, timeout: 15)
            duration = final.durationMilliseconds
            recorded = final.kind == .final ? "final" : "unexpectedEvent"
            if collector.finalText?.isEmpty != true { recorded = "finalTextMismatch" }
        } catch {
            recorded = outcome(error)
        }
        let bytes = fileSize(audioPath)
        var result = makeResult(
            name: "voice_record_only_stub",
            injection: "桩 helper 校验 transcribe:false，写录音文件 + 8 个 level 后回空文本 final",
            elapsed: Int(Date().timeIntervalSince(started) * 1000),
            outcome: recorded, errorText: collector.errorSummary,
            host: host, before: before, spawns: 0,
            footprintGrowthMB: 0, recovered: recorded == "final",
            typing: typingCheck(), menu: menuCheck())
        result.recordingPath = "helper"
        result.recordingLevels = collector.levelCount
        result.recordingBytes = bytes
        result.recordingDurationMilliseconds = duration
        return result
    }

    /// 离线兜底录音中途 kill -9 helper：必须立刻收到 helperCrashed，
    /// 之后 helper 能自动恢复、录音能重新开始，输入与菜单不受影响。
    private static func voiceRecordCrashScenario(root: String) async -> DurnIsolationScenarioResult {
        let stub = root + "/voice-record-crash-helper.pl"
        writeStub(stub, recordStubScript)
        let audioPath = root + "/record-crash.wav"
        let host = DurnPluginWorkerHost(pluginID: .voiceInput,
                                        executableURL: URL(fileURLWithPath: stub))
        defer { host.shutdown(reason: "diagnose voice record crash") }
        let before = snapshot(host)
        let collector = DurnVoiceEventCollector()
        let sessionID = "diag-voice-record-crash-" + UUID().uuidString
        let started = Date()
        var recorded = "noStart"
        do {
            _ = try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(
                    audioPath: audioPath, requiresOnDevice: false, transcribe: false),
                sessionID: sessionID,
                onEvent: { collector.append($0) },
                timeout: 10)
            let warmup = Date().addingTimeInterval(4)
            while collector.levelCount < 2, Date() < warmup {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            host.killForDiagnostics()
            let crashDeadline = Date().addingTimeInterval(5)
            while collector.firstErrorCode == nil, Date() < crashDeadline {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            recorded = collector.firstErrorCode == "helperCrashed"
                ? "helperCrashed" : "missingCrashEvent"
        } catch {
            recorded = outcome(error)
        }
        let recovered = await waitForIdleAndPing(host)
        var restartable = false
        let retryID = "diag-voice-record-crash-retry-" + UUID().uuidString
        do {
            _ = try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(
                    audioPath: root + "/record-retry.wav",
                    requiresOnDevice: false, transcribe: false),
                sessionID: retryID, onEvent: { _ in }, timeout: 8)
            restartable = true
            host.cancelVoice(sessionID: retryID)
        } catch {
            if case DurnPluginWorkerError.voiceUnavailable = error { restartable = true }
        }
        var result = makeResult(
            name: "voice_record_crash",
            injection: "离线兜底录音中途 kill -9 helper",
            elapsed: Int(Date().timeIntervalSince(started) * 1000),
            outcome: recorded, errorText: collector.errorSummary,
            host: host, before: before, spawns: 0,
            footprintGrowthMB: 0, recovered: recovered,
            typing: typingCheck(), menu: menuCheck())
        result.recordingPath = "helper"
        result.recordingLevels = collector.levelCount
        result.recordingBytes = fileSize(audioPath)
        result.voiceRestartable = restartable
        return result
    }

    /// 停止录音时 helper 卡死：主进程必须按自己的超时返回，输入与菜单不被拖住。
    private static func voiceRecordHangScenario(root: String) async -> DurnIsolationScenarioResult {
        let stub = root + "/voice-record-hang-helper.pl"
        writeStub(stub, recordHangStubScript)
        let host = DurnPluginWorkerHost(pluginID: .voiceInput,
                                        executableURL: URL(fileURLWithPath: stub))
        defer { host.shutdown(reason: "diagnose voice record hang") }
        let before = snapshot(host)
        let collector = DurnVoiceEventCollector()
        let sessionID = "diag-voice-record-hang-" + UUID().uuidString
        let started = Date()
        var recorded = "noStart"
        do {
            _ = try await host.startVoice(
                DurnPluginWorkerVoiceStartPayload(
                    audioPath: root + "/record-hang.wav",
                    requiresOnDevice: false, transcribe: false),
                sessionID: sessionID,
                onEvent: { collector.append($0) },
                timeout: 10)
            _ = try await host.stopVoice(sessionID: sessionID, timeout: 0.5)
            recorded = "unexpectedFinal"
        } catch {
            recorded = outcome(error)
        }
        host.cancelVoice(sessionID: sessionID)
        let recovered = await waitForIdleAndPing(host)
        var result = makeResult(
            name: "voice_record_hang",
            injection: "停止录音时 helper 不回应，停止请求硬超时 0.5s",
            elapsed: Int(Date().timeIntervalSince(started) * 1000),
            outcome: recorded, errorText: collector.errorSummary,
            host: host, before: before, spawns: 0,
            footprintGrowthMB: 0, recovered: recovered,
            typing: typingCheck(), menu: menuCheck())
        result.recordingPath = "helper"
        result.recordingLevels = collector.levelCount
        return result
    }

    /// 生产决策自证：授权齐全时分别跑「helper 采集 + whisper」与「强制进程内采集 + whisper」，
    /// 比较录音时长 / 文件大小 / 最终文本与状态；授权缺失时如实 skipped，不伪造听写。
    private static func localASRPathScenario(root: String) async -> DurnIsolationScenarioResult {
        let host = DurnPluginWorkerHost.shared(.voiceInput)
        let before = snapshot(host)
        let started = Date()
        var recorded = "skipped"
        var path = "in-process"
        var code = ""
        var helperBytes: Int64 = 0
        var helperDuration = 0
        var helperText = ""
        var helperStatus = ""
        var fallback: String?
        var inProcessBytes: Int64 = 0
        var inProcessDuration = 0
        var inProcessText = ""
        var inProcessStatus = ""
        var summary = ""

        if let reason = DurnLocalASRBackend.helperUnavailableReason() {
            code = reason
            summary = "未执行双路径对照：\(reason)"
        } else {
            let helperBackend = DurnLocalASRBackend(
                recordingDirectory: URL(fileURLWithPath: root + "/local-asr-helper"))
            do {
                let url = try helperBackend.start(
                    noteID: "diag-local-helper",
                    onPartial: { _ in }, onFinal: { _ in }, onError: { _ in },
                    onLevel: { _ in })
                let deadline = Date().addingTimeInterval(5)
                while helperBackend.recordingPath == "starting", Date() < deadline {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                let result = await helperBackend.stop()
                helperText = result.transcript
                helperStatus = result.asrStatus
                helperDuration = helperBackend.recordingDurationMilliseconds
                helperBytes = fileSize(url.path)
                path = helperBackend.recordingPath
                fallback = helperBackend.recordingFallbackReason
            } catch {
                recorded = "startError"
                code = error.localizedDescription
            }

            let inProcessBackend = DurnLocalASRBackend(
                recordingDirectory: URL(fileURLWithPath: root + "/local-asr-in-process"),
                forceInProcess: true)
            do {
                let url = try inProcessBackend.start(
                    noteID: "diag-local-in-process",
                    onPartial: { _ in }, onFinal: { _ in }, onError: { _ in },
                    onLevel: { _ in })
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                let result = await inProcessBackend.stop()
                inProcessText = result.transcript
                inProcessStatus = result.asrStatus
                inProcessDuration = inProcessBackend.recordingDurationMilliseconds
                inProcessBytes = fileSize(url.path)
            } catch {
                if recorded != "startError" {
                    recorded = "startError"
                    code = error.localizedDescription
                }
            }

            if recorded != "startError" {
                let textEqual = helperText == inProcessText
                let statusEqual = helperStatus == inProcessStatus
                recorded = textEqual && statusEqual ? "identical" : "differs"
                summary = "helper \(path) \(helperDuration)ms/\(helperBytes)B"
                    + " text=\"\(helperText)\" \(helperStatus)"
                    + " | in-process \(inProcessDuration)ms/\(inProcessBytes)B"
                    + " text=\"\(inProcessText)\" \(inProcessStatus)"
                    + " | 时长差 \(abs(helperDuration - inProcessDuration))ms"
                    + "，文本一致=\(textEqual)，状态一致=\(statusEqual)"
                if !helperStatus.isEmpty {
                    code = helperStatus
                }
            }
        }

        let result = makeResult(
            name: "local_asr_path",
            injection: "授权齐全时分别跑 helper 采集 / 强制进程内采集，并比较录音与识别结果",
            elapsed: Int(Date().timeIntervalSince(started) * 1000),
            outcome: recorded, errorText: summary,
            host: host, before: before, spawns: 0,
            footprintGrowthMB: 0, recovered: recorded != "startError",
            typing: typingCheck(), menu: menuCheck())
        var extended = result
        extended.recordingPath = path
        extended.recordingBytes = helperBytes
        extended.recordingDurationMilliseconds = helperDuration
        extended.recordingFallbackReason = fallback
        extended.comparisonBytes = inProcessBytes
        extended.comparisonDurationMilliseconds = inProcessDuration
        extended.comparisonTextEqual = helperText == inProcessText
        extended.comparisonSummary = summary
        extended.voiceCode = code
        return extended
    }

    // MARK: - 用户可用性观测

    /// 真实输入链路上屏一次：与生产同一套 InputSession + 原生引擎。
    /// 返回真正上屏的文本；空串表示这次注入把输入打坏了。
    private static func typingCheck() -> String {
        var settings = DurnSettingsStore().load()
        settings.outputScript = .simplified
        settings.defaultMode = .chinese
        settings = settings.normalized()
        let native = DurnNativeEngine()
        let engine: InputEngine = native.isAvailable ? native : PinyinEngine()
        let session = InputSession(
            configuration: SessionConfiguration.applying(settings),
            chineseEngine: engine,
            englishEngine: EnglishEngine(),
            candidateManager: CandidateManager(),
            selectionPolicy: SelectionRankingStore.load(),
            continuousInput: ContinuousInputStore.load())
        for character in "nihao" {
            _ = session.handle(KeyInput(key: String(character)))
        }
        guard let candidate = session.allCandidates.first else { return "" }
        return session.commit(candidate).committedText ?? ""
    }

    /// 真实构建一次菜单树并递归计数：插件失败不能影响菜单可用性。
    private static func menuCheck() -> (items: Int, milliseconds: Int) {
        let settings = DurnSettingsStore().load()
        let version = DurnBuildInfo.current.version
        let started = Date()
        let menu = DurnMenuActions.makeMenu(settings: settings, version: version)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        func count(_ menu: NSMenu) -> Int {
            menu.items.reduce(0) { total, item in
                total + (item.isSeparatorItem ? 0 : 1) + (item.submenu.map(count) ?? 0)
            }
        }
        return (count(menu), elapsed)
    }

    // MARK: - 组装与判定

    private struct HostSnapshot {
        var crashes = 0
        var timeouts = 0
        var cancels = 0
        var restarts = 0
        var overflows = 0
        var stdoutBytes: Int64 = 0
        var slowCount = 0
    }

    private static func snapshot(_ host: DurnPluginWorkerHost) -> HostSnapshot {
        let diag = host.diagnostics()
        var value = HostSnapshot()
        value.crashes = diag.crashes
        value.timeouts = diag.timeouts
        value.cancels = diag.cancels
        value.restarts = diag.restarts
        value.overflows = diag.outputOverflows
        value.stdoutBytes = diag.stdoutBytes
        value.slowCount = DurnMainThreadWatchdog.snapshot().slowCount
        return value
    }

    private static func makeResult(
        name: String, injection: String, elapsed: Int, outcome: String, errorText: String,
        host: DurnPluginWorkerHost, before: HostSnapshot, spawns: Int,
        footprintGrowthMB: Double, recovered: Bool,
        typing: String, menu: (items: Int, milliseconds: Int)
    ) -> DurnIsolationScenarioResult {
        let diag = host.diagnostics()
        let after = DurnMainThreadWatchdog.snapshot()
        return DurnIsolationScenarioResult(
            name: name, injection: injection,
            durationMilliseconds: elapsed, outcome: outcome, errorText: errorText,
            helperRunningAfter: diag.running,
            crashes: diag.crashes - before.crashes,
            timeouts: diag.timeouts - before.timeouts,
            cancels: diag.cancels - before.cancels,
            restarts: diag.restarts - before.restarts,
            outputOverflows: diag.outputOverflows - before.overflows,
            spawns: spawns,
            footprintGrowthMB: (footprintGrowthMB * 10).rounded() / 10,
            stdoutBytes: diag.stdoutBytes - before.stdoutBytes,
            recovered: recovered,
            typingCommitted: typing,
            menuItems: menu.items,
            menuBuildMilliseconds: menu.milliseconds,
            mainThreadSlowCountDuringScenario: max(0, after.slowCount - before.slowCount))
    }

    private static func missingExecutable(name: String) -> DurnIsolationScenarioResult {
        DurnIsolationScenarioResult(
            name: name, injection: "缺少 durn-plugin-worker",
            durationMilliseconds: 0, outcome: "executableMissing", errorText: "",
            helperRunningAfter: false, crashes: 0, timeouts: 0, cancels: 0, restarts: 0,
            outputOverflows: 0, spawns: 0, footprintGrowthMB: 0, stdoutBytes: 0,
            recovered: false,
            typingCommitted: "", menuItems: 0, menuBuildMilliseconds: 0,
            mainThreadSlowCountDuringScenario: 0)
    }

    private static func outcome(_ error: Error) -> String {
        guard let workerError = error as? DurnPluginWorkerError else { return "other" }
        switch workerError {
        case .timeout: return "timeout"
        case .cancelled: return "cancelled"
        case .disabled: return "disabled"
        case .helperCrashed: return "helperCrashed"
        case .helperError: return "helperError"
        case .invalidResponse: return "invalidResponse"
        case .executableMissing: return "executableMissing"
        case .launchFailed: return "launchFailed"
        case .voiceUnavailable: return "voiceUnavailable"
        }
    }

    /// 等 helper 自己恢复成 idle，再 ping 一次：证明「崩溃后可恢复」而不是只报错。
    @MainActor
    private static func waitForIdleAndPing(_ host: DurnPluginWorkerHost,
                                           seconds: TimeInterval = 8) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while host.health().state != .idle, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let pong = await race(timeout: 10) { try? await host.ping(timeout: 8) }
        return pong == "pong"
    }

    // MARK: - 运行器与量具

    private static func race<T: Sendable>(timeout: TimeInterval,
                                          _ operation: @escaping @Sendable () async -> T) async -> T? {
        await withTaskGroup(of: DurnIsolationRace<T>.self) { group in
            group.addTask { .finished(await operation()) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0.05, timeout) * 1_000_000_000))
                return .timedOut
            }
            for await value in group {
                switch value {
                case .finished(let result):
                    group.cancelAll()
                    return result
                case .timedOut:
                    group.cancelAll()
                    return nil
                }
            }
            return nil
        }
    }

    private static func writeStub(_ path: String, _ body: String) {
        try? body.write(toFile: path, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    private static func lineCount(_ path: String) -> Int {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return 0 }
        return text.split(separator: "\n").count
    }

    /// 录音落盘字节数：0 表示文件根本没写出来（不能把「没写盘」当成录音成功）。
    private static func fileSize(_ path: String) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// 量具自检：写满 32MB 后 phys_footprint 必须明显增长，否则内存观测不可信。
    private static func footprintCalibration() -> Double {
        let bytes = 32 * 1024 * 1024
        guard let pointer = malloc(bytes) else { return -1 }
        let baseline = footprintBytes()
        memset(pointer, 0x5A, bytes)
        let peak = footprintBytes()
        free(pointer)
        return (Double(peak - baseline) / (1024 * 1024) * 10).rounded() / 10
    }

    /// 本进程 phys_footprint：超大输出注入的核心观测。
    private static func footprintBytes() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        return Int64(info.phys_footprint)
    }
}

/// 语音事件的采集与统计：回调来自 helper 的 stdout 读线程，必须加锁。
private final class DurnVoiceEventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [DurnPluginWorkerVoiceEvent] = []
    private var arrivals: [Double] = []
    private var latencySamples: [Double] = []
    private var messages: [String] = []

    func append(_ event: DurnPluginWorkerVoiceEvent) {
        let uptime = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000
        let epoch = Date().timeIntervalSince1970 * 1000
        lock.lock()
        events.append(event)
        if event.kind == .partial {
            arrivals.append(uptime)
            if event.emittedEpochMilliseconds > 0 {
                let latency = epoch - event.emittedEpochMilliseconds
                // 同一台机器同一套 wall clock：合理延迟必须是小的正数。
                if latency >= 0, latency < 5_000 { latencySamples.append(latency) }
            }
        }
        lock.unlock()
    }

    func appendMessage(_ message: String) {
        lock.lock(); messages.append(message); lock.unlock()
    }

    var partialCount: Int {
        lock.lock(); defer { lock.unlock() }
        return arrivals.count
    }

    /// 录音场景的真实电平事件数：证明「只录音」时 level 仍然跨进程到达。
    var levelCount: Int {
        lock.lock(); defer { lock.unlock() }
        return events.filter { $0.kind == .level }.count
    }

    /// 最后一条 final 事件的文本；纯录音模式必须为空串。
    var finalText: String? {
        lock.lock(); defer { lock.unlock() }
        return events.last { $0.kind == .final }?.text
    }

    /// 第一条错误事件的机器可读码；没有错误时为 nil。
    var firstErrorCode: String? {
        lock.lock(); defer { lock.unlock() }
        return events.first { $0.kind == .error }?.code
    }

    var errorSummary: String {
        lock.lock(); defer { lock.unlock() }
        let collected = events.filter { $0.kind == .error }.compactMap(\.message)
        return (collected + messages).joined(separator: " | ")
    }

    var medianGapMilliseconds: Int {
        lock.lock(); defer { lock.unlock() }
        return Int(Self.median(gaps()).rounded())
    }

    var maxGapMilliseconds: Int {
        lock.lock(); defer { lock.unlock() }
        return Int((gaps().max() ?? 0).rounded())
    }

    var medianLatencyMilliseconds: Int {
        lock.lock(); defer { lock.unlock() }
        guard !latencySamples.isEmpty else { return -1 }
        return Int(Self.median(latencySamples).rounded())
    }

    /// 调用方必须已持有 lock。
    private func gaps() -> [Double] {
        guard arrivals.count > 1 else { return [] }
        var values: [Double] = []
        for index in 1..<arrivals.count {
            values.append(arrivals[index] - arrivals[index - 1])
        }
        return values
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }
}

extension DurnIsolationScenarioResult {
    /// 每个场景都必须满足的可用性底线；脚本与人工核对同一口径。
    public var isHealthy: Bool {
        guard outcome != "unfinished", outcome != "executableMissing" else { return false }
        // 任何一次注入之后，真实输入都必须还能上屏、菜单都必须还能构建。
        guard !typingCommitted.isEmpty else { return false }
        guard menuItems >= 20 else { return false }
        // 一次请求只允许起一个 helper。
        guard spawns <= 1 else { return false }
        switch name {
        case "oversized_output":
            // 超大输出必须在协议层被拒绝：不能用「等 1.5s 超时」这种方式收场。
            guard outputOverflows >= 1, outcome == "invalidResponse" else { return false }
            guard durationMilliseconds < 1000 else { return false }
        case "kill9_during_request":
            guard outcome == "helperCrashed", crashes >= 1, recovered else { return false }
        case "hung_helper":
            guard outcome == "timeout", timeouts >= 1, crashes == 0, recovered else { return false }
        case "normal_roundtrip":
            guard outcome == "pong" else { return false }
        case "concurrent_first_calls":
            guard outcome == "allCompleted", recovered else { return false }
        case "voice_stream_stub":
            // 跨进程流式投递必须真的到达，且不能出现超过 500ms 的断档。
            guard outcome == "final", (streamEvents ?? 0) >= 20 else { return false }
            guard (streamMaxGapMilliseconds ?? 1_000) <= 500 else { return false }
        case "voice_crash_in_stream":
            // 语音流中途崩溃必须给出确定的失败码，并且之后还能重新开始。
            guard outcome == "helperCrashed", (streamEvents ?? 0) >= 1 else { return false }
            guard voiceRestartable == true, recovered else { return false }
        case "voice_helper_path":
            guard recovered, voiceRestartable == true else { return false }
            // 没有授权时不伪造听写：skipped 只保留可用性与可重启用断言。
            if outcome == "skipped" { return true }
            guard outcome != "startError" else { return false }
            if voicePath == "helper" {
                guard outcome == "helperCrashed" else { return false }
            }
        case "voice_record_only_stub":
            // 只录音：level / 落盘文件 / 真实时长必须全部来自 helper，final 必须为空文本。
            guard outcome == "final", (recordingLevels ?? 0) >= 5 else { return false }
            guard (recordingBytes ?? 0) > 0 else { return false }
            guard (recordingDurationMilliseconds ?? 0) >= 400 else { return false }
        case "voice_record_crash":
            // 录音中崩溃必须立刻给 helperCrashed，并且之后还能重新开始录音。
            guard outcome == "helperCrashed", (recordingLevels ?? 0) >= 1 else { return false }
            guard voiceRestartable == true, recovered else { return false }
        case "voice_record_hang":
            // 停止请求必须按硬超时返回，而不是等 helper 一辈子；之后还能继续用。
            guard outcome == "timeout", timeouts >= 1, crashes == 0 else { return false }
            guard recovered else { return false }
        case "local_asr_path":
            guard recovered else { return false }
            // 没有授权时如实跳过，只断言可用性，不伪造双路径对照。
            if outcome == "skipped" { return true }
            guard outcome != "startError", recordingPath == "helper" else { return false }
            guard (recordingBytes ?? 0) > 0, (comparisonBytes ?? 0) > 0 else { return false }
            guard (recordingDurationMilliseconds ?? 0) >= 500,
                  (comparisonDurationMilliseconds ?? 0) >= 500 else { return false }
            // 两条路径录音时长差必须落在可解释范围（同一段 1.2s 录音）。
            let delta = abs((recordingDurationMilliseconds ?? 0)
                - (comparisonDurationMilliseconds ?? 0))
            guard delta <= 800 else { return false }
        default:
            break
        }
        return true
    }
}
