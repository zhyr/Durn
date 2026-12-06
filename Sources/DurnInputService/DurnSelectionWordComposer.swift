import AppKit
import DurnEngines
import DurnProtocol
import DurnRuntime
import DurnStorage
import Foundation

// 选中组词：把辅助功能读到的当前焦点应用选中文字组成新词，
// 真正写入 user_dictionary，并立即注入共享原生引擎参与候选。
//
// 硬约束：
//   · 选区只走真实 AX 链路（DurnSelectedTextReader.systemAXSelection），
//     不读剪贴板、不手填；没读到选中文字时返回 consumed=false 让按键放行。
//   · 写入与候选注入都走既有 DictionaryRepository / DurnNativeEngine 接口，
//     不改候选排序与词典加载逻辑。
//   · 事件日志只记动作与长度，不写用户选中的内容。

public struct DurnSelectionWordComposeResult: Codable, Equatable {
    public var ok: Bool
    /// 是否消费这次按键。没有真实选中文字时为 false，组合键交还宿主。
    public var consumed: Bool
    public var word: String
    public var reading: String
    public var entryID: String
    public var detail: String

    public static func passThrough() -> DurnSelectionWordComposeResult {
        DurnSelectionWordComposeResult(
            ok: false, consumed: false, word: "", reading: "", entryID: "",
            detail: "没有读到当前焦点应用的选中文字")
    }
}

public enum DurnSelectionWordComposer {
    public static let maximumWordLength = 24
    /// 用户显式组词给一个较高的基础词频，保证候选里稳定可见。
    public static let entryFrequency = 900

    /// 默认从辅助功能读选区；参数仅用于诊断 / 单测注入，生产路径不传。
    @discardableResult
    public static func perform(
        selection: String? = nil,
        repository: DictionaryRepository? = nil,
        engine: DurnNativeEngine? = nil
    ) -> DurnSelectionWordComposeResult {
        let raw = selection ?? DurnSelectedTextReader.systemAXSelection() ?? ""
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .passThrough()
        }
        guard let word = normalizedWord(raw) else {
            return DurnSelectionWordComposeResult(
                ok: false, consumed: true, word: "", reading: "", entryID: "",
                detail: "选中的内容不是可加入个人词库的中文词语（最多 \(maximumWordLength) 个字）")
        }
        guard let reading = pinyinReading(for: word) else {
            return DurnSelectionWordComposeResult(
                ok: false, consumed: true, word: word, reading: "", entryID: "",
                detail: "无法为「\(word)」生成拼音读音")
        }
        guard let target = repository ?? DurnRuntime.shared?.dictionaryRepository else {
            return DurnSelectionWordComposeResult(
                ok: false, consumed: true, word: word, reading: reading, entryID: "",
                detail: "本机数据目录不可用，未能写入个人词库")
        }

        let entry = DictionaryEntry(
            id: "userword_\(word)",
            word: word,
            reading: reading,
            abbreviation: nil,
            category: "selection",
            frequency: entryFrequency,
            weight: 1.0)
        do {
            try target.upsert(entry)
        } catch {
            return DurnSelectionWordComposeResult(
                ok: false, consumed: true, word: word, reading: reading,
                entryID: entry.id, detail: "写入个人词库失败：\(error)")
        }

        // 与连续组词同一条注入路径：立即进入共享原生引擎，下一次按键即可召回。
        (engine ?? DurnNativeEngine.shared).addUserEntries([
            (word: word, reading: reading, abbrev: nil,
             frequency: UInt32(entryFrequency), type: 1)
        ])
        DurnEventLog.record(
            "selection-word compose ok=true wordLen=\(word.count) readingLen=\(reading.count)")
        return DurnSelectionWordComposeResult(
            ok: true, consumed: true, word: word, reading: reading,
            entryID: entry.id, detail: "已加入个人词库并立即参与候选")
    }

    /// 去空白、只接受 CJK，长度 1…maximumWordLength。
    public static func normalizedWord(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var result = ""
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            guard isCJK(scalar) else { return nil }
            result.unicodeScalars.append(scalar)
        }
        guard (1...maximumWordLength).contains(result.count) else { return nil }
        return result
    }

    /// 汉字 → 无空格小写拼音，复用系统 ICU 转写（与候选的 reading 口径一致）。
    public static func pinyinReading(for word: String) -> String? {
        let latin = NSMutableString(string: word)
        CFStringTransform(latin, nil, kCFStringTransformToLatin, false)
        CFStringTransform(latin, nil, kCFStringTransformStripDiacritics, false)
        let reading = (latin as String).lowercased().unicodeScalars
            .filter { (97...122).contains($0.value) }
            .map(String.init)
            .joined()
        return reading.isEmpty ? nil : reading
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }
}
