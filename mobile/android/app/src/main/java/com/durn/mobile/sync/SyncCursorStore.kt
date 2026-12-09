package com.durn.mobile.sync

import android.content.Context
import org.json.JSONObject

/**
 * 每台已配对设备的增量同步游标：recordID → 内容指纹。
 *
 * 游标只记录「本机已成功发给该设备」的记录版本，不包含任何明文内容。
 * 撤销配对时必须清理，重新配对后从头全量同步，避免凭旧游标漏传。
 */
object SyncCursorStore {
    private const val PREFS = "durn_sync_cursor"
    private const val PREFIX = "cursor_"

    private val lock = Any()

    fun load(context: Context, deviceID: String): MutableMap<String, String> = synchronized(lock) {
        val raw = prefs(context).getString(PREFIX + deviceID, null) ?: return@synchronized mutableMapOf()
        runCatching {
            val obj = JSONObject(raw)
            val map = mutableMapOf<String, String>()
            val keys = obj.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                map[key] = obj.optString(key, "")
            }
            map
        }.getOrDefault(mutableMapOf())
    }

    fun save(context: Context, deviceID: String, cursor: Map<String, String>) {
        synchronized(lock) {
            val obj = JSONObject()
            for ((id, fingerprint) in cursor) obj.put(id, fingerprint)
            prefs(context).edit().putString(PREFIX + deviceID, obj.toString()).apply()
        }
    }

    /** 撤销配对时调用：删除该设备的游标，重新配对后必须全量。 */
    fun clear(context: Context, deviceID: String) {
        synchronized(lock) {
            prefs(context).edit().remove(PREFIX + deviceID).apply()
        }
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
