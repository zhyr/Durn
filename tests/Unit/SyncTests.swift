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

    // 同步结果映射：失败必须 error，纯状态信息不能变成一次性通知。
    TestCase(name: "sync_notice_policy_maps_failure_to_error") {
        try expect(DurnSyncNoticePolicy.outcomeNotice(
            SyncOutcome(kind: .info, message: "收到配对请求")) == nil,
                   "纯状态信息不应走一次性提示")

        let failure = DurnSyncNoticePolicy.outcomeNotice(
            SyncOutcome(kind: .failure, message: "设备不在线"))
        try expectEqual(failure?.kind, .error)
        try expectEqual(failure?.title, "同步失败")
        try expectEqual(failure?.detail, "设备不在线")

        try expectEqual(DurnSyncNoticePolicy.outcomeNotice(
            SyncOutcome(kind: .success, message: "已合并 3 条记录"))?.kind, .success)

        let disconnected = DurnSyncNoticePolicy.disconnectedNotice(["局域网"])
        try expectEqual(disconnected?.kind, .warning)
        try expectEqual(disconnected?.title, "同步连接已断开")
        try expect(DurnSyncNoticePolicy.disconnectedNotice([]) == nil,
                   "没有断开通道时不得产生提示")
    }
])
