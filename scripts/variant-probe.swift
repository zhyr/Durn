// 变体实验探针：枚举 TIS 输入源，逐个变体报告是否出现。
// 用法：variant-probe <bundle-id> [<bundle-id> ...]
// 输出为稳定格式，便于脚本 grep：
//   probe      includeAllInstalled=false count=<n> | true count=<m>
//   selfcheck  Squirrel=<present|absent> WeType=<present|absent>
//   variant    <bundle-id> FOUND id=<source-id> enabled=<b> selectable=<b> | ABSENT
//   durn-family <source-id> bundle=<bundle-id>      （所有 ID 含 durn 的源，便于发现意外 ID）
import Foundation
import Carbon

let referenceIDs = ["im.rime.inputmethod.Squirrel.Hans", "com.tencent.inputmethod.wetype.pinyin"]

func sources(_ includeAllInstalled: Bool) -> [TISInputSource] {
    guard let list = TISCreateInputSourceList(nil, includeAllInstalled)?.takeRetainedValue() else { return [] }
    return list as? [TISInputSource] ?? []
}

func str(_ source: TISInputSource, _ key: CFString) -> String {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return "" }
    return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? String ?? ""
}

func flag(_ source: TISInputSource, _ key: CFString) -> Bool {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return false }
    return (Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? Bool) ?? false
}

let targets = Array(CommandLine.arguments.dropFirst())
guard !targets.isEmpty else {
    FileHandle.standardError.write("usage: variant-probe <bundle-id> [...]\n".data(using: .utf8)!)
    exit(2)
}

let visible = sources(false)
let all = sources(true)
print("probe      includeAllInstalled=false count=\(visible.count) | true count=\(all.count)")

let allIDs = Set(all.map { str($0, kTISPropertyInputSourceID) })
let selfCheckOK = referenceIDs.allSatisfy { allIDs.contains($0) }
print("selfcheck  Squirrel=\(allIDs.contains(referenceIDs[0]) ? "present" : "absent") WeType=\(allIDs.contains(referenceIDs[1]) ? "present" : "absent") ok=\(selfCheckOK)")

for source in all {
    let sourceID = str(source, kTISPropertyInputSourceID)
    let bundleID = str(source, kTISPropertyBundleID)
    if sourceID.lowercased().contains("durn") || bundleID.lowercased().contains("durn") {
        print("durn-family \(sourceID) bundle=\(bundleID)")
    }
}

for target in targets {
    // 现代形态（ComponentInputModeDict）的 source id 是 "<bundle-id>.<mode>"；
    // 传统形态（Hallelujah 式）的 source id 就是 bundle id 本身。
    let matched = all.filter {
        let sid = str($0, kTISPropertyInputSourceID)
        let bid = str($0, kTISPropertyBundleID)
        return bid == target || sid == target || sid.hasPrefix(target + ".")
    }
    if matched.isEmpty {
        print("variant    \(target) ABSENT")
    } else {
        for source in matched {
            let sid = str(source, kTISPropertyInputSourceID)
            print("variant    \(target) FOUND id=\(sid) enabled=\(flag(source, kTISPropertyInputSourceIsEnabled)) selectable=\(flag(source, kTISPropertyInputSourceIsSelectCapable))")
        }
    }
}
