import AppKit
import Carbon
import InputMethodKit
import DurnInputService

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
    default:
        print("usage: Durn [--register-input-source|--enable-input-source|--select-input-source]")
        exit(2)
    }
}

// IMKServer 通过 Info.plist 的类名反射创建控制器；这里输出一次类名，
// 同时保证控制器符号不被链接器丢弃。
FileHandle.standardError.write("[durn-imk] controller=\(DurnInputController.self)\n".data(using: .utf8)!)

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
application.run()
_ = server
