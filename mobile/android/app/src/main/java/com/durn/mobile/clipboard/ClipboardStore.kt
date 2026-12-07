package com.durn.mobile.clipboard

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

data class ClipboardEntry(
    val id: String,
    val text: String,
    val source: String,
    val updatedAt: Double,
)

/**
 * 手机端剪贴板历史（应用私有 SharedPreferences，最多保留 99 条）。
 * 只存文本；与桌面剪贴板历史一样按时间倒序展示。
 * 自动同步默认开启，可在剪贴板历史页关闭。
 */
object ClipboardStore {
    private const val PREFS = "durn_clipboard"
    private const val KEY_ITEMS = "items"
    private const val KEY_AUTO = "auto_sync"
    private const val MAX_ITEMS = 99

    private var cache: MutableList<ClipboardEntry>? = null

    @Volatile
    var generation: Int = 0
        private set

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    @Synchronized
    fun items(context: Context): List<ClipboardEntry> {
        cache?.let { return it.toList() }
        val raw = prefs(context).getString(KEY_ITEMS, null)
        val loaded = if (raw.isNullOrEmpty()) {
            mutableListOf()
        } else {
            runCatching {
                val arr = JSONArray(raw)
                (0 until arr.length()).mapTo(mutableListOf()) { i ->
                    val o = arr.getJSONObject(i)
                    ClipboardEntry(
                        id = o.getString("id"),
                        text = o.getString("text"),
                        source = o.optString("source", "本机"),
                        updatedAt = o.optDouble("updatedAt", 0.0),
                    )
                }
            }.getOrDefault(mutableListOf())
        }
        cache = loaded
        return loaded.toList()
    }

    /** 新增一条历史（同文本去重到最新一条）。 */
    @Synchronized
    fun add(context: Context, text: String, source: String): ClipboardEntry? {
        if (text.isBlank()) return null
        val list = items(context).toMutableList()
        list.removeAll { it.text == text }
        val entry = ClipboardEntry(
            id = "clip_${System.currentTimeMillis()}_${list.size}",
            text = text,
            source = source,
            updatedAt = System.currentTimeMillis() / 1000.0,
        )
        list.add(0, entry)
        persist(context, list.take(MAX_ITEMS))
        return entry
    }

    @Synchronized
    fun clear(context: Context) {
        persist(context, emptyList())
    }

    /** 删除一条历史记录；返回是否找到并删除。 */
    @Synchronized
    fun remove(context: Context, id: String): Boolean {
        val list = items(context)
        if (list.none { it.id == id }) return false
        persist(context, list.filterNot { it.id == id })
        return true
    }

    fun autoSync(context: Context): Boolean = prefs(context).getBoolean(KEY_AUTO, true)

    fun setAutoSync(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_AUTO, enabled).apply()
    }

    private fun persist(context: Context, list: List<ClipboardEntry>) {
        val arr = JSONArray()
        for (e in list) {
            arr.put(JSONObject().apply {
                put("id", e.id)
                put("text", e.text)
                put("source", e.source)
                put("updatedAt", e.updatedAt)
            })
        }
        prefs(context).edit().putString(KEY_ITEMS, arr.toString()).apply()
        cache = list.toMutableList()
        generation += 1
    }
}
