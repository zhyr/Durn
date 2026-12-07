package com.durn.sync

/**
 * 与桌面端 `Sources/DurnSync/SyncMerge.swift` 完全一致的合并策略。
 *
 * 桌面端验收口径「同步冲突不会静默覆盖用户数据」：
 * - 远端明显更新（超过容差 1.0 秒）才采用；
 * - 时间接近、本地更新或双方内容都被改过 → 判定冲突，**保留两份**，
 *   给远端记录派生 ID `<id>#remote-<deviceID 前 8 位>`，绝不覆盖本地。
 *
 * 放在 :durn-sync（纯 Kotlin，无 android 依赖）以便 JVM 单测覆盖，
 * 手机端 CorpusStore 直接复用，避免两套合并语义。
 */
data class SyncConflict(
    val id: String,
    val local: SyncRecord,
    val remote: SyncRecord,
    val reason: String,
)

data class MergeResult(
    val merged: List<SyncRecord>,
    val conflicts: List<SyncConflict>,
    val appliedRemote: Int,
    val keptLocal: Int,
)

object SyncMerge {
    fun merge(
        local: List<SyncRecord>,
        remote: List<SyncRecord>,
        tolerance: Double = 1.0,
    ): MergeResult {
        val byId = LinkedHashMap<String, SyncRecord>()
        for (record in local) byId[record.id] = record

        val conflicts = mutableListOf<SyncConflict>()
        var applied = 0
        var kept = 0

        for (incoming in remote) {
            val current = byId[incoming.id]
            if (current == null) {
                byId[incoming.id] = incoming
                applied += 1
                continue
            }

            if (current.content == incoming.content && current.deleted == incoming.deleted) {
                byId[incoming.id] =
                    if (current.updatedAt >= incoming.updatedAt) current else incoming
                kept += 1
                continue
            }

            if (incoming.deleted && incoming.updatedAt > current.updatedAt + tolerance) {
                byId[incoming.id] = incoming
                applied += 1
                continue
            }
            if (current.deleted && current.updatedAt >= incoming.updatedAt - tolerance) {
                kept += 1
                continue
            }

            if (incoming.updatedAt > current.updatedAt + tolerance) {
                byId[incoming.id] = incoming
                applied += 1
                continue
            }

            // 冲突：两边都保留。远端派生 ID 保证同一 id 的两份内容不互相覆盖。
            val derivedId = "${incoming.id}#remote-${incoming.deviceID.take(8)}"
            byId[derivedId] = incoming.copy(id = derivedId)
            conflicts.add(
                SyncConflict(
                    id = incoming.id,
                    local = current,
                    remote = incoming,
                    reason = "两台设备在同一时间窗口内修改了同一条记录，已保留两份",
                ),
            )
            kept += 1
        }

        return MergeResult(
            merged = byId.values.sortedBy { it.id },
            conflicts = conflicts,
            appliedRemote = applied,
            keptLocal = kept,
        )
    }
}
