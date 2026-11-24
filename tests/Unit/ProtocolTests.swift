import Foundation
import DurnIPC
import DurnProtocol

private func protocolTestCandidate(
    primary: String = "你好",
    sessionID: String = "session_unit",
    trigger: String = "nihao",
    score: Double = 1.0,
    actions: [CandidateAction] = [.insertTextDefault],
    requiresConfirmation: Bool = false
) -> Candidate {
    Candidate(
        candidateID: "cand_unit",
        sessionID: sessionID,
        type: .word,
        content: CandidateContent(primary: primary, raw: trigger),
        metadata: CandidateMetadata(source: "unit", languages: ["zh-CN"]),
        match: CandidateMatch(strategy: .exact, trigger: trigger, score: score),
        actions: actions,
        permissions: CandidatePermissions(requiresUserConfirmation: requiresConfirmation),
        ranking: CandidateRanking()
    )
}

let protocolSuite = TestSuite(name: "Protocol", cases: [
    TestCase(name: "candidate_roundtrip_uses_schema_field_names") {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let original = protocolTestCandidate()
        let data = try encoder.encode(original)
        let text = String(data: data, encoding: .utf8) ?? ""
        try expect(text.contains("\"schema_version\""), "schema_version key missing")
        try expect(text.contains("\"candidate_id\""), "candidate_id key missing")
        try expect(text.contains("\"language\""), "metadata.language key missing")
        let decoded = try decoder.decode(Candidate.self, from: data)
        try expectEqual(decoded, original)
    },

    TestCase(name: "validator_accepts_protocol_compliant_candidate") {
        let issues = CandidateValidator.validate(protocolTestCandidate())
        try expect(issues.isEmpty, "unexpected issues: \(issues)")
    },

    TestCase(name: "validator_rejects_empty_primary_and_bad_score") {
        let emptyPrimary = protocolTestCandidate(primary: "  ")
        try expect(CandidateValidator.validate(emptyPrimary).contains { $0.path == "content.primary" }, "empty primary not rejected")
        let badScore = protocolTestCandidate(score: 1.5)
        try expect(CandidateValidator.validate(badScore).contains { $0.path == "match.score" }, "score > 1 not rejected")
    },

    TestCase(name: "validator_requires_confirmation_for_agent_action") {
        let agent = CandidateAction(actionID: "agent", label: "Agent", kind: .invokeAgent, requiresConfirmation: false)
        let candidate = protocolTestCandidate(actions: [.insertTextDefault, agent], requiresConfirmation: true)
        let issues = CandidateValidator.validate(candidate)
        try expect(issues.contains { $0.path == "actions[].requires_confirmation" }, "agent confirmation rule not enforced: \(issues)")
    },

    TestCase(name: "json_value_roundtrip_preserves_numbers") {
        let value = JSONValue.object([
            "count": .number(3),
            "ratio": .number(0.25),
            "name": .string("durn"),
            "flags": .array([.bool(true), .null])
        ])
        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        try expectEqual(decoded, value)
    },

    TestCase(name: "ipc_frame_roundtrip_preserves_envelope") {
        let payload = try IPCMessage.payload(from: CandidateQueryPayload(input: "nihao"))
        let message = IPCMessage(requestID: "req_frame", sessionID: "session_frame", type: .candidateQuery, payload: payload)
        let frame = try IPCFraming.encodeFrame(message)
        try expectEqual(frame.count - 4, try message.encoded().count, "frame length prefix mismatch")
        let decoded = try IPCFraming.decodeFrame(Data(frame.dropFirst(4)))
        try expectEqual(decoded, message)
    },

    TestCase(name: "ipc_decode_rejects_invalid_payload") {
        try expectThrows(IPCError.self, "garbage frame") {
            _ = try IPCFraming.decodeFrame(Data("not a message".utf8))
        }
    },

    TestCase(name: "key_input_classifies_letters_and_digits") {
        try expect(KeyInput(key: "n").isCharacter, "n should be character")
        try expect(KeyInput(key: "n").isDigit == false, "n should not be digit")
        try expect(KeyInput(key: "7").isDigit, "7 should be digit")
        try expect(KeyInput(key: "7").isCharacter == false, "7 should not be character")
        try expect(KeyInput(key: "n", modifiers: [.command]).modifiers.contains(.command), "modifier lost")
    },

    TestCase(name: "replay_event_encodes_snake_case_keys") {
        let event = ReplayEvent(
            eventID: "evt_1",
            sequence: 1,
            timestampMs: 10,
            key: "n",
            compositionAfter: "n",
            expectedHandled: true
        )
        let data = try JSONEncoder().encode(event)
        let text = String(data: data, encoding: .utf8) ?? ""
        try expect(text.contains("\"expected_handled\""), "expected_handled key missing")
        try expect(text.contains("\"composition_after\""), "composition_after key missing")
        let decoded = try JSONDecoder().decode(ReplayEvent.self, from: data)
        try expectEqual(decoded, event)
    }
])
