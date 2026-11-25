// 变体实验探针：枚举 TIS 输入源，逐个变体报告是否出现。
// 用法：variant-probe <bundle-id> [<bundle-id> ...]
// 输出为稳定格式，便于脚本 grep：
//   probe      includeAllInstalled=false count=<n> | true count=<m>
//   selfcheck  Squirrel=<present|absent> WeType=<present|absent> ok=<bool>
//   source     id=<source-id> bundle=<bundle-id> enabled=<b> selectable=<b>    （ID 或 bundle 含 durn 的源）
//   variant    <target> exact-id=<yes|no> bundle-hits=<n> ids=<a,b|-> enabled-any=<yes|no>
//
// 匹配规则刻意收紧为「精确相等」：source id == target 或 bundle id == target。
// 之前用 sid.hasPrefix(target + ".") 会把 com.durn.inputmethod.trusted 误判成
// com.durn.inputmethod 命中，必须避免这种假阳性。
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
        print("source     id=\(sourceID) bundle=\(bundleID)"
            + " enabled=\(flag(source, kTISPropertyInputSourceIsEnabled))"
            + " selectable=\(flag(source, kTISPropertyInputSourceIsSelectCapable))")
    }
}

for target in targets {
    let exact = all.contains { str($0, kTISPropertyInputSourceID) == target }
    let hits = all.filter {
        str($0, kTISPropertyBundleID) == target || str($0, kTISPropertyInputSourceID) == target
    }
    let ids = hits.map { str($0, kTISPropertyInputSourceID) }.sorted()
    let anyEnabled = hits.contains { flag($0, kTISPropertyInputSourceIsEnabled) }
    print("variant    \(target) exact-id=\(exact ? "yes" : "no") bundle-hits=\(hits.count)"
        + " ids=\(ids.isEmpty ? "-" : ids.joined(separator: ",")) enabled-any=\(anyEnabled ? "yes" : "no")")
}
