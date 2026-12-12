package com.durn.mobile.sync

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * 一条待投递的剪贴板文本。
 *
 * 复制那一刻对端可能不在线（Bonjour 还没解析 / Wi-Fi 切换 / 对端重启），
 * 旧实现直接丢弃；这里持久化到本机，重连后补发，失败必须带原因暴露出来。
 */
data class PendingClip(
    val id: String,
    val deviceID: String,
    val deviceName: String,
    val text: String,
    val createdAt: Double,
    val expiresAt: Double,
    val attempts: Int,
    val nextAttemptAt: Double,
    val lastSentAt: Double,
    val lastError: String,
)

/**
 * 剪贴板待发队列的本地持久化（SharedPreferences + JSON）。
 * 与桌面端 `SyncStore.outbox` 语义一致：进程重启后仍能补发。
 */
object ClipboardOutboxStore {
    private const val PREFS = "durn_sync_outbox"
    private const val KEY = "pending"
    /** 超过仍未送达就明确判失败，不再无限占用存储。 */
    const val TTL_SECONDS = 15 * 60.0
    const val MAX_ATTEMPTS = 6
    const val MAX_ENTRIES = 60
    /** 已写出但迟迟没回执：视为未送达并重发。 */
    const val ACK_TIMEOUT_SECONDS = 8.0

    private val lock = Any()

    fun load(context: Context): MutableList<PendingClip> = synchronized(lock) {
        val raw = prefs(context).getString(KEY, null)
            ?: return@synchronized mutableListOf()
        runCatching {
            val array = JSONArray(raw)
            val list = mutableListOf<PendingClip>()
            for (index in 0 until array.length()) {
                val obj = array.getJSONObject(index)
                val id = obj.optString("id")
                if (id.isEmpty()) continue
                list.add(
                    PendingClip(
                        id = id,
                        deviceID = obj.optString("deviceID"),
                        deviceName = obj.optString("deviceName"),
                        text = obj.optString("text"),
                        createdAt = obj.optDouble("createdAt", 0.0),
                        expiresAt = obj.optDouble("expiresAt", 0.0),
                        attempts = obj.optInt("attempts", 0),
                        nextAttemptAt = obj.optDouble("nextAttemptAt", 0.0),
                        lastSentAt = obj.optDouble("lastSentAt", 0.0),
                        lastError = obj.optString("lastError"),
                    ),
                )
            }
            list
        }.getOrDefault(mutableListOf())
    }

    fun save(context: Context, entries: List<PendingClip>) {
        synchronized(lock) {
            val array = JSONArray()
            for (entry in entries.takeLast(MAX_ENTRIES)) {
                array.put(
                    JSONObject().apply {
                        put("id", entry.id)
                        put("deviceID", entry.deviceID)
                        put("deviceName", entry.deviceName)
                        put("text", entry.text)
                        put("createdAt", entry.createdAt)
                        put("expiresAt", entry.expiresAt)
                        put("attempts", entry.attempts)
                        put("nextAttemptAt", entry.nextAttemptAt)
                        put("lastSentAt", entry.lastSentAt)
                        put("lastError", entry.lastError)
                    },
                )
            }
            prefs(context).edit().putString(KEY, array.toString()).apply()
        }
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
