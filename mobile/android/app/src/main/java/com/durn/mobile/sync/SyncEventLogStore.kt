package com.durn.mobile.sync

import android.content.Context
import com.durn.sync.SyncLogEntry
import com.durn.sync.SyncLogKind
import com.durn.sync.SyncLogPolicy
import com.durn.sync.SyncLogResult
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * 连接 / 授权 / 同步日志的本地持久化。
 *
 * - 只记录事件元数据：时间、类型、对端设备名、结果、简短原因；
 *   绝不写入输入内容、词条内容或串码明文。
 * - 保留最近 7 天，且总条数有上限，避免无限增长。
 * - [pruneNow] 在协调器启动时调用，[record]/[all] 也会真正重写存储完成清理，
 *   不是只在 UI 上隐藏旧记录。
 */
object SyncEventLogStore {
    private const val PREFS = "durn_sync_log"
    private const val KEY = "entries"
    private const val MAX_REASON_CHARS = 120

    private val lock = Any()

    /** 启动时清理一次过期记录。 */
    fun pruneNow(context: Context) {
        synchronized(lock) {
            val current = read(context)
            val pruned = SyncLogPolicy.prune(current, System.currentTimeMillis())
            if (pruned.size != current.size) persist(context, pruned)
        }
    }

    /** 追加一条日志；写入前先裁剪过期/超量记录。 */
    fun record(
        context: Context,
        kind: SyncLogKind,
        deviceID: String,
        deviceName: String,
        result: SyncLogResult,
        reason: String,
        recordCount: Int = 0,
        durationMs: Long = 0L,
        incremental: Boolean = false,
    ) {
        synchronized(lock) {
            val now = System.currentTimeMillis()
            val entry = SyncLogEntry(
                id = UUID.randomUUID().toString(),
                timeMs = now,
                kind = kind,
                deviceID = deviceID,
                deviceName = deviceName.ifBlank { "未知设备" },
                result = result,
                reason = sanitize(reason),
                recordCount = recordCount,
                durationMs = durationMs,
                incremental = incremental,
            )
            persist(context, SyncLogPolicy.append(read(context), entry, now))
        }
    }

    /** 读取日志；读取时也执行一次真实清理，保证过期数据不会继续落盘。 */
    fun all(context: Context): List<SyncLogEntry> {
        synchronized(lock) {
            val current = read(context)
            val pruned = SyncLogPolicy.prune(current, System.currentTimeMillis())
            if (pruned.size != current.size) persist(context, pruned)
            return pruned
        }
    }

    private fun read(context: Context): List<SyncLogEntry> {
        val raw = prefs(context).getString(KEY, null) ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            (0 until arr.length()).mapNotNull { i ->
                val o = arr.optJSONObject(i) ?: return@mapNotNull null
                val kind = SyncLogKind.fromWire(o.optString("kind")) ?: return@mapNotNull null
                val result = SyncLogResult.fromWire(o.optString("result")) ?: return@mapNotNull null
                SyncLogEntry(
                    id = o.optString("id"),
                    timeMs = o.optLong("timeMs"),
                    kind = kind,
                    deviceID = o.optString("deviceID"),
                    deviceName = o.optString("deviceName", "未知设备"),
                    result = result,
                    reason = o.optString("reason"),
                    recordCount = o.optInt("recordCount", 0),
                    durationMs = o.optLong("durationMs", 0L),
                    incremental = o.optBoolean("incremental", false),
                )
            }
        }.getOrDefault(emptyList())
    }

    private fun persist(context: Context, entries: List<SyncLogEntry>) {
        val arr = JSONArray()
        for (e in entries) {
            arr.put(JSONObject().apply {
                put("id", e.id)
                put("timeMs", e.timeMs)
                put("kind", e.kind.wire)
                put("deviceID", e.deviceID)
                put("deviceName", e.deviceName)
                put("result", e.result.wire)
                put("reason", e.reason)
                put("recordCount", e.recordCount)
                put("durationMs", e.durationMs)
                put("incremental", e.incremental)
            })
        }
        prefs(context).edit().putString(KEY, arr.toString()).apply()
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** 单行、限长，避免把异常里的长文本或换行写进日志。 */
    private fun sanitize(reason: String): String =
        reason.replace('\n', ' ').replace('\r', ' ').trim().take(MAX_REASON_CHARS)
}
