import AppKit
import InputMethodKit
import DurnInputService

// IMKServer 通过 Info.plist 的类名反射创建控制器；这里输出一次类名，
// 同时保证控制器符号不被链接器丢弃。
FileHandle.standardError.write("[durn-imk] controller=\(DurnInputController.self)\n".data(using: .utf8)!)

let bundle = Bundle.main
let connectionName = bundle.infoDictionary?["InputMethodConnectionName"] as? String ?? "Durn_1_Connection"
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
