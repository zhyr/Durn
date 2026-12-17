import Foundation
import DurnInputService
import DurnPlugins
import DurnProtocol
import DurnSync

private func tempRoot() -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-sync-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func identity(_ root: URL) -> DeviceIdentityStore {
    DeviceIdentityStore(url: root.appendingPathComponent("identity.json"))
}

let syncSuite = TestSuite(name: "LocalSync", cases: [
    TestCase(name: "device_code_has_stable_format_and_digest") {
        let code = DeviceCode.generate(seed: "device-a")
        try expect(DeviceCode.isValid(code), "生成的串码必须符合 DURN-XXXX-XXXX 格式")
        try expectEqual(DeviceCode.digest(code), DeviceCode.digest(code.lowercased().replacingOccurrences(of: "-", with: "")),
                        "串码摘要必须忽略大小写与分隔符")
        try expect(DeviceCode.digest(code) != DeviceCode.digest(DeviceCode.generate(seed: "device-b")),
                   "不同设备的串码摘要必须不同")
        try expect(!DeviceCode.isValid("durn-short"), "非法串码必须被拒绝")
    },

    TestCase(name: "device_identity_persists_until_regenerated") {
        let root = tempRoot()
        let store = identity(root)
        let first = store.load()
        let again = DeviceIdentityStore(url: root.appendingPathComponent("identity.json")).load()
        try expectEqual(first.pairCode, again.pairCode, "串码必须持久化，不能每次启动都变")
        let regenerated = store.regenerate()
        try expect(regenerated.pairCode != first.pairCode, "重置后必须生成新串码")
        try expectEqual(regenerated.deviceID, first.deviceID, "重置串码不应改变设备 ID")
    },

    TestCase(name: "envelope_checksum_detects_tampering") {
        let record = SyncRecord(id: "r1", scope: .dictionary, content: "你好", deviceID: "dev-a")
        var envelope = SyncEnvelope(kind: .snapshot, deviceID: "dev-a", deviceName: "A",
                                    pairDigest: "digest", channel: .lan,
                                    scopes: [.dictionary], records: [record])
        try expect(envelope.isValid, "原始信封必须通过校验")
        let data = try JSONEncoder().encode(envelope)
        let decoded = try JSONDecoder().decode(SyncEnvelope.self, from: data)
        try expect(decoded.isValid, "JSON 往返后校验必须仍然成立")
        envelope.records = [SyncRecord(id: "r1", scope: .dictionary, content: "被篡改", deviceID: "dev-a")]
        try expect(!envelope.isValid, "篡改记录后校验必须失败")
    },

    TestCase(name: "merge_applies_clearly_newer_remote_record") {
        let local = SyncRecord(id: "r1", scope: .phrases, content: "旧内容", updatedAt: 100, deviceID: "a")
        let remote = SyncRecord(id: "r1", scope: .phrases, content: "新内容", updatedAt: 200, deviceID: "b")
        let result = SyncMerge.merge(local: [local], remote: [remote])
        try expectEqual(result.merged.count, 1)
        try expectEqual(result.merged.first?.content, "新内容")
        try expectEqual(result.appliedRemote, 1)
        try expect(result.conflicts.isEmpty, "明显更新的远端记录不应判为冲突")
    },

    TestCase(name: "merge_keeps_both_sides_on_concurrent_edit") {
        let local = SyncRecord(id: "r1", scope: .prompts, content: "本机修改", updatedAt: 100, deviceID: "a")
        let remote = SyncRecord(id: "r1", scope: .prompts, content: "对端修改", updatedAt: 100.2, deviceID: "b")
        let result = SyncMerge.merge(local: [local], remote: [remote])
        try expectEqual(result.conflicts.count, 1, "同一时间窗口内的并发修改必须判定冲突")
        try expectEqual(result.merged.count, 2, "冲突时必须保留两份，不能静默覆盖")
        try expect(result.merged.contains { $0.content == "本机修改" }, "本地版本必须保留")
        try expect(result.merged.contains { $0.content == "对端修改" }, "远端版本必须保留")
    },

    TestCase(name: "merge_respects_newer_tombstone") {
        let local = SyncRecord(id: "r1", scope: .dictionary, content: "词条", updatedAt: 100, deviceID: "a")
        let remote = SyncRecord(id: "r1", scope: .dictionary, content: "", updatedAt: 200,
                                deviceID: "b", deleted: true)
        let result = SyncMerge.merge(local: [local], remote: [remote])
        try expectEqual(result.merged.first?.deleted, true, "较新的删除标记必须生效")
    },

    TestCase(name: "sync_store_state_records_and_audit_persist") {
        let root = tempRoot()
        let store = SyncStore(root: root)
        try expectEqual(store.state().enabled, false, "同步必须默认关闭")
        store.updateState { state in
            state.enabled = true
            state.scopes = [.dictionary, .preferences]
        }
        let reloaded = SyncStore(root: root)
        try expectEqual(reloaded.state().enabled, true)
        try expectEqual(reloaded.state().scopes, Set([.dictionary, .preferences]))

        let record = SyncRecord(id: "r1", scope: .dictionary, content: "你好", deviceID: "dev-a")
        store.ingest([record])
        try expectEqual(reloaded.export(scopes: [.dictionary]).count, 1)
        try expect(reloaded.export(scopes: [.phrases]).isEmpty, "未勾选范围不得导出")

        let result = store.apply(remote: [SyncRecord(id: "r2", scope: .dictionary,
                                                    content: "世界", deviceID: "dev-b")],
                                 peerName: "B", channel: .lan, confirmed: true)
        try expectEqual(result.appliedRemote, 1)
        try expectEqual(reloaded.records().count, 2)
        try expectEqual(reloaded.audit(limit: 10).count, 1, "同步必须写入审计日志")
    },

    TestCase(name: "plugin_registry_reflects_delivered_plugins") {
        let suite = "com.durn.tests.plugins.\(UUID().uuidString)"
        let registry = DurnPluginRegistry(store: DurnSettingsStore(suiteName: suite))
        let store = DurnSettingsStore(suiteName: suite)
        try expect(registry.isEnabled("phraseLibrary"), "常用语插件默认启用")
        try expect(registry.isEnabled("promptLibrary"), "Prompt 插件默认启用")
        // 用户要求：不再保留「规划中」占位，所有列出的插件都必须已交付。
        try expect(!DurnBuiltInPlugins.all.contains { $0.availability == .planned },
                   "不允许残留规划中插件")

        registry.setEnabled("aiAssistant", true)
        try expect(registry.isEnabled("aiAssistant"), "已交付插件必须可以打开")
        registry.setEnabled("phraseLibrary", false)
        try expect(!registry.isEnabled("phraseLibrary"), "已可用插件必须可以关闭")
        store.reset()
    },

    TestCase(name: "disabled_plugin_removes_only_its_providers") {
        let suite = "com.durn.tests.plugins.\(UUID().uuidString)"
        let registry = DurnPluginRegistry(store: DurnSettingsStore(suiteName: suite))
        let store = DurnSettingsStore(suiteName: suite)
        var settings = DurnSettings.default
        settings.enabledProviders["phrase.personal"] = true
        settings.enabledProviders["prompt.library"] = true
        settings.enabledProviders["pinyin.fallback"] = true
        settings.enabledProviders["rime"] = true
        let baseline = registry.enabledProviderIDs(from: settings)
        try expect(baseline.contains("phrase.personal"), "启用插件时其 Provider 必须参与召回")

        registry.setEnabled("phraseLibrary", false)
        let filtered = registry.enabledProviderIDs(from: settings)
        try expect(!filtered.contains("phrase.personal"), "关闭插件后其 Provider 必须退出召回")
        try expect(filtered.contains("prompt.library"), "其它插件的 Provider 不受影响")
        try expect(filtered.contains("rime") && filtered.contains("pinyin.fallback"),
                   "基础输入引擎永远不能被插件开关关闭")
        store.reset()
    },

    TestCase(name: "every_plugin_declares_permission_and_entry") {
        for descriptor in DurnBuiltInPlugins.all {
            try expect(!descriptor.name.isEmpty && !descriptor.entryHint.isEmpty,
                       "\(descriptor.id) 必须声明名称与入口")
            if descriptor.availability == .planned {
                try expect(!descriptor.defaultEnabled, "规划中能力不得默认启用：\(descriptor.id)")
            }
            if descriptor.permission == .microphone || descriptor.permission == .clipboardRead {
                try expect(descriptor.availability != .available,
                           "涉及隐私权限的插件必须标注需授权或规划中：\(descriptor.id)")
            }
        }
    },

    TestCase(name: "candidate_panel_window_configuration_is_safe") {
        // P0 回归：hidesOnDeactivate=true 会让输入法进程的候选窗永不映射。
        try expect(DurnPanelDiagnostics.windowConfigurationIsSafe,
                   "候选面板不得设置 hidesOnDeactivate")
    },

    // 连接断开必须是「边沿」：首次观察、主动停止、关闭同步、主动关闭通道都不能误报。
    TestCase(name: "sync_health_flags_disconnect_only_on_real_edge") {
        let running = SyncHealthSnapshot(enabled: true, lanRequested: true,
                                         bluetoothRequested: true, lanRunning: true,
                                         bluetoothRunning: true, stoppedByUser: false)
        var stopped = running
        stopped.lanRunning = false
        stopped.bluetoothRunning = false

        try expect(SyncHealth.disconnectedChannels(previous: nil, current: stopped).isEmpty,
                   "首次观察不是断开")
        try expect(SyncHealth.disconnectedChannels(previous: running, current: running).isEmpty,
                   "通道仍在运行不能算断开")
        try expectEqual(SyncHealth.disconnectedChannels(previous: running, current: stopped),
                        ["局域网", "蓝牙"], "运行中的通道同时停止必须全部报出")

        var userStopped = stopped
        userStopped.stoppedByUser = true
        try expect(SyncHealth.disconnectedChannels(previous: running, current: userStopped).isEmpty,
                   "用户主动停止同步不应弹断开提示")

        var disabled = stopped
        disabled.enabled = false
        try expect(SyncHealth.disconnectedChannels(previous: running, current: disabled).isEmpty,
                   "关闭同步总开关不应弹断开提示")

        var lanDisabled = stopped
        lanDisabled.lanRequested = false
        try expectEqual(SyncHealth.disconnectedChannels(previous: running, current: lanDisabled),
                        ["蓝牙"], "主动关闭局域网后只应报蓝牙断开")
    },

    // 监听体检必须读真实链路状态：SO_ACCEPTCONN 在 Darwin 上不受支持（ENOPROTOOPT），
    // 旧实现因此永远判「不健康」，每 15 秒重建监听并弹一条「已自动重建」。
    TestCase(name: "lan_transport_reports_real_listen_health") {
        let transport = LANTransport(identity: DeviceIdentity())
        transport.start()
        try expect(transport.isRunning, "局域网通道必须真的进入监听")
        try expect(transport.boundPort > 0, "监听端口必须真实绑定")
        try expect(transport.isListeningHealthy, "监听中的 socket 必须判定为健康")

        transport.simulateListenerDeathForDiagnostics()
        try expect(!transport.isListeningHealthy, "socket 失效后必须判定为不健康")

        transport.stop()
        transport.start()
        try expect(transport.isListeningHealthy, "自愈重启后必须重新判定为健康")
        transport.stop()
        try expect(!transport.isListeningHealthy, "停止后不得再报告健康")
    },

    // 自愈只是后台状态：留在设置页状态栏与审计里，任何同步结果都不弹桌面提示。
    TestCase(name: "sync_recovery_is_silent_unless_still_broken") {
        let recovered = LocalSyncCoordinator.recoveryOutcome(
            reason: "局域网监听已失效，已自动重建", recovered: true)
        try expectEqual(recovered, "局域网监听已失效，已自动重建")
        try expect(DurnSyncNoticePolicy.outcomeNotice(
            SyncOutcome(kind: .info, message: recovered)) == nil,
                   "自愈成功不得产生一次性提示")

        let broken = LocalSyncCoordinator.recoveryOutcome(
            reason: "局域网监听已失效，已自动重建", recovered: false)
        try expectEqual(broken, "局域网监听已失效，已自动重建，但通道仍不可用")
        try expect(DurnSyncNoticePolicy.outcomeNotice(
            SyncOutcome(kind: .failure, message: broken)) == nil,
                   "重建后仍不可用也只进状态栏与审计，不再弹桌面提示")
    },

    // 口径：任何同步结果（info / success / warning / failure）都不进桌面一次性提示队列，
    // 状态与最近原因只在「设备与同步」页展示。只有「通道意外断开」这一边沿提示保留。
    TestCase(name: "sync_outcomes_never_enter_desktop_notice_queue") {
        for kind in [SyncOutcome.Kind.info, .success, .warning, .failure] {
            try expect(DurnSyncNoticePolicy.outcomeNotice(
                SyncOutcome(kind: kind, message: "同步结果")) == nil,
                       "\(kind) 结果不得产生桌面提示")
        }
        try expect(DurnSyncNoticePolicy.outcomeNotice(
            SyncOutcome(kind: .failure, message: "samsung SM-F926U1 的剪贴板内容未送达")) == nil,
                   "手动发送失败同样不弹桌面提示，改在「设备与同步」页展示")

        let disconnected = DurnSyncNoticePolicy.disconnectedNotice(["局域网"])
        try expectEqual(disconnected?.kind, .warning)
        try expectEqual(disconnected?.title, "同步连接已断开")
        try expect(DurnSyncNoticePolicy.disconnectedNotice([]) == nil,
                   "没有断开通道时不得产生提示")
    },

    // Task 6 / TR-6.1：新增 recorder scope 必须可用、可编解码，并进入默认同步范围。
    TestCase(name: "recorder_scope_is_known_and_codable") {
        try expect(SyncScope.allCases.contains(.recorder), "SyncScope 必须包含 recorder")
        try expectEqual(SyncScope.recorder.rawValue, "recorder")
        try expectEqual(SyncScope.recorder.displayName, "录音笔记")
        let data = try JSONEncoder().encode([SyncScope.recorder])
        let decoded = try JSONDecoder().decode([SyncScope].self, from: data)
        try expectEqual(decoded, [.recorder])
        try expect(SyncState.default.scopes.contains(.recorder),
                   "新安装默认同步范围必须包含录音笔记")
    },

    // Task 6 / TR-6.2：接入一条 .recorder 同步记录 → DurnRecorderStore 必须出现该笔记，
    // 转写文本落地、来源设备被标注。
    TestCase(name: "recorder_bridge_materializes_incoming_record") {
        let root = tempRoot()
        let store = DurnRecorderStore(rootURL: root)
        try expect(store.load().isEmpty, "初始存储应为空")

        let note = DurnRecorderNote(id: "n1", title: "手机会议", createdAt: 1000,
                                    duration: 42, transcript: "这是手机转写的文本",
                                    asrStatus: "onDevice")
        let outgoing = DurnRecorderSyncBridge.records(from: [note], deviceID: "phone-1")
        try expectEqual(outgoing.count, 1)
        try expectEqual(outgoing.first?.scope, .recorder)

        // 模拟对端（手机）发来的记录：content 是 note JSON。
        let incoming = outgoing.map { SyncRecord(id: $0.id, scope: $0.scope, content: $0.content,
                                                 updatedAt: $0.updatedAt, deviceID: "phone-1") }
        let landed = DurnRecorderSyncBridge.apply(records: incoming, to: store)
        try expectEqual(landed.count, 1, "接入后 DurnRecorderStore 必须出现该笔记")

        let loaded = store.load()
        try expectEqual(loaded.first?.id, "n1")
        try expectEqual(loaded.first?.transcript, "这是手机转写的文本", "转写文本必须落地")
        try expectEqual(loaded.first?.sourceDeviceID, "phone-1", "必须标注来源设备")
        try expect(loaded.first?.subtitle.contains("来自他端") == true,
                   "副标题必须标注来自他端")

        // 幂等：再次 apply 同一记录不应产生重复。
        _ = DurnRecorderSyncBridge.apply(records: incoming, to: store)
        try expectEqual(store.load().count, 1, "重复接入同一条记录不得产生重复")
    },

    // Task 6 / TR-6.3：信封 scopes 出现本端不认识的未来 scope 时，过滤而非抛异常/崩溃，
    // 已知 scope 与校验仍成立。
    TestCase(name: "envelope_filters_unknown_scope_without_crashing") {
        let record = SyncRecord(id: "r1", scope: .recorder, content: "x", deviceID: "dev-a")
        let envelope = SyncEnvelope(kind: .snapshot, deviceID: "dev-a", deviceName: "A",
                                    pairDigest: "d", channel: .lan,
                                    scopes: [.recorder], records: [record])
        let data = try JSONEncoder().encode(envelope)
        guard var json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "信封必须能解析为字典"])
        }
        json["scopes"] = ["recorder", "futureScope"]
        let mutated = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(SyncEnvelope.self, from: mutated)
        try expect(!decoded.scopes.contains(where: { $0.rawValue == "futureScope" }),
                   "未知 scope 必须被过滤，不能进入 scopes")
        try expect(decoded.scopes.contains(.recorder), "已知 scope 必须保留")
        try expect(decoded.isValid, "过滤未知 scope 后校验仍应成立")
    },

    // Task 3 / TR-3.3：桌面端收到手机侧未知 Android 型号标识时（手机 hardwareModel = Build.MODEL，
    // 如 "SM-F926U1"），DeviceModel 必须返回非空通用展示且不崩溃。
    TestCase(name: "device_model_unknown_android_identifier_falls_back_without_crashing") {
        let unknown = "SM-F926U1"
        let resolved = DeviceModel.resolve(identifier: unknown)
        try expect(!resolved.displayName.isEmpty, "未知型号 displayName 不得为空")
        try expectEqual(resolved.marketingName, unknown, "未知型号应回退展示原始标识")

        // 模拟来自手机的信封：deviceModel 为未知 Android 标识，展示名必须可用且不崩溃。
        let record = SyncRecord(id: "r1", scope: .recorder, content: "x", deviceID: "phone-1")
        let envelope = SyncEnvelope(kind: .snapshot, deviceID: "phone-1",
                                    deviceName: "samsung SM-F926U1", deviceModel: unknown,
                                    pairDigest: "d", channel: .lan,
                                    scopes: [.recorder], records: [record])
        let display = envelope.remoteModelDisplay ?? ""
        try expect(!display.isEmpty, "信封对未知 deviceModel 的展示名不得为空，亦不得崩溃")
    },

    TestCase(name: "sync_state_defaults_to_trusted_silent_sync") {
        let state = SyncState.default
        try expect(state.autoSync, "已配对设备应默认自动同步")
        try expect(!state.requireReceiveConfirmation,
                   "逐次接收确认应默认关闭，配对本身即一次性授权")
        try expect(state.syncCursors.isEmpty, "首次同步不应有增量游标")
    },

    TestCase(name: "sync_fingerprint_changes_on_content_time_or_tombstone") {
        let base = SyncRecord(id: "r1", scope: .phrases, content: "旧", updatedAt: 100,
                              deviceID: "phone")
        try expectEqual(base.fingerprint, base.fingerprint)
        try expect(base.fingerprint != SyncRecord(id: "r1", scope: .phrases, content: "新",
                                                   updatedAt: 100, deviceID: "phone").fingerprint,
                   "内容变化必须改变指纹")
        try expect(base.fingerprint != SyncRecord(id: "r1", scope: .phrases, content: "旧",
                                                   updatedAt: 101, deviceID: "phone").fingerprint,
                   "更新时间变化必须改变指纹")
        try expect(base.fingerprint != SyncRecord(id: "r1", scope: .phrases, content: "旧",
                                                   updatedAt: 100, deviceID: "phone",
                                                   deleted: true).fingerprint,
                   "墓碑必须产生新指纹")
    },

    TestCase(name: "sync_delta_plan_only_sends_changes_and_respects_page_cap") {
        let a = SyncRecord(id: "a", scope: .phrases, content: "A", updatedAt: 100, deviceID: "p")
        let b = SyncRecord(id: "b", scope: .phrases, content: "B", updatedAt: 100, deviceID: "p")
        let c = SyncRecord(id: "c", scope: .phrases, content: "C", updatedAt: 100, deviceID: "p")
        var cursor: [String: String] = [:]
        let first = SyncDeltaPlanner.plan(local: [a, b, c], cursor: cursor)
        try expect(first.isFull, "无游标时首次必须全量")
        SyncDeltaPlanner.advance(cursor: &cursor, records: first.records)

        let changedB = SyncRecord(id: "b", scope: .phrases, content: "B2", updatedAt: 200, deviceID: "p")
        let tombstoneC = SyncRecord(id: "c", scope: .phrases, content: "", updatedAt: 300,
                                    deviceID: "p", deleted: true)
        let freshD = SyncRecord(id: "d", scope: .phrases, content: "D", updatedAt: 400, deviceID: "p")
        let delta = SyncDeltaPlanner.plan(local: [a, changedB, tombstoneC, freshD], cursor: cursor)
        try expect(!delta.isFull, "已有游标时走增量")
        try expectEqual(delta.records.map(\.id), ["b", "c", "d"], "只发变更、墓碑与新增")
        try expect(delta.records.first { $0.id == "c" }?.deleted == true, "删除必须通过墓碑同步")

        SyncDeltaPlanner.advance(cursor: &cursor, records: delta.records)
        let idle = SyncDeltaPlanner.plan(local: [a, changedB, tombstoneC, freshD], cursor: cursor)
        try expect(idle.isEmpty, "没有变化时不得再次推送同一批数据")

        let many = (1...450).map {
            SyncRecord(id: "r\($0)", scope: .dictionary, content: "x", updatedAt: 1, deviceID: "p")
        }
        let paged = SyncDeltaPlanner.plan(local: many, cursor: [:], maxPerPage: 200)
        try expectEqual(paged.pages.map(\.count), [200, 200, 50], "单页必须有数量上限")
    },

    TestCase(name: "sync_state_round_trip_keeps_incremental_cursor") {
        var state = SyncState.default
        state.syncCursors["phone-1"] = ["r1": "fingerprint"]
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(SyncState.self, from: data)
        try expectEqual(decoded.syncCursors["phone-1"]?["r1"] ?? "", "fingerprint")
    },

    // MARK: - 剪贴板待投递队列

    TestCase(name: "outbox_chunks_large_text_without_breaking_characters") {
        let text = String(repeating: "启椟ab图片", count: 2_000)
        let chunks = SyncOutboxPolicy.textChunks(text, maxBytes: 64)
        try expect(chunks.count > 1, "超过上限必须分块")
        try expectEqual(chunks.joined(), text, "分块拼接必须与原文完全一致")
        try expect(chunks.allSatisfy { $0.utf8.count <= 64 }, "每块都必须控制在字节上限内")
    },

    TestCase(name: "outbox_prune_drops_only_finished_entries") {
        var delivered = SyncOutboxEntry(deviceID: "d", deviceName: "D", kind: .text, text: "x")
        delivered.state = .delivered
        delivered.lastSentAt = 0
        var pending = SyncOutboxEntry(deviceID: "d", deviceName: "D", kind: .text, text: "y")
        pending.state = .pending
        let pruned = SyncOutboxPolicy.prune([delivered, pending],
                                            now: SyncOutboxPolicy.keepFinishedFor + 10)
        try expectEqual(pruned.count, 1, "只清理已完成条目")
        try expectEqual(pruned.first?.state, .pending, "未完成条目必须保留，待重连补发")
    },

    TestCase(name: "clipboard_queues_when_peer_offline_and_persists") {
        let root = tempRoot()
        let store = SyncStore(root: root)
        let coordinator = LocalSyncCoordinator(
            identityStore: identity(root), store: store,
            airTransferCodes: DurnAirTransferCodeStore(url: root.appendingPathComponent("air.json")))
        store.updateState { state in
            state.enabled = true
            state.clipboardHistoryAutoSync = true
            state.pairedDevices = [PairedDevice(
                deviceID: "peer-1", name: "手机", pairDigest: "digest",
                lastSeen: 0, trusted: true, model: "Phone", securityKey: Data("shared-key".utf8).base64EncodedString())]
        }
        coordinator.sendText("断网时复制的内容", note: LocalSyncCoordinator.clipboardAutoSyncNote)

        let status = coordinator.clipboardSyncStatus()
        try expectEqual(status.queued, 1, "对端不在线也必须入队，不能静默丢弃")
        try expectEqual(status.delivered, 0, "没有回执就不能算送达")
        let persisted = store.outbox()
        try expectEqual(persisted.count, 1, "待发内容必须落盘，进程重启后仍能补发")
        try expect(persisted.first?.lastError.contains("等待重连后补发") == true,
                   "待发条目必须带明确原因：\(persisted.first?.lastError ?? "nil")")
    },

    TestCase(name: "clipboard_counts_delivery_only_after_receipt") {
        let root = tempRoot()
        let store = SyncStore(root: root)
        let coordinator = LocalSyncCoordinator(
            identityStore: identity(root), store: store,
            airTransferCodes: DurnAirTransferCodeStore(url: root.appendingPathComponent("air.json")))
        store.updateState { state in
            state.enabled = true
            state.clipboardHistoryAutoSync = true
            state.pairedDevices = [PairedDevice(
                deviceID: "peer-1", name: "手机", pairDigest: "digest",
                lastSeen: 0, trusted: true, model: "Phone", securityKey: Data("shared-key".utf8).base64EncodedString())]
        }
        coordinator.sendText("需要回执确认的内容", note: LocalSyncCoordinator.clipboardAutoSyncNote)
        guard let entry = store.outbox().first else {
            throw AssertionFailure(message: "入队失败", file: #file, line: #line)
        }

        // 只写出帧不算送达：此时仍未产生「已送达」计数。
        try expectEqual(coordinator.clipboardSyncStatus().delivered, 0)

        let accept = PairSecurity.authenticate(SyncEnvelope(
            kind: .transferAccept, deviceID: "peer-1", deviceName: "手机",
            pairDigest: "digest", channel: .lan, note: "ack:\(entry.id)"),
            securityKey: Data("shared-key".utf8).base64EncodedString())
        coordinator.lanTransport(LANTransport(identity: identity(root).load()),
                                 didReceive: accept, fromDeviceID: "peer-1", endpoint: nil)
        try expectEqual(coordinator.clipboardSyncStatus().delivered, 1, "收到回执才算真正送达")
        try expectEqual(store.outbox().first?.state, .delivered)
    },

    TestCase(name: "sync_runtime_starts_only_when_user_enabled_it") {
        let root = tempRoot()
        let store = SyncStore(root: root)
        let coordinator = LocalSyncCoordinator(
            identityStore: identity(root), store: store,
            airTransferCodes: DurnAirTransferCodeStore(url: root.appendingPathComponent("air.json")))
        store.updateState { state in
            state.enabled = false
            state.lanEnabled = true
            state.bluetoothEnabled = false
        }
        try expect(!DurnSyncRuntime.startIfEnabled(coordinator),
                   "未启用同步时，进程启动不得偷偷开网络通道")
        store.updateState { $0.enabled = true }
        try expect(DurnSyncRuntime.startIfEnabled(coordinator),
                   "用户明确开启过同步时，进程重启必须自愈（否则重启后双向静默失效）")
        try expect(coordinator.lanListenPortForDiagnostics > 0,
                   "自愈后必须有真实 TCP 监听端口，否则接收方向必然失效")
        coordinator.stop()
    },

    TestCase(name: "clipboard_is_not_queued_after_sync_stopped") {
        let root = tempRoot()
        let store = SyncStore(root: root)
        let coordinator = LocalSyncCoordinator(
            identityStore: identity(root), store: store,
            airTransferCodes: DurnAirTransferCodeStore(url: root.appendingPathComponent("air.json")))
        store.updateState { state in
            state.enabled = false
            state.clipboardHistoryAutoSync = true
            state.pairedDevices = [PairedDevice(
                deviceID: "peer-1", name: "手机", pairDigest: "digest",
                lastSeen: 0, trusted: true, model: "Phone",
                securityKey: Data("shared-key".utf8).base64EncodedString())]
        }
        coordinator.sendText("停止同步后复制的内容", note: LocalSyncCoordinator.clipboardAutoSyncNote)
        try expectEqual(store.outbox().count, 0,
                        "用户已停止同步时不应入队，否则每次复制都记一条注定失败的记录")
    },

    TestCase(name: "received_auto_clipboard_is_attributed_to_sender") {
        let root = tempRoot()
        let store = SyncStore(root: root)
        let coordinator = LocalSyncCoordinator(
            identityStore: identity(root), store: store,
            airTransferCodes: DurnAirTransferCodeStore(url: root.appendingPathComponent("air.json")))
        store.updateState { state in
            state.clipboardHistoryAutoSync = true
            state.pairedDevices = [PairedDevice(
                deviceID: "peer-1", name: "手机", pairDigest: "digest",
                lastSeen: 0, trusted: true, model: "Phone", securityKey: Data("shared-key".utf8).base64EncodedString())]
        }
        let request = PairSecurity.authenticate(SyncEnvelope(
            kind: .transferRequest, deviceID: "peer-1", deviceName: "手机",
            pairDigest: "digest", channel: .lan, scopes: [.clipboard],
            records: [SyncRecord(id: "r1", scope: .clipboard, content: "来自手机",
                                 deviceID: "peer-1")],
            note: LocalSyncCoordinator.clipboardAutoSyncNote),
            securityKey: Data("shared-key".utf8).base64EncodedString())
        coordinator.lanTransport(LANTransport(identity: identity(root).load()),
                                 didReceive: request, fromDeviceID: "peer-1", endpoint: nil)
        try expect(coordinator.lastMessage.contains("已静默接收"), "自动同步不能弹逐次确认：\(coordinator.lastMessage)")
        let record = store.records().first { $0.content == "来自手机" }
        try expect(record != nil, "内容必须入库")
        try expectEqual(record?.deviceID, "peer-1",
                        "记录必须归属来源设备，否则会被当成新数据回传对端")
    },

    // 口径：同步失败（无论自动还是手动发送）都不进桌面提示队列，只更新状态栏与审计。
    TestCase(name: "sync_failure_is_status_only_not_a_desktop_notice") {
        try expect(DurnSyncNoticePolicy.outcomeNotice(SyncOutcome(
            kind: .failure,
            message: "手机 的剪贴板内容未送达：超过 15 分钟未送达")) == nil,
                   "设备离线 / 内容过期的失败不得弹桌面提示")

        try expect(DurnSyncNoticePolicy.outcomeNotice(SyncOutcome(
            kind: .failure, message: "目标设备不在线或未配对，未发送")) == nil,
                   "手动发送失败同样不走桌面提示，改在「设备与同步」页展示")
    },

    // 队列收敛：过期条目只判失败一次，失败原因进状态栏与审计，不产生桌面通知。
    TestCase(name: "expired_outbox_entry_fails_once_and_stays_silent") {
        let root = tempRoot()
        let store = SyncStore(root: root)
        store.updateState { state in
            state.enabled = true
            state.clipboardHistoryAutoSync = true
            state.pairedDevices = [PairedDevice(
                deviceID: "peer-1", name: "samsung SM-F926U1", pairDigest: "digest",
                lastSeen: 0, trusted: true, model: "Phone",
                securityKey: Data("shared-key".utf8).base64EncodedString())]
        }
        let now = Date().timeIntervalSince1970
        store.saveOutbox([SyncOutboxEntry(
            deviceID: "peer-1", deviceName: "samsung SM-F926U1", kind: .text,
            text: "过期内容", createdAt: now - 1000, expiresAt: now - 1,
            nextAttemptAt: now - 1000)])
        let coordinator = LocalSyncCoordinator(
            identityStore: identity(root), store: store,
            airTransferCodes: DurnAirTransferCodeStore(url: root.appendingPathComponent("air.json")))

        coordinator.flushClipboardOutboxNow()
        let failedEntry = store.outbox().first
        try expectEqual(failedEntry?.state, .failed, "过期未送达必须明确判失败")
        try expect(failedEntry?.lastError.contains("未送达") == true,
                   "失败原因必须写清楚：\(failedEntry?.lastError ?? "nil")")
        try expectEqual(failedEntry?.attempts, 0, "设备不在线不能计入真实重试次数")

        try expectEqual(coordinator.lastOutcome.kind, .failure, "失败必须写进真实 outcome 供状态栏展示")
        try expect(DurnSyncNoticePolicy.outcomeNotice(coordinator.lastOutcome) == nil,
                   "同步失败不得产生桌面提示")
        try expect(coordinator.lastMessage.contains("未送达"),
                   "状态栏必须如实反映失败原因：\(coordinator.lastMessage)")
        try expectEqual(coordinator.clipboardSyncStatus().failed, 1, "状态栏必须显示当前失败条数")

        let auditAfterFirst = store.audit(limit: 50).filter { $0.peerName == "samsung SM-F926U1" }
        try expectEqual(auditAfterFirst.count, 1, "失败必须写一条审计")
        try expectEqual(auditAfterFirst.first?.confirmed, false)

        // 再推进两次：同一条不能再被判失败、不能重复写审计、不能重复提示。
        let revision = coordinator.outcomeRevision
        coordinator.flushClipboardOutboxNow()
        coordinator.flushClipboardOutboxNow()
        try expectEqual(coordinator.outcomeRevision, revision, "同一条失败不得再次上报")
        try expectEqual(store.audit(limit: 50).filter { $0.peerName == "samsung SM-F926U1" }.count, 1,
                        "同一条失败不得重复写审计")
        try expectEqual(store.outbox().first?.state, .failed)
    },

    // 所有条目都结束后（只剩失败/已送达），清理仍必须发生，outbox.json 不能无限堆积。
    TestCase(name: "finished_outbox_entries_are_pruned_without_new_copy") {
        let root = tempRoot()
        let store = SyncStore(root: root)
        store.updateState { $0.enabled = true }
        var failed = SyncOutboxEntry(deviceID: "peer-1", deviceName: "手机", kind: .text, text: "旧内容")
        failed.state = .failed
        failed.lastError = "超过 15 分钟未送达"
        failed.lastSentAt = Date().timeIntervalSince1970 - SyncOutboxPolicy.keepFinishedFor - 10
        store.saveOutbox([failed])
        let coordinator = LocalSyncCoordinator(
            identityStore: identity(root), store: store,
            airTransferCodes: DurnAirTransferCodeStore(url: root.appendingPathComponent("air.json")))

        coordinator.flushClipboardOutboxNow()
        try expect(store.outbox().isEmpty,
                   "没有新内容入队时，过期失败条目也必须被清理，否则队列只增不减")
        try expectEqual(coordinator.clipboardSyncStatus().failed, 0, "清理后失败条数必须收敛为 0")
    }
])
