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

/// 测试需要本机私钥来派生与生产一致的共享密钥，因此同时返回身份。
private func makePair(_ root: URL, codes: DurnAirTransferCodeStore? = nil)
    -> (coordinator: LocalSyncCoordinator, identity: DeviceIdentity) {
    let identityStore = DeviceIdentityStore(url: root.appendingPathComponent("identity.json"))
    let coordinator = LocalSyncCoordinator(
        identityStore: identityStore,
        store: SyncStore(root: root),
        airTransferCodes: codes ?? isolatedCodeStore(root))
    return (coordinator, identityStore.load())
}

/// 与生产派生逻辑完全一致的每对设备共享密钥。
private func pairKey(local: DeviceIdentity, peer: DeviceIdentity) -> String {
    PairSecurity.sharedKey(privateKeyBase64: local.securityPrivateKey!,
                           peerPublicKeyBase64: peer.securityPublicKey!,
                           localDeviceID: local.deviceID,
                           peerDeviceID: peer.deviceID)!
}

let directionalKeySuite = TestSuite(name: "DirectionalKeys", cases: [
    TestCase(name: "minus_equals_page_by_screen_only_in_candidate_selection") {
        try expectEqual(KeyEventMapper.directionalKey(for: 27, characters: "-"), "prevpage",
                        "选词态 - 必须等价于 PageUp（向上翻一屏）")
        try expectEqual(KeyEventMapper.directionalKey(for: 24, characters: "="), "nextpage",
                        "选词态 = 必须等价于 PageDown（向下翻一屏）")
        try expectEqual(KeyEventMapper.directionalKey(for: 27, characters: "_"), nil,
                        "Shift+- 是下划线，不能当翻页键")
        try expectEqual(KeyEventMapper.directionalKey(for: 24, characters: "+"), nil,
                        "Shift+= 是加号，不能当翻页键")
        try expectEqual(KeyEventMapper.directionalKey(for: 27, characters: "-",
                                                     modifiers: [.option]), nil,
                        "带 Option 的组合键不能劫持为翻页键")

        try expectEqual(KeyEventMapper.keyInput(
            keyCode: 27, charactersIgnoringModifiers: "-", characters: "-",
            candidateSelectionActive: true)?.key, "prevpage",
                        "候选窗可见时 keyCode 27 必须翻到上一屏")
        try expectEqual(KeyEventMapper.keyInput(
            keyCode: 24, charactersIgnoringModifiers: "=", characters: "=",
            candidateSelectionActive: true)?.key, "nextpage")
        try expectEqual(KeyEventMapper.keyInput(
            keyCode: 27, charactersIgnoringModifiers: "-", characters: "-",
            candidateSelectionActive: false)?.key, "prevpage",
                        "非选词态保持旧分页语义")
    },

    TestCase(name: "full_controller_route_maps_minus_equals_without_swallowing_literal_punctuation") {
        func route(_ keyCode: UInt16, _ chars: String?, composition: String,
                   candidates: Int, pages: Int = 1, visible: Bool,
                   mode: InputMode = .chinese,
                   precededByIdentifier: Bool = false) -> String? {
            DurnInputController.keyInput(for: DurnKeyEventSnapshot(
                keyCode: keyCode, characters: chars,
                charactersIgnoringModifiers: chars,
                composition: composition, candidateCount: candidates,
                candidatePageCount: pages, panelVisible: visible, mode: mode,
                precededByIdentifier: precededByIdentifier))?.key
        }
        // 唯一允许翻页的场景：合法拼音 + 候选多页 + 面板可见。
        try expectEqual(route(27, "-", composition: "nihao", candidates: 9, pages: 2, visible: true),
                        "prevpage",
                        "合法拼音多页时 - 才翻到上一屏")
        try expectEqual(route(24, "=", composition: "nihao", candidates: 9, pages: 2, visible: true),
                        "nextpage",
                        "合法拼音多页时 = 才翻到下一屏")
        // 字面优先：非拼音标识串、单字母、单页候选都必须是字符本身。
        try expectEqual(route(27, "-", composition: "haxitag", candidates: 9, pages: 3, visible: true),
                        "-", "haxitag-ai-cms 的连字符不能被吞成翻页")
        try expectEqual(route(24, "=", composition: "haxitag", candidates: 9, pages: 3, visible: true),
                        "=", "标识串里的等号不能被吞成翻页")
        try expectEqual(route(27, "-", composition: "a", candidates: 9, pages: 3, visible: true),
                        "-", "单字母后敲 - 必须是字符（a-b）")
        try expectEqual(route(27, "-", composition: "nihao", candidates: 5, pages: 1, visible: true),
                        "-", "候选只有一页时不能翻页")
        // 无候选 / 面板隐藏：连字符、等号必须仍是字面标点。
        try expectEqual(route(27, "-", composition: "my", candidates: 0, visible: false), "-",
                        "普通输入里的连字符不能被吞掉")
        try expectEqual(route(24, "=", composition: "a", candidates: 0, visible: false), "=",
                        "普通输入里的等号不能被吞掉")
        try expectEqual(route(27, "-", composition: "nihao", candidates: 9, pages: 2, visible: false), "-",
                        "面板已隐藏时不能劫持翻页键")
        // Shift+- 产生的是下划线，不是翻页键。
        try expectEqual(route(27, "_", composition: "nihao", candidates: 9, pages: 2, visible: true), "_",
                        "Shift+- 必须仍按真实字符处理")
        // 英文态从不把连字符 / 等号当翻页键：候选窗可见时也必须原样进入组合串，
        // 否则 foo-bar / a=b 在英文补全候选出现后会直接丢符号。
        try expectEqual(route(27, "-", composition: "my", candidates: 9, pages: 2, visible: true,
                              mode: .english), "-",
                        "英文态连字符不能被劫持成翻页")
        try expectEqual(route(24, "=", composition: "a", candidates: 9, pages: 2, visible: true,
                              mode: .english), "=",
                        "英文态等号不能被劫持成翻页")
        // PageUp / PageDown 继续承担真正的翻页，语义与 - / = 完全一致。
        try expectEqual(route(116, nil, composition: "nihao", candidates: 9, pages: 2, visible: true), "pageup")
        try expectEqual(route(121, nil, composition: "nihao", candidates: 9, pages: 2, visible: true), "pagedown")
        // 上下文是「前一个字符」而不是「应用是谁」：
        // 前面紧挨 ASCII 标识符（foo| / a=|）时 - / = 直接字面；
        // 前面是行首 / 空格 / 中文时仍保留翻页，交给「下一个键回滚」兜底。
        try expectEqual(route(27, "-", composition: "data", candidates: 9, pages: 6, visible: true,
                              precededByIdentifier: true),
                        "-", "标识符中间（foo|）的 data- 连字符必须字面")
        try expectEqual(route(24, "=", composition: "data", candidates: 9, pages: 6, visible: true,
                              precededByIdentifier: true),
                        "=", "标识符中间（a=|）的 data= 等号必须字面")
        try expectEqual(route(27, "-", composition: "nihao", candidates: 9, pages: 2, visible: true,
                              precededByIdentifier: false),
                        "prevpage", "行首 / 空格后的合法拼音仍保留 - 翻页")
        try expectEqual(route(24, "=", composition: "women", candidates: 9, pages: 2, visible: true,
                              precededByIdentifier: false),
                        "nextpage", "行首 / 空格后的合法拼音仍保留 = 翻页")
    },

    TestCase(name: "selection_predicate_requires_candidates_and_visible_panel") {
        try expect(DurnInputController.candidateSelectionActive(candidateCount: 7, panelVisible: true),
                   "有候选且面板可见才是选词态")
        try expect(!DurnInputController.candidateSelectionActive(candidateCount: 0, panelVisible: true),
                   "候选池为空不能劫持 -/=")
        try expect(!DurnInputController.candidateSelectionActive(candidateCount: 7, panelVisible: false),
                   "面板隐藏不能劫持 -/=")
    },

    TestCase(name: "session_layer_keeps_hyphen_inside_identifier_run") {
        // 会话层把 - / = 当字面字符保留在 ASCII 标识串里，整串由空格 / 回车上屏。
        try expect(KeyInput(key: "-").isPunctuation, "连字符在会话层仍是标点字符")
        let session = InputSession()
        for character in "my" { _ = session.handle(KeyInput(key: String(character))) }
        let hyphen = session.handle(KeyInput(key: "-"))
        try expectEqual(hyphen.committedText, nil, "my- 不能在连字符处提前上屏")
        try expectEqual(session.composition, "my-")
        for character in "file.md" { _ = session.handle(KeyInput(key: String(character))) }
        try expectEqual(session.composition, "my-file.md", "标识串必须整串累积")
        try expectEqual(session.handle(KeyInput(key: "return")).committedText, "my-file.md")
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
            note: code.digest, senderPublicKey: DeviceIdentity().securityPublicKey)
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
        // 已配对设备的重复请求走幂等确认；错误连接码必须用一台**未配对**设备验证，
        // 否则会被幂等分支接住，测不到串码校验。
        let bad = SyncEnvelope(
            kind: .pairRequest, deviceID: "stranger-device", deviceName: "陌生设备",
            pairDigest: "stranger-digest", channel: .lan,
            note: DeviceCode.digest("000000"), senderPublicKey: DeviceIdentity().securityPublicKey)
        coordinator.lanTransport(lan, didReceive: bad, fromDeviceID: "stranger-device", endpoint: nil)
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
            pairDigest: "a-digest", channel: .lan, note: code.digest,
            senderPublicKey: DeviceIdentity().securityPublicKey)
        coordinator.lanTransport(lan, didReceive: request, fromDeviceID: "remote-a", endpoint: nil)
        // 配对应答只接受本机主动请求过的设备：先注入真实 peer 并发起一次配对。
        let remoteB = DeviceIdentity()
        coordinator.injectPeerForDiagnostics(SyncPeer(
            key: "lan|\(remoteB.deviceID)", deviceID: remoteB.deviceID, name: "B 机",
            channel: .lan, endpoint: "127.0.0.1:9"))
        coordinator.pair(peerKey: "lan|\(remoteB.deviceID)", code: "123456")
        let accept = SyncEnvelope(
            kind: .pairAccept, deviceID: remoteB.deviceID, deviceName: "B 机",
            pairDigest: remoteB.digest, channel: .lan,
            senderPublicKey: remoteB.securityPublicKey)
        coordinator.lanTransport(lan, didReceive: accept, fromDeviceID: remoteB.deviceID, endpoint: nil)
        try expectEqual(peers, ["A 机", "B 机"], "两侧都必须提示完成配对")
        try expectEqual(initiators, [false, true], "接收方与发起方分别标记")
        try expect(coordinator.syncStore.state().pairedDevices.contains {
            $0.deviceID == remoteB.deviceID && !($0.securityKey ?? "").isEmpty
        }, "配对应答必须落盘每对设备的安全密钥")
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
            note: DeviceCode.digest(identityStore.load().pairCode),
            senderPublicKey: DeviceIdentity().securityPublicKey)
        coordinator.lanTransport(lan, didReceive: envelope, fromDeviceID: "remote-device", endpoint: nil)
        try expectEqual(coordinator.pending, nil,
                        "默认互信配置下旧持久串码应静默完成配对，不再等待人工确认")
        try expect(coordinator.syncStore.state().pairedDevices.contains {
            $0.deviceID == "remote-device" && $0.trusted && !($0.securityKey ?? "").isEmpty
        }, "旧的 DURN-XXXX-XXXX 持久串码协议必须保持兼容并建立安全密钥")
        try expect(coordinator.lastMessage.contains("完成配对"),
                   "持久串码配对必须给出成功状态：\(coordinator.lastMessage)")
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
        // 功能入口收进「数据与个性化」子菜单，查找必须同样递归，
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
                   "诊断菜单树入口 target 必须指向进程内端点")
        try expect(entry.isEnabled, "入口不能是禁用占位")
        // 隔空传送属于「数据与个性化」分类，必须在它的二级菜单里。
        guard let data = menu.items.first(where: { $0.title == "数据与个性化…" })?.submenu else {
            try expect(false, "缺少数据与个性化父菜单")
            return
        }
        try expect(data.items.contains { $0.title == "隔空传送…" },
                   "隔空传送必须收在数据与个性化下一级")
        try expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title)
                       .contains("隔空传送…") == false,
                   "隔空传送不能残留在第一层")
        try expectEqual(occurrences("隔空传送", in: menu.items), 0,
                        "不能再出现不带省略号的同名假开关")
    },

    TestCase(name: "device_feature_rows_only_list_real_capabilities") {
        let online = DurnAirTransferDeviceCapabilities.features(paired: true, online: true, channel: .lan)
        try expect(online.contains("发送剪贴板文本"), "必须列出真实的定向传送")
        try expect(online.contains("同步词库 / 常用语 / 提示词 / 偏好"), "必须列出真实的同步能力")
        let offline = DurnAirTransferDeviceCapabilities.features(paired: true, online: false, channel: nil)
        try expect(offline.contains("离线 · 需等待设备上线"), "离线设备不能显示可传送")
        let unpaired = DurnAirTransferDeviceCapabilities.features(paired: false, online: true, channel: .lan)
        try expect(unpaired.contains("输入连接码配对"), "未配对设备只能列出配对立项")
    },

    TestCase(name: "hardware_model_year_matches_2021_and_2022_macs") {
        // Mac 2021（M1 Pro / Max，16 / 14 英寸）
        for identifier in ["MacBookPro18,1", "MacBookPro18,2"] {
            let model = DeviceModel.resolve(identifier: identifier)
            try expectEqual(model.year, 2021, "\(identifier) 必须识别为 2021 款")
            try expect(model.displayName.contains("16-inch") && model.displayName.contains("2021"),
                       "\(identifier) 展示名应含尺寸与年份：\(model.displayName)")
        }
        for identifier in ["MacBookPro18,3", "MacBookPro18,4"] {
            let model = DeviceModel.resolve(identifier: identifier)
            try expectEqual(model.year, 2021, "\(identifier) 必须识别为 2021 款")
            try expect(model.displayName.contains("14-inch") && model.displayName.contains("2021"),
                       "\(identifier) 展示名应含尺寸与年份：\(model.displayName)")
        }
        // Mac 2022（M2 Air / M2 13 英寸 Pro / Mac Studio）
        let air = DeviceModel.resolve(identifier: "Mac14,2")
        try expectEqual(air.year, 2022, "Mac14,2 必须是 2022 款 MacBook Air")
        try expect(air.displayName.contains("MacBook Air") && air.displayName.contains("2022"),
                   "Mac14,2 展示名错误：\(air.displayName)")
        let pro13 = DeviceModel.resolve(identifier: "Mac14,7")
        try expectEqual(pro13.year, 2022, "Mac14,7 必须是 2022 款 13 英寸 MacBook Pro")
        let studio = DeviceModel.resolve(identifier: "Mac13,1")
        try expectEqual(studio.year, 2022, "Mac13,1 必须是 2022 款 Mac Studio")
        // 未收录机型如实回退原始标识，不猜年份。
        let unknown = DeviceModel.resolve(identifier: "Mac99,9")
        try expectEqual(unknown.marketingName, "Mac99,9")
        try expect(unknown.year == nil, "未知机型不能编造年份")
    },

    TestCase(name: "local_identity_carries_real_hw_model_and_migrates_old_json") {
        let live = DeviceModel.currentIdentifier()
        try expect(!live.isEmpty, "必须能读到真实 hw.model")
        let identity = DeviceIdentity()
        try expectEqual(identity.hardwareModel, live, "新身份必须带上当前真机型号")
        try expectEqual(identity.model.identifier, live)

        // 旧版 identity.json 没有 hardwareModel：解码时回退到当前型号，不能崩。
        let legacy = """
        {"deviceID":"A","pairCode":"DURN-ABCD-EFGH","deviceName":"ZYR’s 2022","createdAt":1}
        """
        let decoded = try JSONDecoder().decode(DeviceIdentity.self, from: Data(legacy.utf8))
        try expectEqual(decoded.deviceName, "ZYR’s 2022", "旧设备名必须保留")
        try expectEqual(decoded.hardwareModel, live, "缺失型号必须回退真机型号")

        // 应用名可以被用户改成 2022，但型号仍然按 hw.model 正确识别。
        let model = DeviceModel.resolve(identifier: live)
        if live == "MacBookPro18,1" {
            try expectEqual(model.year, 2021, "名字里的 2022 不能覆盖真实 2021 型号")
        }
    },

    TestCase(name: "peer_and_paired_device_display_model_to_disambiguate") {
        let peer = SyncPeer(key: "lan|a", deviceID: "a", name: "ZYR’s 2022",
                            channel: .lan, endpoint: "1.2.3.4:9",
                            model: DeviceModel.resolve(identifier: "MacBookPro18,1"))
        try expect(peer.displayName.contains("MacBook Pro (16-inch, 2021)"),
                   "同名设备必须带上真实型号：\(peer.displayName)")
        let legacyPeer = SyncPeer(key: "lan|b", deviceID: "b", name: "Old Mac",
                                  channel: .lan, endpoint: "1.2.3.5:9")
        try expectEqual(legacyPeer.displayName, "Old Mac", "旧对端没有型号时不能编造")

        let paired = PairedDevice(deviceID: "a", name: "ZYR’s 2022",
                                  pairDigest: "d", lastSeen: 0, trusted: true,
                                  model: "Mac14,2")
        try expect(paired.displayName.contains("MacBook Air (M2, 2022)"),
                   "配对列表也必须显示型号：\(paired.displayName)")
    },

    TestCase(name: "sync_state_migrates_legacy_json_with_defaults") {
        // 旧版 sync-state.json 没有 clipboardHistoryAutoSync / fileReceiveDirectory：
        // 缺失时必须回退默认值，绝不能解码崩溃。
        let legacy = """
        {"enabled":true,"lanEnabled":true,"bluetoothEnabled":true,"autoSync":false,\
        "requireReceiveConfirmation":true,"scopes":["dictionary"],"pairedDevices":[]}
        """
        let decoded = try JSONDecoder().decode(SyncState.self, from: Data(legacy.utf8))
        try expectEqual(decoded.enabled, true, "旧字段必须完整保留")
        try expectEqual(decoded.clipboardHistoryAutoSync, false,
                        "旧配置必须默认关闭剪贴板自动同步")
        try expectEqual(decoded.fileReceiveDirectory, nil,
                        "旧配置必须默认无接收目录（运行时回退下载目录）")
    },

    TestCase(name: "sync_state_new_fields_round_trip") {
        var state = SyncState.default
        state.clipboardHistoryAutoSync = true
        state.fileReceiveDirectory = "/tmp/durn-recv-diag"
        let encoded = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(SyncState.self, from: encoded)
        try expectEqual(decoded.clipboardHistoryAutoSync, true, "自动同步开关必须持久化")
        try expectEqual(decoded.fileReceiveDirectory, "/tmp/durn-recv-diag",
                        "接收目录必须持久化")
    },

    TestCase(name: "clipboard_autosync_bypasses_confirmation_when_enabled") {
        let root = airTempRoot()
        let (receiver, localIdentity) = makePair(root)
        let sender = DeviceIdentity()
        let key = pairKey(local: localIdentity, peer: sender)
        receiver.syncStore.updateState { state in
            state.pairedDevices = [PairedDevice(
                deviceID: sender.deviceID, name: "Sender", pairDigest: sender.digest,
                lastSeen: Date().timeIntervalSince1970, trusted: true, model: nil,
                securityKey: key)]
            state.clipboardHistoryAutoSync = true
        }
        var receivedText: String?
        let token = NotificationCenter.default.addObserver(
            forName: LocalSyncCoordinator.didAcceptTransferNotification, object: nil, queue: nil
        ) { note in
            receivedText = note.userInfo?["text"] as? String
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let lan = LANTransport(identity: DeviceIdentity())
        let envelope = PairSecurity.authenticate(SyncEnvelope(
            kind: .transferRequest, deviceID: sender.deviceID, deviceName: "Sender",
            pairDigest: sender.digest, channel: .lan, scopes: [.clipboard],
            records: [SyncRecord(id: "r1", scope: .clipboard,
                                 content: "hello-auto-sync", deviceID: sender.deviceID)],
            note: LocalSyncCoordinator.clipboardAutoSyncNote), securityKey: key)
        receiver.lanTransport(lan, didReceive: envelope,
                              fromDeviceID: sender.deviceID, endpoint: nil)

        try expectEqual(receiver.pending, nil,
                        "接收端开启自动同步时，自动同步文本不应停在人工确认")
        try expectEqual(receivedText, "hello-auto-sync",
                        "免确认接收必须把文本广播给观察者，由其写剪贴板 + 历史")
    },

    TestCase(name: "clipboard_autosync_is_ignored_when_disabled") {
        let root = airTempRoot()
        let (receiver, localIdentity) = makePair(root)
        let sender = DeviceIdentity()
        let key = pairKey(local: localIdentity, peer: sender)
        receiver.syncStore.updateState { state in
            state.pairedDevices = [PairedDevice(
                deviceID: sender.deviceID, name: "Sender", pairDigest: sender.digest,
                lastSeen: Date().timeIntervalSince1970, trusted: true, model: nil,
                securityKey: key)]
            state.clipboardHistoryAutoSync = false
        }
        var receivedText: String?
        let token = NotificationCenter.default.addObserver(
            forName: LocalSyncCoordinator.didAcceptTransferNotification, object: nil, queue: nil
        ) { note in
            receivedText = note.userInfo?["text"] as? String
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let lan = LANTransport(identity: DeviceIdentity())
        let envelope = PairSecurity.authenticate(SyncEnvelope(
            kind: .transferRequest, deviceID: sender.deviceID, deviceName: "Sender",
            pairDigest: sender.digest, channel: .lan, scopes: [.clipboard],
            records: [SyncRecord(id: "r1", scope: .clipboard,
                                 content: "needs-confirm", deviceID: sender.deviceID)],
            note: LocalSyncCoordinator.clipboardAutoSyncNote), securityKey: key)
        receiver.lanTransport(lan, didReceive: envelope,
                              fromDeviceID: sender.deviceID, endpoint: nil)

        try expectEqual(receiver.pending, nil,
                        "关闭剪贴板历史同步后，自动同步内容应直接忽略，不能停在人工确认")
        try expectEqual(receivedText, nil, "关闭自动同步时不得静默写入剪贴板")
        try expect(receiver.lastMessage.contains("已关闭剪贴板历史同步"),
                   "状态必须说明自动同步已关闭：\(receiver.lastMessage)")
    },

    TestCase(name: "unauthenticated_or_tampered_transfer_is_rejected") {
        let root = airTempRoot()
        let (receiver, localIdentity) = makePair(root)
        let sender = DeviceIdentity()
        let key = pairKey(local: localIdentity, peer: sender)
        receiver.syncStore.updateState { state in
            state.pairedDevices = [PairedDevice(
                deviceID: sender.deviceID, name: "Sender", pairDigest: sender.digest,
                lastSeen: Date().timeIntervalSince1970, trusted: true, model: nil,
                securityKey: key)]
            state.requireReceiveConfirmation = true
        }
        let lan = LANTransport(identity: DeviceIdentity())
        let unsigned = SyncEnvelope(
            kind: .transferRequest, deviceID: sender.deviceID, deviceName: "Sender",
            pairDigest: sender.digest, channel: .lan, scopes: [.clipboard],
            records: [SyncRecord(id: "r1", scope: .clipboard,
                                 content: "no-hmac", deviceID: sender.deviceID)])
        receiver.lanTransport(lan, didReceive: unsigned,
                              fromDeviceID: sender.deviceID, endpoint: nil)
        try expectEqual(receiver.pending, nil,
                        "即使 deviceID 与摘要都能对上，没有 HMAC 也必须拒绝")
        try expect(receiver.lastMessage.contains("拒绝"),
                   "拒绝原因必须写进真实状态：\(receiver.lastMessage)")

        // 签名后篡改内容：HMAC 必须失效。
        var signed = PairSecurity.authenticate(SyncEnvelope(
            kind: .transferRequest, deviceID: sender.deviceID, deviceName: "Sender",
            pairDigest: sender.digest, channel: .lan, scopes: [.clipboard],
            records: [SyncRecord(id: "r2", scope: .clipboard,
                                 content: "original", deviceID: sender.deviceID)]),
            securityKey: key)
        signed.records[0].content = "tampered"
        receiver.lanTransport(lan, didReceive: signed,
                              fromDeviceID: sender.deviceID, endpoint: nil)
        try expectEqual(receiver.pending, nil, "内容被篡改的已签名信封必须拒绝")
    },

    TestCase(name: "pairing_derives_identical_security_key_on_both_sides") {
        let rootA = airTempRoot()
        let rootB = airTempRoot()
        let (a, identityA) = makePair(rootA)
        let (b, identityB) = makePair(rootB)
        let lanA = LANTransport(identity: identityA)
        let lanB = LANTransport(identity: identityB)

        // B 的 6 位连接码：A 输入后发起配对，B 直接授权并发回应答。
        let code = b.issueAirTransferCode()
        let request = SyncEnvelope(
            kind: .pairRequest, deviceID: identityA.deviceID, deviceName: identityA.deviceName,
            pairDigest: identityA.digest, channel: .lan, note: code.digest,
            senderPublicKey: identityA.securityPublicKey)
        b.lanTransport(lanB, didReceive: request, fromDeviceID: identityA.deviceID, endpoint: nil)
        let accept = SyncEnvelope(
            kind: .pairAccept, deviceID: identityB.deviceID, deviceName: identityB.deviceName,
            pairDigest: identityB.digest, channel: .lan,
            senderPublicKey: identityB.securityPublicKey)
        // A 必须先主动请求过 B 才会接受应答。
        a.injectPeerForDiagnostics(SyncPeer(key: "lan|\(identityB.deviceID)",
                                           deviceID: identityB.deviceID,
                                           name: identityB.deviceName, channel: .lan,
                                           endpoint: "127.0.0.1:9"))
        a.pair(peerKey: "lan|\(identityB.deviceID)", code: "123456")
        a.lanTransport(lanA, didReceive: accept, fromDeviceID: identityB.deviceID, endpoint: nil)

        let keyA = a.syncStore.state().pairedDevices
            .first { $0.deviceID == identityB.deviceID }?.securityKey
        let keyB = b.syncStore.state().pairedDevices
            .first { $0.deviceID == identityA.deviceID }?.securityKey
        try expect(keyA != nil && keyB != nil, "两侧都必须落盘安全密钥")
        try expectEqual(keyA, keyB, "两侧派生的共享密钥必须完全一致")
        try expectEqual(keyA, pairKey(local: identityA, peer: identityB),
                        "派生结果必须与生产算法一致")
    },

    TestCase(name: "duplicate_pair_request_for_paired_device_is_idempotent") {
        let root = airTempRoot()
        let (receiver, _) = makePair(root)
        let pairCode = DeviceIdentityStore(url: root.appendingPathComponent("identity.json"))
            .load().pairCode
        let remote = DeviceIdentity()
        let request = SyncEnvelope(
            kind: .pairRequest, deviceID: remote.deviceID, deviceName: "Remote",
            pairDigest: remote.digest, channel: .lan,
            note: DeviceCode.digest(pairCode), senderPublicKey: remote.securityPublicKey)
        let lan = LANTransport(identity: DeviceIdentity())
        // 本用例验证「重复请求幂等」，显式开启人工确认以覆盖确认后再重发的路径。
        receiver.syncStore.updateState { $0.requireReceiveConfirmation = true }
        receiver.lanTransport(lan, didReceive: request,
                              fromDeviceID: remote.deviceID, endpoint: nil)
        try expectEqual(receiver.pending?.kind, "pair", "首次请求仍需人工确认")
        receiver.confirmPending(accept: true)
        try expectEqual(receiver.pending, nil)

        // 发送端首包重发：对已配对设备必须幂等确认，不能再次弹确认框，
        // 否则会打断紧接着的剪贴板 / 文件传送。
        receiver.lanTransport(lan, didReceive: request,
                              fromDeviceID: remote.deviceID, endpoint: nil)
        try expectEqual(receiver.pending, nil, "重复配对请求不能再生成 pending")
        try expect(receiver.lastMessage.contains("已配对"),
                   "重复请求应走幂等确认：\(receiver.lastMessage)")
        try expectEqual(receiver.syncStore.state().pairedDevices.count, 1,
                        "重复请求不能产生第二条配对记录")
    },

    TestCase(name: "send_file_to_offline_peer_reports_failure") {
        let root = airTempRoot()
        let coordinator = isolatedCoordinator(root)
        let ok = coordinator.sendFile(Data([1, 2, 3, 4]), name: "tiny.bin", to: "ghost-device")
        try expect(!ok, "目标不在线或未配对时必须明确失败，不能静默")
        try expectEqual(coordinator.lastOutcome.kind, .failure,
                        "失败必须写入真实 outcome，供 UI 边沿检测提示")
    }
])
