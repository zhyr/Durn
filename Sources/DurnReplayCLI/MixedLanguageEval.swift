import Foundation
import DurnCore
import DurnProtocol

// MARK: - 中英混输后处理评测
//
// 语料是「受控合成」的：`asr` 字段代表典型识别结果（专名全小写、中文句插空格），
// `expected` 是期望上屏文本。这里衡量的是**后处理链路**（清洗 → 空格 → 术语正规化），
// 不是设备端识别率；识别层错误（同音误识）在报告里单独归因，不冒充已被修复。

private struct MixedCorpus: Decodable {
    var schema: String
    var note: String?
    var items: [MixedItem]
}

private struct MixedItem: Decodable {
    var id: String
    var category: String
    var asr: String
    var expected: String
    var terms: [String]?
    var identifiers: [String]?
}

private struct PipelineScore: Codable {
    var cjkCER: Double
    var englishWER: Double
    var termExactRate: Double
    var caseAccuracy: Double
    var identifierFidelity: Double
    var chineseOnlyCER: Double
    var englishOnlyWER: Double
    var englishPunctuationAdded: Int
    var asciiSpaceLoss: Int
    var exactMatchRate: Double
}

private struct ItemScore: Codable {
    var id: String
    var category: String
    var input: String
    var expected: String
    var baseline: String
    var improved: String
    var baselineTermHits: Int
    var improvedTermHits: Int
}

private struct MixedEvalReport: Codable {
    var schema: String
    var corpus: String
    var note: String
    var totals: Totals
    var baseline: PipelineScore
    var improved: PipelineScore
    var byCategory: [String: CategoryScore]
    var items: [ItemScore]

    struct Totals: Codable {
        var items: Int
        var withTerms: Int
        var withIdentifiers: Int
    }

    struct CategoryScore: Codable {
        var items: Int
        var baselineTermExactRate: Double
        var improvedTermExactRate: Double
        var baselineExactMatchRate: Double
        var improvedExactMatchRate: Double
    }
}

/// v0.1.41 的清洗口径：只要 CJK 占比 ≥ 40% 就删掉全部空白。
/// 这里按原实现复刻一份基线（含当时未加 ASCII 保护的三种去重），
/// 用于同语料前后对比，不参与生产路径。
private func legacySanitize(_ raw: String) -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return "" }
    if DurnASRTextMerge.isMostlyCJK(text) {
        text = text.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
    }
    text = removeIsolatedNoiseBigramsLegacy(text)
    text = collapseExactRepeatsLegacy(text)
    text = removeNearDuplicatesLegacy(text)
    text = collapseClusteredStutterLegacy(text)
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: - 冻结的 v0.1.41 基线实现（不参与生产，只用于对照）

private func findIn(_ needle: [Character], _ haystack: [Character], from: Int) -> Int? {
    guard !needle.isEmpty, from <= haystack.count - needle.count else { return nil }
    for start in from...(haystack.count - needle.count) where
        Array(haystack[start..<(start + needle.count)]) == needle {
        return start
    }
    return nil
}

private func removeIsolatedNoiseBigramsLegacy(_ text: String) -> String {
    var result = text
    for noise in ["你它", "它你", "啊啊", "嗯嗯"] {
        guard let regex = try? NSRegularExpression(
            pattern: "(.{4,})\(NSRegularExpression.escapedPattern(for: noise))(.{4,})",
            options: [.dotMatchesLineSeparators]) else { continue }
        let range = NSRange(result.startIndex..., in: result)
        result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1$2")
    }
    return result
}

private func collapseExactRepeatsLegacy(_ text: String, minUnit: Int = 3, maxUnit: Int = 24) -> String {
    let chars = Array(text)
    guard chars.count >= minUnit * 2 else { return text }
    let upper = min(maxUnit, chars.count / 2)
    guard upper >= minUnit else { return text }
    for unitLen in stride(from: upper, through: minUnit, by: -1) {
        var parts: [Character] = []
        var index = 0
        var collapsed = false
        while index < chars.count {
            guard index + unitLen <= chars.count else {
                parts.append(contentsOf: chars[index...])
                break
            }
            let unit = Array(chars[index..<(index + unitLen)])
            var next = index + unitLen
            while next + unitLen <= chars.count, Array(chars[next..<(next + unitLen)]) == unit {
                next += unitLen
                collapsed = true
            }
            if next > index + unitLen {
                parts.append(contentsOf: unit)
                index = next
            } else {
                parts.append(chars[index])
                index += 1
            }
        }
        if collapsed { return collapseExactRepeatsLegacy(String(parts), minUnit: minUnit, maxUnit: maxUnit) }
    }
    return text
}

private func removeNearDuplicatesLegacy(_ text: String, minLen: Int = 4, maxLen: Int = 22) -> String {
    var chars = Array(text)
    let upper = min(maxLen, chars.count)
    guard upper >= minLen else { return text }
    for len in stride(from: upper, through: minLen, by: -1) {
        for index in 0...(chars.count - len) {
            let phrase = Array(chars[index..<(index + len)])
            let searchFrom = index + max(1, len / 2)
            if let next = findIn(phrase, chars, from: searchFrom),
               next <= index + Int(Double(len) * 2.5) {
                chars.removeSubrange(next..<(next + len))
                return removeNearDuplicatesLegacy(String(chars), minLen: minLen, maxLen: maxLen)
            }
        }
    }
    return text
}

private func collapseClusteredStutterLegacy(_ text: String) -> String {
    let chars = Array(text)
    for window in stride(from: min(16, chars.count), through: 4, by: -1) {
        guard chars.count >= window else { continue }
        for start in 0...(chars.count - window) {
            let phrase = Array(chars[start..<(start + window)])
            var positions: [Int] = []
            var position = 0
            while let index = findIn(phrase, chars, from: position) {
                positions.append(index)
                position = index + 1
                if positions.count > 40 { break }
            }
            guard positions.count >= 3, let first = positions.first, let last = positions.last else { continue }
            let span = last - first
            guard span <= Int(Double(window * positions.count) * 1.35) else { continue }
            let head = String(chars[0..<(first + window)])
            let tail = String(chars[min(last + window, chars.count)...])
            let merged = DurnASRTextMerge.mergeWithOverlap(head, tail)
            if merged.count < text.count { return collapseClusteredStutterLegacy(merged) }
        }
    }
    return text
}

private func currentPipeline(_ raw: String,
                             lexicon: DurnVoiceTermLexicon) -> String {
    let cleaned = DurnASRTextSanitizer.sanitize(raw, engine: .streamingIncremental).text
    return lexicon.normalize(cleaned).text
}

// MARK: 距离

private func levenshtein<T: Equatable>(_ lhs: [T], _ rhs: [T]) -> Int {
    if lhs.isEmpty { return rhs.count }
    if rhs.isEmpty { return lhs.count }
    var previous = Array(0...rhs.count)
    var current = [Int](repeating: 0, count: rhs.count + 1)
    for i in 1...lhs.count {
        current[0] = i
        for j in 1...rhs.count {
            let cost = lhs[i - 1] == rhs[j - 1] ? 0 : 1
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
        }
        swap(&previous, &current)
    }
    return previous[rhs.count]
}

private func cjkCharacters(_ text: String) -> [Character] {
    text.filter { character in
        guard let scalar = character.unicodeScalars.first,
              character.unicodeScalars.count == 1 else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value)
    }
}

private func asciiWords(_ text: String) -> [String] {
    text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
        .map(String.init)
        .filter { !$0.isEmpty }
}

/// 期望里带大写 / camelCase 的拉丁词，用来衡量大小写保真。
private func caseSensitiveWords(_ text: String) -> [String] {
    asciiWords(text).filter { word in
        word.dropFirst().contains { $0.isUppercase } || word.dropFirst().count >= 1 && word.first?.isUppercase == true
    }
}

private func score(_ pairs: [(item: MixedItem, output: String)]) -> PipelineScore {
    var cerValues: [Double] = []
    var werValues: [Double] = []
    var chineseCER: [Double] = []
    var englishWER: [Double] = []
    var termHits = 0
    var termItems = 0
    var caseTotal = 0
    var caseKept = 0
    var identifierTotal = 0
    var identifierKept = 0
    var punctuationAdded = 0
    var spaceLoss = 0
    var exact = 0

    for pair in pairs {
        let expected = pair.item.expected
        let output = pair.output
        if output == expected { exact += 1 }

        let expectedCJK = cjkCharacters(expected)
        if !expectedCJK.isEmpty {
            let distance = levenshtein(cjkCharacters(output), expectedCJK)
            let value = Double(distance) / Double(expectedCJK.count)
            cerValues.append(value)
            if pair.item.category == "chinese_only" { chineseCER.append(value) }
        }

        let expectedWords = asciiWords(expected)
        if expectedWords.count >= 2 {
            let distance = levenshtein(asciiWords(output), expectedWords)
            let value = Double(distance) / Double(expectedWords.count)
            werValues.append(value)
            if pair.item.category == "english_only" { englishWER.append(value) }
        }

        let terms = pair.item.terms ?? []
        if !terms.isEmpty {
            termItems += 1
            if terms.allSatisfy({ output.contains($0) }) { termHits += 1 }
        }

        for word in caseSensitiveWords(expected) {
            caseTotal += 1
            if output.contains(word) { caseKept += 1 }
        }

        for identifier in pair.item.identifiers ?? [] {
            identifierTotal += 1
            if output.contains(identifier) { identifierKept += 1 }
        }

        if pair.item.category == "english_only" {
            if let last = output.last, "。，！？；：".contains(last) { punctuationAdded += 1 }
        }

        // 期望里两个相邻 ASCII 词被粘成一个词 = 术语被空格策略改坏。
        let words = asciiWords(expected)
        if words.count >= 2 {
            for index in 1..<words.count where output.contains(words[index - 1] + words[index]) {
                spaceLoss += 1
                break
            }
        }
    }

    func average(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    return PipelineScore(
        cjkCER: average(cerValues),
        englishWER: average(werValues),
        termExactRate: termItems == 0 ? 0 : Double(termHits) / Double(termItems),
        caseAccuracy: caseTotal == 0 ? 1 : Double(caseKept) / Double(caseTotal),
        identifierFidelity: identifierTotal == 0 ? 1 : Double(identifierKept) / Double(identifierTotal),
        chineseOnlyCER: average(chineseCER),
        englishOnlyWER: average(englishWER),
        englishPunctuationAdded: punctuationAdded,
        asciiSpaceLoss: spaceLoss,
        exactMatchRate: pairs.isEmpty ? 0 : Double(exact) / Double(pairs.count))
}

func runMixedLanguageEval(arguments: [String]) -> Int32 {
    func value(_ name: String) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
    guard let path = value("--asr-mixed-eval"),
          let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let corpus = try? JSONDecoder().decode(MixedCorpus.self, from: data) else {
        FileHandle.standardError.write(
            "durn-replay: 无法读取 --asr-mixed-eval 语料\n".data(using: .utf8) ?? Data())
        return 2
    }
    let lexicon = DurnVoiceTermLexicon.default
    var baselinePairs: [(item: MixedItem, output: String)] = []
    var improvedPairs: [(item: MixedItem, output: String)] = []
    var itemScores: [ItemScore] = []
    for item in corpus.items {
        let baseline = legacySanitize(item.asr)
        let improved = currentPipeline(item.asr, lexicon: lexicon)
        baselinePairs.append((item: item, output: baseline))
        improvedPairs.append((item: item, output: improved))
        let terms = item.terms ?? []
        let baselineHits = terms.filter { baseline.contains($0) }.count
        let improvedHits = terms.filter { improved.contains($0) }.count
        itemScores.append(ItemScore(
            id: item.id, category: item.category, input: item.asr, expected: item.expected,
            baseline: baseline, improved: improved,
            baselineTermHits: baselineHits, improvedTermHits: improvedHits))
    }

    let baseline = score(baselinePairs)
    let improved = score(improvedPairs)

    var categories: [String: MixedEvalReport.CategoryScore] = [:]
    for category in Set(corpus.items.map(\.category)).sorted() {
        let base = baselinePairs.filter { $0.item.category == category }
        let next = improvedPairs.filter { $0.item.category == category }
        let baseScore = score(base)
        let nextScore = score(next)
        categories[category] = MixedEvalReport.CategoryScore(
            items: base.count,
            baselineTermExactRate: baseScore.termExactRate,
            improvedTermExactRate: nextScore.termExactRate,
            baselineExactMatchRate: baseScore.exactMatchRate,
            improvedExactMatchRate: nextScore.exactMatchRate)
    }

    let report = MixedEvalReport(
        schema: "durn.voice-mixed-eval.v1",
        corpus: path,
        note: corpus.note ?? "",
        totals: .init(items: corpus.items.count,
                       withTerms: corpus.items.filter { !($0.terms ?? []).isEmpty }.count,
                       withIdentifiers: corpus.items.filter { !($0.identifiers ?? []).isEmpty }.count),
        baseline: baseline,
        improved: improved,
        byCategory: categories,
        items: itemScores)

    func percent(_ value: Double) -> String { String(format: "%.1f%%", value * 100) }
    print("corpus: \(path) items=\(corpus.items.count)")
    print(String(format: "CJK CER        baseline=%.3f improved=%.3f", baseline.cjkCER, improved.cjkCER))
    print(String(format: "English WER    baseline=%.3f improved=%.3f", baseline.englishWER, improved.englishWER))
    print("Term exact     baseline=\(percent(baseline.termExactRate)) improved=\(percent(improved.termExactRate))")
    print("Case accuracy  baseline=\(percent(baseline.caseAccuracy)) improved=\(percent(improved.caseAccuracy))")
    print("Identifier     baseline=\(percent(baseline.identifierFidelity)) improved=\(percent(improved.identifierFidelity))")
    print("Chinese-only   baseline=\(percent(baseline.chineseOnlyCER)) improved=\(percent(improved.chineseOnlyCER)) (CER)")
    print("English-only   baseline=\(percent(baseline.englishOnlyWER)) improved=\(percent(improved.englishOnlyWER)) (WER)")
    print("Space loss     baseline=\(baseline.asciiSpaceLoss) improved=\(improved.asciiSpaceLoss)")
    print("Exact match    baseline=\(percent(baseline.exactMatchRate)) improved=\(percent(improved.exactMatchRate))")

    if let output = value("--json") {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(report).write(to: URL(fileURLWithPath: output))
    }
    return improved.termExactRate >= baseline.termExactRate && improved.exactMatchRate >= baseline.exactMatchRate
        && improved.identifierFidelity >= baseline.identifierFidelity ? 0 : 1
}
