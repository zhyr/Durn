import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnSession

private func typeText(_ session: InputSession, _ text: String) -> SessionOutput {
    var last = SessionOutput.ignored
    for character in text {
        last = session.handle(KeyInput(key: String(character)))
    }
    return last
}

private func asyncCandidate(sessionID: String, primary: String) -> Candidate {
    Candidate(
        candidateID: "cand_async_" + primary,
        sessionID: sessionID,
        type: .text,
        content: CandidateContent(primary: primary),
        metadata: CandidateMetadata(source: "async"),
        match: CandidateMatch(strategy: .prefix, trigger: "ni", score: 0.5),
        actions: [.insertTextDefault],
        ranking: CandidateRanking()
    )
}

let sessionSuite = TestSuite(name: "Session", cases: [
    TestCase(name: "full_pinyin_composition_and_space_commit") {
        let session = InputSession()
        let typed = typeText(session, "nihao")
        try expectEqual(typed.composition, "nihao")
        try expectEqual(typed.candidates.first?.content.primary, "你好")
        try expectEqual(typed.state, .presenting)

        let committed = session.handle(KeyInput(key: "space"))
        try expectEqual(committed.committedText, "你好")
        try expectEqual(committed.composition, "")
        try expectEqual(committed.state, .idle)
    },

    TestCase(name: "digit_key_selects_candidate") {
        let session = InputSession()
        _ = typeText(session, "ni")
        try expect(session.candidates.count >= 2, "need at least two candidates for digit selection")
        let expected = session.candidates[1].content.primary
        let output = session.handle(KeyInput(key: "2"))
        try expectEqual(output.committedText, expected)
        try expectEqual(session.composition, "")
    },

    TestCase(name: "backspace_shrinks_composition_then_ignores") {
        let session = InputSession()
        _ = typeText(session, "ni")
        let first = session.handle(KeyInput(key: "backspace"))
        try expectEqual(first.composition, "n")
        try expect(first.handled, "backspace should be handled while composing")
        let second = session.handle(KeyInput(key: "backspace"))
        try expectEqual(second.composition, "")
        try expect(second.handled, "backspace clearing composition should be handled")
        let third = session.handle(KeyInput(key: "backspace"))
        try expect(third.handled == false, "backspace with empty composition must pass through")
    },

    TestCase(name: "escape_cancels_composition") {
        let session = InputSession()
        _ = typeText(session, "ni")
        let output = session.handle(KeyInput(key: "escape"))
        try expect(output.handled, "escape should be handled")
        try expectEqual(output.state, .cancelled)
        try expectEqual(output.composition, "")
        try expect(output.candidates.isEmpty, "candidates must be cleared")
        try expectEqual(session.state, .idle)
    },

    TestCase(name: "up_down_tab_moves_selection") {
        let session = InputSession()
        _ = typeText(session, "ni")
        try expect(session.candidates.count >= 2, "need at least two candidates")
        let down = session.handle(KeyInput(key: "down"))
        try expectEqual(down.selectedIndex, 1)
        let up = session.handle(KeyInput(key: "up"))
        try expectEqual(up.selectedIndex, 0)
        let expanded = session.handle(KeyInput(key: "tab"))
        try expectEqual(expanded.state, .expanded)
    },

    TestCase(name: "mode_switch_uses_english_engine") {
        let session = InputSession()
        session.setMode(.english)
        let typed = typeText(session, "hel")
        try expectEqual(typed.candidates.first?.content.primary, "hello")
        let committed = session.handle(KeyInput(key: "space"))
        try expectEqual(committed.committedText, "hello")
        session.setMode(.chinese)
        try expectEqual(session.configuration.mode, .chinese)
    },

    TestCase(name: "stale_async_result_is_rejected_and_fresh_is_accepted") {
        let session = InputSession()
        _ = typeText(session, "ni")
        guard let requestID = session.currentRequestID else {
            throw AssertionFailure(message: "missing request id", file: #file, line: #line)
        }

        let stale = CandidateResult(
            requestID: "req_stale",
            candidates: [asyncCandidate(sessionID: session.configuration.sessionID, primary: "旧")]
        )
        try expect(session.applyAsyncResult(stale) == false, "stale request must be rejected")

        let fresh = CandidateResult(
            requestID: requestID,
            candidates: [asyncCandidate(sessionID: session.configuration.sessionID, primary: "妮")]
        )
        try expect(session.applyAsyncResult(fresh), "fresh request must be accepted")
        try expect(session.candidates.contains { $0.content.primary == "妮" }, "fresh candidate missing")
    },

    TestCase(name: "duplicate_commit_of_same_candidate_is_suppressed") {
        let session = InputSession()
        _ = typeText(session, "ni")
        guard let candidate = session.selectedCandidate else {
            throw AssertionFailure(message: "missing selected candidate", file: #file, line: #line)
        }
        let first = session.commit(candidate)
        try expectEqual(first.committedText, candidate.content.primary)
        let second = session.commit(candidate)
        try expect(second.handled, "duplicate commit must still be consumed")
        try expect(second.committedText == nil, "duplicate commit must not insert text again")
    },

    TestCase(name: "return_commits_raw_composition") {
        let session = InputSession()
        _ = typeText(session, "zzzz")
        let output = session.handle(KeyInput(key: "return"))
        try expectEqual(output.committedText, "zzzz")
    },

    TestCase(name: "tab_toggles_horizontal_candidate_detail") {
        let session = InputSession()
        _ = typeText(session, "nihao")
        guard let selected = session.selectedCandidate else {
            throw AssertionFailure(message: "missing selected candidate", file: #file, line: #line)
        }

        let expanded = session.handle(KeyInput(key: "tab"))
        try expectEqual(expanded.state, .expanded)
        try expect(expanded.detail != nil, "expanded output must carry candidate detail")
        try expectEqual(expanded.detail?.candidate.content.primary, selected.content.primary)
        try expect(expanded.detail?.candidate.id == selected.candidateID, "detail points to wrong candidate")
        try expect(expanded.detail?.availableActions.isEmpty == false, "detail must expose candidate actions")

        let collapsed = session.handle(KeyInput(key: "tab"))
        try expectEqual(collapsed.state, .presenting)
        try expect(collapsed.detail == nil, "collapsed output must not carry detail")

        _ = session.handle(KeyInput(key: "tab"))
        let dismissed = session.handle(KeyInput(key: "escape"))
        try expectEqual(dismissed.state, .presenting)
        try expectEqual(dismissed.composition, "nihao", "escape from detail must keep the composition")
    },

    TestCase(name: "option_space_toggles_chinese_english") {
        let session = InputSession()
        _ = typeText(session, "nihao")
        let toggled = session.handle(KeyInput(key: "space", modifiers: [.option]))
        try expect(toggled.handled, "option+space must be consumed by the input method")
        try expectEqual(session.configuration.mode, .english)
        try expectEqual(toggled.composition, "", "mode switch must clear the previous composition")

        let back = session.handle(KeyInput(key: "space", modifiers: [.option]))
        try expect(back.handled, "second option+space must be consumed")
        try expectEqual(session.configuration.mode, .chinese)
    },

    TestCase(name: "rime_engine_session_commits_nihao") {
        let engine = RimeInputEngine(fallback: PinyinEngine())
        guard engine.isAvailable else {
            print("[evidence] rime session unavailable: \(engine.statusMessage)")
            return
        }
        let session = InputSession(chineseEngine: engine)
        let typed = typeText(session, "nihao")
        try expectEqual(typed.state, .presenting)
        try expect(typed.candidates.contains { $0.content.primary == "你好" }, "rime session missing 你好")
        let committed = session.handle(KeyInput(key: "space"))
        print("[evidence] rime session commit nihao -> \(committed.committedText ?? "nil")")
        try expectEqual(committed.committedText, "你好")
    }
])
