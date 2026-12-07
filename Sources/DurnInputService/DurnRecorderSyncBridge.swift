import Foundation
import DurnSync

/// 录音笔记与同步记录之间的桥接：
/// - 发送：`DurnRecorderNote` → `SyncRecord`（scope = .recorder，content = note 的 JSON）。
/// - 接收：`SyncRecord` → `DurnRecorderNote`，合并写入 `DurnRecorderStore`，标注来源设备。
///
/// 放在 DurnInputService（可同时 import DurnSync 与 DurnRecorderStore），
/// DurnSync 模块不反向依赖输入服务，保持依赖方向正确。
public enum DurnRecorderSyncBridge {
    /// 通知名：同步落地了新的录音笔记后广播，录音笔窗口据此刷新列表。
    public static let didApplySyncedNotes = Notification.Name("com.durn.recorder.didApplySyncedNotes")

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private static let decoder = JSONDecoder()

    /// 把本地录音笔记映射为待同步记录（发送方向）。
    public static func records(from notes: [DurnRecorderNote], deviceID: String) -> [SyncRecord] {
        notes.compactMap { note in
            guard let data = try? encoder.encode(note),
                  let json = String(data: data, encoding: .utf8) else { return nil }
            return SyncRecord(
                id: "recorder:\(note.id)",
                scope: .recorder,
                content: json,
                updatedAt: note.createdAt,
                deviceID: deviceID
            )
        }
    }

    /// 把一条同步记录解码为录音笔记（接收方向），标注来源设备；无法解码返回 nil。
    public static func note(from record: SyncRecord) -> DurnRecorderNote? {
        guard record.scope == .recorder, !record.deleted else { return nil }
        guard let data = record.content.data(using: .utf8),
              var note = try? decoder.decode(DurnRecorderNote.self, from: data) else { return nil }
        // 以记录的 deviceID 作为来源标注；本地直接新建的笔记 sourceDeviceID 为 nil。
        note.sourceDeviceID = record.deviceID
        return note
    }

    /// 把一组同步记录落地到录音笔存储：按 id 合并（较新的 updatedAt 覆盖），
    /// deleted 记录会删除对应笔记；保留未在记录中的本地笔记。返回落地后的笔记列表。
    @discardableResult
    public static func apply(records: [SyncRecord], to store: DurnRecorderStore) -> [DurnRecorderNote] {
        var byID: [String: DurnRecorderNote] = [:]
        for note in store.load() { byID[note.id] = note }

        var changed = false
        for record in records where record.scope == .recorder {
            let noteID: String
            if record.id.hasPrefix("recorder:") {
                noteID = String(record.id.dropFirst("recorder:".count))
            } else {
                noteID = record.id
            }
            if record.deleted {
                if byID.removeValue(forKey: noteID) != nil { changed = true }
                continue
            }
            guard var incoming = note(from: record) else { continue }
            incoming.id = noteID // 以同步记录里的 id 为准，避免 content 内嵌 id 不一致
            if let existing = byID[noteID], existing.createdAt >= incoming.createdAt {
                continue // 已有更新或同级版本，不回退
            }
            byID[noteID] = incoming
            changed = true
        }

        guard changed else { return store.load() }
        let merged = Array(byID.values)
        _ = store.save(merged)
        let result = store.load()
        NotificationCenter.default.post(name: didApplySyncedNotes, object: nil)
        return result
    }
}
