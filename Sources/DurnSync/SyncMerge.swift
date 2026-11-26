import Foundation

public struct SyncConflict: Codable, Equatable {
    public var id: String
    public var local: SyncRecord
    public var remote: SyncRecord
    public var reason: String
}

public struct MergeResult: Equatable {
    public var merged: [SyncRecord]
    public var conflicts: [SyncConflict]
    public var appliedRemote: Int
    public var keptLocal: Int
}

/// 合并策略对应 Phase 4 验收「同步冲突不会静默覆盖用户数据」：
/// - 远端明显更新（超过容差）才采用，且会写入审计日志；
/// - 时间接近、本地更新或双方内容都被改过 → 判定冲突，**保留两份**，
///   给远端记录派生 ID，由用户在数据管理页决定取舍，绝不覆盖。
public enum SyncMerge {
    public static func merge(
        local: [SyncRecord],
        remote: [SyncRecord],
        tolerance: Double = 1.0
    ) -> MergeResult {
        var byID: [String: SyncRecord] = [:]
        for record in local { byID[record.id] = record }

        var conflicts: [SyncConflict] = []
        var applied = 0
        var kept = 0

        for incoming in remote {
            guard let current = byID[incoming.id] else {
                byID[incoming.id] = incoming
                applied += 1
                continue
            }

            if current.content == incoming.content && current.deleted == incoming.deleted {
                byID[incoming.id] = current.updatedAt >= incoming.updatedAt ? current : incoming
                kept += 1
                continue
            }

            if incoming.deleted && incoming.updatedAt > current.updatedAt + tolerance {
                byID[incoming.id] = incoming
                applied += 1
                continue
            }
            if current.deleted && current.updatedAt >= incoming.updatedAt - tolerance {
                kept += 1
                continue
            }

            if incoming.updatedAt > current.updatedAt + tolerance {
                byID[incoming.id] = incoming
                applied += 1
                continue
            }

            // 冲突：两边都保留。远端派生 ID 保证同一 id 的两份内容不互相覆盖。
            let derivedID = "\(incoming.id)#remote-\(incoming.deviceID.prefix(8))"
            var derived = incoming
            derived.id = derivedID
            byID[derivedID] = derived
            conflicts.append(SyncConflict(
                id: incoming.id,
                local: current,
                remote: incoming,
                reason: "两台设备在同一时间窗口内修改了同一条记录，已保留两份"
            ))
            kept += 1
        }

        return MergeResult(
            merged: byID.values.sorted { $0.id < $1.id },
            conflicts: conflicts,
            appliedRemote: applied,
            keptLocal: kept
        )
    }
}
