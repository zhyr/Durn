// 安装辅助：调用 Carbon TIS 让系统立即认识新安装的输入法，并查询它是否已可见。
// 用法：
//   register-input-source register <Durn.app 路径>
//   register-input-source find <TISInputSourceID>
import Foundation
import Carbon

func allInputSources() -> [TISInputSource] {
    (TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
}

func stringProperty(_ source: TISInputSource, _ key: CFString) -> String {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return "" }
    return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? String ?? ""
}

func boolProperty(_ source: TISInputSource, _ key: CFString) -> Bool {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return false }
    return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? Bool ?? false
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write("usage: register-input-source register <bundle> | find <source-id>\n".data(using: .utf8)!)
    exit(2)
}

switch arguments[1] {
case "register":
    let bundleURL = URL(fileURLWithPath: arguments[2]) as CFURL
    let status = TISRegisterInputSource(bundleURL)
    print("TISRegisterInputSource status=\(status)")
    exit(status == noErr ? 0 : 1)
case "find":
    let target = arguments[2]
    var matches = 0
    for source in allInputSources() where stringProperty(source, kTISPropertyInputSourceID) == target {
        matches += 1
        let enabled = boolProperty(source, kTISPropertyInputSourceIsEnabled)
        let selectable = boolProperty(source, kTISPropertyInputSourceIsSelectCapable)
        print("found id=\(target) enabled=\(enabled) selectable=\(selectable)")
    }
    if matches == 0 {
        print("NOT_FOUND \(target)")
        exit(1)
    }
default:
    FileHandle.standardError.write("unknown command: \(arguments[1])\n".data(using: .utf8)!)
    exit(2)
}
