import AppKit
import Carbon
import DurnProtocol
import Foundation

// K-035 建立、K-039 扩展为四动作的 Carbon 全局热键层。
//
// 诚实边界（k035_probe4 实测）：
//   RegisterEventHotKey / InstallEventHandler 都返回 0，但命令行进程
//   frontmost=nil、LOCAL_KEYS=[]、FIRED_IDS=[] —— 合成 CGEvent 被投递给真正的
//   前台应用，probe 进程根本收不到。所以「注册成功」绝不等于「回调已验证」。
//   真实物理按键是否触发，只能由装机后实机验收；本文件的报告把两者分开记录。
//
// 另一个真实约束：Carbon 热键是系统级消费，回调里无法把按键「还给」宿主。
// 因此按需求文本默认只全局注册 Ctrl+1（截图）与 Ctrl+Command+S（录屏）；
// Ctrl+A（行首）与 Command+S（保存）默认只走 IMK 通道，用户可在窗口里
// 显式开启全局注册并自行承担占用宿主快捷键的后果。

public struct DurnGlobalHotKeyReport: Codable, Equatable {
    public var handlerInstalled: Bool
    public var registeredActions: [String]
    public var registrationFailures: [String]
    /// 自动化环境永远为 false：Carbon 回调不能由合成事件验证，必须实机物理按键。
    public var callbackVerified: Bool
    public var limitation: String

    public var healthy: Bool {
        handlerInstalled && registeredActions.count > 0 && registrationFailures.isEmpty
    }
}

/// C 函数指针回调：不能捕获 Swift 上下文，通过 userData 传回 registry。
private let durnHotKeyCallback: EventHandlerUPP = { _, event, userData -> OSStatus in
    guard let event, let userData else { return noErr }
    var hkID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
    guard status == noErr else { return noErr }
    guard let action = DurnHotKeyCatalog.all.first(where: { $0.carbonID == hkID.id }) else {
        return noErr
    }
    let registry = Unmanaged<DurnGlobalHotKeys>.fromOpaque(userData).takeUnretainedValue()
    // Carbon 回调在系统事件线程，AppKit UI 必须回主线程。
    DispatchQueue.main.async { registry.fire(action) }
    return noErr
}

public final class DurnGlobalHotKeys {
    public static let shared = DurnGlobalHotKeys()

    private let signature: OSType = 0x4455524E // 'DURN'
    private var handlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var handler: ((DurnHotKeyID, DurnQuickTranslateSource) -> Void)?
    private var didVerifyCallback = false

    public private(set) var report = DurnGlobalHotKeyReport(
        handlerInstalled: false, registeredActions: [], registrationFailures: [],
        callbackVerified: false,
        limitation: "Carbon 回调只能由真实 HID 按键触发；自动化进程无法合成，需实机验收")

    private init() {}

    /// KeyEventModifiers → Carbon RegisterEventHotKey 的修饰键位掩码。
    /// 只认四个功能修饰键，Caps Lock / Function 不参与注册。
    public static func carbonModifiers(_ value: KeyEventModifiers) -> UInt32 {
        var bits: UInt32 = 0
        if value.contains(.control) { bits |= UInt32(controlKey) }
        if value.contains(.command) { bits |= UInt32(cmdKey) }
        if value.contains(.option) { bits |= UInt32(optionKey) }
        if value.contains(.shift) { bits |= UInt32(shiftKey) }
        return bits
    }

    /// 由 IMK 入口在 application.run() 之前调用。重复调用会先注销旧注册。
    @discardableResult
    public func register(settings: DurnQuickTranslateSettings,
                         keyBindings: DurnSettings? = nil,
                         handler: @escaping (DurnHotKeyID, DurnQuickTranslateSource) -> Void)
        -> DurnGlobalHotKeyReport {
        unregister()
        self.handler = handler

        guard settings.globalHotKeysEnabled else {
            report = DurnGlobalHotKeyReport(
                handlerInstalled: false, registeredActions: [], registrationFailures: [],
                callbackVerified: false, limitation: "全局热键已在设置中关闭")
            return report
        }

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(GetApplicationEventTarget(),
                                                durnHotKeyCallback, 1, &spec,
                                                selfPtr, &handlerRef)
        guard installStatus == noErr, handlerRef != nil else {
            report = DurnGlobalHotKeyReport(
                handlerInstalled: false, registeredActions: [],
                registrationFailures: ["InstallEventHandler status=\(installStatus)"],
                callbackVerified: false,
                limitation: "Carbon 事件处理器安装失败")
            return report
        }

        var registered: [String] = []
        var failures: [String] = []
        for id in DurnHotKeyCatalog.all {
            guard DurnHotKeyCatalog.isGloballyRegistered(id, settings: settings),
                  let binding = DurnHotKeyCatalog.optionalBinding(id, settings: keyBindings) else {
                continue
            }
            let hotKeyID = EventHotKeyID(signature: signature, id: id.carbonID)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(binding.keyCode),
                                             Self.carbonModifiers(binding.modifiers),
                                             hotKeyID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                hotKeyRefs.append(ref)
                registered.append("\(binding.label):\(id.rawValue)")
            } else {
                // 常见于被其它应用抢注同一组合键；如实报出，不静默当成成功。
                failures.append("\(binding.label) status=\(status)")
            }
        }

        report = DurnGlobalHotKeyReport(
            handlerInstalled: true,
            registeredActions: registered,
            registrationFailures: failures,
            callbackVerified: didVerifyCallback,
            limitation: "注册 status=0 只证明系统接受了热键；回调需实机物理按键验收（自动化合成事件投递给前台应用，本进程收不到）")
        return report
    }

    public func unregister() {
        for ref in hotKeyRefs { UnregisterEventHotKey(ref) }
        hotKeyRefs.removeAll()
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
        handler = nil
    }

    /// 只有真正收到 Carbon 事件时才调用；诊断可以据此把 callbackVerified 置真。
    fileprivate func fire(_ action: DurnHotKeyID) {
        didVerifyCallback = true
        report.callbackVerified = true
        handler?(action, .globalHotKey)
    }

    deinit { unregister() }
}
