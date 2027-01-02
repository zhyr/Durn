import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnSession

// 近键误击确定性语料门禁。
//
// 固定集：tests/data/near-key/typos.tsv（由 809 条冻结排序用例机械生成，10,263 条）
// 留出集：tests/data/near-key/holdout.tsv（来源回放用例，原词 / 拼音与 809 不重叠）
//
// 语料只提供输入与期望；拼音合法性、候选、Top1/Top3、空格上屏全部由真实
// DurnNativeEngine + InputSession 在默认配置下计算，不使用 mock。

private func corpusRoot() -> URL {
    if let root = ProcessInfo.processInfo.environment["DURN_PROJECT_ROOT"], !root.isEmpty {
        return URL(fileURLWithPath: root)
    }
    return URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}

private struct CorpusRow {
    let typo: String
    let source: String
    let expected: String
    let category: String
    let conflict: Bool
}

private func isolatedNativeEngine() -> (DurnNativeEngine, URL) {
    let temp = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-near-key-corpus-\(UUID().uuidString).tsv")
    return (DurnNativeEngine(userFrequencyURL: temp), temp)
}

private func loadCorpus(_ name: String) throws -> [CorpusRow] {
    let url = corpusRoot().appendingPathComponent("tests/data/near-key/\(name)")
    let text = try String(contentsOf: url, encoding: .utf8)
    var rows: [CorpusRow] = []
    var columns: [String] = []
    for line in text.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
        let parts = trimmed.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        if columns.isEmpty {
            columns = parts
            continue
        }
        guard let index = { (name: String) -> Int? in columns.firstIndex(of: name) }("typo"),
              let sourceIndex = columns.firstIndex(of: "source"),
              let expectedIndex = columns.firstIndex(of: "expected"),
              let categoryIndex = columns.firstIndex(of: "category"),
              let conflictIndex = columns.firstIndex(of: "conflict"),
              parts.count > max(index, max(sourceIndex, max(expectedIndex, conflictIndex))) else {
            continue
        }
        rows.append(CorpusRow(
            typo: parts[index],
            source: parts[sourceIndex],
            expected: parts[expectedIndex],
            category: parts[categoryIndex],
            conflict: parts[conflictIndex] == "1"))
    }
    return rows
}

private struct CorpusMetrics {
    var total = 0
    var legal = 0
    var illegal = 0
    var fired = 0
    var top1 = 0
    var top3 = 0
    var commit = 0
    var legalNearKeyPolluted = 0
    var conflictRows = 0
    var conflictTop1 = 0
    var lastKeyMs: [Double] = []
    var failures: [String] = []

    var p95: Double {
        guard !lastKeyMs.isEmpty else { return 0 }
        let sorted = lastKeyMs.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    }

    func summary(_ name: String) -> String {
        let recall = illegal == 0 ? 0 : Double(fired) / Double(illegal)
        let top1Rate = illegal == 0 ? 0 : Double(top1) / Double(illegal)
        let top3Rate = illegal == 0 ? 0 : Double(top3) / Double(illegal)
        let commitRate = illegal == 0 ? 0 : Double(commit) / Double(illegal)
        return String(
            format: "%@: total=%d legal=%d illegal=%d fired=%d(%.3f%%) "
                + "top1=%d(%.3f%%) top3=%d(%.3f%%) commit=%d(%.3f%%) "
                + "legalPolluted=%d conflictRows=%d conflictTop1=%d "
                + "lastKeyP95=%.3fms",
            name, total, legal, illegal, fired, recall * 100,
            top1, top1Rate * 100, top3, top3Rate * 100,
            commit, commitRate * 100, legalNearKeyPolluted,
            conflictRows, conflictTop1, p95)
    }
}

private func evaluateCorpus(
    _ rows: [CorpusRow], engine: DurnNativeEngine
) -> CorpusMetrics {
    let configuration = SessionConfiguration(
        sessionID: "near-key-corpus", maxCandidates: 9, pageSize: 9)
    var metrics = CorpusMetrics()
    metrics.total = rows.count

    for row in rows {
        let legal = PinyinSyllables.segmentation(row.typo) != nil
        let session = InputSession(configuration: configuration, chineseEngine: engine)
        var output = SessionOutput.ignored
        var lastKeyMs = 0.0
        let characters = Array(row.typo)
        for (index, character) in characters.enumerated() {
            let start = DispatchTime.now().uptimeNanoseconds
            output = session.handle(KeyInput(key: String(character)))
            if index == characters.count - 1 {
                lastKeyMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            }
        }
        let candidates = output.candidates
        let first = candidates.first?.content.primary ?? "<none>"
        let nearKey = candidates.filter {
            $0.metadata.tags.contains("near-key-correction")
        }
        if row.conflict { metrics.conflictRows += 1 }

        if legal {
            metrics.legal += 1
            if !nearKey.isEmpty { metrics.legalNearKeyPolluted += 1 }
            continue
        }

        metrics.illegal += 1
        metrics.lastKeyMs.append(lastKeyMs)
        let fired = !nearKey.isEmpty
        if fired { metrics.fired += 1 }
        let isTop1 = first == row.expected
        if isTop1 { metrics.top1 += 1 }
        if row.conflict && isTop1 { metrics.conflictTop1 += 1 }
        if candidates.prefix(3).contains(where: { $0.content.primary == row.expected }) {
            metrics.top3 += 1
        }
        let committed = session.handle(KeyInput(key: "space")).committedText ?? ""
        if committed == row.expected { metrics.commit += 1 }
        if !isTop1 {
            metrics.failures.append(
                "\(row.typo)->\(first) 期望 \(row.expected)（\(fired ? "已触发" : "未触发")，"
                + "空格 \(committed)，近键 \(nearKey.prefix(6).map(\.content.primary))）")
        }
    }
    return metrics
}

private func expectProtectedEnglish(_ engine: DurnNativeEngine) throws {
    let configuration = SessionConfiguration(
        sessionID: "near-key-english", maxCandidates: 9, pageSize: 9)
    for typed in ["wendy", "lieu", "linkin", "gauge", "node", "lending"] {
        let session = InputSession(configuration: configuration, chineseEngine: engine)
        var output = SessionOutput.ignored
        for character in typed {
            output = session.handle(KeyInput(key: String(character)))
        }
        let nearKey = output.candidates.filter {
            $0.metadata.tags.contains("near-key-correction")
        }
        try expect(nearKey.isEmpty,
                   "\(typed) 是英文完整词，不得被近键改成中文："
                   + nearKey.map(\.content.primary).joined(separator: ","))
    }
    // 用户显式简称 / 快捷码必须保持优先，不能被近键抢走。
    for typed in ["aif", "rgzn"] {
        let session = InputSession(configuration: configuration, chineseEngine: engine)
        var output = SessionOutput.ignored
        for character in typed {
            output = session.handle(KeyInput(key: String(character)))
        }
        let nearKey = output.candidates.filter {
            $0.metadata.tags.contains("near-key-correction")
        }
        try expect(nearKey.isEmpty,
                   "\(typed) 是显式快捷码，不得出现近键候选："
                   + nearKey.map(\.content.primary).joined(separator: ","))
    }
}

let nearKeyCorpusSuite = TestSuite(name: "NearKeyCorpus", cases: [
    TestCase(name: "deterministic_fixed_and_holdout_corpora_quality") {
        let fixed = try loadCorpus("typos.tsv")
        let holdout = try loadCorpus("holdout.tsv")
        try expectEqual(fixed.count, 10_263, "固定集必须是 10,263 条确定性邻键样本")
        try expect(fixed.filter(\.conflict).count >= 40,
                   "固定集应标出同一误击对应多个目标的冲突行")
        try expect(holdout.count > 80, "留出集至少要有 80 条样本")
        try expect(Set(fixed.map(\.source)).count == 808,
                   "固定集必须覆盖 809 条冻结用例中可生成邻键的 808 个拼音串")

        let (engine, temp) = isolatedNativeEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        try expect(engine.isAvailable, "近键语料门禁需要真实 DDB：\(engine.statusMessage)")

        let fixedMetrics = evaluateCorpus(fixed, engine: engine)
        let holdoutMetrics = evaluateCorpus(holdout, engine: engine)
        print(fixedMetrics.summary("near-key-fixed"))
        print(holdoutMetrics.summary("near-key-holdout"))
        if !fixedMetrics.failures.isEmpty {
            print("near-key-fixed failures:")
            for failure in fixedMetrics.failures.prefix(24) { print("  \(failure)") }
        }
        if !holdoutMetrics.failures.isEmpty {
            print("near-key-holdout failures:")
            for failure in holdoutMetrics.failures.prefix(24) { print("  \(failure)") }
        }

        let recall = Double(fixedMetrics.fired) / Double(fixedMetrics.illegal)
        let top1 = Double(fixedMetrics.top1) / Double(fixedMetrics.illegal)
        let top3 = Double(fixedMetrics.top3) / Double(fixedMetrics.illegal)
        let commit = Double(fixedMetrics.commit) / Double(fixedMetrics.illegal)
        try expect(recall >= 0.995, "非法误击近键触发率 \(recall) 低于 99.5%")
        try expect(top1 >= 0.99, "非法误击 Top1 \(top1) 低于 99%")
        try expect(top3 >= 0.995, "非法误击 Top3 \(top3) 低于 99.5%")
        try expect(commit >= 0.99, "非法误击空格上屏 \(commit) 低于 99%")
        try expectEqual(fixedMetrics.legalNearKeyPolluted, 0,
                        "合法拼音出现近键候选（误伤）")
        try expect(fixedMetrics.p95 <= 6.0,
                   String(format: "近键末键 P95 %.3fms 超过 6ms", fixedMetrics.p95))
        try expect(fixedMetrics.failures.count <= 25,
                   "固定集失败样本 \(fixedMetrics.failures.count) 条，超过 25 条")

        // 留出集只做独立 sanity check：不参与 P0 调参，阈值略宽。
        if holdoutMetrics.illegal > 0 {
            let holdoutTop1 = Double(holdoutMetrics.top1) / Double(holdoutMetrics.illegal)
            try expect(holdoutTop1 >= 0.25,
                       "留出集 Top1 \(holdoutTop1) 低于 25%")
            try expectEqual(holdoutMetrics.legalNearKeyPolluted, 0,
                            "留出集合法输入出现近键误伤")
        }
        try expectProtectedEnglish(engine)
    },
])
