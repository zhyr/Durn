package com.durn.mobile.corpus

import android.content.Context
import com.durn.sync.MergeResult
import com.durn.sync.SyncMerge
import com.durn.sync.SyncRecord
import com.durn.sync.SyncScopes
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID

data class CorpusConflict(
    val id: String,
    val remoteId: String,
    val reason: String,
    val localContent: String,
    val remoteContent: String,
    val at: Double,
)

data class CorpusSummary(
    val counts: Map<String, Int>,
    val total: Int,
    val lastSyncAt: Double,
    val lastSyncMessage: String,
    val conflictCount: Int,
    val autoSync: Boolean,
)

data class CorpusItem(
    val id: String,
    val scope: String,
    val title: String,
    val preview: String,
    val triggerCode: String?,
    val updatedAt: Double,
    val deviceID: String,
)

/**
 * 手机端语料落地库：dictionary / phrases / prompts / preferences 的同步记录。
 *
 * 与桌面端 `SyncStore.records.json` 同构——记录只负责版本、范围与内容 JSON，
 * 具体字段由各消费方解析（IME 用 word/reading/title/content 召回候选）。
 * 合并语义直接复用 [SyncMerge]，与桌面 `SyncMerge.swift` 一致。
 *
 * 存储用应用私有普通 SharedPreferences：语料本身不含密钥，IME 需要在
 * 候选召回路径上快速读取；密钥类数据仍只走 EncryptedSharedPreferences。
 */
object CorpusStore {
    private const val PREFS = "durn_corpus"
    private const val KEY_RECORDS = "records"
    private const val KEY_REVISION = "records_revision"
    private const val KEY_CONFLICTS = "conflicts"
    private const val KEY_LAST_SYNC_AT = "last_sync_at"
    private const val KEY_LAST_SYNC_MESSAGE = "last_sync_message"
    private const val KEY_AUTO_SYNC = "auto_sync"
    private const val KEY_RECEIVE_CONFIRM = "receive_confirm"

    /** 手机端当前参与同步的范围（Task 4）。剪贴板 / 录音等由后续任务接入。 */
    val defaultScopes: List<String> = listOf(
        SyncScopes.DICTIONARY,
        SyncScopes.PHRASES,
        SyncScopes.PROMPTS,
        SyncScopes.PREFERENCES,
    )

    private var cache: MutableList<SyncRecord>? = null
    private var conflictsCache: MutableList<CorpusConflict>? = null

    /** 进程内记录变更计数（仅同进程内快速失效用）；落盘缓存以 [contentSignature] 为准。 */
    @Volatile
    var generation: Int = 0
        private set

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    @Synchronized
    fun records(context: Context): List<SyncRecord> {
        cache?.let { return it.toList() }
        val raw = prefs(context).getString(KEY_RECORDS, null)
        val loaded = if (raw.isNullOrEmpty()) {
            mutableListOf()
        } else {
            runCatching {
                val arr = JSONArray(raw)
                (0 until arr.length()).mapTo(mutableListOf()) { i -> fromJson(arr.getJSONObject(i)) }
            }.getOrDefault(mutableListOf())
        }
        cache = loaded
        return loaded.toList()
    }

    /**
     * 语料内容签名：每次写入自增并随记录一起持久化的 revision。
     * 读取只做一次 SharedPreferences getInt，不解析 JSON、不 hash 原始串；
     * 旧版本升级后（尚无 revision）回退到旧的「长度 + hash」签名，已落盘缓存仍可复用。
     */
    @Synchronized
    fun contentSignature(context: Context): Int {
        val prefs = prefs(context)
        return if (prefs.contains(KEY_REVISION)) {
            prefs.getInt(KEY_REVISION, 0)
        } else {
            legacySignature(prefs)
        }
    }

    private fun legacySignature(prefs: android.content.SharedPreferences): Int {
        val raw = prefs.getString(KEY_RECORDS, null) ?: return 0
        return 31 * raw.length + raw.hashCode()
    }

    /** 与桌面 `SyncStore.export(scopes:)` 一致：只导出范围内的未删除记录。 */
    @Synchronized
    fun export(context: Context, scopes: Collection<String>): List<SyncRecord> =
        records(context).filter { scopes.contains(it.scope) && !it.deleted }

    /**
     * 导出范围内全部记录（含墓碑）。增量同步必须带上 deleted=true 的记录，
     * 接收端才能知道哪些条目被删除，而不是让旧数据永远残留。
     */
    @Synchronized
    fun exportAll(context: Context, scopes: Collection<String>): List<SyncRecord> =
        records(context).filter { scopes.contains(it.scope) }

    /** 合并远端 snapshot/delta，返回真实合并结果（含冲突），并持久化。 */
    @Synchronized
    fun mergeRemote(context: Context, remote: List<SyncRecord>): MergeResult {
        val result = SyncMerge.merge(records(context), remote)
        persistRecords(context, result.merged)
        persistConflicts(context, result.conflicts.map { c ->
            CorpusConflict(
                id = c.id,
                remoteId = "${c.id}#remote-${c.remote.deviceID.take(8)}",
                reason = c.reason,
                localContent = c.local.content,
                remoteContent = c.remote.content,
                at = nowSeconds(),
            )
        })
        val message = "应用 ${result.appliedRemote} 条，保留本地 ${result.keptLocal} 条，冲突 ${result.conflicts.size} 条"
        prefs(context).edit()
            .putLong(KEY_LAST_SYNC_AT, (nowSeconds() * 1000).toLong())
            .putString(KEY_LAST_SYNC_MESSAGE, message)
            .apply()
        return result
    }

    // MARK: - 本地短语（手机端自己的语料）

    @Synchronized
    fun addPhrase(
        context: Context,
        deviceID: String,
        title: String,
        content: String,
        triggerCode: String?,
    ): String {
        val id = "phrase_mobile_${UUID.randomUUID()}"
        upsertLocal(context, SyncRecord(
            id = id,
            scope = SyncScopes.PHRASES,
            content = phraseContent(id, title, content, triggerCode, nowIso()),
            updatedAt = nowSeconds(),
            deviceID = deviceID,
        ))
        return id
    }

    /** 修改本地短语（保留 tags / usageCount / enabled 等既有字段）。 */
    @Synchronized
    fun updatePhrase(
        context: Context,
        deviceID: String,
        id: String,
        title: String,
        content: String,
        triggerCode: String?,
    ): Boolean {
        val existing = records(context).firstOrNull { it.id == id } ?: return false
        val old = runCatching { JSONObject(existing.content) }.getOrNull()
        val merged = phraseContent(
            id = id,
            title = title,
            content = content,
            triggerCode = triggerCode,
            updatedAt = nowIso(),
            tags = old?.optJSONArray("tags"),
            usageCount = old?.optInt("usageCount", 0) ?: 0,
            enabled = old?.optBoolean("enabled", true) ?: true,
            category = old?.let { if (it.isNull("category")) null else it.optString("category") },
        )
        upsertLocal(context, existing.copy(content = merged, updatedAt = nowSeconds(), deviceID = deviceID))
        return true
    }

    @Synchronized
    fun upsertLocal(context: Context, record: SyncRecord) {
        val list = records(context).toMutableList()
        val idx = list.indexOfFirst { it.id == record.id }
        if (idx >= 0) list[idx] = record else list.add(record)
        persistRecords(context, list)
    }

    /** 手机端发起同步后记录时间与结果（与桌面 `store.updateState { lastSyncAt }` 对齐）。 */
    @Synchronized
    fun markSyncAttempt(context: Context, message: String) {
        prefs(context).edit()
            .putLong(KEY_LAST_SYNC_AT, (nowSeconds() * 1000).toLong())
            .putString(KEY_LAST_SYNC_MESSAGE, message)
            .apply()
    }

    // MARK: - 状态 / 展示

    @Synchronized
    fun summary(context: Context): CorpusSummary {
        val all = records(context).filter { !it.deleted }
        val counts = defaultScopes.associateWith { scope -> all.count { it.scope == scope } }
        return CorpusSummary(
            counts = counts,
            total = all.size,
            lastSyncAt = prefs(context).getLong(KEY_LAST_SYNC_AT, 0L) / 1000.0,
            lastSyncMessage = prefs(context).getString(KEY_LAST_SYNC_MESSAGE, "") ?: "",
            conflictCount = conflicts(context).size,
            autoSync = autoSync(context),
        )
    }

    @Synchronized
    fun conflicts(context: Context): List<CorpusConflict> {
        conflictsCache?.let { return it.toList() }
        val raw = prefs(context).getString(KEY_CONFLICTS, null)
        val loaded = if (raw.isNullOrEmpty()) {
            mutableListOf()
        } else {
            runCatching {
                val arr = JSONArray(raw)
                val parsed = (0 until arr.length()).map { i ->
                    val o = arr.getJSONObject(i)
                    CorpusConflict(
                        id = o.getString("id"),
                        remoteId = o.getString("remoteId"),
                        reason = o.getString("reason"),
                        localContent = o.optString("localContent", ""),
                        remoteContent = o.optString("remoteContent", ""),
                        at = o.optDouble("at", 0.0),
                    )
                }
                // 同一条记录的多次冲突只保留最近一次，避免重复同步把计数越堆越大。
                parsed.associateBy { it.id }.values.toMutableList()
            }.getOrDefault(mutableListOf())
        }
        conflictsCache = loaded
        return loaded.toList()
    }

    /** 供同步页展示的记录摘要（按更新时间倒序）。 */
    @Synchronized
    fun items(context: Context, scope: String?, limit: Int): List<CorpusItem> {
        val list = records(context).filter { !it.deleted }
            .filter { scope.isNullOrEmpty() || it.scope == scope }
            .sortedByDescending { it.updatedAt }
            .take(limit)
        return list.map { r -> item(r) }
    }

    /**
     * 已配对设备视为互相信任：默认开启自动同步，连接后静默交换增量。
     * 用户仍可在设置页整体关闭。
     */
    fun autoSync(context: Context): Boolean = prefs(context).getBoolean(KEY_AUTO_SYNC, true)

    fun setAutoSync(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_AUTO_SYNC, enabled).apply()
    }

    /**
     * 接收前确认：对齐桌面 `requireReceiveConfirmation`。
     * 默认关闭（首启即用、局域网已配对设备可直收），用户可在同步页开启。
     */
    fun receiveConfirmation(context: Context): Boolean =
        prefs(context).getBoolean(KEY_RECEIVE_CONFIRM, false)

    fun setReceiveConfirmation(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY_RECEIVE_CONFIRM, enabled).apply()
    }

    // MARK: - 内部

    private fun item(r: SyncRecord): CorpusItem {
        val obj = runCatching { JSONObject(r.content) }.getOrNull()
        fun text(key: String) = obj?.optString(key, "") ?: ""
        return when (r.scope) {
            SyncScopes.DICTIONARY -> CorpusItem(
                id = r.id, scope = r.scope,
                title = text("word").ifEmpty { r.id },
                preview = listOf(text("reading"), text("abbreviation")).filter { it.isNotEmpty() }
                    .joinToString(" · "),
                triggerCode = null,
                updatedAt = r.updatedAt, deviceID = r.deviceID,
            )
            SyncScopes.PHRASES -> CorpusItem(
                id = r.id, scope = r.scope,
                title = text("title").ifEmpty { r.id },
                preview = text("content"),
                triggerCode = obj?.let { if (it.isNull("triggerCode")) null else it.optString("triggerCode") },
                updatedAt = r.updatedAt, deviceID = r.deviceID,
            )
            SyncScopes.PROMPTS -> CorpusItem(
                id = r.id, scope = r.scope,
                title = text("name").ifEmpty { r.id },
                preview = text("template").take(80),
                triggerCode = null,
                updatedAt = r.updatedAt, deviceID = r.deviceID,
            )
            else -> CorpusItem(
                id = r.id, scope = r.scope,
                title = r.id,
                preview = r.content.take(80),
                triggerCode = null,
                updatedAt = r.updatedAt, deviceID = r.deviceID,
            )
        }
    }

    private fun persistRecords(context: Context, list: List<SyncRecord>) {
        val arr = JSONArray()
        for (r in list) arr.put(toJson(r))
        val prefs = prefs(context)
        // revision 与记录在同一次提交里持久化，二者不会失配；IME 缓存据此失效。
        val base = if (prefs.contains(KEY_REVISION)) {
            prefs.getInt(KEY_REVISION, 0)
        } else {
            legacySignature(prefs)
        }
        prefs.edit()
            .putString(KEY_RECORDS, arr.toString())
            .putInt(KEY_REVISION, base + 1)
            .apply()
        cache = list.toMutableList()
        generation += 1
    }

    private fun persistConflicts(context: Context, incoming: List<CorpusConflict>) {
        if (incoming.isEmpty()) return
        val incomingIds = incoming.map { it.id }.toSet()
        val existing = conflicts(context).filterNot { it.id in incomingIds }.toMutableList()
        existing.addAll(incoming)
        val trimmed = existing.takeLast(100)
        val arr = JSONArray()
        for (c in trimmed) {
            arr.put(JSONObject().apply {
                put("id", c.id)
                put("remoteId", c.remoteId)
                put("reason", c.reason)
                put("localContent", c.localContent)
                put("remoteContent", c.remoteContent)
                put("at", c.at)
            })
        }
        prefs(context).edit().putString(KEY_CONFLICTS, arr.toString()).apply()
        conflictsCache = trimmed.toMutableList()
    }

    private fun toJson(r: SyncRecord): JSONObject = JSONObject().apply {
        put("id", r.id)
        put("scope", r.scope)
        put("content", r.content)
        put("updatedAt", r.updatedAt)
        put("deviceID", r.deviceID)
        put("deleted", r.deleted)
    }

    private fun fromJson(o: JSONObject): SyncRecord = SyncRecord(
        id = o.getString("id"),
        scope = o.getString("scope"),
        content = o.optString("content", ""),
        updatedAt = o.optDouble("updatedAt", 0.0),
        deviceID = o.optString("deviceID", ""),
        deleted = o.optBoolean("deleted", false),
    )

    private fun phraseContent(
        id: String,
        title: String,
        content: String,
        triggerCode: String?,
        updatedAt: String,
        tags: JSONArray? = null,
        usageCount: Int = 0,
        enabled: Boolean = true,
        category: String? = null,
    ): String = JSONObject().apply {
        put("id", id)
        put("title", title)
        put("content", content)
        put("triggerCode", triggerCode ?: JSONObject.NULL)
        put("category", category ?: JSONObject.NULL)
        put("tags", tags ?: JSONArray())
        put("usageCount", usageCount)
        put("enabled", enabled)
        put("updatedAt", updatedAt)
    }.toString()

    /** 与桌面 `DurnClock.now()` 相同的 ISO8601（秒级 UTC）。 */
    private fun nowIso(): String {
        val f = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
        f.timeZone = TimeZone.getTimeZone("UTC")
        return f.format(Date())
    }

    private fun nowSeconds(): Double = System.currentTimeMillis() / 1000.0
}
