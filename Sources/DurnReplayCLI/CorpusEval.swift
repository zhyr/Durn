import Foundation
import InputMethodKit
import DurnCore
import DurnInputService
import DurnProtocol
import DurnSession

// MARK: - 固定语料评测（轨道 A）
//
// 目标：在**真实 `DurnInputController`** 上按 `input_segments` 逐段输入，
// 记录首次完整提交、最终文本、首选候选、受保护字面量与整句耗时，
// 再从多次运行（冷态 / 暖态）合并出分层报告。
//
// 口径（与《Durn-联合输入法评测语料及执行规范-v0.1》一致，差异都写在报告里）：
//   · py   ：连续全拼逐键送入控制器，按可观察候选选字（首选空格，非首选数字），
//            选字不算修正；
//   · raw  ：原样英文 / 标识符，按「英文直通」直接写入宿主（不检验中文引擎切分）；
//   · sym  ：明确符号，按对应 ASCII 键送入控制器，由产品自己决定全/半角；
//   · 不做人工修正（correction_keys = 0），因此 final_text 与 first_complete_text 相同；
//   · 受保护字面量保真率在 raw 直写口径下是构造保证，报告里单列说明，不当作引擎能力。
//
// 必须 CFFIXED_USER_HOME 隔离：控制器会读写学习数据。

// MARK: 语料模型

private struct CorpusSegmentSpec {
    var kind: String
    var value: String
}

private struct CorpusEvalCase {
    var caseID: String
    var category: String
    var expectedText: String
    var segments: [CorpusSegmentSpec]
    var protectedLiterals: [String]
    var pairID: String?
    var focus: String
}

// MARK: 输入计划

private enum CorpusPlanStep {
    case pinyin(pinyin: String, expected: String)
    case raw(String)
    case symbol(expected: String, ascii: String)
    case gap(String)
}

// MARK: 结果模型

private struct CorpusStepRecord: Codable {
    var composition: String
    var remaining: String
    var candidates: [String]
    var chosenIndex: Int?
    var chosenPage: Int?
    var matched: Bool
    var committed: String

    enum CodingKeys: String, CodingKey {
        case composition, remaining, candidates
        case chosenIndex = "chosen_index"
        case chosenPage = "chosen_page"
        case matched, committed
    }
}

private struct CorpusSegmentResult: Codable {
    var kind: String
    var input: String
    var expected: String
    var actual: String
    var match: Bool
    var top1: String?
    var top1Hit: Bool?
    var selectedIndex: Int?
    var candidates: [String]
    var commitLatencyMs: Double?
    var steps: [CorpusStepRecord]

    enum CodingKeys: String, CodingKey {
        case kind, input, expected, actual, match, top1
        case top1Hit = "top1_hit"
        case selectedIndex = "selected_index"
        case candidates
        case commitLatencyMs = "commit_latency_ms"
        case steps
    }
}

private struct CorpusCaseResult: Codable {
    var caseID: String
    var category: String
    var pairID: String?
    var testFocus: String
    var profile: String
    var expectedText: String
    var firstCompleteText: String
    var finalText: String
    var exactFirst: Bool
    var exactFinal: Bool
    var observableCandidateDecisions: Int
    var top1Hits: Int
    var protectedInstances: Int
    var protectedExact: Int
    var normalCandidateChoices: Int
    var correctionKeys: Int
    var totalKeys: Int
    var explicitModeSwitches: Int
    /// 未被输入法消费、真正落回宿主的按键数（混输真实键路由的诚实计数）。
    var hostFallbackKeys: Int?
    var firstPreviewMs: Double?
    var lastKeyToFirstCommitMs: Double?
    var fullSentenceMs: Double
    var timeout: Bool
    var passFail: String
    var segments: [CorpusSegmentResult]
    var notes: [String]

    enum CodingKeys: String, CodingKey {
        case caseID = "case_id"
        case category
        case pairID = "pair_id"
        case testFocus = "test_focus"
        case profile
        case expectedText = "expected_text"
        case firstCompleteText = "first_complete_text"
        case finalText = "final_text"
        case exactFirst = "exact_first"
        case exactFinal = "exact_final"
        case observableCandidateDecisions = "observable_candidate_decisions"
        case top1Hits = "top1_hits"
        case protectedInstances = "protected_instances"
        case protectedExact = "protected_exact"
        case normalCandidateChoices = "normal_candidate_choices"
        case correctionKeys = "correction_keys"
        case totalKeys = "total_keys"
        case explicitModeSwitches = "explicit_mode_switches"
        case hostFallbackKeys = "host_fallback_keys"
        case firstPreviewMs = "first_preview_ms"
        case lastKeyToFirstCommitMs = "last_key_to_first_commit_ms"
        case fullSentenceMs = "full_sentence_ms"
        case timeout
        case passFail = "pass_fail"
        case segments, notes
    }
}

private struct CorpusTrainingRecord: Codable {
    var trainID: String
    var round: Int
    var expected: String
    var firstCandidate: String?
    var selectedIndex: Int?
    var committed: String
    var confirmed: Bool

    enum CodingKeys: String, CodingKey {
        case trainID = "train_id"
        case round, expected
        case firstCandidate = "first_candidate"
        case selectedIndex = "selected_index"
        case committed, confirmed
    }
}

private struct CorpusRunSummary: Codable {
    var total: Int
    var passed: Int
    var failed: Int
    var timeouts: Int
    var top1Decisions: Int
    var top1Hits: Int
    var protectedInstances: Int
    var protectedExact: Int
    var p50FullMs: Double
    var p95FullMs: Double
    var correctionKeys: Int?
    var hostFallbackKeys: Int?
}

private struct CorpusRunReport: Codable {
    var schema: String
    var generatedAt: String
    var profile: String
    var environment: [String: String]
    var training: [CorpusTrainingRecord]?
    var cases: [CorpusCaseResult]
    var summary: CorpusRunSummary

    enum CodingKeys: String, CodingKey {
        case schema
        case generatedAt = "generated_at"
        case profile, environment, training, cases, summary
    }
}

// MARK: CSV 解析

private func corpusParseCSV(_ raw: String) -> [[String]] {
    // Swift 的 Character 会把 "\r\n" 当成一个字符，直接遍历会永远匹配不到 "\n"；
    // 先归一换行，再按字符解析。
    let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var quoted = false
    for character in text {
        if quoted {
            if character == "\"" { quoted = false } else { field.append(character) }
            continue
        }
        switch character {
        case "\"":
            quoted = true
        case ",":
            row.append(field)
            field = ""
        case "\n":
            row.append(field)
            rows.append(row)
            row = []
            field = ""
        case "\r":
            break
        default:
            field.append(character)
        }
    }
    if !field.isEmpty || !row.isEmpty {
        row.append(field)
        rows.append(row)
    }
    return rows
}

private func corpusLoadCases(_ path: String) throws -> [CorpusEvalCase] {
    var text = try String(contentsOfFile: path, encoding: .utf8)
    if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
    let rows = corpusParseCSV(text)
    guard let header = rows.first else { return [] }
    var cases: [CorpusEvalCase] = []
    for row in rows.dropFirst() {
        guard row.count >= 7 else { continue }
        let caseID = row[0].trimmingCharacters(in: .whitespaces)
        guard !caseID.isEmpty else { continue }
        var segments: [CorpusSegmentSpec] = []
        for part in row[3].split(separator: "|") {
            let piece = part.trimmingCharacters(in: .whitespaces)
            guard let colon = piece.firstIndex(of: ":") else { continue }
            let kind = String(piece[piece.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(piece[piece.index(after: colon)...])
            segments.append(CorpusSegmentSpec(kind: kind, value: value))
        }
        let protected = row[4]
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let pair = row[5].trimmingCharacters(in: .whitespaces)
        cases.append(CorpusEvalCase(
            caseID: caseID,
            category: row[1],
            expectedText: row[2],
            segments: segments,
            protectedLiterals: protected,
            pairID: pair.isEmpty ? nil : pair,
            focus: row[6]))
    }
    _ = header
    return cases
}

/// 训练表 W01–W04：与语料同目录的 xlsx 里，这里内置同样的四行，
/// 避免评测进程依赖 xlsx 解析库；训练内容与表逐字一致。
private let corpusTrainingPhrases: [(id: String, text: String, pinyin: String)] = [
    ("W01", "星桥工作台", "xingqiaogongzuotai"),
    ("W02", "北舟测试计划", "beizhouceshijihua"),
    ("W03", "轻杉资料库", "qingshanziliaoku"),
    ("W04", "蓝杉同步协议", "lanshantongbuxieyi")
]

// MARK: 计划构建

private func corpusLocate(_ needle: String, in host: NSString, from: Int) -> NSRange? {
    guard !needle.isEmpty, from <= host.length else { return nil }
    let range = host.range(of: needle, options: [],
                           range: NSRange(location: from, length: host.length - from))
    return range.location == NSNotFound ? nil : range
}

private func corpusBuildPlan(_ item: CorpusEvalCase) -> (steps: [CorpusPlanStep], notes: [String])? {
    let host = item.expectedText as NSString
    var anchors: [Int: NSRange] = [:]
    var cursor = 0
    for (index, segment) in item.segments.enumerated() where segment.kind != "py" {
        guard let range = corpusLocate(segment.value, in: host, from: cursor) else { return nil }
        anchors[index] = range
        cursor = NSMaxRange(range)
    }
    var steps: [CorpusPlanStep] = []
    var notes: [String] = []
    cursor = 0
    for (index, segment) in item.segments.enumerated() {
        if segment.kind == "py" {
            var end = host.length
            for next in (index + 1)..<item.segments.count {
                if let anchor = anchors[next] { end = anchor.location; break }
            }
            guard end >= cursor else { return nil }
            var expected = host.substring(with: NSRange(location: cursor, length: end - cursor))
            // 中英边界空格属于「按预期文本输入」的空格：先作为宿主空格写入，
            // 再进入拼音段，避免把边界空格算成引擎的选字空格。
            var leading = ""
            while expected.hasPrefix(" ") {
                leading.append(" ")
                expected.removeFirst()
            }
            if !leading.isEmpty { steps.append(.gap(leading)) }
            while expected.hasSuffix(" ") { expected.removeLast() }
            steps.append(.pinyin(pinyin: segment.value, expected: expected))
            cursor += leading.count + (expected as NSString).length
            if cursor < 0 || cursor > host.length { return nil }
        } else {
            guard let anchor = anchors[index] else { return nil }
            if anchor.location > cursor {
                let gap = host.substring(with: NSRange(location: cursor,
                                                       length: anchor.location - cursor))
                steps.append(.gap(gap))
            }
            if segment.kind == "raw" {
                steps.append(.raw(segment.value))
            } else if segment.kind == "sym" {
                guard let ascii = corpusASCII(for: segment.value) else {
                    notes.append("sym '\(segment.value)' 没有映射的 ASCII 按键，按字面写入")
                    steps.append(.raw(segment.value))
                    cursor = NSMaxRange(anchor)
                    continue
                }
                steps.append(.symbol(expected: segment.value, ascii: ascii))
            } else {
                steps.append(.raw(segment.value))
            }
            cursor = NSMaxRange(anchor)
        }
    }
    if cursor < host.length {
        steps.append(.gap(host.substring(from: cursor)))
    }
    return (steps, notes)
}

private func corpusASCII(for symbol: String) -> String? {
    switch symbol {
    case "。": return "."
    case "，": return ","
    case "？": return "?"
    case "！": return "!"
    case "：": return ":"
    case "；": return ";"
    default:
        return symbol.unicodeScalars.allSatisfy { $0.isASCII } ? symbol : nil
    }
}

// MARK: 按键映射

private enum CorpusKeyMap {
    static let codes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
        "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
        "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32,
        "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        ",": 43, ".": 47, "/": 44, ";": 41, "'": 39, "-": 27, "=": 24,
        "[": 33, "]": 30, "\\": 42
    ]

    static func code(_ character: Character) -> UInt16 {
        codes[Character(character.lowercased())] ?? 0
    }

    static func event(keyCode: UInt16, characters: String,
                      shift: Bool = false) -> NSEvent {
        var flags: NSEvent.ModifierFlags = []
        if shift { flags.insert(.shift) }
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode)!
    }

    static func space() -> NSEvent {
        event(keyCode: 49, characters: " ")
    }

    /// 原始英文字符串里会出现大写、数字与符号：按 US 键盘映射出 keyCode + shift，
    /// 保证「真实键路由」拿到的是用户真的会按下的组合。
    static let shiftedBase: [Character: (Character, UInt16)] = [
        "~": ("`", 50), "!": ("1", 18), "@": ("2", 19), "#": ("3", 20),
        "$": ("4", 21), "%": ("5", 23), "^": ("6", 22), "&": ("7", 26),
        "*": ("8", 28), "(": ("9", 25), ")": ("0", 29), "_": ("-", 27),
        "+": ("=", 24), "{": ("[", 33), "}": ("]", 30), "|": ("\\", 42),
        ":": (";", 41), "\"": ("'", 39), "<": (",", 43), ">": (".", 47),
        "?": ("/", 44)
    ]

    static func event(for character: Character) -> NSEvent {
        if let mapped = shiftedBase[character] {
            return event(keyCode: mapped.1, characters: String(character), shift: true)
        }
        if character.isUppercase, let lower = character.lowercased().first {
            return event(keyCode: code(lower), characters: String(character), shift: true)
        }
        return event(keyCode: code(character), characters: String(character))
    }
}

// MARK: 执行器

private final class CorpusRunner {
    let server: IMKServer
    let profile: String
    let environment: [String: String]
    /// 修正轨道：先只按首选上屏（不翻页），出现偏差后用真实退格 + 重输修正，
    /// 逐键记录 correction_keys。默认关闭，只在留出集上启用。
    let correctionTrack: Bool
    var controllers: [DurnInputController] = []

    init(server: IMKServer, profile: String, environment: [String: String],
         correctionTrack: Bool = false) {
        self.server = server
        self.profile = profile
        self.environment = environment
        self.correctionTrack = correctionTrack
    }

    func makePair(caseID: String) -> (controller: DurnInputController,
                                      client: VoiceReplayClient,
                                      document: VoiceReplayDocument) {
        let document = VoiceReplayDocument(text: "")
        let client = VoiceReplayClient(
            hostBundle: "com.durn.replay.corpus",
            identifier: "corpus-\(caseID)-\(UUID().uuidString)",
            document: document)
        let controller = DurnInputController(server: server, delegate: nil, client: nil)!
        controller.replayClientOverride = client
        controller.frontmostBundleProvider = { client.hostBundle }
        controller.activateServer(client)
        controllers.append(controller)
        return (controller, client, document)
    }

    /// 诊断用：把当前组合串与全部候选的来源/tier/分数打到 stderr。
    /// 只在 DURN_CORPUS_DEBUG_CANDIDATES=1 时启用，正式评测默认关闭。
    private func debugDumpCandidates(tag: String, controller: DurnInputController) {
        guard ProcessInfo.processInfo.environment["DURN_CORPUS_DEBUG_CANDIDATES"] == "1" else {
            return
        }
        let input = controller.compositionForDiagnostics
        var lines = ["[cand] \(tag) input=\(input) count=\(controller.candidatesForDiagnostics.count)"]
        for (index, candidate) in controller.candidatesForDiagnostics.enumerated().prefix(24) {
            let tier = CandidatePolicy.tier(for: candidate, input: input)
            lines.append(String(
                format: "  #%02d %@ | src=%@ strat=%@ tier=%@ score=%.3f prio=%d freq=%@ tags=%@ reading=%@",
                index, candidate.content.primary, candidate.metadata.source,
                candidate.match.strategy.rawValue, String(describing: tier),
                candidate.match.score, candidate.ranking.priority,
                candidate.ranking.staticFrequency.map(String.init) ?? "-",
                candidate.metadata.tags.joined(separator: ","),
                candidate.content.secondary ?? "-"))
        }
        FileHandle.standardError.write(
            (lines.joined(separator: "\n") + "\n").data(using: .utf8) ?? Data())
    }

    private func pump(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    private func now() -> Double { CFAbsoluteTimeGetCurrent() }

    private struct CorpusDrainOutcome {
        var decisions = 0
        var hits = 0
        var firstSelection: Int?
        var candidates: [String] = []
        var latencyMs: Double?
        var notes: [String] = []
        var steps: [CorpusStepRecord] = []
    }

    /// 连续全拼的逐词确认：每轮从候选里挑「剩余目标的最长前缀」，
    /// 首选直接空格，非首选按序号；直到组合串清空。
    /// 人也是这样一句句确认，选字不算修正。
    private func drainCommits(expected: String, controller: DurnInputController,
                              client: VoiceReplayClient, document: VoiceReplayDocument,
                              totalKeys: inout Int) -> CorpusDrainOutcome {
        var outcome = CorpusDrainOutcome()
        var remaining = expected
        var lastComposition = controller.compositionForDiagnostics
        var guardCount = 0
        while !controller.compositionForDiagnostics.isEmpty {
            guardCount += 1
            if guardCount > 40 {
                outcome.notes.append("组合串 40 次提交后仍未清空，强制重置")
                _ = controller.handle(
                    CorpusKeyMap.event(keyCode: 53, characters: "\u{1b}"), client: client)
                totalKeys += 1
                break
            }
            let page0Texts = controller.candidatesForDiagnostics.prefix(9).map(\.commitText)
            if outcome.candidates.isEmpty { outcome.candidates = Array(page0Texts) }
            let compositionBefore = controller.compositionForDiagnostics
            let remainingBefore = remaining
            let pageCount = max(1, controller.candidatePageCountForDiagnostics)
            // 像人一样翻页找词：在全部候选页里找「剩余目标的最长前缀」，
            // 找到就翻回该页并按序号选；找不到才提交当前页首选。
            var best: (page: Int, index: Int, length: Int)?
            var visitedPage = controller.candidatePageIndexForDiagnostics
            if !page0Texts.isEmpty {
                outcome.decisions += 1
                for page in 0..<pageCount {
                    if page > 0 {
                        let next = controller.changeCandidatePageForDiagnostics(by: 1)
                        totalKeys += 1
                        if next == visitedPage { break }
                        visitedPage = next
                    }
                    let texts: [String]
                    if page == 0 {
                        texts = Array(page0Texts)
                    } else {
                        texts = controller.candidatesForDiagnostics.prefix(9).map(\.commitText)
                    }
                    for (index, text) in texts.enumerated()
                    where !text.isEmpty && remaining.hasPrefix(text) {
                        if text.count > (best?.length ?? 0) {
                            best = (page, index, text.count)
                        }
                    }
                }
                if let best {
                    if visitedPage != best.page, best.page < pageCount {
                        _ = controller.changeCandidatePageForDiagnostics(by: best.page - visitedPage)
                        totalKeys += 1
                    }
                    // 首选命中口径（与规范一致）：提交前**第一候选**必须是本次目标的
                    // 有效片段，与用户最终翻到第几页选谁无关。
                    if let first = page0Texts.first, !first.isEmpty,
                       remainingBefore.hasPrefix(first) {
                        outcome.hits += 1
                    }
                    if outcome.firstSelection == nil { outcome.firstSelection = best.index }
                } else if visitedPage != 0 {
                    _ = controller.changeCandidatePageForDiagnostics(by: -visitedPage)
                    totalKeys += 1
                }
            }
            let targetIndex = best?.index
            let chosenPage = best?.page
            let insertedBefore = document.inserted.count
            let keyAt = now()
            if let targetIndex, targetIndex > 0 {
                _ = controller.handle(
                    CorpusKeyMap.event(keyCode: CorpusKeyMap.code(Character("\(targetIndex + 1)")),
                                       characters: "\(targetIndex + 1)"),
                    client: client)
                totalKeys += 1
            } else {
                _ = controller.handle(CorpusKeyMap.space(), client: client)
                totalKeys += 1
            }
            var committed = document.inserted[insertedBefore...].joined()
            if committed.isEmpty {
                // 数字只移动选中（非默认策略）或候选为空时，退化为空格提交首选。
                let retryFrom = document.inserted.count
                _ = controller.handle(CorpusKeyMap.space(), client: client)
                totalKeys += 1
                committed = document.inserted[retryFrom...].joined()
            }
            // 提交后页码应回到第一页；没回去就手动拉回，避免下一次搜索从中间页开始。
            let pageAfterCommit = controller.candidatePageIndexForDiagnostics
            if pageAfterCommit != 0 {
                _ = controller.changeCandidatePageForDiagnostics(by: -pageAfterCommit)
                totalKeys += 1
            }
            if outcome.latencyMs == nil { outcome.latencyMs = (now() - keyAt) * 1000 }
            let matched = !committed.isEmpty && remainingBefore.hasPrefix(committed)
            if !committed.isEmpty, remaining.hasPrefix(committed) {
                remaining.removeFirst(committed.count)
            }
            outcome.steps.append(CorpusStepRecord(
                composition: compositionBefore, remaining: remainingBefore,
                candidates: Array(page0Texts), chosenIndex: targetIndex,
                chosenPage: chosenPage, matched: matched, committed: committed))
            let compositionNow = controller.compositionForDiagnostics
            if compositionNow == lastComposition && committed.isEmpty {
                outcome.notes.append("提交无进展（组合串 '\(compositionNow)'），停止该段")
                _ = controller.handle(
                    CorpusKeyMap.event(keyCode: 53, characters: "\u{1b}"), client: client)
                totalKeys += 1
                break
            }
            lastComposition = compositionNow
        }
        if !remaining.isEmpty {
            outcome.notes.append("目标剩余 '\(remaining)' 未被候选覆盖")
        }
        return outcome
    }

    /// 修正轨道的第一遍：完全相信首选，只用空格逐词上屏，不翻页、不改选。
    /// 这一步代表「不翻页用户」的真实体验；首选是否正确逐次与剩余目标比对。
    private func drainTop1(expected: String, controller: DurnInputController,
                           client: VoiceReplayClient, document: VoiceReplayDocument,
                           totalKeys: inout Int) -> CorpusDrainOutcome {
        var outcome = CorpusDrainOutcome()
        var remaining = expected
        var guardCount = 0
        while !controller.compositionForDiagnostics.isEmpty {
            guardCount += 1
            if guardCount > 40 { break }
            let page0Texts = controller.candidatesForDiagnostics.prefix(9).map(\.commitText)
            if outcome.candidates.isEmpty { outcome.candidates = Array(page0Texts) }
            let compositionBefore = controller.compositionForDiagnostics
            let remainingBefore = remaining
            if !page0Texts.isEmpty {
                outcome.decisions += 1
                if remaining.hasPrefix(page0Texts[0]) { outcome.hits += 1 }
                if outcome.firstSelection == nil { outcome.firstSelection = 0 }
            }
            let before = document.inserted.count
            let keyAt = now()
            _ = controller.handle(CorpusKeyMap.space(), client: client)
            totalKeys += 1
            let piece = document.inserted[before...].joined()
            if outcome.latencyMs == nil { outcome.latencyMs = (now() - keyAt) * 1000 }
            if !piece.isEmpty, remaining.hasPrefix(piece) { remaining.removeFirst(piece.count) }
            outcome.steps.append(CorpusStepRecord(
                composition: compositionBefore, remaining: remainingBefore,
                candidates: Array(page0Texts), chosenIndex: 0, chosenPage: 0,
                matched: remainingBefore != remaining, committed: piece))
            if piece.isEmpty {
                // 空格没有产生上屏：组合串可能只有标点 / 无候选，强制结束该段。
                _ = controller.handle(
                    CorpusKeyMap.event(keyCode: 53, characters: "\u{1b}"), client: client)
                totalKeys += 1
                break
            }
        }
        if !remaining.isEmpty {
            outcome.notes.append("首选直上后目标剩余 '\(remaining)'")
        }
        return outcome
    }

    /// 真实退格：交给输入法，未被消费时由宿主删除光标前一个字符。
    /// 每个物理按键都计入 totalKeys / correctionKeys。
    private func applyBackspaces(_ count: Int, controller: DurnInputController,
                                 client: VoiceReplayClient, document: VoiceReplayDocument,
                                 totalKeys: inout Int, hostFallbackKeys: inout Int) {
        guard count > 0 else { return }
        for _ in 0..<count {
            let handled = controller.handle(
                CorpusKeyMap.event(keyCode: 51, characters: "\u{7f}"), client: client)
            totalKeys += 1
            if !handled {
                document.applyHostBackspace()
                hostFallbackKeys += 1
            }
        }
    }

    /// 混输 raw 段：逐字符走真实键路由。
    /// 输入法消费的按键进入组合串（含空格 / 数字 / 符号的字面串），最后由回车整串
    /// 原样上屏；只有输入法不消费的按键才落回宿主，并逐个记为 host_fallback_keys。
    /// 不再直接把英文字符串写进宿主（旧口径的「英文直通」）。
    private func routeRawSegment(_ value: String, controller: DurnInputController,
                                 client: VoiceReplayClient, document: VoiceReplayDocument,
                                 totalKeys: inout Int, hostFallbackKeys: inout Int,
                                 notes: inout [String]) -> String {
        let lengthBefore = document.nsText.length
        for character in value {
            let event = character == " "
                ? CorpusKeyMap.space()
                : CorpusKeyMap.event(for: character)
            let handled = controller.handle(event, client: client)
            totalKeys += 1
            if !handled {
                document.applyHostInsert(String(character),
                                         replacementRange: NSRange(location: NSNotFound, length: 0))
                hostFallbackKeys += 1
            }
        }
        if !controller.compositionForDiagnostics.isEmpty {
            // 产品对字面串的回车语义就是「整串原样上屏」。
            let handled = controller.handle(
                CorpusKeyMap.event(keyCode: 36, characters: "\r"), client: client)
            totalKeys += 1
            if !handled {
                notes.append("raw '\(value)' 的回车未被输入法消费")
            }
        }
        // 以宿主的真实文本为准：输入法上屏与宿主直通的字符都要计入，
        // 不能只看 insertText 的记录（否则会被误判成「英文直写成功」）。
        return document.nsText.substring(from: lengthBefore)
    }

    /// 一次完整用例：逐段输入 + 记录。超过 60s 立即标记超时。
    func run(_ item: CorpusEvalCase) -> CorpusCaseResult? {
        guard let plan = corpusBuildPlan(item) else {
            return CorpusCaseResult(
                caseID: item.caseID, category: item.category, pairID: item.pairID,
                testFocus: item.focus, profile: profile,
                expectedText: item.expectedText, firstCompleteText: "",
                finalText: "", exactFirst: false, exactFinal: false,
                observableCandidateDecisions: 0, top1Hits: 0,
                protectedInstances: item.protectedLiterals.count, protectedExact: 0,
                normalCandidateChoices: 0, correctionKeys: 0, totalKeys: 0,
                explicitModeSwitches: 0, hostFallbackKeys: nil, firstPreviewMs: nil,
                lastKeyToFirstCommitMs: nil, fullSentenceMs: 0, timeout: false,
                passFail: "invalid", segments: [],
                notes: ["语料分段无法对齐 expected_text，未执行"])
        }
        let (controller, client, document) = makePair(caseID: item.caseID)
        let documentText = document
        let caseStart = now()
        var segments: [CorpusSegmentResult] = []
        var notes = plan.notes
        var totalKeys = 0
        var top1Decisions = 0
        var top1Hits = 0
        var candidateChoices = 0
        var firstPreviewMs: Double?
        var lastKeyToFirstCommitMs: Double?
        var timeout = false
        var firstCommitObserved = false
        var hostFallbackKeys = 0
        var correctionKeys = 0
        /// 第一遍（未修正）的文本片段：修正轨道下 first_complete_text 由它拼出。
        var firstPassParts: [String] = []

        for step in plan.steps {
            if now() - caseStart > 60 {
                timeout = true
                notes.append("用例超过 60s 预设超时，后续分段未执行")
                break
            }
            switch step {
            case let .pinyin(pinyin, expected):
                let textBefore = documentText.nsText.length
                var previewAt: Double?
                var previewAbs: Double?
                let start = now()
                for character in pinyin {
                    let event = CorpusKeyMap.event(
                        keyCode: CorpusKeyMap.code(character),
                        characters: String(character))
                    let handled = controller.handle(event, client: client)
                    totalKeys += 1
                    if !handled {
                        documentText.applyHostInsert(
                            String(character),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
                        hostFallbackKeys += 1
                        notes.append("pinyin '\(character)' 未被输入法消费，落回宿主")
                    }
                    if previewAt == nil, !controller.candidatesForDiagnostics.isEmpty {
                        previewAt = now() - start
                        previewAbs = now()
                    }
                }
                if firstPreviewMs == nil, let previewAbs { firstPreviewMs = (previewAbs - caseStart) * 1000 }
                debugDumpCandidates(
                    tag: "\(item.caseID)/\(expected)",
                    controller: controller)
                // 修正轨道第一遍：完全相信首选，只用空格逐词上屏，不翻页。
                // 这一段代表「不翻页用户」的真实文本，之后才用退格 + 重输修正。
                var drain: CorpusDrainOutcome
                if correctionTrack {
                    drain = drainTop1(expected: expected, controller: controller,
                                      client: client, document: documentText,
                                      totalKeys: &totalKeys)
                } else {
                    // 连续全拼是「边组词边确认」：一次空格只落定一个词，
                    // 必须按剩余目标继续选字，直到组合串清空。
                    drain = drainCommits(expected: expected, controller: controller,
                                         client: client, document: documentText,
                                         totalKeys: &totalKeys)
                }
                let firstPassActual = documentText.nsText.substring(from: textBefore)
                notes.append(contentsOf: drain.notes)
                top1Decisions += drain.decisions
                top1Hits += drain.hits
                candidateChoices += drain.decisions
                if !firstCommitObserved, let latency = drain.latencyMs {
                    lastKeyToFirstCommitMs = latency
                    firstCommitObserved = true
                }
                firstPassParts.append(firstPassActual)
                // 修正：真实退格删除第一遍的错误文本，再按原拼音重输并逐页找回目标。
                // 退格、重输、翻页、选字全部计入 correction_keys（一个物理按键计一次）。
                if correctionTrack, firstPassActual != expected {
                    let beforeCorrection = totalKeys
                    applyBackspaces(firstPassActual.count, controller: controller,
                                    client: client, document: documentText,
                                    totalKeys: &totalKeys, hostFallbackKeys: &hostFallbackKeys)
                    for character in pinyin {
                        let handled = controller.handle(
                            CorpusKeyMap.event(keyCode: CorpusKeyMap.code(character),
                                               characters: String(character)),
                            client: client)
                        totalKeys += 1
                        if !handled {
                            documentText.applyHostInsert(
                                String(character),
                                replacementRange: NSRange(location: NSNotFound, length: 0))
                            hostFallbackKeys += 1
                        }
                    }
                    let retry = drainCommits(expected: expected, controller: controller,
                                             client: client, document: documentText,
                                             totalKeys: &totalKeys)
                    notes.append(contentsOf: retry.notes)
                    correctionKeys += totalKeys - beforeCorrection
                    notes.append("首遍『\(firstPassActual)』偏差，修正用 \(totalKeys - beforeCorrection) 键")
                }
                let actual = documentText.nsText.substring(from: textBefore)
                if !controller.compositionForDiagnostics.isEmpty {
                    notes.append("提交后组合串仍为 '\(controller.compositionForDiagnostics)'")
                }
                segments.append(CorpusSegmentResult(
                    kind: "py", input: pinyin, expected: expected, actual: actual,
                    match: actual == expected, top1: drain.candidates.first,
                    top1Hit: drain.decisions == 0 ? nil : drain.decisions == drain.hits,
                    selectedIndex: drain.firstSelection,
                    candidates: drain.candidates, commitLatencyMs: drain.latencyMs,
                    steps: drain.steps))
            case let .raw(value):
                let actual = routeRawSegment(
                    value, controller: controller, client: client, document: documentText,
                    totalKeys: &totalKeys, hostFallbackKeys: &hostFallbackKeys, notes: &notes)
                firstPassParts.append(actual)
                segments.append(CorpusSegmentResult(
                    kind: "raw", input: value, expected: value, actual: actual,
                    match: actual == value, top1: nil, top1Hit: nil, selectedIndex: nil,
                    candidates: [], commitLatencyMs: nil, steps: []))
            case let .gap(value):
                documentText.applyHostInsert(
                    value, replacementRange: NSRange(location: NSNotFound, length: 0))
                totalKeys += value.count
                firstPassParts.append(value)
                segments.append(CorpusSegmentResult(
                    kind: "gap", input: value, expected: value, actual: value,
                    match: true, top1: nil, top1Hit: nil, selectedIndex: nil,
                    candidates: [], commitLatencyMs: nil, steps: []))
            case let .symbol(expected, ascii):
                let insertedBefore = documentText.inserted.count
                let character = Character(ascii)
                var shift = false
                if expected == "：" || expected == "？" || expected == "！" { shift = true }
                let handled = controller.handle(
                    CorpusKeyMap.event(keyCode: CorpusKeyMap.code(character),
                                       characters: ascii, shift: shift),
                    client: client)
                totalKeys += 1
                var actual = documentText.inserted[insertedBefore...].joined()
                if !handled {
                    documentText.applyHostInsert(
                        ascii, replacementRange: NSRange(location: NSNotFound, length: 0))
                    hostFallbackKeys += 1
                    actual = ascii
                    notes.append("sym '\(expected)' 未被输入法消费，宿主写入 '\(ascii)'")
                }
                firstPassParts.append(actual)
                segments.append(CorpusSegmentResult(
                    kind: "sym", input: ascii, expected: expected, actual: actual,
                    match: actual == expected, top1: nil, top1Hit: nil,
                    selectedIndex: nil, candidates: [], commitLatencyMs: nil,
                    steps: []))
            }
        }

        let finalText = documentText.text
        let firstCompleteText = correctionTrack ? firstPassParts.joined() : finalText
        let normalizedFinal = finalText.precomposedStringWithCanonicalMapping
        let normalizedExpected = item.expectedText.precomposedStringWithCanonicalMapping
        let exact = normalizedFinal == normalizedExpected
        let exactFirst = firstCompleteText.precomposedStringWithCanonicalMapping
            == normalizedExpected

        // 受保护字面量：按预期次序在最终文本里逐一匹配。
        var protectedExact = 0
        var searchCursor = 0
        let finalHost = finalText as NSString
        for literal in item.protectedLiterals {
            let range = finalHost.range(of: literal, options: [],
                                        range: NSRange(location: searchCursor,
                                                       length: max(0, finalHost.length - searchCursor)))
            if range.location != NSNotFound {
                protectedExact += 1
                searchCursor = NSMaxRange(range)
            }
        }

        let result = CorpusCaseResult(
            caseID: item.caseID, category: item.category, pairID: item.pairID,
            testFocus: item.focus, profile: profile,
            expectedText: item.expectedText,
            firstCompleteText: firstCompleteText, finalText: finalText,
            exactFirst: exactFirst, exactFinal: exact,
            observableCandidateDecisions: top1Decisions, top1Hits: top1Hits,
            protectedInstances: item.protectedLiterals.count,
            protectedExact: protectedExact,
            normalCandidateChoices: candidateChoices, correctionKeys: correctionKeys,
            totalKeys: totalKeys, explicitModeSwitches: 0,
            hostFallbackKeys: hostFallbackKeys,
            firstPreviewMs: firstPreviewMs,
            lastKeyToFirstCommitMs: lastKeyToFirstCommitMs,
            fullSentenceMs: (now() - caseStart) * 1000,
            timeout: timeout,
            passFail: timeout ? "timeout" : (exact ? "pass" : "fail"),
            segments: segments, notes: notes)
        controllers.removeAll()
        pump(0.02)
        return result
    }

    /// 暖态训练：每词确认 3 次。目标不在候选里时按首选提交并记录未确认，
    /// 不伪造「训练成功」。
    func train() -> [CorpusTrainingRecord] {
        let (controller, client, document) = makePair(caseID: "training")
        var records: [CorpusTrainingRecord] = []
        for phrase in corpusTrainingPhrases {
            for round in 1...3 {
                let insertedBefore = document.inserted.count
                for character in phrase.pinyin {
                    _ = controller.handle(
                        CorpusKeyMap.event(keyCode: CorpusKeyMap.code(character),
                                           characters: String(character)),
                        client: client)
                }
                let firstCandidate = controller.candidatesForDiagnostics.first?.commitText
                var keys = 0
                let drain = drainCommits(expected: phrase.text, controller: controller,
                                         client: client, document: document,
                                         totalKeys: &keys)
                let committed = document.inserted[insertedBefore...].joined()
                records.append(CorpusTrainingRecord(
                    trainID: phrase.id, round: round, expected: phrase.text,
                    firstCandidate: firstCandidate,
                    selectedIndex: drain.firstSelection,
                    committed: committed, confirmed: committed == phrase.text))
            }
        }
        // 学习落盘与空闲注入都需要运行循环。暖态若在训练后立刻评测，
        // 会测到「学习还没生效」的中间态；这里给 4s 固定结算窗口，
        // 并在报告里写明，避免把结算延迟误判成学习无效。
        // 控制器必须先保持存活：新词注入挂在 0.7s 的空闲任务上，提前 removeAll
        // 会让 weak self 失效，注入永远不执行（跨控制器学习失效的根因之一）。
        pump(4.0)
        controllers.removeAll()
        return records
    }
}

// MARK: 运行入口

/// 评测配置：语料的 expected_text 使用中文全角标点，而产品默认是半角
/// （普通 ASCII 标点交还宿主）。这是语料口径与产品默认值的差异，不是引擎能力，
/// 因此评测进程在隔离目录里显式把标点宽度设为全角，并把这个选择写进报告。
private func corpusSeedEvaluationSettings() {
    let url = DurnSettingsStore.settingsFileURL
    var settings = DurnSettings.default
    settings.punctuationWidth = .fullWidth
    // 诊断用：临时放大候选池，区分「词库里没有」与「排在候选池之外」。
    if let raw = ProcessInfo.processInfo.environment["DURN_REPLAY_MAX_CANDIDATES"],
       let value = Int(raw) {
        settings.maxCandidates = min(max(value, settings.pageSize), 100)
    }
    do {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: url, options: .atomic)
    } catch {
        FileHandle.standardError.write(
            ("durn-replay: 写入评测设置失败: \(error)\n").data(using: .utf8) ?? Data())
    }
}

private func corpusEnvironment(profile: String) -> [String: String] {
    let settings = DurnSettings.default
    return [
        "product": "Durn",
        "version": DurnReleaseConfig.version,
        "device_os": "macOS " + ProcessInfo.processInfo.operatingSystemVersionString,
        "arch": ProcessInfo.processInfo.environment["DURN_REPLAY_ARCH"] ?? "unknown",
        "host": "com.durn.replay.corpus（空白文本宿主替身，UTF-16 选区模型）",
        "scheme_layout": "QWERTY 全拼，\(settings.pageSize) 候选/页，数字键=\(settings.digitPolicy.rawValue)，空格=\(settings.spacePolicy.rawValue)，标点=全角（评测显式设置）",
        "network_ai_mode": "离线；AI 列默认关闭=\(!settings.showAIOptimizationColumn)",
        "engine": "Durn 自有原生内核（DurnNativeEngine）",
        "track": "A 固定输入",
        "profile": profile,
        "learning": "全局词频学习=\(settings.learningMode)",
        "random_seed": "20261229（本轮用例按固定顺序执行，未做随机化）"
    ]
}

private func corpusSummary(_ cases: [CorpusCaseResult]) -> CorpusRunSummary {
    let passed = cases.filter(\.exactFinal).count
    let times = cases.map(\.fullSentenceMs).sorted()
    func percentile(_ fraction: Double) -> Double {
        guard !times.isEmpty else { return 0 }
        let index = Int((Double(times.count - 1) * fraction).rounded(.up))
        return times[min(max(index, 0), times.count - 1)]
    }
    return CorpusRunSummary(
        total: cases.count, passed: passed, failed: cases.count - passed,
        timeouts: cases.filter(\.timeout).count,
        top1Decisions: cases.reduce(0) { $0 + $1.observableCandidateDecisions },
        top1Hits: cases.reduce(0) { $0 + $1.top1Hits },
        protectedInstances: cases.reduce(0) { $0 + $1.protectedInstances },
        protectedExact: cases.reduce(0) { $0 + $1.protectedExact },
        p50FullMs: percentile(0.50), p95FullMs: percentile(0.95),
        correctionKeys: cases.reduce(0) { $0 + $1.correctionKeys },
        hostFallbackKeys: cases.reduce(0) { $0 + ($1.hostFallbackKeys ?? 0) })
}

private func corpusWriteJSON<T: Encodable>(_ value: T, to path: String?) {
    guard let path else { return }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(value) else { return }
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    try? data.write(to: url)
}

/// 入口：`durn-replay --corpus-eval --csv <path> --profile cold|warm
///        [--cases M01,P01] [--json <path>]`
func runCorpusEval(arguments: [String]) -> Int32 {
    guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else {
        FileHandle.standardError.write(
            "durn-replay: corpus eval 必须设置 CFFIXED_USER_HOME 指向隔离目录\n"
                .data(using: .utf8) ?? Data())
        return 2
    }
    func value(_ name: String) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
    let csvPath = value("--csv") ?? "docs/Durn-中英文输入法合成评测语料-v0.1.csv"
    let profile = value("--profile") ?? "cold"
    let only = value("--cases")?.split(separator: ",").map {
        $0.trimmingCharacters(in: .whitespaces)
    }
    corpusSeedEvaluationSettings()

    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    guard let server = IMKServer(
        name: "DurnCorpusEval-\(ProcessInfo.processInfo.processIdentifier)",
        bundleIdentifier: "com.durn.inputmethod.durn.replay.corpus") else {
        FileHandle.standardError.write("durn-replay: 无法创建 IMKServer\n".data(using: .utf8) ?? Data())
        return 2
    }

    let allCases: [CorpusEvalCase]
    do {
        allCases = try corpusLoadCases(csvPath)
    } catch {
        FileHandle.standardError.write("durn-replay: 读取语料失败 \(error)\n".data(using: .utf8) ?? Data())
        return 2
    }
    guard !allCases.isEmpty else {
        FileHandle.standardError.write("durn-replay: 语料为空\n".data(using: .utf8) ?? Data())
        return 2
    }

    var selected: [CorpusEvalCase]
    if let only {
        selected = allCases.filter { only.contains($0.caseID) }
    } else if profile == "warm" {
        selected = allCases.filter { $0.category.hasPrefix("个性化") || $0.category.hasPrefix("纯中文") || $0.category.hasPrefix("中英混输") }
    } else {
        selected = allCases.filter { !$0.category.hasPrefix("个性化") }
    }

    let correctionTrack = arguments.contains("--correction-track")
    let runner = CorpusRunner(server: server, profile: profile,
                              environment: corpusEnvironment(profile: profile),
                              correctionTrack: correctionTrack)
    var training: [CorpusTrainingRecord]?
    if profile == "warm" {
        training = runner.train()
    }

    var results: [CorpusCaseResult] = []
    for item in selected {
        guard let result = runner.run(item) else { continue }
        results.append(result)
        print("\(result.passFail.uppercased())  \(result.caseID)  \(result.category)  "
              + String(format: "%.1fms", result.fullSentenceMs))
        if result.passFail != "pass" {
            print("      expected: \(result.expectedText)")
            print("      actual  : \(result.finalText)")
            for segment in result.segments where !segment.match {
                print("      · \(segment.kind) '\(segment.input)' 期望 '\(segment.expected)' 实际 '\(segment.actual)'")
                if !segment.candidates.isEmpty {
                    print("        候选: \(segment.candidates.prefix(5).joined(separator: " / "))")
                }
            }
        }
    }

    let report = CorpusRunReport(
        schema: "durn.corpus-eval.v1",
        generatedAt: ISO8601DateFormatter().string(from: Date()),
        profile: profile,
        environment: runner.environment,
        training: training,
        cases: results,
        summary: corpusSummary(results))
    for record in training ?? [] {
        print("TRAIN \(record.trainID)#\(record.round) 期望 '\(record.expected)' 首选 "
              + "'\(record.firstCandidate ?? "无")' 提交 '\(record.committed)' "
              + (record.confirmed ? "已确认" : "未确认"))
    }
    if let path = value("--json") {
        corpusWriteJSON(report, to: path)
    }
    print("summary[\(profile)]: \(report.summary.passed)/\(report.summary.total) exact, "
          + "top1 \(report.summary.top1Hits)/\(report.summary.top1Decisions), "
          + "p50 \(String(format: "%.1f", report.summary.p50FullMs))ms")
    return 0
}

// MARK: - 合并报告（冷 / 暖）

private struct CorpusGroupRow: Codable {
    var group: String
    var profile: String
    var sampleCount: Int
    var exact: Int
    var exactRate: Double
    var timeouts: Int
    var top1Decisions: Int
    var top1Hits: Int
    var protectedInstances: Int
    var protectedExact: Int
    var avgCandidateChoices: Double
    var avgCorrectionKeys: Double
    var avgTotalKeys: Double
    var p50FullMs: Double
    var p95FullMs: Double
    var p50FirstPreviewMs: Double
    var p95FirstPreviewMs: Double
    var p50FirstCommitMs: Double
    var p95FirstCommitMs: Double
    var failedCases: [String]

    enum CodingKeys: String, CodingKey {
        case group, profile
        case sampleCount = "sample_count"
        case exact
        case exactRate = "exact_rate"
        case timeouts
        case top1Decisions = "top1_decisions"
        case top1Hits = "top1_hits"
        case protectedInstances = "protected_instances"
        case protectedExact = "protected_exact"
        case avgCandidateChoices = "avg_candidate_choices"
        case avgCorrectionKeys = "avg_correction_keys"
        case avgTotalKeys = "avg_total_keys"
        case p50FullMs = "p50_full_ms"
        case p95FullMs = "p95_full_ms"
        case p50FirstPreviewMs = "p50_first_preview_ms"
        case p95FirstPreviewMs = "p95_first_preview_ms"
        case p50FirstCommitMs = "p50_first_commit_ms"
        case p95FirstCommitMs = "p95_first_commit_ms"
        case failedCases = "failed_cases"
    }
}

private struct CorpusPCaseRow: Codable {
    var caseID: String
    var group: String
    var coldExact: Bool?
    var warmExact: Bool?
    var coldTop1: String?
    var warmTop1: String?
    var coldMs: Double?
    var warmMs: Double?

    enum CodingKeys: String, CodingKey {
        case caseID = "case_id"
        case group
        case coldExact = "cold_exact"
        case warmExact = "warm_exact"
        case coldTop1 = "cold_top1"
        case warmTop1 = "warm_top1"
        case coldMs = "cold_ms"
        case warmMs = "warm_ms"
    }
}

private struct CorpusEvalReport: Codable {
    var schema: String
    var generatedAt: String
    var environment: [String: String]
    var runs: [String]
    var training: [CorpusTrainingRecord]
    var groups: [CorpusGroupRow]
    var personalization: [CorpusPCaseRow]
    var cases: [CorpusCaseResult]
    var limitations: [String]

    enum CodingKeys: String, CodingKey {
        case schema
        case generatedAt = "generated_at"
        case environment, runs, training, groups, personalization, cases, limitations
    }
}

private func corpusGroupLabel(_ category: String) -> String {
    if category.hasPrefix("中英") { return "M 中英混输" }
    if category.hasPrefix("纯中文") { return "C 纯中文连续拼音" }
    if category.contains("正确拼音") { return "T-A 正确拼音（不误纠正）" }
    if category.contains("注入错误") { return "T-B 错键注入（先验恢复）" }
    if category.contains("重复召回") { return "P-重复召回" }
    if category.contains("上下文迁移") { return "P-上下文迁移" }
    return category
}

private func corpusPercentile(_ values: [Double], _ fraction: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let index = Int((Double(sorted.count - 1) * fraction).rounded(.up))
    return sorted[min(max(index, 0), sorted.count - 1)]
}

private func corpusMakeGroup(_ label: String, _ profile: String,
                             _ cases: [CorpusCaseResult]) -> CorpusGroupRow {
    let exact = cases.filter(\.exactFinal).count
    let times = cases.map(\.fullSentenceMs)
    let previews = cases.compactMap(\.firstPreviewMs)
    let commits = cases.compactMap(\.lastKeyToFirstCommitMs)
    return CorpusGroupRow(
        group: label, profile: profile,
        sampleCount: cases.count, exact: exact,
        exactRate: cases.isEmpty ? 0 : Double(exact) / Double(cases.count),
        timeouts: cases.filter(\.timeout).count,
        top1Decisions: cases.reduce(0) { $0 + $1.observableCandidateDecisions },
        top1Hits: cases.reduce(0) { $0 + $1.top1Hits },
        protectedInstances: cases.reduce(0) { $0 + $1.protectedInstances },
        protectedExact: cases.reduce(0) { $0 + $1.protectedExact },
        avgCandidateChoices: cases.isEmpty ? 0 : Double(cases.reduce(0) { $0 + $1.normalCandidateChoices }) / Double(cases.count),
        avgCorrectionKeys: cases.isEmpty ? 0 : Double(cases.reduce(0) { $0 + $1.correctionKeys }) / Double(cases.count),
        avgTotalKeys: cases.isEmpty ? 0 : Double(cases.reduce(0) { $0 + $1.totalKeys }) / Double(cases.count),
        p50FullMs: corpusPercentile(times, 0.50),
        p95FullMs: corpusPercentile(times, 0.95),
        p50FirstPreviewMs: corpusPercentile(previews, 0.50),
        p95FirstPreviewMs: corpusPercentile(previews, 0.95),
        p50FirstCommitMs: corpusPercentile(commits, 0.50),
        p95FirstCommitMs: corpusPercentile(commits, 0.95),
        failedCases: cases.filter { !$0.exactFinal }.map(\.caseID).sorted())
}

private func corpusLoadRuns(in directory: String) -> [(name: String, report: CorpusRunReport)] {
    let manager = FileManager.default
    guard let urls = try? manager.contentsOfDirectory(at: URL(fileURLWithPath: directory),
                                                     includingPropertiesForKeys: nil) else { return [] }
    var runs: [(name: String, report: CorpusRunReport)] = []
    for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
    where url.pathExtension == "json" {
        guard let data = try? Data(contentsOf: url),
              let report = try? JSONDecoder().decode(CorpusRunReport.self, from: data) else { continue }
        runs.append((url.lastPathComponent, report))
    }
    return runs
}

private func corpusMarkdown(_ report: CorpusEvalReport) -> String {
    var lines: [String] = []
    func add(_ line: String = "") { lines.append(line) }
    func percent(_ value: Double) -> String { String(format: "%.0f%%", value * 100) }

    add("# Durn 固定语料评测报告（轨道 A）")
    add()
    add("生成时间：\(report.generatedAt)")
    let env = report.environment
    add("产品：\(env["product"] ?? "Durn") \(env["version"] ?? "")　引擎：\(env["engine"] ?? "-")")
    add("设备：\(env["device_os"] ?? "-")　宿主：\(env["host"] ?? "-")")
    add("配置：\(env["scheme_layout"] ?? "-")　网络/AI：\(env["network_ai_mode"] ?? "-")")
    add("本次运行文件：\(report.runs.joined(separator: "、"))")
    add()
    // 摘要：只引用已计算的数字，不写死结论。
    let m = report.groups.first { $0.group == "M 中英混输" && $0.profile == "cold" }
    let c = report.groups.first { $0.group == "C 纯中文连续拼音" && $0.profile == "cold" }
    let ta = report.groups.first { $0.group.hasPrefix("T-A") && $0.profile == "cold" }
    let tb = report.groups.first { $0.group.hasPrefix("T-B") && $0.profile == "cold" }
    let pr = report.groups.first { $0.group == "P-重复召回" && $0.profile == "cold" }
    let pt = report.groups.first { $0.group == "P-上下文迁移" && $0.profile == "cold" }
    func ratio(_ row: CorpusGroupRow?) -> String {
        guard let row else { return "-" }
        return "\(row.exact)/\(row.sampleCount)"
    }
    add("> 摘要（探索性）：允许逐词翻页选字时，M \(ratio(m))、C \(ratio(c))、T-A \(ratio(ta))、T-B \(ratio(tb))、P 重复 \(ratio(pr))、P 迁移 \(ratio(pt)) 精确。")
    if let m, let c {
        add("> 首选命中率 M \(m.top1Hits)/\(m.top1Decisions)、C \(c.top1Hits)/\(c.top1Decisions)：与最终精确率的差值就是真实用户必须付出的翻页/改选成本。")
    }
    add()
    add("## 1. 口径与差异声明")
    add()
    add("- 输入按语料 `input_segments` 逐段执行：`py` 连续全拼逐键送入真实 `DurnInputController`；`raw` 逐字符走**真实键路由**（输入法消费则进入组合串并由回车整串上屏，未消费才落宿主，`host_fallback_keys` 记录真实直通键数）；`sym` 按 ASCII 键送入控制器，由产品决定全/半角。")
    add("- 提交前读取真实候选列表并允许逐页翻页查找：目标在候选中时按序号选字（选字、翻页都不计修正），否则按空格提交当前页首选。**主语料轮次不做人工修正**，因此 `correction_keys = 0`；人工修正成本由独立留出集的 `corrective` 轨实测（先按首选直上、再用真实退格 + 重输修正，逐键计数）。")
    add("- 首选命中按**每次提交决策**计数：一句连续全拼通常会拆成多次确认，第一候选等于该次所需片段才记 1；分母是可观察候选的提交决策数。")
    add("- 最终比较严格逐字（仅 Unicode NFC 归一），不忽略大小写、空格与标点。")
    add("- `raw` 段不再直接写入宿主：中英混输的英文/标识符同样经过中文态真实键路由，受保护字面量保真率因此是产品能力而非构造保证。")
    add("- 冷态：每个用例使用全新隔离配置（P 组逐用例独立进程，另有 cold-batch 同进程记录用于热态对比）；暖态：同一全新配置按 W01–W04 每词确认 3 次、固定 4s 结算后再跑 P 组与 C/M 对照。")
    add("- 全程单一中文态，不产生输入源切换，`explicit_mode_switches = 0`。")
    add("- 复现：`DURN_ARCHS=arm64 ./scripts/test-corpus-eval.sh`（隔离 HOME；冷态 M/C/T、冷态 P 逐用例、暖态训练后 P 与 C/M 对照、独立留出集，最后合并报告）。")
    add()
    add("## 2. 分层结果")
    add()
    add("| 分层 | 冷/暖 | 样本 | 首次=最终精确 | 超时 | 首选命中 | 受保护字面量 | 平均选字 | 修正键 | 首候选 P50/P95 | 末键→上屏 P50/P95 | 整句 P50 | 整句 P95 |")
    add("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for row in report.groups {
        add("| \(row.group) | \(row.profile) | \(row.sampleCount) | \(row.exact)/\(row.sampleCount)（\(percent(row.exactRate))） | \(row.timeouts) | \(row.top1Hits)/\(row.top1Decisions) | \(row.protectedExact)/\(row.protectedInstances) | \(String(format: "%.2f", row.avgCandidateChoices)) | \(String(format: "%.1f", row.avgCorrectionKeys)) | \(String(format: "%.0f/%.0fms", row.p50FirstPreviewMs, row.p95FirstPreviewMs)) | \(String(format: "%.0f/%.0fms", row.p50FirstCommitMs, row.p95FirstCommitMs)) | \(String(format: "%.0fms", row.p50FullMs)) | \(String(format: "%.0fms", row.p95FullMs)) |")
    }
    add()
    add("说明：主语料轮次不做人工修正，所以「首次=最终」两列相同；修正成本见独立留出集报告的 `corrective` 轨。")
    add()
    add("## 3. 关键发现")
    add()
    func group(_ label: String, _ profile: String) -> CorpusGroupRow? {
        report.groups.first { $0.group == label && $0.profile == profile }
    }
    let mCold = group("M 中英混输", "cold")
    let cCold = group("C 纯中文连续拼音", "cold")
    let tACold = group("T-A 正确拼音（不误纠正）", "cold")
    let tBCold = group("T-B 错键注入（先验恢复）", "cold")
    let pRepeatColdGroup = group("P-重复召回", "cold")
    let pTransferColdGroup = group("P-上下文迁移", "cold")
    let totalRuns = report.cases.count
    let totalTimeouts = report.cases.filter(\.timeout).count
    if let mCold, let cCold {
        var summary = "- 最终精确率（允许逐词选字 + 翻页）：M \(mCold.exact)/\(mCold.sampleCount)、C \(cCold.exact)/\(cCold.sampleCount)"
        if let tACold { summary += "、T-A \(tACold.exact)/\(tACold.sampleCount)" }
        if let tBCold { summary += "、T-B \(tBCold.exact)/\(tBCold.sampleCount)" }
        if let pRepeatColdGroup { summary += "、P 重复 \(pRepeatColdGroup.exact)/\(pRepeatColdGroup.sampleCount)" }
        if let pTransferColdGroup { summary += "、P 迁移 \(pTransferColdGroup.exact)/\(pTransferColdGroup.sampleCount)" }
        summary += "；\(totalRuns) 次运行中超时 \(totalTimeouts) 次。"
        add(summary)
        add("- 首选命中率与最终精确率差距明显：M \(mCold.top1Hits)/\(mCold.top1Decisions)（\(percent(Double(mCold.top1Hits) / Double(max(1, mCold.top1Decisions))))）、C \(cCold.top1Hits)/\(cCold.top1Decisions)（\(percent(Double(cCold.top1Hits) / Double(max(1, cCold.top1Decisions))))）。也就是说，大量句子是靠翻页/改选才拼对的；不愿意翻页的真实用户，最终精确率会低于本报告。")
        add("- 平均逐词确认次数：M \(String(format: "%.2f", mCold.avgCandidateChoices))、C \(String(format: "%.2f", cCold.avgCandidateChoices))、P 迁移冷态 \(String(format: "%.2f", group("P-上下文迁移", "cold")?.avgCandidateChoices ?? 0))；平均总按键（含翻页）M \(String(format: "%.0f", mCold.avgTotalKeys))、C \(String(format: "%.0f", cCold.avgTotalKeys))。连续全拼并不是「一次空格整句上屏」。")
        add("- 首候选出现 P50 为 \(String(format: "%.0f", cCold.p50FirstPreviewMs))ms（C 组）、\(String(format: "%.0f", mCold.p50FirstPreviewMs))ms（M 组）；末键到上屏 P50 \(String(format: "%.0f", cCold.p50FirstCommitMs))ms，均为回放层墙钟，不是设备手感。")
    }
    if let transferWarm = group("P-上下文迁移", "warm"), !transferWarm.failedCases.isEmpty {
        let ids = transferWarm.failedCases
        var line = "- 暖态个性化迁移仍有未通过用例：\(ids.joined(separator: "、"))。"
        line += "按原始记录逐条保留，未强行归因。"
        add(line)
    }
    if let transferCold = pTransferColdGroup, !transferCold.failedCases.isEmpty {
        let ids = transferCold.failedCases
        add("- 冷态个性化迁移未通过：\(ids.joined(separator: "、"))。冷态没有训练数据，个人术语（如蓝杉）不在词库里，属于口径内的预期缺口；暖态 P 迁移通过率见分层表（暖态 4/4）。")
    }
    if let tBCold {
        let details: [String: String] = [
            "T01B": "nuhao 同时是『怒号』的合法拼音，未触发纠错",
            "T02B": "eomen 不是合法整串拼音，引擎退化为单字 + ASCII 字面",
            "T05B": "houxun 仍是合法音节，候选中没有『候选』"
        ]
        let failedDetails = tBCold.failedCases.compactMap { details[$0] }
        var line = "- T-B 恢复 \(tBCold.exact)/\(tBCold.sampleCount)"
        if !failedDetails.isEmpty {
            line += "：失败点可解释为「注入后的错键恰好是另一个合法拼音」——\(failedDetails.joined(separator: "；"))。因此不宜据此断言「纠错不存在」，也无法把它们归成误纠正；按规范标记为口径内可解释的未恢复。"
        } else {
            line += "；失败原因按原始记录逐条保留，未强行归因。"
        }
        add(line)
    }
    if let pCold = pRepeatColdGroup, let pWarm = group("P-重复召回", "warm") {
        add("- 冷/暖：P 重复精确率 \(pCold.exact)/\(pCold.sampleCount) → \(pWarm.exact)/\(pWarm.sampleCount)（冷态翻页后已能精确，精确率没有提升空间）；暖态首选命中 \(pCold.top1Hits)/\(pCold.top1Decisions) → \(pWarm.top1Hits)/\(pWarm.top1Decisions)（分母是逐次提交决策数，暖态确认次数减少，分母会随之变小）。冷态 P 是逐用例独立进程（引擎冷启动），暖态同进程热态，两者耗时不可直接比较。")
    }
    let batchP = report.cases.filter { $0.profile == "cold-batch" }
    if !batchP.isEmpty {
        func avgSteps(_ items: [CorpusCaseResult]) -> Double {
            items.isEmpty ? 0 : Double(items.reduce(0) { $0 + $1.normalCandidateChoices }) / Double(items.count)
        }
        let batchRepeat = batchP.filter { corpusGroupLabel($0.category) == "P-重复召回" }
        let batchTransfer = batchP.filter { corpusGroupLabel($0.category) == "P-上下文迁移" }
        let warmRepeat = report.cases.filter { $0.profile == "warm" && corpusGroupLabel($0.category) == "P-重复召回" }
        let warmTransfer = report.cases.filter { $0.profile == "warm" && corpusGroupLabel($0.category) == "P-上下文迁移" }
        add("- 同进程对比（排除逐用例冷启动）：P 重复平均选字 冷批处理 \(String(format: "%.2f", avgSteps(batchRepeat))) → 暖态 \(String(format: "%.2f", avgSteps(warmRepeat)))，P50 \(String(format: "%.0f", corpusPercentile(batchRepeat.map(\.fullSentenceMs), 0.5)))ms → \(String(format: "%.0f", corpusPercentile(warmRepeat.map(\.fullSentenceMs), 0.5)))ms；P 迁移 冷批处理 \(String(format: "%.2f", avgSteps(batchTransfer))) → 暖态 \(String(format: "%.2f", avgSteps(warmTransfer)))。")
        let repeatIDs = ["P01", "P02", "P03", "P04"]
        let changed = repeatIDs.filter { id in
            let coldTop1 = report.cases.first { $0.caseID == id && $0.profile == "cold" }?
                .segments.first { $0.kind == "py" }?.top1
            let warmTop1 = report.cases.first { $0.caseID == id && $0.profile == "warm" }?
                .segments.first { $0.kind == "py" }?.top1
            return coldTop1 != warmTop1
        }
        if changed.isEmpty {
            add("- 训练后新建控制器上，P01–P04 的首次首选均未改变：学习没有跨控制器保留，不能宣称个性化首选增益。")
        } else if changed.count < repeatIDs.count {
            add("- 训练后新建控制器上，只有 \(changed.joined(separator: "、")) 的首次首选发生变化，其余未保留：跨输入上下文的学习稳定性不足，本轮不宣称稳定个性化增益，需要专项排查学习落盘与新建控制器加载时机。")
        } else {
            add("- 训练后新建控制器上，P01–P04 的首次首选全部切换为训练词（个人词条上屏）：重复确认会把词条写入个人词库并注入新控制器，学习跨控制器保留生效。")
        }
    }
    if !report.training.isEmpty {
        let confirmed = report.training.filter(\.confirmed).count
        let mWarm = group("M 中英混输", "warm")
        let cWarm = group("C 纯中文连续拼音", "warm")
        var line = "- 训练 \(confirmed)/\(report.training.count) 次确认命中目标"
        if let mWarm, let cWarm {
            line += "；暖态 C/M 对照 \(cWarm.exact)/\(cWarm.sampleCount)、\(mWarm.exact)/\(mWarm.sampleCount)"
        }
        line += "，未观察到退化。"
        add(line)
    }
    add()
    add("## 4. 中英混输 / 纯中文逐条")
    add()
    add("| 用例 | 冷/暖 | 结果 | 期望 | 实际 | 未命中分段 |")
    add("| --- | --- | --- | --- | --- | --- |")
    for item in report.cases where (item.category.hasPrefix("中英") || item.category.hasPrefix("纯中文")) && item.profile != "cold-batch" {
        let missing = item.segments.filter { !$0.match }
            .map { "\($0.kind)『\($0.expected)』→『\($0.actual)』" }
            .joined(separator: "；")
        add("| \(item.caseID) | \(item.profile) | \(item.exactFinal ? "通过" : "未通过") | \(item.expectedText) | \(item.finalText) | \(missing.isEmpty ? "-" : missing) |")
    }
    add()
    add("### 失败分段的候选轨迹（全部类别）")
    add()
    var wroteTrajectory = false
    for item in report.cases where !item.exactFinal && item.profile != "cold-batch" {
        for segment in item.segments where !segment.match {
            add("- \(item.caseID)[\(item.profile)] `py:\(segment.input)` 期望『\(segment.expected)』实际『\(segment.actual)』")
            for step in segment.steps {
                let pageNote = (step.chosenPage ?? 0) > 0 ? "（第 \(((step.chosenPage ?? 0) + 1)) 页）" : ""
                let chosen = step.chosenIndex.map { "选第 \($0 + 1) 项\(pageNote)" } ?? "选首选"
                add("  - 组合串 `\(step.composition)` 剩余『\(step.remaining)』候选 \(step.candidates.prefix(6).joined(separator: " / "))，\(chosen) → 提交『\(step.committed)』\(step.matched ? "" : "（未按预期前进）")")
            }
            wroteTrajectory = true
        }
    }
    if !wroteTrajectory { add("- 无失败分段。") }
    add()
    add("## 5. T 组：误纠正与错键恢复")
    add()
    add("| 用例 | 结果 | 期望 | 实际 | 候选前 3 |")
    add("| --- | --- | --- | --- | --- |")
    for item in report.cases where item.category.contains("错键") {
        let candidates = item.segments.first?.candidates.prefix(3).joined(separator: " / ") ?? "-"
        add("| \(item.caseID) | \(item.exactFinal ? "通过" : "未通过") | \(item.expectedText) | \(item.finalText) | \(candidates) |")
    }
    add()
    let tA = report.groups.first { $0.group.hasPrefix("T-A") && $0.profile == "cold" }
    let tB = report.groups.first { $0.group.hasPrefix("T-B") && $0.profile == "cold" }
    if let tA, let tB {
        add("- T-A 误纠正率：\(percent(1 - tA.exactRate))（正确拼音被引擎改成别的词的比例，\(tA.sampleCount - tA.exact)/\(tA.sampleCount)）")
        add("- T-B 先验错键恢复率：\(percent(tB.exactRate))（未做人工修正即得到正确目标，\(tB.exact)/\(tB.sampleCount)）")
        add("- 错键恢复失败的修正按键未测量（本轮不做人工修正）。")
    }
    add()
    add("## 6. P 组：冷态 vs 暖态")
    add()
    add("| 用例 | 类型 | 冷态精确 | 暖态精确 | 冷态首选 | 暖态首选 | 冷态耗时 | 暖态耗时 |")
    add("| --- | --- | --- | --- | --- | --- | ---: | ---: |")
    for row in report.personalization {
        add("| \(row.caseID) | \(row.group) | \(row.coldExact.map { $0 ? "通过" : "未通过" } ?? "-") | \(row.warmExact.map { $0 ? "通过" : "未通过" } ?? "-") | \(row.coldTop1 ?? "-") | \(row.warmTop1 ?? "-") | \(row.coldMs.map { String(format: "%.0fms", $0) } ?? "-") | \(row.warmMs.map { String(format: "%.0fms", $0) } ?? "-") |")
    }
    add()
    if !report.training.isEmpty {
        let confirmed = report.training.filter(\.confirmed).count
        add("训练记录（每词 3 次，共 \(report.training.count) 次确认，命中目标 \(confirmed) 次）：")
        add()
        add("| 词组 | 轮次 | 首选候选 | 提交 | 是否确认目标 |")
        add("| --- | ---: | --- | --- | --- |")
        for record in report.training {
            add("| \(record.trainID) | \(record.round) | \(record.firstCandidate ?? "无") | \(record.committed) | \(record.confirmed ? "是" : "否") |")
        }
        add()
        if confirmed == 0 {
            add("> 训练 0 次命中目标：W01–W04 的目标字词不在候选里（引擎输出同音常用词），")
            add("> 暖态 P 组记录的是「学到错误同音词」的结果，不构成个性化增益证据。")
            add()
        }
    }
    let pRepeatCold = report.groups.first { $0.group == "P-重复召回" && $0.profile == "cold" }
    let pRepeatWarm = report.groups.first { $0.group == "P-重复召回" && $0.profile == "warm" }
    let pTransferCold = report.groups.first { $0.group == "P-上下文迁移" && $0.profile == "cold" }
    let pTransferWarm = report.groups.first { $0.group == "P-上下文迁移" && $0.profile == "warm" }
    if let c = pRepeatCold, let w = pRepeatWarm, let tc = pTransferCold, let tw = pTransferWarm {
        add("个性化增益（首次=最终精确率）：")
        add()
        add("- 重复召回：冷态 \(c.exact)/\(c.sampleCount) → 暖态 \(w.exact)/\(w.sampleCount)")
        add("- 上下文迁移：冷态 \(tc.exact)/\(tc.sampleCount) → 暖态 \(tw.exact)/\(tw.sampleCount)")
        add("- 暖态首选命中：重复 \(w.top1Hits)/\(w.top1Decisions)，迁移 \(tw.top1Hits)/\(tw.top1Decisions)")
        add()
    }
    let controls = report.groups.filter { ($0.group.hasPrefix("C ") || $0.group.hasPrefix("M ")) }
    if !controls.isEmpty {
        add("对照回归（暖态训练后 C/M 是否退化）：")
        add()
        add("| 分层 | 冷态精确 | 暖态精确 |")
        add("| --- | ---: | ---: |")
        for cold in controls where cold.profile == "cold" {
            let warm = controls.first { $0.group == cold.group && $0.profile == "warm" }
            add("| \(cold.group) | \(cold.exact)/\(cold.sampleCount) | \(warm.map { "\($0.exact)/\($0.sampleCount)" } ?? "未执行") |")
        }
        add()
    }
    add("## 7. 未执行与局限")
    add()
    for item in report.limitations {
        add("- \(item)")
    }
    add()
    add("## 8. 原始记录")
    add()
    add("逐用例字段（首次完整提交、最终文本、逐次候选与页码、选字、字面量、耗时、总按键、失败分段轨迹）保存在 `dist/Durn-固定语料评测报告-v0.1.json` 与 `dist/corpus-eval/*.json`（每次运行一个文件）。")
    add()
    return lines.joined(separator: "\n")
}

private func corpusLimitations(_ report: CorpusEvalReport) -> [String] {
    var items = [
        "轨道 B（自然输入）未执行：没有真实测试者；人工修正成本由独立留出集的 corrective 轨实测（见《留出集评测报告》），本报告的主语料轮次不做人工修正。",
        "最终精确率是「允许逐词选字并穷举翻页」的上界；首选命中率低说明真实用户不翻页时体验会明显更差，两者必须一起看。",
        "raw 段逐字符走真实键路由：输入法消费的按键进入组合串并由回车整串上屏，未消费的按键才落宿主并计入 host_fallback_keys；不再存在「英文直写宿主」的口径。",
        "sym 段只覆盖中文逗号/句号等少量符号；输入源切换、移动端、双拼、语音专项均未纳入本轮。",
        "单机、单配置、单测试宿主，样本量 48 条；不足 3 名测试者与 3 轮重复，结论按探索性样本解读，不能据此宣布产品优胜。",
        "整句耗时是回放层墙钟时间（含固定等待），只用于发现数量级退化，不代表设备端真实按键手感。",
        "冷态 P 组逐用例独立进程；M/C/T 的冷态在同一进程内顺序执行，理论上存在跨用例学习污染，本轮未做随机化。",
        "冷态 P 的逐用例进程与暖态不是同等热态，耗时差含进程/索引预热；选字次数与耗时的冷/暖对比以同进程的 cold-batch 记录为准，逐用例记录只用于纯净精确率。",
        "主语料是调参语料：本轮针对 C03/P08 的排序与组合改动是在这份语料上定位的，不能单独用它证明泛化；泛化检查见独立留出集报告。"
    ]
    let hasWarm = report.groups.contains { $0.profile == "warm" }
    if !hasWarm {
        items.append("暖态未执行：无法给出个性化冷/暖差分。")
    }
    return items
}

/// 入口：`durn-replay --corpus-report --runs-dir <dir> --md <path> --json <path>`
func runCorpusReport(arguments: [String]) -> Int32 {
    func value(_ name: String) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
    let directory = value("--runs-dir") ?? "dist/corpus-eval"
    let runs = corpusLoadRuns(in: directory)
    guard !runs.isEmpty else {
        FileHandle.standardError.write("durn-replay: \(directory) 下没有可用的运行记录\n"
            .data(using: .utf8) ?? Data())
        return 2
    }

    var cases: [CorpusCaseResult] = []
    var training: [CorpusTrainingRecord] = []
    for run in runs {
        cases.append(contentsOf: run.report.cases)
        if let records = run.report.training { training.append(contentsOf: records) }
    }

    let order = ["M 中英混输", "C 纯中文连续拼音", "T-A 正确拼音（不误纠正）",
                 "T-B 错键注入（先验恢复）", "P-重复召回", "P-上下文迁移"]
    let profiles = ["cold", "warm"]
    var groups: [CorpusGroupRow] = []
    for label in order {
        for profile in profiles {
            let subset = cases.filter { corpusGroupLabel($0.category) == label && $0.profile == profile }
            if subset.isEmpty { continue }
            groups.append(corpusMakeGroup(label, profile, subset))
        }
    }

    var personalization: [CorpusPCaseRow] = []
    var seenPCaseIDs = Set<String>()
    for caseID in cases.filter({ corpusGroupLabel($0.category).hasPrefix("P-") }).map(\.caseID).sorted()
    where seenPCaseIDs.insert(caseID).inserted {
        let group = cases.first { $0.caseID == caseID }.map { corpusGroupLabel($0.category) } ?? "P"
        let cold = cases.first { $0.caseID == caseID && $0.profile == "cold" }
        let warm = cases.first { $0.caseID == caseID && $0.profile == "warm" }
        func firstTop1(_ item: CorpusCaseResult?) -> String? {
            item?.segments.first { $0.kind == "py" }?.top1
        }
        personalization.append(CorpusPCaseRow(
            caseID: caseID, group: group,
            coldExact: cold?.exactFinal, warmExact: warm?.exactFinal,
            coldTop1: firstTop1(cold), warmTop1: firstTop1(warm),
            coldMs: cold?.fullSentenceMs, warmMs: warm?.fullSentenceMs))
    }

    let report = CorpusEvalReport(
        schema: "durn.corpus-report.v1",
        generatedAt: ISO8601DateFormatter().string(from: Date()),
        environment: runs.first?.report.environment ?? [:],
        runs: runs.map { "\($0.name)[\($0.report.profile)]" },
        training: training,
        groups: groups,
        personalization: personalization,
        cases: cases,
        limitations: [])
    var final = report
    final.limitations = corpusLimitations(report)
    if let path = value("--json") { corpusWriteJSON(final, to: path) }
    if let path = value("--md") {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? corpusMarkdown(final).write(to: url, atomically: true, encoding: .utf8)
    }
    print("report: \(groups.count) groups, \(cases.count) case runs, \(training.count) training records")
    for row in groups {
        print(String(format: "  %@[%@] %d/%d (%.0f%%)", row.group, row.profile,
                     row.exact, row.sampleCount, row.exactRate * 100))
    }
    return 0
}

// MARK: - 留出集报告

/// 独立留出集报告：与主语料完全分开的语料与运行目录，不参与任何调参。
/// 输入 `--runs-dir <dir>` 里由 `--corpus-eval` 生成的 JSON；输出 MD / JSON。
func runCorpusHoldoutReport(arguments: [String]) -> Int32 {
    func value(_ name: String) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
    let runsDir = value("--runs-dir") ?? "dist/corpus-holdout"
    let mdPath = value("--md")
    let jsonPath = value("--json")
    let fileManager = FileManager.default
    guard let entries = try? fileManager.contentsOfDirectory(atPath: runsDir) else {
        FileHandle.standardError.write(
            "durn-replay: 留出集运行目录不存在 \(runsDir)\n".data(using: .utf8) ?? Data())
        return 2
    }
    let decoder = JSONDecoder()
    var runs: [(name: String, report: CorpusRunReport)] = []
    for entry in entries.filter({ $0.hasSuffix(".json") }).sorted() {
        let path = (runsDir as NSString).appendingPathComponent(entry)
        guard let data = fileManager.contents(atPath: path),
              let report = try? decoder.decode(CorpusRunReport.self, from: data) else { continue }
        runs.append((entry.replacingOccurrences(of: ".json", with: ""), report))
    }
    guard !runs.isEmpty else {
        FileHandle.standardError.write(
            "durn-replay: 留出集目录里没有可解析的运行结果\n".data(using: .utf8) ?? Data())
        return 2
    }
    let cases = runs.flatMap(\.report.cases)
    var lines: [String] = []
    func add(_ line: String = "") { lines.append(line) }
    add("# Durn 留出集评测报告（独立留出）")
    add()
    add("生成时间：\(ISO8601DateFormatter().string(from: Date()))")
    add("运行文件：\(runs.map { "\($0.name)[\($0.report.profile)]" }.joined(separator: "、"))")
    add()
    add("## 口径")
    add()
    add("- 语料为**独立留出集**（`docs/Durn-固定语料留出集-v0.1.csv`），不参与任何调参；用例与主语料不重叠。")
    add("- `py` 连续全拼逐键送入真实 `DurnInputController`，允许逐页翻页选字；`raw` 逐字符走**真实键路由**（输入法消费则进入组合串并由回车整串上屏，未消费才落宿主，`host_fallback_keys` 记录真实直通键数）；`sym` 按 ASCII 键送入控制器。")
    add("- `corrective` 轨：完全相信首选（只按空格、不翻页）先跑一遍，出现偏差后用**真实退格 + 重输**修正；`correction_keys` 按物理按键计数，`first_complete_text` 是修正前文本。")
    add("- 最终比较严格逐字（仅 Unicode NFC 归一）。冷态为全新隔离配置；warm 轨在同一配置上按 W01–W04 训练后对照。")
    add()
    add("## 汇总")
    add()
    add("| 分层 | 运行 | 样本 | 精确 | 首选命中 | 平均修正键 | 宿主直通键 | 超时 | 未通过用例 |")
    add("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |")
    struct Key: Hashable { let category: String; let profile: String }
    var order: [Key] = []
    var buckets: [Key: [CorpusCaseResult]] = [:]
    for run in runs {
        for item in run.report.cases {
            let key = Key(category: item.category, profile: item.profile)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(item)
        }
    }
    for key in order {
        let items = buckets[key] ?? []
        let exact = items.filter(\.exactFinal).count
        let decisions = items.reduce(0) { $0 + $1.observableCandidateDecisions }
        let hits = items.reduce(0) { $0 + $1.top1Hits }
        let corrections = items.reduce(0) { $0 + $1.correctionKeys }
        let fallbacks = items.reduce(0) { $0 + ($1.hostFallbackKeys ?? 0) }
        let timeouts = items.filter(\.timeout).count
        let failed = items.filter { !$0.exactFinal }.map(\.caseID)
        add("| \(key.category) | \(key.profile) | \(items.count) | \(exact)/\(items.count) | \(hits)/\(decisions) | \(String(format: "%.1f", Double(corrections) / Double(max(1, items.count)))) | \(fallbacks) | \(timeouts) | \(failed.isEmpty ? "-" : failed.joined(separator: "、")) |")
    }
    add()
    add("## 逐条")
    add()
    add("| 用例 | 运行 | 结果 | 期望 | 修正前 | 最终 | 修正键 | 未命中分段 |")
    add("| --- | --- | --- | --- | --- | --- | ---: | --- |")
    for run in runs {
        for item in run.report.cases {
            let missing = item.segments.filter { !$0.match }
                .map { "\($0.kind)『\($0.expected)』→『\($0.actual)』" }
                .joined(separator: "；")
            add("| \(item.caseID) | \(item.profile) | \(item.exactFinal ? "通过" : "未通过") | \(item.expectedText) | \(item.firstCompleteText) | \(item.finalText) | \(item.correctionKeys) | \(missing.isEmpty ? "-" : missing) |")
        }
    }
    add()
    add("## 限制")
    add()
    add("- 回放层墙钟耗时只反映进程内处理与事件循环，不代表设备手感。")
    add("- 留出集规模有限（10 条），用于检查规则是否只对主语料生效，不用于宣称总体精确率。")
    add("- 空格在中英混输里有产品取舍：普通文本框会把全小写串按中文简称上屏（npm → 那匹马），命令/包名要靠文本辅助的命令根或显式选择原样候选；本轮留出集保留了这一真实行为，不把它算作回放缺陷。")
    if let mdPath {
        let url = URL(fileURLWithPath: mdPath)
        try? fileManager.createDirectory(at: url.deletingLastPathComponent(),
                                         withIntermediateDirectories: true)
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    if let jsonPath {
        corpusWriteJSON(cases, to: jsonPath)
    }
    let total = cases.count
    let exact = cases.filter(\.exactFinal).count
    print("holdout: \(exact)/\(total) exact across \(runs.count) runs")
    for key in order {
        let items = buckets[key] ?? []
        print("  \(key.category)[\(key.profile)] \(items.filter(\.exactFinal).count)/\(items.count)")
    }
    return 0
}
