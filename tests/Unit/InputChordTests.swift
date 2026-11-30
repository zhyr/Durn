import Foundation
import DurnCore
import DurnInputService
import DurnProtocol
import DurnSession

private func chordTempStore() -> (CandidateBanStore, URL) {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-ban-tests-\(UUID().uuidString)")
        .appendingPathComponent("banned-candidates.tsv")
    return (CandidateBanStore(url: url), url)
}

let inputChordSuite = TestSuite(name: "InputChord", cases: [
    TestCase(name: "chords_require_exactly_shift_and_control") {
        try expectEqual(KeyEventMapper.chord(keyCode: 47, modifiers: [.shift, .control]),
                        .togglePunctuationWidth,
                        "Shift+Ctrl+. 必须切全/半角")
        try expectEqual(KeyEventMapper.chord(keyCode: 27, modifiers: [.shift, .control]),
                        .deleteSelectedCandidate,
                        "Shift+Ctrl+- 必须删除选中候选")
        try expectEqual(KeyEventMapper.chord(keyCode: 47, modifiers: [.control]), nil,
                        "少了 Shift 不能触发，避免和宿主 Ctrl+. 冲突")
        try expectEqual(KeyEventMapper.chord(keyCode: 27, modifiers: [.shift, .control, .option]), nil,
                        "夹带 Option 不能触发")
        try expectEqual(KeyEventMapper.chord(keyCode: 27, modifiers: [.shift]), nil,
                        "单独 Shift+- 仍是下划线，不能删除候选")
        // Caps Lock 是电平，不应影响复合键判定。
        try expectEqual(KeyEventMapper.chord(keyCode: 27, modifiers: [.shift, .control, .capsLock]),
                        .deleteSelectedCandidate,
                        "Caps Lock 灯亮时复合键仍然可用")
    },

    TestCase(name: "chords_match_physical_key_even_when_shift_changes_character") {
        // 回归：NSEvent.charactersIgnoringModifiers 不忽略 Shift（Shift+- → "_"，
        // Shift+. → ">"）。旧实现按字符匹配，导致复合键永远不生效。
        // 现在只按物理键码识别，这两个真实字符值必须仍能命中。
        for shifted in ["_", "-", ">", ".", "…"] {
            try expectEqual(KeyEventMapper.chord(keyCode: 27, modifiers: [.shift, .control]),
                            .deleteSelectedCandidate,
                            "物理键 27 在 Shift 下字符为 \(shifted) 时仍须删除候选")
            try expectEqual(KeyEventMapper.chord(keyCode: 47, modifiers: [.shift, .control]),
                            .togglePunctuationWidth,
                            "物理键 47 在 Shift 下字符为 \(shifted) 时仍须切全/半角")
        }
        // 逗号不再是切换键：用户要求只保留 Shift+Ctrl+.
        try expectEqual(KeyEventMapper.chord(keyCode: 43, modifiers: [.shift, .control]), nil,
                        "Shift+Ctrl+, 不再切全/半角")
    },

    TestCase(name: "delete_selected_candidate_bans_word_for_same_code") {
        let (store, url) = chordTempStore()
        let session = InputSession(candidateBans: store)
        for character in "nihao" { _ = session.handle(KeyInput(key: String(character))) }
        try expect(!session.candidates.isEmpty, "nihao 必须产生候选，否则本用例没有意义")
        guard let target = session.candidates.first?.content.primary else {
            try expect(false, "缺少首个候选")
            return
        }
        let before = session.candidates.map { $0.content.primary }
        let output = session.deleteSelectedCandidate()
        try expect(output.handled, "删除动作必须被会话消费")
        try expectEqual(output.bannedCandidate, target, "必须回传被删除的词供提示")
        try expectEqual(output.committedText, nil, "删除候选不能顺手把内容上屏")
        try expect(!session.candidates.map { $0.content.primary }.contains(target),
                   "被删的词必须立即从当前列表消失")
        try expect(before.contains(target), "前置条件：删除前列表确实有这个词")

        // 同一编码重新输入：禁用表必须继续生效。
        session.reset()
        for character in "nihao" { _ = session.handle(KeyInput(key: String(character))) }
        try expect(!session.candidates.map { $0.content.primary }.contains(target),
                   "重新输入同一编码不能再召回被删除的候选")

        // 落盘且可被新的 store 实例读回。
        let reloaded = CandidateBanStore(url: url)
        try expect(reloaded.contains(code: "nihao", word: target),
                   "禁用记录必须真实写入本机文件")
        try expectEqual(reloaded.all().first?.word, target, "文件内容必须可被读回")
    },

    TestCase(name: "delete_without_candidates_is_ignored") {
        let (store, _) = chordTempStore()
        let session = InputSession(candidateBans: store)
        // 空闲态没有组合串 / 候选：必须交还宿主，不能吞键。
        let output = session.deleteSelectedCandidate()
        try expect(!output.handled, "没有候选时不能消费按键，应交还宿主")
        try expect(store.isEmpty, "没有实际删除时不能写禁用表")
    },

    TestCase(name: "ban_store_round_trip_and_remove") {
        let (store, _) = chordTempStore()
        try expect(store.isEmpty, "新表必须为空")
        try expect(store.add(code: "NIHAO ", word: " 你好 "), "首次写入必须生效")
        try expect(!store.add(code: "nihao", word: "你好"), "重复写入必须返回 false")
        try expect(store.contains(code: "nihao", word: "你好"), "归一化后必须命中")
        try expect(!store.contains(code: "nihao", word: "尼好"), "不同词不能误伤")
        try expect(store.remove(code: "nihao", word: "你好"), "删除禁用记录必须生效")
        try expect(store.isEmpty, "删除后必须为空")
    }
])
