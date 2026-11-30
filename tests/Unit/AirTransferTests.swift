import AppKit
import Foundation
import DurnInputService
import DurnPlugins
import DurnProtocol
import DurnSession
import DurnSync

private func airTempRoot() -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-air-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func isolatedCodeStore(_ root: URL) -> DurnAirTransferCodeStore {
    DurnAirTransferCodeStore(url: root.appendingPathComponent("air-transfer-code.json"))
}

private func isolatedCoordinator(_ root: URL, codes: DurnAirTransferCodeStore? = nil)
    -> LocalSyncCoordinator {
    LocalSyncCoordinator(
        identityStore: DeviceIdentityStore(url: root.appendingPathComponent("identity.json")),
        store: SyncStore(root: root),
        airTransferCodes: codes ?? isolatedCodeStore(root))
}

let directionalKeySuite = TestSuite(name: "DirectionalKeys", cases: [
    TestCase(name: "minus_equals_equal_up_down_only_in_candidate_selection") {
        try expectEqual(KeyEventMapper.directionalKey(for: 27, characters: "-"), "up",
                        "选词态 - 必须等价于 ↑")
        try expectEqual(KeyEventMapper.directionalKey(for: 24, characters: "="), "down",
                        "选词态 = 必须等价于 ↓")
        try expectEqual(KeyEventMapper.directionalKey(for: 27, characters: "_"), nil,
                        "Shift+- 是下划线，不能当方向键")
        try expectEqual(KeyEventMapper.directionalKey(for: 24, characters: "+"), nil,
                        "Shift+= 是加号，不能当方向键")
        try expectEqual(KeyEventMapper.directionalKey(for: 27, characters: "-",
                                                     modifiers: [.option]), nil,
                        "带 Option 的组合键不能劫持为方向键")

        try expectEqual(KeyEventMapper.keyInput(
            keyCode: 27, charactersIgnoringModifiers: "-", characters: "-",
            candidateSelectionActive: true)?.key, "up",
                        "候选窗可见时 keyCode 27 应覆盖 prevpage 语义")
        try expectEqual(KeyEventMapper.keyInput(
            keyCode: 24, charactersIgnoringModifiers: "=", characters: "=",
            candidateSelectionActive: true)?.key, "down")
        try expectEqual(KeyEventMapper.keyInput(
            keyCode: 27, charactersIgnoringModifiers: "-", characters: "-",
            candidateSelectionActive: false)?.key, "prevpage",
                        "非选词态保持旧分页语义")
    },

    TestCase(name: "full_controller_route_maps_minus_equals_without_swallowing_literal_punctuation") {
        func route(_ keyCode: UInt16, _ chars: String?, composition: String,
                   candidates: Int, visible: Bool) -> String? {
            DurnInputController.keyInput(for: DurnKeyEventSnapshot(
                keyCode: keyCode, characters: chars,
                charactersIgnoringModifiers: chars,
                composition: composition, candidateCount: candidates,
                panelVisible: visible))?.key
        }
        // 最容易被旧「标点优先」分支吃掉的场景：组合串非空 + 候选窗可见。
        try expectEqual(route(27, "-", composition: "nihao", candidates: 7, visible: true), "up",
                        "选词态 - 必须真的走到 ↑，不能被当标点上屏")
        try expectEqual(route(24, "=", composition: "nihao", candidates: 7, visible: true), "down",
                        "选词态 = 必须真的走到 ↓")
        // 无候选 / 面板隐藏：连字符、等号必须仍是字面标点。
        try expectEqual(route(27, "-", composition: "my", candidates: 0, visible: false), "-",
                        "普通输入里的连字符不能被吞掉")
        try expectEqual(route(24, "=", composition: "a", candidates: 0, visible: false), "=",
                        "普通输入里的等号不能被吞掉")
        try expectEqual(route(27, "-", composition: "nihao", candidates: 7, visible: false), "-",
                        "面板已隐藏时不能劫持方向键")
        // Shift+- 产生的是下划线，不是方向键。
        try expectEqual(route(27, "_", composition: "nihao", candidates: 7, visible: true), "_",
                        "Shift+- 必须仍按真实字符处理")
        // PageUp / PageDown 继续承担真正的翻页。
        try expectEqual(route(116, nil, composition: "nihao", candidates: 7, visible: true), "pageup")
        try expectEqual(route(121, nil, composition: "nihao", candidates: 7, visible: true), "pagedown")
    },

    TestCase(name: "selection_predicate_requires_candidates_and_visible_panel") {
        try expect(DurnInputController.candidateSelectionActive(candidateCount: 7, panelVisible: true),
                   "有候选且面板可见才是选词态")
        try expect(!DurnInputController.candidateSelectionActive(candidateCount: 0, panelVisible: true),
                   "候选池为空不能劫持 -/=")
        try expect(!DurnInputController.candidateSelectionActive(candidateCount: 7, panelVisible: false),
                   "面板隐藏不能劫持 -/=")
    },

    TestCase(name: "session_layer_keeps_hyphen_as_punctuation") {
        // 关键回归：事件层改语义，绝不能把会话层的连字符改成上移。
        try expect(KeyInput(key: "-").isPunctuation, "连字符在会话层仍是标点")
        let session = InputSession()
        for character in "my" { _ = session.handle(KeyInput(key: String(character))) }
        try expectEqual(session.handle(KeyInput(key: "-")).committedText, "my-",
                        "my-file.md 这类输入必须继续按标点分段提交")
        let up = InputSession().handle(KeyInput(key: "up"))
        try expectEqual(up.committedText, nil, "空闲态方向键绝不能上屏任何文字")
    },

    TestCase(name: "move_selection_up_and_down_is_still_the_real_target") {
        let session = InputSession()
        for character in "nihao" { _ = session.handle(KeyInput(key: String(character))) }
        try expect(!session.candidates.isEmpty, "nihao 必须产生候选，否则本用例没有意义")
        let before = session.selectedIndex
        _ = session.handle(KeyInput(key: "down"))
        let afterDown = session.selectedIndex
        try expect(afterDown >= before, "down 应把选中项向后移动")
        _ = session.handle(KeyInput(key: "up"))
        try expect(session.selectedIndex <= afterDown, "up 应把选中项向前移回")
        try expect(session.selectedIndex >= 0, "选中项不能越界成负数")
    }
])

let airTransferSuite = TestSuite(name: "AirTransfer", cases: [
    TestCase(name: "code_is_six_ascii_digits_with_five_minute_ttl") {
        let root = airTempRoot()
        let store = isolatedCodeStore(root)
        let now = Date().timeIntervalSince1970
        let code = store.issue(deviceID: "dev-a", deviceName: "本机 A", now: now)
        try expect(code.isSixDigits, "连接码必须是 6 位 ASCII 数字")
        try expectEqual(code.expiresAt - code.issuedAt, 300, "连接码必须 5 分钟有效")
        try expectEqual(Int(DurnAirTransferCodePolicy.ttlSeconds), 300)
        try expectEqual(store.active(at: now)?.code, code.code, "刚生成时必须可用")
        try expect((code.remainingSeconds(at: now)) >= 299, "剩余时间应接近 300 秒")
        try expectEqual(store.active(at: now + 301), nil, "超过 5 分钟必须失效")
    },

    TestCase(name: "code_is_single_use_and_wrong_digest_does_not_burn_it") {
        let root = airTempRoot()
        let store = isolatedCodeStore(root)
        let code = store.issue(deviceID: "dev-a", deviceName: "本机 A")
        try expect(!store.consumeIfMatching(digest: DeviceCode.digest("000000")),
                   "错误摘要必须被拒绝")
        try expectEqual(store.active()?.code, code.code, "错误输入不能误伤正确码")
        try expect(store.consumeIfMatching(digest: code.digest), "正确摘要应消费成功")
        try expect(!store.consumeIfMatching(digest: code.digest), "连接码只能成功配对一次")
        try expectEqual(store.active(), nil, "消费后不得继续显示有效码")
    },

    TestCase(name: "code_input_validation_accepts_only_six_digits") {
        try expect(DurnAirTransferCodePolicy.isValidInput("779512"), "六位数字必须合法")
        try expect(DurnAirTransferCodePolicy.isValidInput("779 512"), "展示用的空格分隔应可接受")
        try expect(!DurnAirTransferCodePolicy.isValidInput("12x"), "夹字符必须拒绝")
        try expect(!DurnAirTransferCodePolicy.isValidInput("12345"), "不足六位必须拒绝")
        try expect(!DurnAirTransferCodePolicy.isValidInput("1234567"), "超过六位必须拒绝")
        try expect(!DurnAirTransferCodePolicy.isValidInput("７７９５１２"), "全角数字不算合法输入")
        try expectEqual(DurnAirTransferCodePolicy.normalize("7-7 9 512"), "779512")
    },

    TestCase(name: "connect_result_reflects_real_state_not_a_placeholder") {
        let root = airTempRoot()
        let coordinator = isolatedCoordinator(root)
        try expectEqual(coordinator.connect(withAirTransferCode: "12x", peerKey: nil), .invalidCode,
                        "非法码必须被真实拒绝")
        try expectEqual(coordinator.connect(withAirTransferCode: "779512", peerKey: nil), .noPeers,
                        "没有发现设备时必须如实返回 noPeers，而不是假装在连接")
        try expectEqual(coordinator.connect(withAirTransferCode: "779512", peerKey: "missing"),
                        .noPeers, "发现列表为空时指定设备也应回报无设备")
    },

    TestCase(name: "pair_request_accepts_ephemeral_code_then_consumes_it") {
        let root = airTempRoot()
        let codes = isolatedCodeStore(root)
        let coordinator = isolatedCoordinator(root, codes: codes)
        let code = codes.issue(deviceID: coordinator.deviceID, deviceName: coordinator.deviceName)
        let lan = LANTransport(identity: DeviceIdentity())
        let envelope = SyncEnvelope(
            kind: .pairRequest, deviceID: "remote-device", deviceName: "另一台 Mac",
            pairDigest: "remote-digest", channel: .lan,
            note: code.digest)
        try expect(envelope.isValid, "测试报文必须通过完整性校验")
        coordinator.lanTransport(lan, didReceive: envelope, fromDeviceID: "remote-device", endpoint: nil)
        try expectEqual(coordinator.pending, nil,
                        "有效连接码本身就是双向授权，接收端不应再停在人工确认")
        try expectEqual(codes.active(), nil, "成功校验后连接码必须被消费作废")
        try expect(coordinator.syncStore.state().pairedDevices.contains {
            $0.deviceID == "remote-device" && $0.trusted
        }, "接收端必须真实写入已授权设备")
        try expect(coordinator.lastMessage.contains("完成配对"),
                   "接收端也必须显示连接成功，不能只有发起方有提示")

        let second = codes.issue(deviceID: coordinator.deviceID, deviceName: coordinator.deviceName)
        let bad = SyncEnvelope(
            kind: .pairRequest, deviceID: "remote-device", deviceName: "另一台 Mac",
            pairDigest: "remote-digest", channel: .lan,
            note: DeviceCode.digest("000000"))
        coordinator.lanTransport(lan, didReceive: bad, fromDeviceID: "remote-device", endpoint: nil)
        try expectEqual(coordinator.pending, nil, "错误连接码必须被拒绝")
        try expectEqual(codes.active()?.code, second.code, "错误尝试不能作废正确码")
        try expect(coordinator.lastMessage.contains("拒绝"), "拒绝原因必须写进真实状态")
    },

    TestCase(name: "pairing_completion_is_announced_on_both_sides") {
        let root = airTempRoot()
        let codes = isolatedCodeStore(root)
        let coordinator = isolatedCoordinator(root, codes: codes)
        var peers: [String] = []
        var initiators: [Bool] = []
        let token = NotificationCenter.default.addObserver(
            forName: LocalSyncCoordinator.didPairNotification, object: nil, queue: nil
        ) { note in
            peers.append(note.userInfo?["peer"] as? String ?? "")
            initiators.append(note.userInfo?["initiator"] as? Bool ?? false)
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let lan = LANTransport(identity: DeviceIdentity())
        let code = codes.issue(deviceID: coordinator.deviceID, deviceName: coordinator.deviceName)
        let request = SyncEnvelope(
            kind: .pairRequest, deviceID: "remote-a", deviceName: "A 机",
            pairDigest: "a-digest", channel: .lan, note: code.digest)
        coordinator.lanTransport(lan, didReceive: request, fromDeviceID: "remote-a", endpoint: nil)
        let accept = SyncEnvelope(
            kind: .pairAccept, deviceID: "remote-b", deviceName: "B 机",
            pairDigest: "b-digest", channel: .lan)
        coordinator.lanTransport(lan, didReceive: accept, fromDeviceID: "remote-b", endpoint: nil)
        try expectEqual(peers, ["A 机", "B 机"], "两侧都必须提示完成配对")
        try expectEqual(initiators, [false, true], "接收方与发起方分别标记")
    },

    TestCase(name: "persistent_pair_code_still_works_after_adding_ephemeral_code") {
        let root = airTempRoot()
        let codes = isolatedCodeStore(root)
        let identityStore = DeviceIdentityStore(url: root.appendingPathComponent("identity.json"))
        let coordinator = LocalSyncCoordinator(
            identityStore: identityStore, store: SyncStore(root: root), airTransferCodes: codes)
        let lan = LANTransport(identity: DeviceIdentity())
        let envelope = SyncEnvelope(
            kind: .pairRequest, deviceID: "remote-device", deviceName: "另一台 Mac",
            pairDigest: "remote-digest", channel: .lan,
            note: DeviceCode.digest(identityStore.load().pairCode))
        coordinator.lanTransport(lan, didReceive: envelope, fromDeviceID: "remote-device", endpoint: nil)
        try expectEqual(coordinator.pending?.kind, "pair",
                        "旧的 DURN-XXXX-XXXX 持久串码协议必须保持兼容")
    },

    TestCase(name: "plugin_switches_write_real_sync_state") {
        let root = airTempRoot()
        let store = SyncStore(root: root)
        let runtime = DurnSyncPluginRuntimeState(store: store)
        try expectEqual(runtime.runtimeIsEnabled("sync"), false, "同步默认关闭")
        try expectEqual(runtime.runtimeIsEnabled("airTransfer"), false, "隔空传送默认关闭")
        try expectEqual(runtime.runtimeIsEnabled("phraseLibrary"), nil,
                        "普通插件仍由偏好文件管理")
        try expect(runtime.runtimeSetEnabled("airTransfer", true), "同步类插件必须由真源接管")
        try expectEqual(store.state().enabled, true, "开关必须真的写进 SyncState")
        try expect(store.state().scopes.contains(.clipboard), "隔空传送启用后剪贴板范围应可用")
        try expectEqual(runtime.runtimeIsEnabled("sync"), true, "三个开关共用同一真源")

        let registry = DurnPluginRegistry(store: DurnSettingsStore(suiteName: "com.durn.tests.air.\(UUID().uuidString)"))
        registry.runtimeState = runtime
        registry.setEnabled("sync", false)
        try expectEqual(store.state().enabled, false, "通过菜单关闭必须真的停用发现")
        try expect(!registry.isEnabled("sync"), "菜单勾选态必须来自真实状态")
    },

    TestCase(name: "menu_has_exactly_one_air_transfer_entry_with_real_action") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        func occurrences(_ title: String, in items: [NSMenuItem]) -> Int {
            items.reduce(0) { total, item in
                total + (item.title == title ? 1 : 0)
                    + (item.submenu.map { occurrences(title, in: $0.items) } ?? 0)
            }
        }
        // K-041 后功能入口收进「插件管理」子菜单，查找必须同样递归，
        // 否则唯一性计数通过、取入口却只在顶层找，会报假阴性。
        func find(_ title: String, in items: [NSMenuItem]) -> NSMenuItem? {
            for item in items {
                if item.title == title { return item }
                if let sub = item.submenu, let found = find(title, in: sub.items) { return found }
            }
            return nil
        }
        try expectEqual(occurrences("隔空传送…", in: menu.items), 1,
                        "隔空传送入口只能出现一次（K-026 去重口径）")
        guard let entry = find("隔空传送…", in: menu.items) else {
            try expect(false, "缺少隔空传送入口")
            return
        }
        try expect(entry.action != nil, "入口必须绑定真实动作")
        try expect((entry.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared,
                   "入口 target 必须指向动作单例，实机点击才能到达真源")
        try expect(entry.isEnabled, "入口不能是禁用占位")
        let plugins = menu.items.first(where: { $0.title == "更多功能" })?.submenu
        try expect(plugins?.items.contains { $0.title == "隔空传送" } == false,
                   "更多功能里不能再出现一个同名开关")
    },

    TestCase(name: "device_feature_rows_only_list_real_capabilities") {
        let online = DurnAirTransferDeviceCapabilities.features(paired: true, online: true, channel: .lan)
        try expect(online.contains("发送剪贴板文本"), "必须列出真实的定向传送")
        try expect(online.contains("同步词库 / 常用语 / 提示词 / 偏好"), "必须列出真实的同步能力")
        let offline = DurnAirTransferDeviceCapabilities.features(paired: true, online: false, channel: nil)
        try expect(offline.contains("离线 · 需等待设备上线"), "离线设备不能显示可传送")
        let unpaired = DurnAirTransferDeviceCapabilities.features(paired: false, online: true, channel: .lan)
        try expect(unpaired.contains("输入连接码配对"), "未配对设备只能列出配对立项")
    }
])
