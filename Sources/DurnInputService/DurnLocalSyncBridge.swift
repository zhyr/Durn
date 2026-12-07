import Foundation
import DurnProtocol
import DurnRuntime
import DurnStorage
import DurnSync

/// 把桌面本地 SQLite / 偏好 / 录音笔记映射成通用同步记录。
///
/// 设置页「立即同步」与无界面联调节点（`durn-imk --sync-serve`）共用同一份映射，
/// 避免联调节点导出的语料与真实设置页不一致。同步层只负责版本与传输，
/// content 仍是各业务的真实 JSON。
public enum DurnLocalSyncBridge {
    public static func records(
        runtime: DurnRuntime,
        deviceID: String,
        settings: DurnSettings
    ) -> [SyncRecord] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        func stamp(_ raw: String) -> Double {
            formatter.date(from: raw)?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        }
        func encode<T: Encodable>(_ value: T) -> String {
            (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        }

        var records: [SyncRecord] = []
        if let entries = try? runtime.dictionaryRepository.all() {
            for entry in entries {
                records.append(SyncRecord(id: "dict:\(entry.id)", scope: .dictionary,
                                          content: encode(entry), updatedAt: stamp(entry.updatedAt),
                                          deviceID: deviceID))
            }
        }
        if let entries = try? runtime.phraseRepository.all() {
            for entry in entries {
                records.append(SyncRecord(id: "phrase:\(entry.id)", scope: .phrases,
                                          content: encode(entry), updatedAt: stamp(entry.updatedAt),
                                          deviceID: deviceID))
            }
        }
        if let entries = try? runtime.promptRepository.all() {
            for entry in entries {
                records.append(SyncRecord(id: "prompt:\(entry.id)", scope: .prompts,
                                          content: encode(entry), updatedAt: stamp(entry.updatedAt),
                                          deviceID: deviceID))
            }
        }
        records.append(SyncRecord(id: "preferences:\(deviceID)", scope: .preferences,
                                  content: encode(settings),
                                  updatedAt: Date().timeIntervalSince1970,
                                  deviceID: deviceID))
        // 录音笔记：与桌面端同构，content 为 note JSON，接收端落地到 DurnRecorderStore。
        records.append(contentsOf: DurnRecorderSyncBridge.records(
            from: DurnRecorderStore().load(), deviceID: deviceID))
        return records
    }
}
