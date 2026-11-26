// 安装辅助：调用 Carbon TIS 让系统立即认识新安装的输入法，并查询它是否已可见。
// 用法：
//   register-input-source register <Durn.app 路径>
//   register-input-source find <TISInputSourceID>
import Foundation
import Carbon

func allInputSources(_ includeAllInstalled: Bool) -> [TISInputSource] {
    (TISCreateInputSourceList(nil, includeAllInstalled)?.takeRetainedValue() as? [TISInputSource]) ?? []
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
    let bundleID = arguments.count > 3 ? arguments[3] : String(target.split(separator: ".").dropLast().joined(separator: "."))

    let visible = allInputSources(false)
    let all = allInputSources(true)
    print("enumeration includeAllInstalled=false count=\(visible.count) | true count=\(all.count)")

    // 对照自检：这一台机器已知可用的第三方输入法必须能被枚举到，
    // 否则说明探针本身失效，结论不可用。
    let references = ["im.rime.inputmethod.Squirrel.Hans", "com.tencent.inputmethod.wetype.pinyin"]
    let allIDs = Set(all.map { stringProperty($0, kTISPropertyInputSourceID) })
    let missingRefs = references.filter { !allIDs.contains($0) }
    if missingRefs.isEmpty {
        print("selfcheck ok: Squirrel/WeType 均在列表中")
    } else {
        print("WARNING 探针不可信：枚举不到对照输入法 \(missingRefs.joined(separator: ", "))，本次结论不可用")
    }

    // family 只用于展示；判定不能依赖它，否则过滤条件本身会制造漏判。
    let family = all.filter {
        stringProperty($0, kTISPropertyBundleID) == bundleID
            || stringProperty($0, kTISPropertyInputSourceID) == bundleID
            || stringProperty($0, kTISPropertyInputSourceID).hasPrefix(bundleID + ".")
    }
    print("bundle=\(bundleID) sources=\(family.count)")
    for source in family {
        print("  id=\(stringProperty(source, kTISPropertyInputSourceID))"
            + " enabled=\(boolProperty(source, kTISPropertyInputSourceIsEnabled))"
            + " selectable=\(boolProperty(source, kTISPropertyInputSourceIsSelectCapable))")
    }

    // 直接在 includeAllInstalled=true 的全量列表里精确匹配 source ID。
    if all.contains(where: { stringProperty($0, kTISPropertyInputSourceID) == target }) {
        print("found id=\(target)")
    } else {
        print("NOT_FOUND \(target)")
        exit(1)
    }
default:
    FileHandle.standardError.write("unknown command: \(arguments[1])\n".data(using: .utf8)!)
    exit(2)
}
