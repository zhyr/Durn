import Foundation
import DurnCore
import DurnSession

private struct ContextTimelineTestRecord: Decodable {
    var schema: String
    var sessionID: String
    var word: String
    var reading: String
    var timestamp: Double

    enum CodingKeys: String, CodingKey {
        case schema
        case sessionID = "session_id"
        case word, reading, timestamp
    }
}

private func contextTimelineRecords(_ url: URL) throws -> [ContextTimelineTestRecord] {
    let text = try String(contentsOf: url, encoding: .utf8)
    return try text.split(separator: "\n").map {
        try JSONDecoder().decode(ContextTimelineTestRecord.self, from: Data($0.utf8))
    }
}

private func contextTimelineRoot() throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-context-timeline-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

let contextTimelineSuite = TestSuite(name: "ContextTimeline", cases: [
    TestCase(name: "disabled_store_does_not_create_input_history") {
        let root = try contextTimelineRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ContextTimelineStore(rootURL: root)
        store.record(word: "今天", reading: "jintian", timestamp: Date(timeIntervalSince1970: 1), sessionID: "s1")
        store.flush()
        try expect(!FileManager.default.fileExists(atPath: store.dataURL.path),
                   "未执行 start 时不得创建输入历史")
        try expect(!SessionConfiguration().contextTimelineCollectionEnabled,
                   "回放与普通 Session 默认不得采集")
    },

    TestCase(name: "enabled_store_appends_ordered_real_commit_records") {
        let root = try contextTimelineRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("context-timeline.enabled"))
        let store = ContextTimelineStore(rootURL: root)
        store.record(word: "今天", reading: "jintian", timestamp: Date(timeIntervalSince1970: 2), sessionID: "s1")
        store.record(word: "明天", reading: "mingtian", timestamp: Date(timeIntervalSince1970: 1), sessionID: "s1")
        store.record(word: "ASCII", reading: "jintian", timestamp: Date(), sessionID: "s1")
        store.flush()
        let records = try contextTimelineRecords(store.dataURL)
        try expectEqual(records.count, 2, "非中文提交不得进入时序")
        try expectEqual(records[0].word, "今天")
        try expectEqual(records[1].word, "明天")
        try expectEqual(records[0].timestamp, 2)
        try expectEqual(records[1].timestamp, 1)
        try expectEqual(records[0].sessionID, "s1")
        let attributes = try FileManager.default.attributesOfItem(atPath: store.dataURL.path)
        try expectEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600,
                        "原始输入历史必须是 0600")
    },

    TestCase(name: "stop_is_immediate_and_rotation_preserves_previous_segment") {
        let root = try contextTimelineRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let enabled = root.appendingPathComponent("context-timeline.enabled")
        try Data().write(to: enabled)
        let store = ContextTimelineStore(rootURL: root, maximumBytes: 1)
        store.record(word: "今天", reading: "jintian", timestamp: Date(timeIntervalSince1970: 1), sessionID: "s1")
        store.flush()
        store.record(word: "明天", reading: "mingtian", timestamp: Date(timeIntervalSince1970: 2), sessionID: "s1")
        store.flush()
        try expect(FileManager.default.fileExists(atPath: store.backupURL.path),
                   "达到字节上限后应保留上一段")
        try expectEqual(try contextTimelineRecords(store.backupURL).first?.word, "今天")
        try expectEqual(try contextTimelineRecords(store.dataURL).first?.word, "明天")

        try FileManager.default.removeItem(at: enabled)
        store.record(word: "后天", reading: "houtian", timestamp: Date(timeIntervalSince1970: 3), sessionID: "s1")
        store.flush()
        try expectEqual(try contextTimelineRecords(store.dataURL).count, 1,
                        "stop 后不得继续追加")
    }
])
