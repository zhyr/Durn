import Foundation

// MARK: - 跨层共用的转写合并口径

/// 语音转写文本的合并原语，helper 与输入法主进程必须同一口径。
///
/// 放在 `DurnProtocol` 而不是 `DurnCore`：`durn-plugin-worker` 只依赖协议层，
/// 却同样要处理 `SFSpeechRecognizer` 的分段 final；两处各写一份合并算法迟早分叉。
public enum DurnASRTextMerge {
    /// CJK 占比 ≥ 40% 视为中文语音，去掉 ASR 插入的空格；中英混排保留空格。
    public static func isMostlyCJK(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let chars = Array(text)
        var cjk = 0
        for ch in chars {
            guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { continue }
            if scalar.value >= 0x4E00 && scalar.value <= 0x9FFF { cjk += 1 }
        }
        return cjk >= max(1, chars.count * 40 / 100)
    }

    /// 汉字：用于判断空格两侧是不是「中文语音插入的空白」。
    static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return false
        }
        return scalar.value >= 0x4E00 && scalar.value <= 0x9FFF
    }

    /// 中英混排空白的唯一口径：只去掉「汉字与汉字之间」的 ASR 空格，
    /// 其它位置折叠成一个空格。旧实现按 CJK 占比把所有空格一起删掉，
    /// 中文句子里夹 `Claude Code` / `foo bar` 这类术语时会把 ASCII 词粘成一个词，
    /// 直接破坏专名与代码标识符。
    public static func normalizeSpacing(_ text: String) -> String {
        let chars = Array(text)
        guard !chars.isEmpty else { return "" }
        var result: [Character] = []
        var index = 0
        while index < chars.count {
            let character = chars[index]
            if !character.isWhitespace {
                result.append(character)
                index += 1
                continue
            }
            // 收集一段连续空白（含换行）。
            var run = ""
            var hasNewline = false
            while index < chars.count, chars[index].isWhitespace {
                if chars[index] == "\n" { hasNewline = true }
                run.append(chars[index])
                index += 1
            }
            let previous = result.last
            let next = index < chars.count ? chars[index] : nil
            if hasNewline {
                // 段落换行是宿主的真实结构，保留一个换行，不参与中文空格折叠。
                if previous != nil, next != nil { result.append("\n") }
                continue
            }
            guard let previous, let next else { continue }
            if isCJK(previous), isCJK(next) { continue }
            result.append(" ")
        }
        return String(result).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 后缀-前缀重叠拼接：a 的尾部与 b 的头部重叠时只保留一份。
    public static func mergeWithOverlap(_ left: String, _ right: String) -> String {
        let a = Array(left), b = Array(right)
        if a.isEmpty { return right }
        if b.isEmpty { return left }
        if Array(b.prefix(a.count)) == a { return right }
        if Array(a.prefix(b.count)) == b { return left }
        let maxCheck = min(a.count, b.count)
        if maxCheck > 0 {
            for overlap in stride(from: maxCheck, through: 1, by: -1) {
                if Array(a.suffix(overlap)) == Array(b.prefix(overlap)) {
                    return String(a) + String(b.dropFirst(overlap))
                }
            }
        }
        // 双方都是中文直接拼接；含拉丁字母时加空格（中英混排）。
        return isMostlyCJK(left) && isMostlyCJK(right) ? left + right : left + " " + right
    }

    /// 单调增长的 partial 决策：系统 ASR 每帧返回当前句全文，可能偶尔缩短或重复叠字。
    public static func pickMonotonicPartial(_ previous: String, _ hypothesis: String) -> String {
        if hypothesis.isEmpty { return previous }
        if previous.isEmpty { return hypothesis }
        if hypothesis.hasPrefix(previous) {
            // ABCD → ABCDABCD：折叠同一片段连发多次
            var rest = String(hypothesis.dropFirst(previous.count))
            while rest.hasPrefix(previous) { rest = String(rest.dropFirst(previous.count)) }
            return previous + rest
        }
        if previous.hasPrefix(hypothesis) { return previous }
        if hypothesis.contains(previous) {
            if let range = hypothesis.range(of: previous) {
                return String(hypothesis[range.lowerBound...])
            }
        }
        if previous.contains(hypothesis) { return previous }
        let merged = mergeWithOverlap(previous, hypothesis)
        return merged.count >= max(previous.count, hypothesis.count) ? merged
            : (previous.count >= hypothesis.count ? previous : hypothesis)
    }
}

// MARK: - 一次手动启停内的转写累积

/// 「按一次开始、再按一次结束」= 一次完整输入，这里把这段时间里的多段识别结果
/// 合并成一份全文。
///
/// 为什么需要它：`SFSpeechRecognizer` 在一段话结束后会给一次 `isFinal` 并结束当前
/// recognitionTask。若直接把 `bestTranscription` 覆盖到变量里，用户停顿一下再说，
/// 前面的内容就会被后一段覆盖；若每段 final 各自落一条笔记，就成了「任意切段」。
/// 正确口径：final 并入 `committed`，当前段 partial 只覆盖 `live`，对外始终是
/// `committed + live` 的全文。
public final class DurnASRUtteranceAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var committed = ""
    private var live = ""

    public init() {}

    /// 当前整段全文（已 final 的部分 + 正在说的这句）。
    public var text: String {
        lock.lock(); defer { lock.unlock() }
        return combinedLocked()
    }

    /// 已经 final 的部分。
    public var committedText: String {
        lock.lock(); defer { lock.unlock() }
        return committed
    }

    /// 当前这句还没 final 的 partial。
    public var liveText: String {
        lock.lock(); defer { lock.unlock() }
        return live
    }

    public var isEmpty: Bool {
        lock.lock(); defer { lock.unlock() }
        return combinedLocked().isEmpty
    }

    public func reset() {
        lock.lock(); committed = ""; live = ""; lock.unlock()
    }

    /// 喂入一帧识别结果，返回合并后的全文。
    ///
    /// - Parameters:
    ///   - hypothesis: 当前识别任务的 `bestTranscription.formattedString`（整句，不是增量）。
    ///   - isFinal: 这一句是否已经收尾；收尾后该句进入 `committed`，`live` 清空。
    @discardableResult
    public func consume(_ hypothesis: String, isFinal: Bool) -> String {
        lock.lock(); defer { lock.unlock() }
        let chunk = DurnASRTextMerge.normalizeSpacing(hypothesis)
        if isFinal {
            if !chunk.isEmpty {
                committed = DurnASRTextMerge.mergeWithOverlap(committed, chunk)
            }
            live = ""
        } else {
            live = DurnASRTextMerge.pickMonotonicPartial(live, chunk)
        }
        return combinedLocked()
    }

    private func combinedLocked() -> String {
        guard !live.isEmpty else { return committed }
        guard !committed.isEmpty else { return live }
        return DurnASRTextMerge.mergeWithOverlap(committed, live)
    }
}
