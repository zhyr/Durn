import Foundation
import DurnProtocol

// MARK: - 参数真源

/// 语音转写后处理的全部参数集中在这里（K-030）。
///
/// 三套口径必须分开，不能混为一谈：
///  · YueliLibrary 真实口径：`ASR_PHRASE_MAX_CHARS = 22`、呼吸 7000ms、硬上限 12000ms、
///    VAD 句末 ≥2 字（packages/yueli-core/src/utils/asrInputMerge.ts:4-8）；
///  · 本轮产品口径：人口语正常 10~15 字、理论上最长 20 字，超过 10~15 字就断句加标点/分段；
///  · 行业口径：静音 >300ms 常对应句末；「规则优先 + 模型修正」两阶段优于纯规则或纯模型
///    （FunASR CT-Transformer / ct-punc-online 流式标点恢复；百度智能云标点后处理实践）。
///    本仓库只实现规则层，模型层是预留协议，未随包、绝不伪造标点预测结果。
public struct DurnASRParameters: Codable, Equatable {
    public static let `default` = DurnASRParameters()

    /// 正常口语短句下限：达到后允许在语义边界插逗号。
    public var softBreathChars: Int = 10
    /// 目标断句字数：达到后即使没有明显边界也收句。
    public var targetPhraseChars: Int = 15
    /// 理论上人类一口气输出的上限：达到必须句号 + 准备分段。
    public var maxPhraseChars: Int = 20
    /// YueliLibrary 的硬护栏，超过一律强制落盘（22 字）。
    public var hardCapChars: Int = 22
    public var breathMs: Int = 7_000
    public var hardCapMs: Int = 12_000
    public var vadMinChars: Int = 2
    /// 静音 / partial 稳定时长：行业经验 >300ms 常对应句末，本轮用「文本不再增长」近似 VAD。
    public var silenceBoundaryMs: Int = 300
    /// 每积累多少句插一个空行分段。
    public var paragraphSentences: Int = 4
    public var punctuationEnabled: Bool = true

    public init() {}

    public func normalized() -> DurnASRParameters {
        var value = self
        value.softBreathChars = min(max(value.softBreathChars, 4), value.targetPhraseChars)
        value.targetPhraseChars = min(max(value.targetPhraseChars, value.softBreathChars), value.maxPhraseChars)
        value.maxPhraseChars = min(max(value.maxPhraseChars, value.targetPhraseChars), value.hardCapChars)
        value.hardCapChars = max(value.hardCapChars, value.maxPhraseChars)
        value.paragraphSentences = min(max(value.paragraphSentences, 1), 12)
        value.silenceBoundaryMs = min(max(value.silenceBoundaryMs, 120), 3_000)
        return value
    }
}

// MARK: - L1 清洗（YueliLibrary asrInputSanitize.ts 的 Swift 移植）

public struct DurnASRSanitizeResult: Equatable {
    public let text: String
    public let changed: Bool
    public let reasons: [String]
}

/// 引擎类型决定清洗强度，与 YueliLibrary `AsrEngineKind` 同语义：
/// `streamingIncremental` = 系统 ASR 增量 hypothesis（会叠字）；
/// `localOfflineLine` = 本地离线模型整段/整行返回（不该做激进去重）。
public enum DurnASREngineKind: String, Codable, Equatable {
    case streamingIncremental
    case localOfflineLine
}

public enum DurnASRTextSanitizer {
    /// CJK 占比 ≥ 40% 视为中文语音，去掉 ASR 插入的空格；中英混排保留空格。
    /// 实现在 `DurnASRTextMerge`（协议层），helper 与主进程共用同一份口径。
    public static func isMostlyCJK(_ text: String) -> Bool {
        DurnASRTextMerge.isMostlyCJK(text)
    }

    /// 后缀-前缀重叠拼接：a 的尾部与 b 的头部重叠时只保留一份。
    public static func mergeWithOverlap(_ left: String, _ right: String) -> String {
        DurnASRTextMerge.mergeWithOverlap(left, right)
    }

    /// 连续完全相同的片段折叠，unit 长度 3...24，命中后递归重跑。
    /// 只作用于叙述性文本段：ASCII 标识符 / 路径 / 代码原样保留。
    public static func collapseExactRepeats(_ text: String, minUnit: Int = 3, maxUnit: Int = 24) -> String {
        applyingToNarrativeRuns(text) {
            collapseExactRepeatsInRun($0, minUnit: minUnit, maxUnit: maxUnit)
        }
    }

    /// ASCII 标识符字符：这些字符连成的片段（`xcode`、`main.ts`、`getUserID`）
    /// 不能参与任何「重复 / stutter」折叠，否则会被当成同义重复删掉。
    private static func isASCIITokenCharacter(_ character: Character) -> Bool {
        guard character.isASCII else { return false }
        return character.isLetter || character.isNumber
            || character == "_" || character == "." || character == "/"
            || character == "-" || character == "$"
    }

    /// 把文本切成「ASCII 标识符」与「叙述文本」两类片段，只对叙述片段做变换。
    private static func applyingToNarrativeRuns(_ text: String, _ body: (String) -> String) -> String {
        let chars = Array(text)
        guard chars.contains(where: { !isASCIITokenCharacter($0) }) else { return text }
        var result = ""
        var index = 0
        while index < chars.count {
            if isASCIITokenCharacter(chars[index]) {
                var end = index
                while end < chars.count, isASCIITokenCharacter(chars[end]) { end += 1 }
                result += String(chars[index..<end])
                index = end
            } else {
                var end = index
                while end < chars.count, !isASCIITokenCharacter(chars[end]) { end += 1 }
                result += body(String(chars[index..<end]))
                index = end
            }
        }
        return result
    }

    private static func collapseExactRepeatsInRun(_ text: String, minUnit: Int, maxUnit: Int) -> String {
        let chars = Array(text)
        guard chars.count >= minUnit * 2 else { return text }
        let upper = min(maxUnit, chars.count / 2)
        guard upper >= minUnit else { return text }
        for unitLen in stride(from: upper, through: minUnit, by: -1) {
            var parts: [Character] = []
            var i = 0
            var collapsed = false
            while i < chars.count {
                guard i + unitLen <= chars.count else {
                    parts.append(contentsOf: chars[i...])
                    break
                }
                let unit = Array(chars[i..<(i + unitLen)])
                var j = i + unitLen
                while j + unitLen <= chars.count, Array(chars[j..<(j + unitLen)]) == unit {
                    j += unitLen
                    collapsed = true
                }
                if j > i + unitLen {
                    parts.append(contentsOf: unit)
                    i = j
                } else {
                    parts.append(chars[i])
                    i += 1
                }
            }
            if collapsed {
                return collapseExactRepeatsInRun(String(parts), minUnit: minUnit, maxUnit: maxUnit)
            }
        }
        return text
    }

    private static func find(_ needle: [Character], in haystack: [Character], from: Int) -> Int? {
        guard !needle.isEmpty, from <= haystack.count - needle.count else { return nil }
        for start in from...(haystack.count - needle.count) {
            if Array(haystack[start..<(start + needle.count)]) == needle { return start }
        }
        return nil
    }

    /// 近距重复短语：同一个 4...22 字片段在 2.5 倍长度窗口内再次出现，删掉第二次。
    public static func removeNearDuplicates(_ text: String, minLen: Int = 4, maxLen: Int = 22) -> String {
        applyingToNarrativeRuns(text) {
            removeNearDuplicatesInRun($0, minLen: minLen, maxLen: maxLen)
        }
    }

    private static func removeNearDuplicatesInRun(_ text: String, minLen: Int, maxLen: Int) -> String {
        var chars = Array(text)
        let upper = min(maxLen, chars.count)
        guard upper >= minLen else { return text }
        for len in stride(from: upper, through: minLen, by: -1) {
            for i in 0...(chars.count - len) {
                let phrase = Array(chars[i..<(i + len)])
                let searchFrom = i + max(1, len / 2)
                if let next = find(phrase, in: chars, from: searchFrom),
                   next <= i + Int(Double(len) * 2.5) {
                    chars.removeSubrange(next..<(next + len))
                    return removeNearDuplicatesInRun(String(chars), minLen: minLen, maxLen: maxLen)
                }
            }
        }
        return text
    }

    /// 短窗高频 stutter：同一片段在短 span 内出现 ≥3 次，保留首段 + 尾部新内容。
    public static func collapseClusteredStutter(_ text: String) -> String {
        applyingToNarrativeRuns(text) { collapseClusteredStutterInRun($0) }
    }

    private static func collapseClusteredStutterInRun(_ text: String) -> String {
        let chars = Array(text)
        for w in stride(from: min(16, chars.count), through: 4, by: -1) {
            guard chars.count >= w else { continue }
            for start in 0...(chars.count - w) {
                let phrase = Array(chars[start..<(start + w)])
                var positions: [Int] = []
                var pos = 0
                while let idx = find(phrase, in: chars, from: pos) {
                    positions.append(idx)
                    pos = idx + 1
                    if positions.count > 40 { break }
                }
                guard positions.count >= 3,
                      let first = positions.first, let last = positions.last else { continue }
                let span = last - first
                guard span <= Int(Double(w * positions.count) * 1.35) else { continue }
                let head = String(chars[0..<(first + w)])
                let tail = String(chars[min(last + w, chars.count)...])
                let merged = mergeWithOverlap(head, tail)
                if merged.count < text.count {
                    return collapseClusteredStutterInRun(merged)
                }
            }
        }
        return text
    }

    /// 去掉被 ≥4 字包围的孤立噪声双字（YueliLibrary 的唯一词表规则）。
    public static func removeIsolatedNoiseBigrams(_ text: String) -> String {
        let noises = ["你它", "它你", "啊啊", "嗯嗯"]
        var result = text
        for noise in noises {
            guard let regex = try? NSRegularExpression(
                pattern: "(.{4,})\(NSRegularExpression.escapedPattern(for: noise))(.{4,})",
                options: [.dotMatchesLineSeparators]) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range,
                                                    withTemplate: "$1$2")
        }
        return result
    }

    /// 本地离线模型整行返回：只去空格 + 连续重复，不做近重复/聚类 stutter。
    public static func sanitizeOfflineLine(_ raw: String) -> DurnASRSanitizeResult {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return DurnASRSanitizeResult(text: "", changed: false, reasons: []) }
        let original = text
        text = DurnASRTextMerge.normalizeSpacing(text)
        let next = collapseExactRepeats(text)
        var reasons: [String] = []
        if next != text { reasons.append("exact_repeat") }
        text = next.trimmingCharacters(in: .whitespacesAndNewlines)
        return DurnASRSanitizeResult(text: text, changed: text != original, reasons: reasons)
    }

    public static func sanitize(_ raw: String, engine: DurnASREngineKind = .streamingIncremental)
        -> DurnASRSanitizeResult {
        guard engine == .streamingIncremental else { return sanitizeOfflineLine(raw) }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return DurnASRSanitizeResult(text: "", changed: false, reasons: []) }
        let original = text
        text = DurnASRTextMerge.normalizeSpacing(text)
        let steps: [(String, (String) -> String)] = [
            ("noise_bigram", { removeIsolatedNoiseBigrams($0) }),
            ("exact_repeat", { collapseExactRepeats($0) }),
            ("near_duplicate", { removeNearDuplicates($0) }),
            ("clustered_stutter", { collapseClusteredStutter($0) }),
        ]
        var reasons: [String] = []
        for (reason, transform) in steps {
            let next = transform(text)
            if next != text { reasons.append(reason); text = next }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return DurnASRSanitizeResult(text: text, changed: text != original, reasons: reasons)
    }
}

// MARK: - 流式 hypothesis 合并（YueliLibrary asrInputMerge.ts 三态机）

public struct DurnASRMergeState: Equatable {
    public var displayText: String = ""
    public var baseText: String = ""
    public var partialText: String = ""
    public init() {}
}

public enum DurnASRStreamMerger {
    /// 单调增长的 partial 决策：系统 ASR 每帧返回当前句全文，可能偶尔缩短或重复叠字。
    /// 实现在 `DurnASRTextMerge`（协议层），helper 与主进程共用同一份口径。
    public static func pickMonotonicPartial(_ previous: String, _ hypothesis: String) -> String {
        DurnASRTextMerge.pickMonotonicPartial(previous, hypothesis)
    }

    /// partial 只维护「当前句 live」，final 才把这一句写进 base。
    public static func merge(_ state: DurnASRMergeState, hypothesis: String,
                             isFinal: Bool) -> DurnASRMergeState {
        var next = state
        let chunk = DurnASRTextMerge.normalizeSpacing(hypothesis)
        if isFinal {
            let committed = DurnASRTextSanitizer.mergeWithOverlap(next.baseText, chunk)
            next.baseText = committed
            next.partialText = ""
            next.displayText = committed
        } else {
            next.partialText = pickMonotonicPartial(next.partialText, chunk)
            next.displayText = DurnASRTextSanitizer.mergeWithOverlap(next.baseText, next.partialText)
        }
        return next
    }
}

// MARK: - 断句决策

public struct DurnASRFlushDecision: Equatable {
    public let shouldFlush: Bool
    public let reason: String
}

public enum DurnASRPhraseFlusher {
    /// 决策优先级与 YueliLibrary 一致（force > 硬时长 > VAD 句末 > 字数 > 呼吸时长），
    /// 但字数阈值换成本轮产品口径：10 字可断、15 字应收、20 字必断、22 字硬护栏。
    public static func decide(liveCharCount: Int, elapsedMs: Int, vadEnded: Bool,
                              force: Bool, parameters p: DurnASRParameters = .default)
        -> DurnASRFlushDecision {
        if liveCharCount <= 0 { return DurnASRFlushDecision(shouldFlush: false, reason: "empty") }
        if force { return DurnASRFlushDecision(shouldFlush: true, reason: "force") }
        if elapsedMs >= p.hardCapMs { return DurnASRFlushDecision(shouldFlush: true, reason: "hard_cap_ms") }
        if vadEnded && liveCharCount >= p.vadMinChars {
            return DurnASRFlushDecision(shouldFlush: true, reason: "vad_end")
        }
        if liveCharCount >= p.hardCapChars { return DurnASRFlushDecision(shouldFlush: true, reason: "hard_cap_chars") }
        if liveCharCount >= p.maxPhraseChars { return DurnASRFlushDecision(shouldFlush: true, reason: "max_20_chars") }
        if liveCharCount >= p.targetPhraseChars { return DurnASRFlushDecision(shouldFlush: true, reason: "target_15_chars") }
        if elapsedMs >= p.breathMs { return DurnASRFlushDecision(shouldFlush: true, reason: "breath_ms") }
        return DurnASRFlushDecision(shouldFlush: false, reason: "hold")
    }
}

// MARK: - 标点恢复（规则层，行业「规则优先 + 模型修正」的第一阶段）

public enum DurnASRPunctuator {
    /// 语义边界线索：语气词 / 连词后面适合插逗号。人工可编辑，绝不声称是模型预测。
    private static let commaBoundaries = [
        "然后", "但是", "所以", "因为", "如果", "而且", "不过", "接着", "另外", "其实",
        "再说", "也就是说", "于是", "虽然", "尽管", "同时", "还有", "接下来",
    ]
    private static let questionEndings = ["吗", "呢", "什么", "怎么", "为什么", "多少", "哪儿", "哪", "几时"]
    private static let exclamationEndings = ["太好了", "真棒", "太棒了", "哇", "哎呀"]

    private static func contentCharCount(_ text: String) -> Int {
        Array(text).filter { !"，。！？；：,.!?;:\n \t".contains($0) }.count
    }

    /// 纯 ASCII 片段（英文句子 / 代码 / 路径）不补中文标点：
    /// 给 `let users = fetch()` 末尾补一个「。」会直接改坏可粘贴的代码。
    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    /// 只有 ASCII 标识符字符才算「不能切断」；汉字本身就是断句单位，必须能切。
    private static func isIdentifierCharacter(_ character: Character) -> Bool {
        guard character.isASCII else { return false }
        return character.isLetter || character.isNumber || "._-$".contains(character)
    }

    private static func trailingPunctuation(_ text: String) -> String {
        guard let last = text.last else { return "" }
        return "，。！？；：,.!?;:".contains(last) ? String(last) : ""
    }

    /// 离线模型一次性返回整段无标点文本时，按口语节奏切成 10~20 字短句并补标点。
    ///
    /// 行业口径：CT-Transformer / ct-punc 类模型做字符级标点预测；本轮只做规则层，
    /// 在「正常口语 10~15 字」之后的最后一个语义边界（连词 / 语气词）优先切，
    /// 找不到边界则在 20 字硬上限切。**绝不在词中间伪造语义判断**。
    public static func segment(_ raw: String, parameters p: DurnASRParameters = .default) -> [String] {
        let q = p.normalized()
        let cleaned = DurnASRTextSanitizer.sanitizeOfflineLine(raw).text
        guard !cleaned.isEmpty else { return [] }
        let chars = Array(cleaned)
        let markers = ["然后", "但是", "所以", "因为", "如果", "而且", "不过",
                       "接着", "另外", "其实", "于是", "虽然", "尽管", "同时", "还有", "接下来"]
        let breathChars: Set<Character> = ["啊", "呢", "吧", "吗", "嘛", "哦", "嗯", "哈"]
        var result: [String] = []
        var start = 0
        while start < chars.count {
            let hardEnd = min(start + q.maxPhraseChars, chars.count)
            var cut = hardEnd
            if hardEnd - start >= q.softBreathChars {
                let window = String(chars[start..<hardEnd])
                var best: Int?
                for marker in markers {
                    if let range = window.range(of: marker, options: .backwards) {
                        let idx = window.distance(from: window.startIndex, to: range.lowerBound)
                        if idx >= q.softBreathChars, best.map({ idx > $0 }) ?? true { best = idx }
                    }
                }
                for (offset, ch) in window.enumerated() where breathChars.contains(ch) {
                    let idx = offset + 1
                    if idx >= q.softBreathChars, best.map({ idx > $0 }) ?? true { best = idx }
                }
                if let best, best > 0, best < hardEnd - start { cut = start + best }
            }
            let phrase = String(chars[start..<cut])
            // 切点落在 ASCII 单词 / 标识符中间会把 `getUserID` 切成两半，
            // 宁可让这一句略长，也不能破坏可粘贴的标识符。
            if cut > start, cut < chars.count,
               isIdentifierCharacter(chars[cut - 1]), isIdentifierCharacter(chars[cut]) {
                var extended = cut
                while extended < chars.count, isIdentifierCharacter(chars[extended]) { extended += 1 }
                let safe = String(chars[start..<extended])
                result.append(punctuate(safe, parameters: q))
                start = extended
                continue
            }
            result.append(punctuate(phrase, parameters: q))
            start = cut
        }
        return result
    }

    /// 给一个已 finalize 的短句补标点。
    /// 规则：① 保留系统 ASR 已给的标点；② 10 字以上在最后一个语义边界后插逗号；
    /// ③ 15/20 字收句加句号；④ 疑问句末用问号；⑤ 不改写正文汉字。
    public static func punctuate(_ rawPhrase: String, parameters p: DurnASRParameters = .default) -> String {
        var phrase = rawPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return "" }
        guard p.punctuationEnabled else { return phrase }
        // 纯英文 / 代码片段保持原样：中文句号、问号不能凭空加到标识符与路径后面。
        guard containsCJK(phrase) else { return phrase }
        let count = contentCharCount(phrase)
        let existing = trailingPunctuation(phrase)

        if count >= p.softBreathChars {
            var bestBoundary: Int?
            for marker in commaBoundaries {
                if let range = phrase.range(of: marker, options: .backwards) {
                    let index = phrase.distance(from: phrase.startIndex, to: range.upperBound)
                    if index > 2, index < phrase.count - 1, bestBoundary.map({ index > $0 }) ?? true {
                        bestBoundary = index
                    }
                }
            }
            if let index = bestBoundary, existing.isEmpty {
                let chars = Array(phrase)
                let head = String(chars[0..<index])
                let tail = String(chars[index...])
                if !tail.trimmingCharacters(in: .punctuationCharacters).isEmpty {
                    phrase = head + "，" + tail
                }
            }
        }

        if !trailingPunctuation(phrase).isEmpty { return phrase }
        if exclamationEndings.contains(where: { phrase.hasSuffix($0) }) { return phrase + "！" }
        if questionEndings.contains(where: { phrase.hasSuffix($0) }) { return phrase + "？" }
        // 10~15 字只断到逗号（短句还可继续连读）；≥15 字收成完整句。
        if count >= p.targetPhraseChars { return phrase + "。" }
        if count >= p.softBreathChars { return phrase + "，" }
        return phrase
    }
}

// MARK: - 本次会话累积转译结果

/// 「此次打开语音输入后所有语音输入的转译结果」：只活在内存里，退出语音模式即清空。
/// 编辑修改写回 `setEdited(_:)`，复制 / 发送 / 清空都读这里，保证四处是同一份真源。
public final class DurnASRTranscriptBuffer {
    private let parameters: DurnASRParameters
    private var text: String = ""
    private var sentenceCount: Int = 0

    public init(parameters: DurnASRParameters = .default) {
        self.parameters = parameters.normalized()
    }

    public var currentText: String { text }
    public var sentences: Int { sentenceCount }

    /// 追加一个已 finalize 的短句：清洗 → 与尾部重叠去重 → 标点 → 分段。
    @discardableResult
    public func append(phrase raw: String, engine: DurnASREngineKind = .streamingIncremental) -> String {
        let cleaned = DurnASRTextSanitizer.sanitize(raw, engine: engine).text
        guard !cleaned.isEmpty else { return text }
        let deduped: String
        if text.isEmpty {
            deduped = cleaned
        } else {
            let merged = DurnASRTextSanitizer.mergeWithOverlap(text, cleaned)
            deduped = String(merged.dropFirst(text.count))
        }
        guard !deduped.isEmpty else { return text }
        let punctuated = DurnASRPunctuator.punctuate(deduped, parameters: parameters)
        if text.isEmpty {
            text = punctuated
        } else if DurnASRTextSanitizer.isMostlyCJK(text) && DurnASRTextSanitizer.isMostlyCJK(punctuated) {
            text += punctuated
        } else {
            text += " " + punctuated
        }
        sentenceCount += 1
        if sentenceCount % parameters.paragraphSentences == 0 { text += "\n\n" }
        return text
    }

    /// 用户在结果窗口里手工编辑：直接接管整份文本，不再做自动清洗覆盖用户意图。
    public func setEdited(_ edited: String) {
        text = edited
        // 逗号也算一处断句，否则「10~15 字只补逗号」的短句会被统计成 0 句。
        sentenceCount = edited.filter { "，,。！？!?".contains($0) }.count
    }

    public func clear() {
        text = ""
        sentenceCount = 0
    }
}
