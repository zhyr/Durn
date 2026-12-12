import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnSession

// 排序质量门禁：用冻结的 809 条常用查询（双字常用词 / 叠词 / 办公与领域词 /
// 成语 / 回归工单点名词）校验「完整拼音输入的首候选」。
//
// ground truth 的生成口径与引擎排序代码无关：同一完整读音下，非低置信、
// 非精确限定的汉字词条中静态词频最高者，且通常不低于次高者 1.4 倍。
// 因此它能在不改引擎、只调策略时发现「常用词被学习 / 点击 / 补全 / 叠词
// 降权悄悄挤下首位」的回归。

private func projectRoot() -> URL {
    if let root = ProcessInfo.processInfo.environment["DURN_PROJECT_ROOT"], !root.isEmpty {
        return URL(fileURLWithPath: root)
    }
    // #filePath = <root>/tests/Unit/RankingQualityGateTests.swift
    return URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}

private struct GateRow {
    let input: String
    let expected: String
    let category: String
}

private func loadGateRows() throws -> [GateRow] {
    let url = projectRoot().appendingPathComponent("tests/data/ranking-quality.tsv")
    let text = try String(contentsOf: url, encoding: .utf8)
    var rows: [GateRow] = []
    for line in text.split(separator: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
        let parts = trimmed.split(separator: "\t", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { continue }
        rows.append(GateRow(
            input: String(parts[0]),
            expected: String(parts[1]),
            category: parts.count >= 3 ? String(parts[2]) : ""))
    }
    return rows
}

private func isolatedNativeEngine() -> (DurnNativeEngine, URL) {
    let temp = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-ranking-gate-\(UUID().uuidString).tsv")
    return (DurnNativeEngine(userFrequencyURL: temp), temp)
}

let rankingQualityGateSuite = TestSuite(name: "RankingQualityGate", cases: [
    TestCase(name: "frozen_common_query_set_keeps_top1") {
        let rows = try loadGateRows()
        try expect(rows.count >= 300, "排序质量门禁至少要有 300 条查询，实际 \(rows.count)")
        let (engine, temp) = isolatedNativeEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        try expect(engine.isAvailable, "门禁需要真实 DDB：\(engine.statusMessage)")

        var top1Misses: [(input: String, expected: String, top1: String, rank: Int)] = []
        var deepMisses: [(input: String, expected: String, rank: Int)] = []
        var complaintMisses: [(input: String, expected: String, top1: String, rank: Int)] = []
        for row in rows {
            let request = MatchRequest(
                sessionID: "ranking-gate", input: row.input, mode: .chinese)
            let words = engine.candidates(for: request, limit: 60).map(\.content.primary)
            let rank = words.firstIndex(of: row.expected) ?? -1
            if rank != 0 {
                let top1 = words.first ?? "<none>"
                top1Misses.append((row.input, row.expected, top1, rank))
                if row.category == "complaint" {
                    complaintMisses.append((row.input, row.expected, top1, rank))
                }
                if rank < 0 || rank > 3 {
                    deepMisses.append((row.input, row.expected, rank))
                }
            }
        }
        let total = rows.count
        let accuracy = 1.0 - Double(top1Misses.count) / Double(total)
        // 阈值：整体 top1 正确率 ≥ 99.5%，且回归工单点名词必须全部首位。
        try expect(accuracy >= 0.995,
                   "排序质量门禁 top1 正确率 \(String(format: "%.2f%%", accuracy * 100))"
                   + " 低于 99.5%，失败 \(top1Misses.count)/\(total)："
                   + top1Misses.prefix(12).map {
                       "\($0.input)->\($0.top1)(期望 \($0.expected) rank \($0.rank))"
                   }.joined(separator: "; "))
        try expect(complaintMisses.isEmpty,
                   "回归工单点名词首候选错误："
                   + complaintMisses.map {
                       "\($0.input)->\($0.top1)(期望 \($0.expected) rank \($0.rank))"
                   }.joined(separator: "; "))
        try expect(deepMisses.isEmpty,
                   "门禁词被挤出前 4："
                   + deepMisses.map { "\($0.input)->\($0.expected) rank \($0.rank)" }
                   .joined(separator: "; "))
    },

    TestCase(name: "near_key_correction_fixes_illegal_typos_and_keeps_legal_inputs") {
        let (engine, temp) = isolatedNativeEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        try expect(engine.isAvailable, "近键纠错回归需要真实 DDB：\(engine.statusMessage)")
        let configuration = SessionConfiguration(
            sessionID: "near-key", maxCandidates: 9, pageSize: 9)

        func firstCandidateAndCommit(_ typed: String) -> (String, String?, String) {
            let session = InputSession(configuration: configuration, chineseEngine: engine)
            var output: SessionOutput?
            for character in typed {
                output = session.handle(KeyInput(key: String(character)))
            }
            let first = output?.candidates.first?.content.primary ?? "<none>"
            let committed = session.handle(KeyInput(key: "space"))
            return (first, committed.committedText, committed.composition)
        }

        // 非法整串 + 末位左右邻键 + 整串命中：空格必须直接上屏修正词。
        for (typed, expected) in [("zhonggup", "中国"), ("nihso", "你好"),
                                  ("womeb", "我们"), ("shurufs", "输入法")] {
            let (first, committed, residual) = firstCandidateAndCommit(typed)
            try expectEqual(first, expected, "\(typed) 首候选必须是近键修正结果")
            try expectEqual(committed, expected, "\(typed) 空格默认上屏必须是修正词")
            try expectEqual(residual, "", "\(typed) 上屏后不得残留字母")
        }

        // 合法输入的首候选必须与改动前一致：合法性门控不允许误纠。
        for (typed, expected) in [("nihai", "你还"), ("zhonggu", "中古"),
                                  ("xuexu", "血虚"), ("wome", "我么"),
                                  ("wangxiao", "网校"), ("lihua", "梨花"),
                                  ("zhangwei", "张伟")] {
            let (first, _, _) = firstCandidateAndCommit(typed)
            try expectEqual(first, expected, "\(typed) 首候选不得被近键纠错改变")
        }
        // 中英混输 token：允许简拼/英文补全决定首候选，但绝不能出现近键纠错。
        for typed in ["app", "ok", "vlog", "email", "prompt"] {
            let session = InputSession(configuration: configuration, chineseEngine: engine)
            var output: SessionOutput?
            for character in typed {
                output = session.handle(KeyInput(key: String(character)))
            }
            let nearKey = output?.candidates.filter {
                $0.metadata.tags.contains("near-key-correction")
            } ?? []
            try expect(nearKey.isEmpty,
                       "\(typed) 是混输 token，不得被近键纠错污染："
                       + nearKey.map(\.content.primary).joined(separator: ","))
        }
    },

    TestCase(name: "selection_click_cannot_promote_rare_variant_past_common_word") {
        let (engine, temp) = isolatedNativeEngine()
        defer { try? FileManager.default.removeItem(at: temp) }
        // 「筦键」是低置信异体，「转圜」词频只有「转换」的 2/3。两者都被
        // 用户点过多次（simulated clicked），也不能越过静态词频主导阈值。
        var policy = SelectionRankingPolicy()
        let now = Date().timeIntervalSinceReferenceDate
        policy.records["guanjian|筦键"] = SelectionRankingPolicy.Record(
            score: 4.0, hits: 6, lastUpdated: now, maxRank: 0,
            positiveHits: 6, commitHits: 3, lastConfirmedAt: now)
        policy.records["guanjian|筦鍵"] = SelectionRankingPolicy.Record(
            score: 4.0, hits: 6, lastUpdated: now, maxRank: 0,
            positiveHits: 6, commitHits: 3, lastConfirmedAt: now)
        policy.records["zhuanhuan|转圜"] = SelectionRankingPolicy.Record(
            score: 8.0, hits: 12, lastUpdated: now, maxRank: 0,
            positiveHits: 12, commitHits: 6, lastConfirmedAt: now)

        for (input, expected, variant) in [
            ("guanjian", "关键", "筦键"), ("zhuanhuan", "转换", "转圜")
        ] {
            let configuration = SessionConfiguration(
                sessionID: "clicked-gate-\(input)", maxCandidates: 120, pageSize: 120)
            let session = InputSession(configuration: configuration, chineseEngine: engine)
            session.setSelectionPolicy(policy)
            var output: SessionOutput?
            for character in input {
                output = session.handle(KeyInput(key: String(character)))
            }
            let words = output?.candidates.map(\.content.primary) ?? []
            try expectEqual(words.first, expected,
                            "\(input) 首候选必须是高频常用词：\(words.prefix(8))")
            guard let variantRank = words.firstIndex(where: {
                $0 == variant || $0 == "筦鍵" || $0 == "轉圜"
            }) else { continue }
            try expect(variantRank > 0,
                       "\(input) 的 \(variant) 不得因点击记录跃居首位：\(words.prefix(8))")
        }
    },
])
