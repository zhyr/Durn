import AppKit
import Carbon
import CoreGraphics
import Foundation
import InputMethodKit
import DurnCore
import DurnInputService
import DurnProtocol
import DurnRuntime
import DurnStorage
import DurnSync

/// 行为策略自检报告：只打印参数与统计，不打印用户输入内容、词库或凭据。
struct DurnBehaviorConfigReport: Codable {
    let selection: SelectionRankingPolicy.Parameters
    let continuous: ContinuousInputParameters
    let offsets: OffsetStatistics
    let bondedWords: Int
    let selectionRecords: Int
    let correctionHabitEntries: Int
    let sampleCorrections: [PinyinCorrection]
}

/// 插件 helper 观测报告：崩溃 / 超时 / 取消 / 重启计数 + 当前运行状态。
struct DurnPluginDiagnosticsReport: Codable {
    let executable: String?
    let plugins: [DurnPluginWorkerDiagnostics]
}

// 安装辅助子命令：由 pkg 的 postinstall 以登录用户身份调用。
// 参考 Squirrel / HallelujahIM 的实现，只做三件事：注册 bundle、启用 mode、选中 mode。
// 注册结果不代表立即可见（TIS 列表在登录时构建），因此这些命令只负责“尽力而为”。
func inputModeIDs(_ bundle: Bundle) -> [String] {
    guard let modes = bundle.object(forInfoDictionaryKey: "ComponentInputModeDict") as? [String: Any] else {
        // 传统单模式形态：输入源 ID 等于 bundle id
        return [bundle.bundleIdentifier].compactMap { $0 }
    }
    if let ordered = modes["tsVisibleInputModeOrderedArrayKey"] as? [String], !ordered.isEmpty {
        return ordered
    }
    return (modes["tsInputModeListKey"] as? [String: Any]).map { Array($0.keys) } ?? []
}

func stringProperty(_ source: TISInputSource, _ key: CFString) -> String {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return "" }
    return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? String ?? ""
}

func boolProperty(_ source: TISInputSource, _ key: CFString) -> Bool {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return false }
    return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? Bool ?? false
}

func enableInputSources(_ ids: [String], select: Bool) -> Int32 {
    let list = (TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
    var failures = 0
    for id in ids {
        guard let source = list.first(where: { stringProperty($0, kTISPropertyInputSourceID) == id }) else {
            print("source not found yet: \(id)")
            failures += 1
            continue
        }
        if !boolProperty(source, kTISPropertyInputSourceIsEnabled) {
            let status = TISEnableInputSource(source)
            print("enable \(id) status=\(status)")
            if status != noErr { failures += 1 }
        }
        if select,
           boolProperty(source, kTISPropertyInputSourceIsSelectCapable),
           !boolProperty(source, kTISPropertyInputSourceIsSelected) {
            let status = TISSelectInputSource(source)
            print("select \(id) status=\(status)")
            if status != noErr { failures += 1 }
        }
    }
    return failures == 0 ? 0 : 1
}

let bundle = Bundle.main
let connectionName = bundle.infoDictionary?["InputMethodConnectionName"] as? String ?? "DurnIme_Connection"
// 默认关闭；只有显式设置 DURN_MAIN_THREAD_STALL_LOG=1 才启动采样线程。
DurnMainThreadWatchdog.startIfEnabled()

if let command = CommandLine.arguments.dropFirst().first, command.hasPrefix("--") {
    let modes = inputModeIDs(bundle)
    switch command {
    case "--register-input-source":
        let status = TISRegisterInputSource(bundle.bundleURL as CFURL)
        print("TISRegisterInputSource status=\(status)")
        exit(status == noErr ? 0 : 1)
    case "--enable-input-source":
        exit(enableInputSources(modes, select: false))
    case "--select-input-source":
        exit(enableInputSources(modes, select: true))
    case "--settings":
        // 独立于 IMKServer 的设置入口：`open -a Durn --args --settings` 或命令行调试用。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DurnSettingsWindowController.shared.show(tab: .general)
        application.run()
        exit(0)
    case "--diagnose-sync":
        // 同步类功能端到端自检：两个真实设备身份 + 真实 Bonjour / TCP 通道，
        // 覆盖配对、快照同步、剪贴板传送、文件字节传输、AI 0600 配置与本机 Ollama、
        // 个性化真实文件读取。全部走生产接口，不做 mock 或算法仿真。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = await DurnSyncDiagnostics.probe()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-clipboard-sync":
        // 剪贴板同步多轮真实链路自检：连续多次复制（含大文本 / 图片 / 断网重连 /
        // 接收端关闭自动同步），逐轮统计真正到达数，用来锁定间歇性失败。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = await DurnClipboardSyncDiagnostics.probe()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--sync-serve":
        // 无界面同步节点：用真实身份 / 真实状态文件 / 真实 Bonjour + TCP 起一个桌面端，
        // 供手机端联调。与设置页里点开「同步」标签走的是同一套 LocalSyncCoordinator，
        // 不做任何 mock；每 2 秒把发现到的对端与配对结果以 JSON 行打到 stdout。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let coordinator = LocalSyncCoordinator()
        func emitStatus(_ tag: String) {
            let state = coordinator.syncStore.state()
            let stats = coordinator.lanFrameStats()
            let payload: [String: Any] = [
                "event": tag,
                "deviceID": coordinator.deviceID,
                "deviceCode": coordinator.deviceCode,
                "deviceName": coordinator.deviceName,
                "port": coordinator.lanListenPortForDiagnostics,
                "lanAccepted": stats.accepted,
                "lanFrames": stats.frames,
                "lanReadFailures": stats.readFailures,
                "lanDecodeFailures": stats.decodeFailures,
                "outcome": coordinator.lastOutcome.message,
                "peers": coordinator.discoveredPeers.map { peer -> [String: Any] in
                    ["deviceID": peer.deviceID, "name": peer.name,
                     "endpoint": peer.endpoint, "channel": peer.channel.rawValue,
                     "digest": peer.pairDigest ?? ""]
                },
                "paired": state.pairedDevices.map { device -> [String: Any] in
                    ["deviceID": device.deviceID, "name": device.name,
                     "hasKey": !(device.securityKey ?? "").isEmpty]
                },
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
               let line = String(data: data, encoding: .utf8) {
                print(line)
                fflush(stdout)
            }
        }
        coordinator.onChange = { emitStatus("change") }
        coordinator.onPendingRequest = { request in
            // 联调节点没有窗口可点：用生产接口 confirmPending 自动确认接收请求，
            // 等价于用户在设置页点「信任」。配对结果仍写真实状态文件。
            print("{\"event\":\"pending\",\"kind\":\"\(request.kind)\",\"name\":\"\(request.deviceName)\"}")
            fflush(stdout)
            coordinator.confirmPending(accept: true)
        }
        // 与设置窗口相同的物化接线：同步落地后把 recorder 记录写入真实录音笔存储，
        // 使无界面联调节点也能验证「手机录音 → 桌面录音笔」的完整链路。
        coordinator.onRecordsApplied = { records in
            _ = DurnRecorderSyncBridge.apply(records: records, to: DurnRecorderStore())
        }
        // 联调节点挂真实剪贴板中心，但只接「接收」侧：收到传送后写系统剪贴板 + 历史库。
        // 不启动 0.5s 轮询监听（无界面节点里 ImageIO 解码图片会异常退出），
        // 桌面→手机请用生产 `sendtext` 手动传送路径验证。
        let clipboardCenter = DurnClipboardHistoryCenter(
            root: DurnClipboardHistoryPaths.root,
            syncCoordinator: nil
        )
        NotificationCenter.default.addObserver(
            forName: LocalSyncCoordinator.didAcceptTransferNotification,
            object: nil,
            queue: .main
        ) { note in
            let info = note.userInfo ?? [:]
            guard let text = info["text"] as? String, !text.isEmpty else { return }
            let from = info["from"] as? String ?? "设备"
            clipboardCenter.applyReceivedClipboard(text: text, from: from)
        }
        coordinator.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { emitStatus("started") }
        let heartbeat = Timer(timeInterval: 2.0, repeats: true) { _ in emitStatus("tick") }
        RunLoop.main.add(heartbeat, forMode: .common)
        // stdin 命令通道（联调用）：每行一条命令，执行结果以 JSON 行打到 stdout。
        //   status | pair <deviceID|key> <code> | code | connect <airTransferCode>
        //   sendtext <deviceID> <text> | syncnow
        //   bridge（把真实 SQLite 语料灌入 SyncStore）| records（按 scope 统计）
        //   editrecord <id> <content...>（模拟桌面本机编辑一条记录，用于冲突复现）
        //   addphrase <title> <content> <trigger>（在真实 SQLite 新建短语并 bridge）
        DispatchQueue.global().async {
            func runCommands() {
                while let line = readLine(strippingNewline: true) {
                    let parts = line.split(separator: " ").map(String.init)
                    guard let command = parts.first, !command.isEmpty else { continue }
                    DispatchQueue.main.async {
                        func reply(_ event: String, _ extra: [String: Any] = [:]) {
                            var payload: [String: Any] = ["event": event]
                            payload.merge(extra) { _, new in new }
                            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
                               let text = String(data: data, encoding: .utf8) {
                                print(text)
                                fflush(stdout)
                            }
                        }
                        switch command {
                        case "status":
                            emitStatus("status")
                        case "pair" where parts.count >= 3:
                            let target = parts[1]
                            let code = parts[2]
                            // 发现是异步的：命令可能先于 Bonjour 解析到达，最多等 12 秒。
                            func attempt(_ triesLeft: Int) {
                                if let peer = coordinator.discoveredPeers.first(
                                    where: { $0.deviceID == target || $0.key == target }) {
                                    coordinator.pair(peerKey: peer.key, code: code)
                                    reply("pair-sent", ["peer": peer.name, "deviceID": peer.deviceID])
                                } else if triesLeft > 0 {
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { attempt(triesLeft - 1) }
                                } else {
                                    reply("error", ["message": "peer not found: \(target)"])
                                }
                            }
                            attempt(12)
                        case "code":
                            let issued = coordinator.issueAirTransferCode()
                            reply("air-code", ["code": issued.code])
                        case "connect" where parts.count >= 2:
                            let result = coordinator.connect(withAirTransferCode: parts[1])
                            reply("connect", ["result": String(describing: result)])
                        case "sendtext" where parts.count >= 3:
                            coordinator.sendText(parts.dropFirst(2).joined(separator: " "), to: parts[1],
                                                 note: "隔空传送")
                            reply("sendtext", ["deviceID": parts[1]])
                        case "sendfile" where parts.count >= 3:
                            let path = parts.dropFirst(2).joined(separator: " ")
                            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
                                reply("error", ["message": "file not readable: \(path)"])
                                break
                            }
                            let sent = coordinator.sendFile(
                                data, name: URL(fileURLWithPath: path).lastPathComponent,
                                to: parts[1])
                            reply("sendfile", ["sent": sent, "bytes": data.count])
                        case "syncnow":
                            coordinator.syncNow()
                            reply("syncnow")
                        case "bridge":
                            // 与设置页「立即同步」同一份生产映射：真实 SQLite 词库/短语/提示词
                            // + 真实偏好 + 真实录音笔记 → SyncStore。
                            guard let runtime = DurnRuntime.shared else {
                                reply("error", ["message": "DurnRuntime unavailable"])
                                break
                            }
                            let records = DurnLocalSyncBridge.records(
                                runtime: runtime,
                                deviceID: coordinator.deviceID,
                                settings: DurnSettingsStore().load()
                            )
                            coordinator.ingestLocal(records)
                            reply("bridge", ["count": records.count])
                        case "records":
                            let all = coordinator.syncStore.records()
                            var byScope: [String: Int] = [:]
                            for record in all { byScope[record.scope.rawValue, default: 0] += 1 }
                            reply("records", [
                                "count": all.count,
                                "byScope": byScope,
                                "ids": all.map(\.id).sorted(),
                            ])
                        case "addphrase" where parts.count >= 4:
                            // 诊断：通过真实 PhraseRepository 新建桌面短语，再走同一份语料映射。
                            guard let runtime = DurnRuntime.shared else {
                                reply("error", ["message": "DurnRuntime unavailable"])
                                break
                            }
                            let entry = PhraseEntry(
                                title: parts[1],
                                content: parts[2],
                                triggerCode: parts[3]
                            )
                            do {
                                try runtime.phraseRepository.upsert(entry)
                                let records = DurnLocalSyncBridge.records(
                                    runtime: runtime,
                                    deviceID: coordinator.deviceID,
                                    settings: DurnSettingsStore().load()
                                )
                                coordinator.ingestLocal(records)
                                reply("addphrase", ["id": entry.id, "title": entry.title])
                            } catch {
                                reply("error", ["message": "addphrase failed: \(error)"])
                            }
                        case "editrecord" where parts.count >= 3:
                            // 诊断：以桌面本机身份修改一条同步记录（等价用户在桌面端编辑），
                            // 用于复现「两端同窗修改同一条记录」的冲突合并。
                            let recordID = parts[1]
                            let content = parts.dropFirst(2).joined(separator: " ")
                            guard var existing = coordinator.syncStore.records().first(
                                where: { $0.id == recordID }) else {
                                reply("error", ["message": "record not found: \(recordID)"])
                                break
                            }
                            existing.content = content
                            existing.updatedAt = Date().timeIntervalSince1970
                            existing.deviceID = coordinator.deviceID
                            coordinator.ingestLocal([existing])
                            reply("editrecord", ["id": recordID, "updatedAt": existing.updatedAt])
                        case "probe" where parts.count >= 2:
                            // 诊断：用与 LANTransport 相同的 POSIX 路径直连一次，报告 errno。
                            let endpoint = parts[1]
                            let halves = endpoint.split(separator: ":", maxSplits: 1,
                                                        omittingEmptySubsequences: false)
                            guard halves.count == 2, let port = UInt16(halves[1]) else {
                                reply("probe", ["ok": false, "error": "bad endpoint"])
                                break
                            }
                            var hints = addrinfo()
                            hints.ai_family = AF_INET
                            hints.ai_socktype = SOCK_STREAM
                            var res: UnsafeMutablePointer<addrinfo>?
                            let gai = getaddrinfo(String(halves[0]), String(port), &hints, &res)
                            guard gai == 0, let addr = res else {
                                reply("probe", ["ok": false, "error": "getaddrinfo=\(gai)"])
                                break
                            }
                            defer { freeaddrinfo(res) }
                            let fd = socket(addr.pointee.ai_family, addr.pointee.ai_socktype,
                                            addr.pointee.ai_protocol)
                            let rc = Darwin.connect(fd, addr.pointee.ai_addr, addr.pointee.ai_addrlen)
                            let err = errno
                            if fd >= 0 { close(fd) }
                            reply("probe", ["ok": rc == 0, "errno": Int(err)])
                        default:
                            reply("error", ["message": "unknown command: \(line)"])
                        }
                    }
                }
            }
            // FIFO 写端关闭会读到 EOF；重新打开继续等待下一条命令（联调脚本逐条 echo）。
            while true {
                runCommands()
                let fd = open("/tmp/durn-sync.fifo", O_RDONLY)
                if fd < 0 { break }
                dup2(fd, STDIN_FILENO)
                close(fd)
                // stdio 在上一轮 EOF 后仍带 EOF 标志，不清除会立即再次返回 nil。
                clearerr(stdin)
            }
        }
        application.run()
        exit(1)
    case "--print-menu":
        // 菜单结构自检：不弹窗即可打印当前偏好下完整的菜单树（含子菜单、勾选与禁用态）。
        let settings = DurnSettingsStore().load()
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        func dump(_ menu: NSMenu, _ indent: String) {
            for item in menu.items {
                if item.isSeparatorItem { print(indent + "────────"); continue }
                let mark = item.state == .on ? "✓ " : "  "
                let suffix = item.isEnabled ? "" : " · 已禁用"
                print("\(indent)\(mark)\(item.title)\(suffix)")
                if let sub = item.submenu { dump(sub, indent + "    ") }
            }
        }
        dump(DurnMenuActions.makeMenu(settings: settings, version: version), "")
        exit(0)
    case "--diagnose-recorder":
        // 录音笔窗口自检：真实打开界面 1 / 界面 2，按窗口号取图判断是否映射，
        // 并打印四项真实系统能力（权限 / 设备 / 本机转写模型 / 存储目录）。
        // DURN_DIAG_RECORDER_PAGE=workspace 显示工作区；DURN_DIAG_RECORDER_SCREENSHOT 写 PNG。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let controller = DurnRecorderWindowController.shared
            let page = ProcessInfo.processInfo.environment["DURN_DIAG_RECORDER_PAGE"] ?? "prepare"
            if page == "workspace" { controller.showWorkspaceForDiagnostics() } else { controller.show() }
            RunLoop.main.run(until: Date().addingTimeInterval(0.7))
            let capability = controller.capabilityForDiagnostics()
            let number = controller.windowNumberForDiagnostics
            // 与候选窗共用同一套取图真源：WindowServer 被遮挡时返回全透明图，
            // 此时用真实视图层 cacheDisplay 重绘，绝不把白图当证据。
            let capture = DurnWindowCapture.capture(
                windowNumber: number, contentView: controller.diagnosticsContentView)
            let mapped = capture.windowMapped
            if let path = ProcessInfo.processInfo.environment["DURN_DIAG_RECORDER_SCREENSHOT"] {
                _ = DurnWindowCapture.writePNG(capture.image, to: path)
            }
            struct Report: Codable {
                let page: String
                let windowNumber: Int
                let windowMapped: Bool
                let screenshotSource: String
                let screenshotUsable: Bool
                let capability: DurnRecorderCapability
                let notes: Int
            }
            let report = Report(
                page: page,
                windowNumber: number,
                windowMapped: mapped,
                screenshotSource: capture.source,
                screenshotUsable: capture.isUsable,
                capability: capability,
                notes: DurnRecorderStore().load().count
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            exit(mapped && capture.isUsable && capability.checklist.count == 4 ? 0 : 1)
        }
        application.run()
        exit(1)
    case let live where live.hasPrefix("--diagnose-voice-live"):
        // 真实麦克风 / 识别端到端自检：真跑一次「开始 → 说话 → 结束」，
        // 报告 TCC、执行位置、音频帧数、停止耗时与真实转写；不做任何 mock。
        // 用法：open -a Durn --args --diagnose-voice-live=/tmp/voice-live.json
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        let parts = live.split(separator: "=", maxSplits: 1)
        let outPath = parts.count > 1
            ? String(parts[1])
            : (ProcessInfo.processInfo.environment["DURN_VOICE_LIVE_OUT"]
                ?? "/tmp/durn-voice-live.json")
        let seconds = Double(ProcessInfo.processInfo.environment["DURN_VOICE_LIVE_SECONDS"] ?? "")
            ?? 8
        let phrase = ProcessInfo.processInfo.environment["DURN_VOICE_LIVE_PHRASE"]
            ?? "今天我们测试语音输入，先连续说一句话。中间停一下，再继续说第二句。"
        let root = NSTemporaryDirectory() + "/durn-voice-live-" + UUID().uuidString
        let store = DurnRecorderStore(rootURL: URL(fileURLWithPath: root))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = await DurnVoiceLiveProbe.run(
                    store: store, seconds: seconds, phrase: phrase)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report) {
                    try? data.write(to: URL(fileURLWithPath: outPath))
                    if let text = String(data: data, encoding: .utf8) { print(text) }
                }
                exit(report.ok ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case let helperAsr where helperAsr.hasPrefix("--diagnose-helper-asr="):
        // 真实音频文件 → 隔离进程 → 设备端识别：在麦克风不可用时仍可证明识别器能出字。
        let audio = String(helperAsr.dropFirst("--diagnose-helper-asr=".count))
        let process = Process()
        process.executableURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/durn-plugin-worker")
        process.arguments = ["--voice-file-selftest=\(audio)"]
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do {
            try process.run()
        } catch {
            print("{\"ok\":false,\"error\":\"helperSpawnFailed\"}")
            exit(2)
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // 经 `open` 启动时 stdout 不可见：同时落一份文件，作为可核对证据。
        try? outData.write(to: URL(fileURLWithPath: "/tmp/durn-helper-asr.json"))
        if let text = String(data: outData, encoding: .utf8) { print(text) }
        if let text = String(data: errData, encoding: .utf8), !text.isEmpty {
            print("[helper stderr]")
            print(text)
        }
        exit(process.terminationStatus)
    case "--diagnose-voice":
        // 听写自检：悬浮条 / 会话真源都在 DurnInputService 模块内，
        // 探针与打印分离，避免入口模块越过模块边界伪造一份「看起来能跑」的报告。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let report = DurnVoiceDiagnostics.probe(
                screenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_VOICE_SCREENSHOT"])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            exit(report.healthy ? 0 : 1)
        }
        application.run()
        exit(1)
    case "--diagnose-air-transfer":
        // K-031 隔空传送自检：真实打开「本机匹配码」页，验证 6 位码 / 5 分钟 TTL /
        // 单次消费 / 复制 / 作废 / 菜单唯一入口 / 窗口映射与截图，全部走隔离临时目录。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let report = DurnAirTransferDiagnostics.probe(
                screenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_AIR_TRANSFER_SCREENSHOT"])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            exit(report.healthy ? 0 : 1)
        }
        application.run()
        exit(1)
    case "--diagnose-clipboard-history":
        // K-032 剪贴板历史自检：隔离临时库播种 20 条真实记录，验证列表 / 分页 /
        // 去重 / 搜索转义 / 复制 / 上屏 / 发送 / 清空 / 采集开关 / 菜单唯一入口 / 两页截图。
        // DURN_DIAG_CLIPBOARD_SCREENSHOT 与 DURN_DIAG_CLIPBOARD_SEARCH_SCREENSHOT 写 PNG。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let report = DurnClipboardHistoryDiagnostics.probe(
                screenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_CLIPBOARD_SCREENSHOT"],
                searchScreenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_CLIPBOARD_SEARCH_SCREENSHOT"])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            exit(report.healthy ? 0 : 1)
        }
        application.run()
        exit(1)
    case "--diagnose-snippets":
        // K-033 提示词 / 常用语自检：隔离临时 SQLite 验证内置清单、新增 / 编辑 / 删除 /
        // 恢复内置、标题与编码召回、右侧全文、ActionDispatcher / InputSession 上屏正文、
        // 菜单唯一入口，以及列表页 / 表单页两页真实窗口截图。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let report = DurnSnippetDiagnostics.probe(
                listScreenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_SNIPPET_LIST_SCREENSHOT"],
                editorScreenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_SNIPPET_EDITOR_SCREENSHOT"])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            exit(report.healthy ? 0 : 1)
        }
        application.run()
        exit(1)
    case "--diagnose-capture":
        // K-034 截图 / 翻译 / 录屏自检：隔离临时目录、程序生成的真图走 OCR 与标注渲染、
        // 三通道真实翻译、LLM 配置 0600、菜单唯一入口、两页真实窗口截图。
        // probe 全异步：不阻塞主线程，避免与 MainActor 系统框架互相等待。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            // 显式 @MainActor：AppKit 窗口必须在主线程创建，普通 Task 不继承 GCD 主线程。
            Task { @MainActor in
                let report = await DurnCaptureDiagnostics.probe(
                    captureScreenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_CAPTURE_SCREENSHOT"],
                    translateScreenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_CAPTURE_TRANSLATE_SCREENSHOT"])
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-quick-translate":
        // K-035 / K-039 快捷键翻译自检：真事件路由、真 Ctrl+A 系统翻译、真 Command+S
        // OCR → 系统翻译 → LLM 兜底链路，以及窗口 / 菜单 / 八个真设置开关。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = await DurnQuickTranslateDiagnostics.probe(
                    screenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_QUICK_TRANSLATE_SCREENSHOT"])
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-ax-translation":
        // 选中文字直译 vs 框选抓屏 + OCR 的真机对照；前台需要有另一个应用选中了文字。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = await DurnAXTranslationDiagnostics.probe()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report),
                   let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-ai":
        // K-036 AI API 配置自检：预设 / URL 规则 / 0600 与密钥 / 真 HTTP 连通 /
        // 真对话 / 统一配置投影 / 窗口 / 菜单。只连本机 Ollama，不发远程请求。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = await DurnAIConfigDiagnostics.probe(
                    screenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_AI_SCREENSHOT"])
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-text-assist":
        // K-038 编程优化自检：三源数据集 / 插件闸门 / 逐键字面输入 / email 个性化落盘 /
        // 宿主地址栏上下文 / 菜单唯一入口 / 真窗口与截图。只写隔离临时目录，不碰用户数据。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DurnHostContextProvider.install()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = await DurnTextAssistDiagnostics.probe(
                    screenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_TEXT_ASSIST_SCREENSHOT"])
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-main-thread":
        // 空闲主线程观测：运行 N 秒（默认 2s），输出 p50/p99/max 与 >阈值事件数。
        // 只记录毫秒数，不读取输入内容；用于验证观测器本身没有误报。
        let seconds = max(Double(CommandLine.arguments.dropFirst(2).first ?? "2") ?? 2, 0.2)
        let threshold = Double(
            ProcessInfo.processInfo.environment["DURN_MAIN_THREAD_STALL_MS"] ?? "") ?? 50
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        // 先让 AppKit 启动完成，再开始采样，避免把启动本身的同步初始化算成空闲误报。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            DurnMainThreadWatchdog.startForDiagnostics(thresholdMs: threshold)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                let report = DurnMainThreadWatchdog.snapshot()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report),
                   let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                DurnMainThreadWatchdog.writeReportIfNeeded()
                exit(report.samples > 0 ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-isolation":
        // 插件隔离自检：注入崩溃 / 挂起 / 超大输出 / 垃圾协议，每次注入后都用真实
        // InputSession 敲一次 nihao 上屏、真构建菜单树、读主线程卡顿观测。
        // 结论只由这些观测决定；退出码 0 表示隔离边界成立。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = await DurnIsolationDiagnostics.probe()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-plugins":
        // 输出进程内已经创建的 helper 快照。计数只在当前进程有效；
        // 独立诊断进程未启动插件时 plugins 为空，但可验证 helper 可执行文件是否就位。
        let report = DurnPluginDiagnosticsReport(
            executable: DurnPluginWorkerHost.defaultExecutableURL()?.path,
            plugins: DurnPluginWorkerHost.diagnosticsAll())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        exit(report.executable == nil ? 1 : 0)
    case "--diagnose-hotkeys":
        // K-039：四个快捷键绑定 / 旧映射作废 / Carbon 注册 / 保存目录与另存为 /
        // 输出账本 / 窗口与菜单文案。真 PNG 落盘与真窗口截图，只写隔离临时目录。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = await DurnHotKeyDiagnostics.probe(
                    screenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_HOTKEYS_SCREENSHOT"])
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-icons":
        // K-040：用户指定的浅 / 深两套图标真进包、真不同、关于页真按主题换图。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = await DurnIconDiagnostics.probe(
                    screenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_ICONS_SCREENSHOT"])
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-menu-actions":
        // K-041：菜单两级结构 / 功能直达快捷键 / 真执行每个菜单 action /
        // 窗口在输入法 accessory 进程里的真实可见性。全程主线程同步，
        // 不引入 cooperative 线程与 TextKit 布局互锁。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = DurnMenuActionDiagnostics.probe(
                    screenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_MENU_SCREENSHOT"])
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-settings":
        // K-040：偏好设置真实保存链路自检。隔离目录写盘回读、真实菜单 action、
        // 会话消费、窗口与关于页的真实路径文案、真窗口截图，以及运行/安装二进制时间证据。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Task { @MainActor in
                let report = await DurnSettingsDiagnostics.probe(
                    screenshotPath: ProcessInfo.processInfo.environment["DURN_DIAG_SETTINGS_SCREENSHOT"])
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                    print(text)
                }
                exit(report.healthy ? 0 : 1)
            }
        }
        application.run()
        exit(1)
    case "--diagnose-caps-lock":
        // K-037：Caps Lock 中英互切自检。不构造窗口、不联网：
        // 逐帧重放 flagsChanged、真会话切换、宿主 marked text 同步、
        // 英文态 ASCII 硬约束、大小写归一、系统层开关与旧配置回退。
        let report = DurnCapsLockDiagnostics.probe()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        exit(report.healthy ? 0 : 1)
    case "--diagnose-startup":
        // 冷启动 / 切换到 Durn 的同步初始化耗时自检：在全新进程里测量原生引擎冷加载、
        // SQLite Runtime 打开迁移、会话组装与首次候选查询。用于启动卡顿优化的 A/B 取证。
        let report = DurnStartupDiagnostics.probe()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        exit(report.engineAvailable ? 0 : 1)
    case "--diagnose-startup-warmed":
        // 预热效果 A/B 测量：模拟进程启动到首键的间隔（毫秒），后台预热并行，
        // 测量首键按下后用户还需阻塞多久。每个 delay 必须用新进程运行（引擎冷态）。
        let delay = Int(CommandLine.arguments.dropFirst(2).first ?? "300") ?? 300
        let report = DurnStartupDiagnostics.probeWarmed(delayMs: delay)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        exit(report.engineAvailable ? 0 : 1)
    case "--print-version":
        // 发布链路自检：确认 Info.plist 注入的版本 / build / 渠道 / URL 与真源一致。
        let info = DurnBuildInfo.current
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(info), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        exit(0)
    case "--check-update":
        // 手动检查更新（只向配置的 HTTPS 源发一个 GET，不上传本机数据）。
        // 退出码：0 已是最新 / 3 有新版 / 2 未配置更新源 / 1 检查失败。
        // 诊断可用环境变量模拟「本地版本 / 热修哈希」与表里不一致的情况，
        // 不修改真实安装包，也不改动飞书表。
        switch runUpdateCheckForDiagnostics() {
        case .upToDate(let version):
            print("up-to-date: \(version)")
            exit(0)
        case .available(let release):
            print("available: \(release.version) (build \(release.buildNumber))")
            if let pkg = release.pkgDownload { print("pkg: \(pkg.url) sha256=\(pkg.sha256)") }
            if !release.releaseNotesURL.isEmpty { print("notes: \(release.releaseNotesURL)") }
            exit(3)
        case .unconfigured:
            print("update feed not configured: 在 scripts/release/.feishu.env 配置飞书版本表，或填 DURN_UPDATE_FEED_URL 后重新打包")
            exit(2)
        case .failed(let message):
            print("update check failed: \(message)")
            exit(1)
        }
    case "--open-update-page":
        // 诊断：复现「启动检查 → 菜单点击更新」的真实动作。
        // 会读取飞书表、写入同一份更新提示，并让默认浏览器打开表里的下载地址。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        switch runUpdateCheckForDiagnostics() {
        case .available(let release):
            guard let pkg = release.pkgDownload, !pkg.url.isEmpty else {
                print("available but no download url")
                exit(1)
            }
            DurnUpdateHintStore.save(DurnUpdateHint(
                version: release.version, buildNumber: release.buildNumber, pageURL: pkg.url))
            DurnMenuActions.shared.openUpdatePage()
            print("opened: \(pkg.url)")
            exit(0)
        case .upToDate(let version):
            print("up-to-date: \(version)")
            exit(0)
        case .unconfigured:
            print("update feed not configured")
            exit(2)
        case .failed(let message):
            print("update check failed: \(message)")
            exit(1)
        }
    case "--print-behavior-config":
        // 对齐策略用：打印生效的阈值、断句 offset 统计与 celue 的修正候选。
        let policy = SelectionRankingStore.load()
        let model = ContinuousInputStore.load()
        let report = DurnBehaviorConfigReport(
            selection: policy.parameters,
            continuous: model.parameters,
            offsets: model.offsetStatistics,
            bondedWords: model.bonds.count,
            selectionRecords: policy.records.count,
            correctionHabitEntries: PinyinHabitStore.snapshot().count,
            sampleCorrections: PinyinHabitCorrector.corrections(for: "celue", limit: 3)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        exit(0)
    case "--diagnose-input-latency":
        // 逐键端到端延迟取证：驱动真实 controller.handle + CandidatePanel，
        // 分段输出 marked text / 插入点 / 候选窗测量 / 布局 / 排序前端 / 绘制耗时。
        // 必须同时设置 DURN_INPUT_LATENCY_LOG=1 才会采集。
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let report = DurnInputLatencyDiagnostics.probe()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            exit(report.conclusion.hasPrefix("PASS") ? 0 : 1)
        }
        application.run()
        exit(1)
    case "--diagnose-panel":
        // 候选窗口自检：验证「候选数据 + 窗口真正映射」，不读取用户输入。
        // 用法："/Library/Input Methods/Durn.app/Contents/MacOS/Durn" --diagnose-panel
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        AppearanceManager.shared.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let report = DurnPanelDiagnostics.probe()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            let healthy = report.conclusion.hasPrefix("PASS")
                && report.windowMapped
                && report.candidatesGenerated > 0
                && report.engineIdentifier == "durn.native"
                && report.renderedCandidateCount == min(report.pageSize, report.candidatePoolCount)
                && report.compositionText == (ProcessInfo.processInfo.environment["DURN_DIAG_INPUT"] ?? "nihao")
            exit(healthy ? 0 : 1)
        }
        application.run()
        exit(1)
    default:
        print("usage: Durn [--register-input-source|--enable-input-source|--select-input-source|--settings|--diagnose-panel|--diagnose-input-latency|--diagnose-recorder|--diagnose-voice|--diagnose-air-transfer|--diagnose-clipboard-history|--diagnose-snippets|--diagnose-capture|--diagnose-quick-translate|--diagnose-ai|--diagnose-sync|--diagnose-caps-lock|--diagnose-startup|--diagnose-startup-warmed|--diagnose-hotkeys|--diagnose-plugins|--diagnose-isolation|--diagnose-main-thread|--diagnose-icons|--diagnose-settings|--diagnose-menu-actions|--diagnose-text-assist|--print-menu|--print-version|--print-behavior-config|--check-update|--open-update-page]")
        exit(2)
    }
}

// IMKServer 通过 Info.plist 的类名反射创建控制器；这里输出一次类名，
// 同时保证控制器符号不被链接器丢弃。
FileHandle.standardError.write("[durn-imk] controller=\(DurnInputController.self)\n".data(using: .utf8)!)

// Task 2：尽早在后台预热原生引擎（static let 首次访问触发 ~1.2s 冷加载），
// 与 IMKServer 创建 / 首帧渲染并行，首键不再同步阻塞等待引擎就绪。
DurnStartupDiagnostics.prewarmEngine()
// 习惯模型（1.1MB）与选词策略（202KB）在后台预热进程内快照：
// 第一个客户端控制器不再同步解码这两个文件（实测合计约 33ms）。
ContinuousInputStore.prewarm()
SelectionRankingStore.prewarm()

// Task 7：后台预热 AICorpusOptimizer 共享实例（首次访问同步创建 DurnRuntime + 开库），
// 避免用户首次点「一键优化」时在主线程阻塞（TR-7.4）。
DispatchQueue.global(qos: .userInitiated).async { _ = AICorpusOptimizer.shared }

guard let bundleIdentifier = bundle.bundleIdentifier else {
    FileHandle.standardError.write("[durn-imk] missing CFBundleIdentifier\n".data(using: .utf8)!)
    exit(1)
}

guard let server = IMKServer(name: connectionName, bundleIdentifier: bundleIdentifier) else {
    FileHandle.standardError.write("[durn-imk] failed to create IMKServer\n".data(using: .utf8)!)
    exit(1)
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
// 启动时按「浅色 / 深色 / 跟随系统」同步 NSApp.appearance 与主题缓存。
AppearanceManager.shared.refresh()
// K-039：按用户设置注册 Carbon 全局热键。默认只注册 Ctrl+1 截图与
// Ctrl+Command+S 录屏；Ctrl+A / Command+S 默认走 IMK 通道，避免无条件吞掉宿主行首与保存。
_ = DurnQuickTranslateCenter.shared.registerGlobalHotKeys()
// 快捷键页保存后必须立即生效：监听偏好变更，按新的绑定重新注册 Carbon 热键。
DurnQuickTranslateCenter.shared.startGlobalHotKeyObservation()
// K-038：把 NSWorkspace + AX 的真实宿主上下文装进 Core 注入点；
// 未授权时只靠输入形态自识别，不谎称已确认地址栏。
DurnHostContextProvider.install()
// 启动时更新检查：主源是飞书多维表格（版本号 / hashcode / 下载地址列由人工维护）。
// 只读一次、不下载、不安装；命中后写菜单提示并弹一条非交互提示。
runLaunchUpdateCheck()
// 用户明确开启过同步时，进程启动即恢复通道与剪贴板监听：
// 以前只有打开「设备与同步」设置页才启动，输入法进程一旦重启（版本更新 / 系统重启）
// 同步就静默失效，双向都不同步，而且界面没有任何提示。
// 延迟 2 秒避开首键的启动关键路径（剪贴板库打开与通道启动不阻塞输入）。
DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
    DurnSyncRuntime.startIfEnabled()
}
application.run()
_ = server

/// 同步执行一次真实更新检查（诊断用）：主源仍是飞书表，允许用环境变量
/// 模拟本地版本 / 哈希，验证「任一不同就提示」且不改动真实安装包或飞书表。
func runUpdateCheckForDiagnostics() -> DurnUpdateOutcome {
    var info = DurnBuildInfo.current
    if let override = ProcessInfo.processInfo.environment["DURN_DIAG_LOCAL_VERSION"], !override.isEmpty {
        info.version = override
    }
    if let override = ProcessInfo.processInfo.environment["DURN_DIAG_LOCAL_HASH"], !override.isEmpty {
        info.versionHash = override
    }
    var outcome: DurnUpdateOutcome = .failed("检查未完成")
    let semaphore = DispatchSemaphore(value: 0)
    DurnUpdateChecker().check(feedURLString: info.updateFeedURL, current: info) { result in
        outcome = result
        semaphore.signal()
    }
    if semaphore.wait(timeout: .now() + 15) == .timedOut {
        outcome = .failed("检查超时，15 秒内未返回")
    }
    return outcome
}

/// 启动检查只认飞书表；appcast 仅在飞书表不可用时由 DurnUpdateChecker 兜底。
/// 下载地址始终取自表里「下载地址」列，不在 app 内写死或拼接。
func runLaunchUpdateCheck() {
    let info = DurnBuildInfo.current
    DurnUpdateChecker().check(feedURLString: info.updateFeedURL, current: info) { outcome in
        switch outcome {
        case .upToDate:
            // 表里版本号与 hashcode 都与本地一致：清掉上一次的提示，菜单不再显示更新。
            DurnUpdateHintStore.clear()
        case .available(let release):
            guard let pkg = release.pkgDownload, !pkg.url.isEmpty else { return }
            DurnUpdateHintStore.save(DurnUpdateHint(
                version: release.version, buildNumber: release.buildNumber, pageURL: pkg.url))
            DispatchQueue.main.async {
                DurnNoticeCenter.shared.show(DurnNotice(
                    kind: .info,
                    title: "发现新版本 \(release.version)",
                    detail: "菜单「关于启椟 Durn → 更新至最新版本」打开表里的下载地址；需手动下载安装，不会静默更新。",
                    source: "update",
                    duration: 8))
            }
        case .unconfigured, .failed:
            // 飞书表读不到时保留上一次的提示，不凭空下结论。
            break
        }
    }
}
