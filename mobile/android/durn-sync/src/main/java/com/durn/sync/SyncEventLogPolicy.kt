package com.durn.sync

/** 日志事件类型（wire 值与 JS 端一致）。 */
enum class SyncLogKind(val wire: String) {
    CONNECT("connect"),
    AUTH("auth"),
    SYNC("sync"),
    ;

    companion object {
        fun fromWire(value: String?): SyncLogKind? = values().firstOrNull { it.wire == value }
    }
}

/** 日志结果（成功 / 失败 / 被拒绝）。 */
enum class SyncLogResult(val wire: String) {
    SUCCESS("success"),
    FAILURE("failure"),
    REJECTED("rejected"),
    ;

    companion object {
        fun fromWire(value: String?): SyncLogResult? = values().firstOrNull { it.wire == value }
    }
}

/**
 * 一条连接 / 授权 / 同步记录。
 * 只保存事件元数据，禁止写入输入内容、词条内容或串码明文。
 */
data class SyncLogEntry(
    val id: String,
    val timeMs: Long,
    val kind: SyncLogKind,
    val deviceID: String,
    val deviceName: String,
    val result: SyncLogResult,
    val reason: String,
    /** 本次同步实际传输的记录条数；连接/授权事件为 0。 */
    val recordCount: Int = 0,
    /** 本次同步耗时（毫秒）；连接/授权事件为 0。 */
    val durationMs: Long = 0L,
    /** 是否走了记录级增量（false 表示全量）。 */
    val incremental: Boolean = false,
)

/**
 * 同步事件摘要文案：把「条数 / 耗时 / 是否增量」写进日志原因，
 * 方便事后判断是否又出现了全量推送。
 */
object SyncLogSummary {
    fun sync(recordCount: Int, durationMs: Long, incremental: Boolean, auto: Boolean = false): String {
        val mode = if (incremental) "增量" else "全量"
        val prefix = if (auto) "自动" else ""
        return "${prefix}${mode}同步 $recordCount 条，耗时 ${durationMs}ms"
    }
}

/**
 * 日志保留策略：只留最近 7 天，并设置条数上限，防止无限增长。
 *
 * 纯 JVM 实现，便于单测；真正的删除由调用方在启动/写入/读取时执行 [prune]。
 */
object SyncLogPolicy {
    const val RETENTION_DAYS = 7
    const val MAX_ENTRIES = 400
    const val RETENTION_MS = RETENTION_DAYS * 24L * 60L * 60L * 1000L

    /** 追加一条记录：先裁剪旧数据，再按时间倒序返回。 */
    fun append(
        existing: List<SyncLogEntry>,
        entry: SyncLogEntry,
        nowMs: Long = entry.timeMs,
        retentionMs: Long = RETENTION_MS,
        maxEntries: Int = MAX_ENTRIES,
    ): List<SyncLogEntry> = prune(existing + entry, nowMs, retentionMs, maxEntries)

    /**
     * 删除超过 [retentionMs] 的记录（超过 7 天即删除），再按 [maxEntries] 截断到最新记录。
     * 返回结果按时间倒序（最新在前），调用方应把返回值真正写回存储。
     */
    fun prune(
        entries: List<SyncLogEntry>,
        nowMs: Long,
        retentionMs: Long = RETENTION_MS,
        maxEntries: Int = MAX_ENTRIES,
    ): List<SyncLogEntry> {
        val cutoff = nowMs - retentionMs
        val kept = entries.filter { it.timeMs >= cutoff }
        val bounded = if (kept.size <= maxEntries) {
            kept
        } else {
            kept.sortedByDescending { it.timeMs }.take(maxEntries)
        }
        return bounded.sortedByDescending { it.timeMs }
    }
}
