import AppKit
import Foundation
import DurnSync

/// 从上往下布局的容器（AppKit 默认坐标原点在左下，手写 frame 会整体倒置）。
private final class AirTransferFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 隔空传送（K-031）。
///
/// 界面 1 对应参考图：标题 + 环境线索 + 「我关联的设备」+「附近设备」+「关联其他设备」+「传给其他人」。
/// 界面 2 对应「本机匹配码」：6 位数字、5 分钟有效、可复制 / 重新生成 / 作废，
/// 并提供「在另一台设备输入连接码后连接到本机」的真实反向入口。
///
/// 真实性约束：
/// - 设备名、通道、在线状态全部来自 `LocalSyncCoordinator`（Bonjour + TCP / MultipeerConnectivity），
///   绝不写死 "Zhang 的 MacBook Pro" 一类的示例数据；
/// - 每台设备列出的「对应功能」只对真实存在的方法负责：sendText / syncNow / confirmPending；
/// - 地理位置只显示系统授权状态，Durn 不获取坐标、不用它识别设备、不上传；
/// - 连接码明文只存本机，网络里只传摘要；配对仍需接收端人工确认。
public final class DurnAirTransferWindowController: NSObject {
    public static let shared = DurnAirTransferWindowController()

    private static let windowWidth: CGFloat = 760
    private static let windowHeight: CGFloat = 720
    private static let idleConnectHint = "尚未发起连接 · 输入 6 位连接码并选定设备后点「连接」"

    private var window: NSWindow?

    /// K-041 诊断只读接口：验证 accessory 进程里窗口的真实呈现属性。
    var windowForDiagnostics: NSWindow? { window }
    private let coordinator: LocalSyncCoordinator
    private let codeStore: DurnAirTransferCodeStore

    private let scroll = NSScrollView()
    private let codeOverlay = AirTransferFlippedView()
    private let codeCard = AirTransferFlippedView()
    private let digitLabels: [NSTextField] = (0..<6).map { _ in NSTextField(labelWithString: "") }
    private let countdownLabel = NSTextField(labelWithString: "")
    private let codeHintLabel = NSTextField(labelWithString: "")
    private let connectInput = NSTextField()
    private let peerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let connectResultLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")

    private var currentCode: DurnAirTransferCode?
    private var countdownTimer: Timer?
    private var includeSSID = false
    private var codePageVisible = false
    /// 两页所有真实按钮的标题集合；refresh 重建主页面时不清空，
    /// 否则诊断只能看到其中一页的按钮，会误判「动作缺失」。
    private var actionTitles: Set<String> = []

    /// 隔空传送的所有结果同时进入全局提示中心，窗口未打开时也不会静默。
    private func notify(_ kind: DurnNotice.Kind, _ title: String, _ detail: String? = nil) {
        DurnNoticeCenter.shared.show(DurnNotice(kind: kind, title: title,
                                                detail: detail, source: "sync-transfer"))
    }

    private override init() {
        // 与「设备与同步」设置页共用一份 coordinator，避免两个窗口各起一个
        // LANTransport 争抢同一个 Bonjour 服务 / TCP 端口。
        self.coordinator = DurnSettingsWindowController.shared.sharedSyncCoordinator()
        self.codeStore = coordinator.airTransferCodeStore
        super.init()
        observePluginState()
    }

    private func observePluginState() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateDidChange(_:)),
            name: DurnSyncPluginRuntimeState.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(pairDidComplete(_:)),
            name: LocalSyncCoordinator.didPairNotification, object: nil)
    }

    @objc private func syncStateDidChange(_ note: Notification) {
        coordinator.restart()
        refresh()
    }

    /// 配对成功在两侧各广播一次；接收方即使停在主界面也要看到「已连接」，
    /// 不能只让发起方看到成功提示。
    @objc private func pairDidComplete(_ note: Notification) {
        let peer = note.userInfo?["peer"] as? String ?? "对方"
        let initiator = note.userInfo?["initiator"] as? Bool ?? false
        let text = initiator
            ? "已与 \(peer) 完成配对，双方已授权连接"
            : "\(peer) 已通过连接码连接本机，双方已授权"
        let apply = { [weak self] in
            guard let self else { return }
            if !initiator, self.window?.isVisible != true {
                // 接收方原本没开窗口时也要有可见提示，否则就是「另一方没有提示」。
                self.show()
            } else {
                self.refresh()
            }
            self.statusLabel.stringValue = text
            if self.codePageVisible { self.connectResultLabel.stringValue = text }
            self.notify(.success, initiator ? "设备配对成功" : "新设备已连接", text)
            DurnEventLog.record("air transfer paired peer=\(peer) initiator=\(initiator)")
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    /// 允许诊断 / 测试注入隔离的 coordinator，避免污染真机配对表。
    public init(coordinator: LocalSyncCoordinator) {
        self.coordinator = coordinator
        self.codeStore = coordinator.airTransferCodeStore
        super.init()
    }

    // MARK: - 窗口与页面

    private func buildIfNeeded() {
        guard window == nil else { return }
        let width = Self.windowWidth
        let height = Self.windowHeight
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        panel.title = "启椟 Durn · 隔空传送"
        panel.minSize = NSSize(width: 620, height: 520)
        panel.isReleasedWhenClosed = false
        panel.center()

        let root = AirTransferFlippedView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        root.wantsLayer = true
        root.layer?.backgroundColor = DS.current.window.cgColor

        scroll.frame = root.bounds
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autoresizingMask = [.width, .height]
        root.addSubview(scroll)

        codeOverlay.frame = root.bounds
        codeOverlay.wantsLayer = true
        codeOverlay.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
        codeOverlay.autoresizingMask = [.width, .height]
        codeOverlay.isHidden = true
        root.addSubview(codeOverlay)
        buildCodeCard(width: width, height: height)

        panel.contentView = root
        window = panel
    }

    public func show() {
        buildIfNeeded()
        // 打开窗口是一次明确的用户授权动作：若真源已启用发现，就在此时真正启动
        // Bonjour / socket / MCSession，而不是只在 UI 上显示「已启用」。
        if coordinator.syncStore.state().enabled { coordinator.start() }
        refresh()
        if let win = window { DurnWindowPresentation.present(win) }
    }

    /// 诊断专用：直接展示「本机匹配码」页，不占用网络、不伪造设备。
    public func showCodePageForDiagnostics() {
        // 必须先渲染界面 1：连接码页是叠加在设备列表上的，
        // 跳过 refresh 会让「主界面按钮是否存在」无法被真实断言。
        refresh()
        generateCode(self)
        if let win = window { DurnWindowPresentation.present(win) }
    }

    public var windowNumberForDiagnostics: Int { window?.windowNumber ?? -1 }
    public var diagnosticsContentView: NSView? { window?.contentView }

    // MARK: - 通用控件

    private func label(_ text: String, size: CGFloat = 12, bold: Bool = false,
                       color: NSColor? = nil, alignment: NSTextAlignment = .left) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = bold ? DS.Font.bold(size) : DS.Font.scaled(size)
        field.textColor = color ?? DS.current.text
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    private func button(_ title: String, _ action: Selector,
                        tint: NSColor? = nil, tag: Int = 0) -> NSButton {
        let control = NSButton(title: title, target: self, action: action)
        control.bezelStyle = .rounded
        control.font = DS.Font.scaled(12, weight: .medium)
        control.tag = tag
        if let tint { control.contentTintColor = tint }
        return control
    }

    private func card(_ page: NSView, x: CGFloat, y: CGFloat,
                      width: CGFloat, height: CGFloat) -> NSView {
        let view = AirTransferFlippedView(frame: NSRect(x: x, y: y, width: width, height: height))
        view.wantsLayer = true
        view.layer?.cornerRadius = DS.Radius.medium
        view.layer?.backgroundColor = DS.current.surface.cgColor
        view.layer?.borderColor = DS.current.border.cgColor
        view.layer?.borderWidth = 1
        page.addSubview(view)
        return view
    }

    private func add(_ text: String, to page: NSView, x: CGFloat, y: CGFloat,
                     width: CGFloat, height: CGFloat = 20, size: CGFloat = 12,
                     bold: Bool = false, color: NSColor? = nil) {
        let field = label(text, size: size, bold: bold, color: color)
        field.frame = NSRect(x: x, y: y, width: width, height: height)
        page.addSubview(field)
    }

    private func add(_ control: NSButton, to page: NSView, x: CGFloat, y: CGFloat,
                     width: CGFloat, height: CGFloat = 28) {
        control.frame = NSRect(x: x, y: y, width: width, height: height)
        page.addSubview(control)
        actionTitles.insert(control.title)
    }

    // MARK: - 界面 1：设备与功能列表

    private func refresh() {
        buildIfNeeded()
        let width = Self.windowWidth
        let page = AirTransferFlippedView(frame: NSRect(x: 0, y: 0, width: width, height: 1600))
        page.wantsLayer = true
        page.layer?.backgroundColor = DS.current.window.cgColor
        var y: CGFloat = 18

        add("隔空传送", to: page, x: 24, y: y, width: 340, height: 26, size: 18, bold: true)
        let settings = button("设置…", #selector(openSyncSettings(_:)))
        add(settings, to: page, x: width - 108, y: y + 1, width: 84)
        y += 30
        add("协作设备仅由蓝牙 / 局域网 Bonjour 实际发现；列表不编造设备名，连接码明文不上线。",
            to: page, x: 24, y: y, width: width - 48, height: 18, size: 11,
            color: DS.current.textTertiary)
        y += 26

        // 环境线索：全部来自真实系统状态 / coordinator 状态。
        let env = DurnAirTransferEnvironmentProbe.snapshot(
            status: coordinator.status(), includeSSID: includeSSID)
        let envCard = card(page, x: 20, y: y, width: width - 40, height: 142)
        add("协作环境", to: envCard, x: 16, y: 10, width: 240, height: 20, size: 12, bold: true)
        let ssidButton = button("读取 Wi-Fi 名称", #selector(readSSID(_:)))
        add(ssidButton, to: envCard, x: envCard.frame.width - 136, y: 8, width: 120, height: 24)
        // 本机识别以 hw.model 为准：设备名可被改成「ZYR’s 2022」，
        // 但真实型号（例如 2021 款 16 英寸）必须如实显示。
        let localModel = coordinator.deviceModel
        add("本机：\(coordinator.deviceName) · \(localModel.displayName) · \(localModel.identifier)",
            to: envCard, x: 16, y: 32, width: envCard.frame.width - 32, height: 20, size: 11)
        add("局域网发现：\(env.lanRunning ? "运行中" : "未启动") · 蓝牙通道：\(env.bluetoothChannelRunning ? "运行中" : "未启动") · 蓝牙授权：\(env.bluetoothAuthorization)",
            to: envCard, x: 16, y: 52, width: envCard.frame.width - 32, height: 20, size: 11)
        let ssidText = env.wifiSSID.map { " · SSID：\($0)" } ?? " · SSID：未读取"
        add("Wi-Fi 接口：\(env.wifiInterfaceName)\(ssidText) · 定位授权：\(env.locationAuthorization)",
            to: envCard, x: 16, y: 72, width: envCard.frame.width - 32, height: 20, size: 11)
        let boundary = label("已发现 \(env.discoveredCount) 台 / 已配对 \(env.pairedCount) 台 · " + env.note,
                            size: 10, color: DS.current.textTertiary)
        boundary.lineBreakMode = .byWordWrapping
        boundary.frame = NSRect(x: 16, y: 94, width: envCard.frame.width - 32, height: 40)
        envCard.addSubview(boundary)
        y += 150

        // 同步总开关：默认关闭，必须用户显式点按钮才启动广播 / socket / MCSession。
        let state = coordinator.syncStore.state()
        let banner = card(page, x: 20, y: y, width: width - 40, height: 46)
        add(state.enabled ? "本地发现已启用，Bonjour + TCP / Multipeer 正在广播" : "本地发现未启用，默认关闭，不广播、不开端口",
            to: banner, x: 16, y: 13, width: banner.frame.width - 190, height: 20, size: 12)
        if state.enabled {
            let restart = button("重启发现", #selector(restartDiscovery(_:)))
            add(restart, to: banner, x: banner.frame.width - 164, y: 9, width: 148, height: 28)
        } else {
            let enable = button("启用局域网 / 蓝牙发现", #selector(enableDiscovery(_:)), tint: DS.current.brand)
            add(enable, to: banner, x: banner.frame.width - 204, y: 9, width: 188, height: 28)
        }
        y += 56

        // 「我关联的设备」：真实已配对表，逐台列出真实可用功能。
        let paired = state.pairedDevices.filter { $0.trusted }
        let peers = coordinator.discoveredPeers
        add("我关联的设备", to: page, x: 24, y: y, width: 300, height: 22, size: 13, bold: true)
        add("\(paired.count) 台", to: page, x: width - 178, y: y + 2, width: 60, height: 18,
            size: 11, color: DS.current.textTertiary)
        let refreshButton = button("刷新", #selector(refreshAll(_:)))
        add(refreshButton, to: page, x: width - 108, y: y - 2, width: 84, height: 26)
        y += 30

        let shownPaired = Array(paired.prefix(3))
        let pairedRows = max(1, shownPaired.count)
        let pairedHeight = CGFloat(pairedRows) * 66 + 12
        let pairedCard = card(page, x: 20, y: y, width: width - 40, height: pairedHeight)
        if shownPaired.isEmpty {
            add("暂无已关联设备 · 对方输入本机连接码并经你确认后才会出现在这里", to: pairedCard,
                x: 16, y: 22, width: pairedCard.frame.width - 32, height: 22, size: 12,
                color: DS.current.textSecondary)
        } else {
            for (index, device) in shownPaired.enumerated() {
                let rowY = CGFloat(6 + index * 66)
                let online = peers.first { $0.deviceID == device.deviceID }
                let features = DurnAirTransferDeviceCapabilities.features(
                    paired: true, online: online != nil, channel: online?.channel)
                add(device.displayName, to: pairedCard, x: 16, y: rowY, width: 360, height: 20,
                    size: 13, bold: true)
                add(online == nil ? "离线 · 等待上线 · \(device.modelDisplay ?? "型号未上报")"
                        : "在线 · \(online?.channel.displayName ?? "") · \(device.modelDisplay ?? online?.model?.displayName ?? "型号未上报")",
                    to: pairedCard, x: 16, y: rowY + 22, width: 360, height: 18, size: 10,
                    color: DS.current.textTertiary)
                add(features.joined(separator: " · "), to: pairedCard,
                    x: 16, y: rowY + 40, width: pairedCard.frame.width - 240,
                    height: 20, size: 10, color: DS.current.textSecondary)
                let send = button("传送文本", #selector(sendToDevice(_:)),
                                  tint: DS.current.tealText, tag: index)
                add(send, to: pairedCard, x: pairedCard.frame.width - 174, y: rowY + 16,
                    width: 50, height: 28)
                let file = button("传送文件…", #selector(sendFile(_:)), tag: index)
                add(file, to: pairedCard, x: pairedCard.frame.width - 119, y: rowY + 16,
                    width: 60, height: 28)
                let sync = button("同步数据", #selector(syncData(_:)), tag: index)
                add(sync, to: pairedCard, x: pairedCard.frame.width - 54, y: rowY + 16,
                    width: 50, height: 28)
            }
            if paired.count > shownPaired.count {
                add("还有 \(paired.count - shownPaired.count) 台，前往「设置 → 设备与同步」查看全部",
                    to: page, x: 24, y: y + pairedHeight + 2, width: width - 48, height: 18,
                    size: 10, color: DS.current.textTertiary)
                y += 20
            }
        }
        y += pairedHeight + 10

        // 「附近设备」：真实 Bonjour / MPC 发现结果。
        add("附近设备", to: page, x: 24, y: y, width: 320, height: 22, size: 13, bold: true)
        y += 30
        let shownPeers = Array(peers.prefix(2))
        let nearbyHeight = CGFloat(max(1, shownPeers.count)) * 56 + 12
        let nearbyCard = card(page, x: 20, y: y, width: width - 40, height: nearbyHeight)
        if shownPeers.isEmpty {
            add("未发现设备 · 需在另一台 Mac 打开「隔空传送」并启用发现；列表不会编造设备名",
                to: nearbyCard, x: 16, y: 18, width: nearbyCard.frame.width - 32,
                height: 20, size: 12, color: DS.current.textSecondary)
        } else {
            for (index, peer) in shownPeers.enumerated() {
                let rowY = CGFloat(6 + index * 56)
                add(peer.name, to: nearbyCard, x: 16, y: rowY, width: 300, height: 20,
                    size: 13, bold: true)
                add("ID \(String(peer.deviceID.prefix(8)).uppercased()) · \(peer.channel.displayName) · \(peer.model?.displayName ?? "型号未上报") · \(coordinator.isPaired(peer.deviceID) ? "已配对" : "未配对")",
                    to: nearbyCard, x: 16, y: rowY + 22, width: nearbyCard.frame.width - 180,
                    height: 18, size: 10, color: DS.current.textTertiary)
                let connect = button("输入连接码连接", #selector(openCodePage(_:)), tag: index)
                add(connect, to: nearbyCard, x: nearbyCard.frame.width - 164, y: rowY + 12,
                    width: 148, height: 28)
            }
        }
        y += nearbyHeight + 12

        add("关联其他设备", to: page, x: 24, y: y, width: 300, height: 22, size: 13, bold: true)
        y += 28
        let associateCard = card(page, x: 20, y: y, width: width - 40, height: 52)
        add("在另一台设备输入本机 6 位连接码，即可向本机发起配对；连接码 5 分钟内有效",
            to: associateCard, x: 16, y: 16, width: associateCard.frame.width - 180,
            height: 20, size: 11, color: DS.current.textSecondary)
        let generate = button("生成本机连接码…", #selector(generateCode(_:)), tint: DS.current.brand)
        add(generate, to: associateCard, x: associateCard.frame.width - 174, y: 11,
            width: 158, height: 30)
        y += 62

        add("传给其他人", to: page, x: 24, y: y, width: 300, height: 22, size: 13, bold: true)
        y += 28
        let sendCard = card(page, x: 20, y: y, width: width - 40, height: 52)
        add("把剪贴板文本发送到所有在线的已配对设备，接收端确认后才写入",
            to: sendCard, x: 16, y: 16, width: sendCard.frame.width - 180,
            height: 20, size: 11, color: DS.current.textSecondary)
        let sendAll = button("发送剪贴板文本", #selector(sendClipboard(_:)), tint: DS.current.tealText)
        add(sendAll, to: sendCard, x: sendCard.frame.width - 174, y: 11, width: 158, height: 30)
        y += 62

        statusLabel.stringValue = coordinator.lastMessage
        statusLabel.font = DS.Font.scaled(11)
        statusLabel.textColor = DS.current.textSecondary
        statusLabel.frame = NSRect(x: 24, y: y + 2, width: width - 48, height: 20)
        page.addSubview(statusLabel)
        y += 34

        page.setFrameSize(NSSize(width: width, height: max(y, Self.windowHeight - 40)))
        scroll.documentView = page
        // 翻转坐标系下 (0,0) 就是文档顶部；避免刷新后停留在上次的滚动位置。
        scroll.contentView.scroll(to: .zero)
    }

    // MARK: - 界面 2：本机匹配码

    private func buildCodeCard(width: CGFloat, height: CGFloat) {
        let cardWidth: CGFloat = 520
        let cardHeight: CGFloat = 452
        let cardX = (width - cardWidth) / 2
        let cardY = (height - cardHeight) / 2
        codeCard.frame = NSRect(x: cardX, y: cardY, width: cardWidth, height: cardHeight)
        codeCard.wantsLayer = true
        codeCard.layer?.cornerRadius = DS.Radius.medium
        codeCard.layer?.backgroundColor = DS.current.surface.cgColor
        codeCard.layer?.borderColor = DS.current.border.cgColor
        codeCard.layer?.borderWidth = 1
        codeOverlay.addSubview(codeCard)

        let close = button("关闭", #selector(closeCodePage(_:)))
        add(close, to: codeCard, x: cardWidth - 84, y: 12, width: 68, height: 26)

        let centeredTitle = label("本机匹配码", size: 18, bold: true, alignment: .center)
        centeredTitle.frame = NSRect(x: 20, y: 18, width: cardWidth - 40, height: 26)
        codeCard.addSubview(centeredTitle)

        let centeredSubtitle = label("匹配码 5 分钟内有效 · 仅保存在本机，明文不上线",
                                    size: 11, color: DS.current.textTertiary, alignment: .center)
        centeredSubtitle.frame = NSRect(x: 20, y: 48, width: cardWidth - 40, height: 18)
        codeCard.addSubview(centeredSubtitle)

        let boxWidth: CGFloat = 58
        let gap: CGFloat = 10
        let total = boxWidth * 6 + gap * 5
        let startX = (cardWidth - total) / 2
        for index in 0..<6 {
            let box = AirTransferFlippedView(frame: NSRect(
                x: startX + CGFloat(index) * (boxWidth + gap), y: 78,
                width: boxWidth, height: 68))
            box.wantsLayer = true
            box.layer?.cornerRadius = DS.Radius.small
            box.layer?.backgroundColor = DS.current.surfaceAlt.cgColor
            codeCard.addSubview(box)
            let digit = digitLabels[index]
            digit.font = DS.Font.digits(30, weight: .semibold)
            digit.textColor = DS.current.tealText
            digit.alignment = .center
            digit.frame = NSRect(x: 0, y: 12, width: boxWidth, height: 44)
            box.addSubview(digit)
        }

        countdownLabel.font = DS.Font.digits(12)
        countdownLabel.textColor = DS.current.textSecondary
        countdownLabel.alignment = .center
        countdownLabel.frame = NSRect(x: 20, y: 152, width: cardWidth - 40, height: 20)
        codeCard.addSubview(countdownLabel)

        let copy = button("复制", #selector(copyCode(_:)))
        add(copy, to: codeCard, x: 20, y: 178, width: 96, height: 28)
        let regenerate = button("重新生成", #selector(regenerateCode(_:)))
        add(regenerate, to: codeCard, x: 122, y: 178, width: 96, height: 28)
        let invalidate = button("作废", #selector(invalidateCode(_:)), tint: DS.current.warning)
        add(invalidate, to: codeCard, x: 224, y: 178, width: 96, height: 28)

        codeHintLabel.stringValue = "请在另一台设备的「隔空传送」中输入上方连接码，向本机发起配对"
        codeHintLabel.font = DS.Font.scaled(11)
        codeHintLabel.textColor = DS.current.textSecondary
        codeHintLabel.alignment = .center
        codeHintLabel.lineBreakMode = .byWordWrapping
        codeHintLabel.frame = NSRect(x: 20, y: 214, width: cardWidth - 40, height: 32)
        codeCard.addSubview(codeHintLabel)

        let separator = NSBox(frame: NSRect(x: 20, y: 252, width: cardWidth - 40, height: 1))
        separator.boxType = .separator
        codeCard.addSubview(separator)

        add("连接到其他设备", to: codeCard, x: 20, y: 262, width: cardWidth - 40,
            height: 20, size: 12, bold: true)
        add("输入对方设备显示的连接码", to: codeCard, x: 20, y: 286, width: 180,
            height: 20, size: 11, color: DS.current.textTertiary)

        connectInput.font = DS.Font.digits(14)
        connectInput.placeholderString = "6 位数字"
        connectInput.bezelStyle = .roundedBezel
        connectInput.frame = NSRect(x: 20, y: 310, width: 148, height: 28)
        codeCard.addSubview(connectInput)

        peerPopup.frame = NSRect(x: 176, y: 308, width: 200, height: 30)
        peerPopup.font = DS.Font.scaled(11)
        codeCard.addSubview(peerPopup)

        let connect = button("连接", #selector(connectWithCode(_:)), tint: DS.current.brand)
        add(connect, to: codeCard, x: 384, y: 309, width: 116, height: 30)

        connectResultLabel.stringValue = Self.idleConnectHint
        connectResultLabel.font = DS.Font.scaled(11)
        connectResultLabel.textColor = DS.current.textSecondary
        connectResultLabel.lineBreakMode = .byWordWrapping
        connectResultLabel.frame = NSRect(x: 20, y: 348, width: cardWidth - 40, height: 44)
        codeCard.addSubview(connectResultLabel)

        add("配对请求经网络只传连接码摘要；对方仍需在本机人工确认才会建立信任。",
            to: codeCard, x: 20, y: 402, width: cardWidth - 40, height: 20, size: 10,
            color: DS.current.textTertiary)
    }

    private func updateCodeViews() {
        let now = Date().timeIntervalSince1970
        let active = codeStore.active(at: now)
        let digits: [Character] = Array(active?.code ?? "------")
        for index in 0..<6 {
            digitLabels[index].stringValue = index < digits.count ? String(digits[index]) : "–"
            digitLabels[index].textColor = active == nil
                ? DS.current.textTertiary : DS.current.tealText
        }
        countdownLabel.stringValue = active.map {
            let remaining = $0.remainingSeconds(at: now)
            return String(format: "剩余 %02d:%02d · 过期后需重新生成", remaining / 60, remaining % 60)
        } ?? "连接码已过期或已作废 · 点「重新生成」"
        codeHintLabel.stringValue = active == nil
            ? "当前没有有效连接码，对方无法用旧码连接本机"
            : "请在另一台设备的「隔空传送」中输入上方连接码，向本机发起配对"

        peerPopup.removeAllItems()
        let peers = coordinator.discoveredPeers
        if peers.isEmpty {
            peerPopup.addItem(withTitle: "未发现设备")
            peerPopup.itemArray.first?.isEnabled = false
        } else {
            for peer in peers {
                peerPopup.addItem(withTitle: "\(peer.name) · ID \(String(peer.deviceID.prefix(8)).uppercased()) · \(peer.channel == .lan ? "局域网" : "蓝牙")")
                peerPopup.itemArray.last?.representedObject = peer.key
            }
        }
    }

    private func showCodePage() {
        codePageVisible = true
        codeOverlay.isHidden = false
        updateCodeViews()
        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(
            timeInterval: 1, target: self, selector: #selector(tick(_:)),
            userInfo: nil, repeats: true)
    }

    @objc private func tick(_ timer: Timer) {
        // 过期后立刻把码置为不可用状态，界面不继续显示旧数字。
        updateCodeViews()
        if codeStore.active() == nil { countdownTimer?.invalidate(); countdownTimer = nil }
    }

    private func hideCodePage() {
        codePageVisible = false
        codeOverlay.isHidden = true
        countdownTimer?.invalidate()
        countdownTimer = nil
        refresh()
    }

    // MARK: - 真实动作

    @objc private func openSyncSettings(_ sender: NSButton) {
        DurnEventLog.record("air transfer open sync settings")
        DurnSettingsWindowController.shared.show(tab: .sync)
    }

    @objc private func readSSID(_ sender: NSButton) {
        includeSSID = true
        DurnEventLog.record("air transfer read ssid")
        refresh()
    }

    @objc private func refreshAll(_ sender: NSButton) {
        refresh()
    }

    @objc private func restartDiscovery(_ sender: NSButton) {
        coordinator.restart()
        DurnEventLog.record("air transfer restart discovery")
        refresh()
    }

    @objc private func enableDiscovery(_ sender: NSButton) {
        // 真实改写 SyncState 并重启 Bonjour / socket / MCSession，不是只改个 UI 开关。
        coordinator.updateState { state in
            state.enabled = true
            state.lanEnabled = true
            state.bluetoothEnabled = true
        }
        DurnEventLog.record("air transfer enable discovery")
        refresh()
    }

    @objc private func generateCode(_ sender: Any) {
        currentCode = coordinator.issueAirTransferCode()
        connectResultLabel.stringValue = Self.idleConnectHint
        DurnEventLog.record("air transfer issue code")
        showCodePage()
    }

    @objc private func openCodePage(_ sender: NSButton) {
        currentCode = codeStore.active() ?? coordinator.issueAirTransferCode()
        DurnEventLog.record("air transfer open code page")
        showCodePage()
    }

    @objc private func regenerateCode(_ sender: NSButton) {
        currentCode = coordinator.issueAirTransferCode()
        connectResultLabel.stringValue = "已生成新连接码，旧码立即失效"
        notify(.info, "已生成新连接码", "旧连接码立即失效")
        DurnEventLog.record("air transfer regenerate code")
        showCodePage()
    }

    @objc private func copyCode(_ sender: NSButton) {
        guard let code = codeStore.active()?.code else {
            connectResultLabel.stringValue = "当前没有有效连接码，不能复制"
            notify(.warning, "没有可复制的连接码", "请先生成本机连接码")
            return
        }
        NSPasteboard.general.clearContents()
        let worked = NSPasteboard.general.setString(code, forType: .string)
        connectResultLabel.stringValue = worked
            ? "已复制 6 位连接码到剪贴板"
            : "复制失败：系统剪贴板不可用"
        notify(worked ? .success : .error,
               worked ? "连接码已复制" : "连接码复制失败",
               worked ? "6 位连接码 5 分钟内有效" : "系统剪贴板不可用")
        DurnEventLog.record("air transfer copy code")
    }

    @objc private func invalidateCode(_ sender: NSButton) {
        coordinator.invalidateAirTransferCode()
        connectResultLabel.stringValue = "连接码已作废，对方无法再用它连接本机"
        notify(.info, "连接码已作废", "对方无法再用它连接本机")
        DurnEventLog.record("air transfer invalidate code")
        updateCodeViews()
    }

    @objc private func closeCodePage(_ sender: NSButton) {
        hideCodePage()
    }

    @objc private func connectWithCode(_ sender: NSButton) {
        let raw = connectInput.stringValue
        let peerKey = peerPopup.selectedItem?.representedObject as? String
        let result = coordinator.connect(withAirTransferCode: raw, peerKey: peerKey)
        switch result {
        case .sent(let name):
            connectResultLabel.stringValue = "已向 \(name) 发送配对请求，等待对方在本机确认"
            notify(.success, "配对请求已发送", "已向 \(name) 发送，等待对方确认")
        case .invalidCode:
            connectResultLabel.stringValue = "连接码格式不正确：必须是 6 位数字"
            notify(.error, "连接码格式不正确", "必须是 6 位数字")
        case .noPeers:
            connectResultLabel.stringValue = "未发现可连接设备：需两台机器同时启用局域网 / 蓝牙发现"
            notify(.warning, "未发现可连接设备", "两台机器需同时启用局域网或蓝牙发现")
        case .needsPeerSelection:
            connectResultLabel.stringValue = "发现多台设备，请在下拉框中明确选择目标"
            notify(.warning, "请选择目标设备", "发现多台设备，请在下拉框中明确选择")
        case .peerOffline:
            connectResultLabel.stringValue = "所选设备已不在线，请刷新后重试"
            notify(.error, "所选设备已不在线", "请刷新设备列表后重试")
        }
        DurnEventLog.record("air transfer connect result = \(result)")
    }

    @objc private func sendClipboard(_ sender: NSButton) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            refresh()
            statusLabel.stringValue = "剪贴板没有文本内容，未发送"
            notify(.warning, "隔空传送未发送", "剪贴板没有文本内容")
            return
        }
        coordinator.sendText(text, note: "隔空传送")
        notifySyncOutcome("隔空传送")
        DurnEventLog.record("air transfer send clipboard")
        refresh()
    }

    private func notifySyncOutcome(_ title: String) {
        let outcome = coordinator.lastOutcome
        let kind: DurnNotice.Kind
        switch outcome.kind {
        case .info: kind = .info
        case .success: kind = .success
        case .warning: kind = .warning
        case .failure: kind = .error
        }
        notify(kind, title, outcome.message)
    }

    @objc private func sendToDevice(_ sender: NSButton) {
        let paired = coordinator.syncStore.state().pairedDevices.filter { $0.trusted }
        guard sender.tag < paired.count else { return }
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            refresh()
            statusLabel.stringValue = "剪贴板没有文本内容，未发送"
            notify(.warning, "隔空传送未发送", "剪贴板没有文本内容")
            return
        }
        let target = paired[sender.tag]
        coordinator.sendText(text, to: target.deviceID, note: "隔空传送给 \(target.name)")
        notifySyncOutcome("隔空传送给 \(target.name)")
        DurnEventLog.record("air transfer send to paired device")
        refresh()
    }

    @objc private func sendFile(_ sender: NSButton) {
        let paired = coordinator.syncStore.state().pairedDevices.filter { $0.trusted }
        guard sender.tag < paired.count else { return }
        let target = paired[sender.tag]
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "选择要传送给「\(target.name)」的文件"
        panel.prompt = "传送"
        guard let hostWindow = window else { return }
        panel.beginSheetModal(for: hostWindow) { [weak self] response in
            guard response == .OK, let self = self, let url = panel.url else { return }
            self.sendFileToDevice(url: url, to: target.deviceID, name: target.name)
        }
    }

    private func sendFileToDevice(url: URL, to deviceID: String, name targetName: String) {
        guard let data = try? Data(contentsOf: url) else {
            statusLabel.stringValue = "无法读取文件 \(url.lastPathComponent)"
            notify(.error, "文件未发送", "无法读取 \(url.lastPathComponent)")
            refresh()
            return
        }
        let ok = coordinator.sendFile(data, name: url.lastPathComponent, to: deviceID)
        if !ok { statusLabel.stringValue = coordinator.lastMessage }
        notifySyncOutcome("传送文件给 \(targetName)")
        DurnEventLog.record("air transfer send file to \(targetName)")
        refresh()
    }

    @objc private func syncData(_ sender: NSButton) {
        coordinator.syncNow()
        notifySyncOutcome("同步")
        DurnEventLog.record("air transfer sync now")
        refresh()
    }

    // MARK: - 诊断用真实动作入口（走与按钮完全相同的实现，不另写一份假动作）

    public func copyCodeForDiagnostics() -> Bool {
        let previous = NSPasteboard.general.string(forType: .string)
        copyCode(NSButton())
        let worked = NSPasteboard.general.string(forType: .string) == codeStore.active()?.code
        NSPasteboard.general.clearContents()
        if let previous { _ = NSPasteboard.general.setString(previous, forType: .string) }
        return worked
    }

    public func connectResultForDiagnostics(_ raw: String) -> String {
        connectInput.stringValue = raw
        connectWithCode(NSButton())
        return connectResultLabel.stringValue
    }

    public func invalidateCodeForDiagnostics() -> Bool {
        invalidateCode(NSButton())
        return codeStore.active() == nil
    }

    /// 诊断门禁：用真实数据驱动「传送文件」走与按钮完全相同的协调器链路，
    /// 不经过 NSOpenPanel。返回发送是否成功（目标在线且已配对）。
    @discardableResult
    public func sendFileForDiagnostics(data: Data, name: String, to deviceID: String) -> Bool {
        let ok = coordinator.sendFile(data, name: name, to: deviceID)
        refresh()
        return ok
    }

    // MARK: - 诊断用真实状态

    public func stateForDiagnostics() -> DurnAirTransferWindowState {
        let state = coordinator.syncStore.state()
        let peers = coordinator.discoveredPeers
        let paired = state.pairedDevices.filter { $0.trusted }
        let env = DurnAirTransferEnvironmentProbe.snapshot(
            status: coordinator.status(), includeSSID: includeSSID)
        let code = codeStore.active()
        return DurnAirTransferWindowState(
            page: codePageVisible ? "code" : "devices",
            localDeviceName: coordinator.deviceName,
            localDeviceModelIdentifier: coordinator.deviceModel.identifier,
            localDeviceModelName: coordinator.deviceModel.displayName,
            localDeviceModelYear: coordinator.deviceModel.year,
            pairedDeviceNames: paired.map(\.name),
            pairedDeviceModels: paired.map { $0.modelDisplay ?? "型号未上报" },
            discoveredDeviceNames: peers.map(\.name),
            discoveredDeviceModels: peers.map { $0.model?.displayName ?? "型号未上报" },
            featureRows: paired.prefix(3).map { device in
                DurnAirTransferDeviceCapabilities.features(
                    paired: true,
                    online: peers.contains { $0.deviceID == device.deviceID },
                    channel: peers.first { $0.deviceID == device.deviceID }?.channel
                ).joined(separator: " · ")
            },
            connectionCode: code?.code ?? "",
            codeIsSixDigits: code?.isSixDigits ?? false,
            codeRemainingSeconds: code?.remainingSeconds(at: Date().timeIntervalSince1970) ?? 0,
            codeTTLSeconds: Int(DurnAirTransferCodePolicy.ttlSeconds),
            environment: env,
            statusText: coordinator.lastMessage,
            actionTitles: actionTitles.sorted(),
            codeDigitLabels: digitLabels.map(\.stringValue)
        )
    }
}

public struct DurnAirTransferWindowState: Codable, Equatable {
    public var page: String
    /// 本机真实设备名 / 硬件型号（hw.model）与其市场名、年份。
    public var localDeviceName: String
    public var localDeviceModelIdentifier: String
    public var localDeviceModelName: String
    public var localDeviceModelYear: Int?
    public var pairedDeviceNames: [String]
    public var pairedDeviceModels: [String]
    public var discoveredDeviceNames: [String]
    public var discoveredDeviceModels: [String]
    public var featureRows: [String]
    public var connectionCode: String
    public var codeIsSixDigits: Bool
    public var codeRemainingSeconds: Int
    public var codeTTLSeconds: Int
    public var environment: DurnAirTransferEnvironment
    public var statusText: String
    public var actionTitles: [String]
    public var codeDigitLabels: [String]
}

/// 每台设备「对应的功能」只列真实存在的能力，不写占位文案。
public enum DurnAirTransferDeviceCapabilities {
    public static func features(paired: Bool, online: Bool,
                                channel: SyncChannel?) -> [String] {
        guard paired else {
            return ["输入连接码配对", "接收端人工确认后建立信任"]
        }
        guard online else {
            return ["离线 · 需等待设备上线", "配对记录已保存在本机"]
        }
        var result = [
            channel == .bluetooth ? "蓝牙 / 点对点" : "局域网 Bonjour + TCP",
            "发送剪贴板文本",
            "发送文件",
            "同步词库 / 常用语 / 提示词 / 偏好",
        ]
        if channel == nil { result[0] = "通道未知 · 仅本机记录" }
        return result
    }
}
