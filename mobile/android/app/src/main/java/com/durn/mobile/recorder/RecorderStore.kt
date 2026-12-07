package com.durn.mobile.recorder

import android.content.Context
import com.durn.sync.SyncRecord
import com.durn.sync.SyncScopes
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * 手机端录音笔记模型，字段与桌面 `DurnRecorderNote` 逐一对应（同一份 JSON 双向解码）：
 * id / title / createdAt / duration / audioFileName / transcript / asrStatus / sourceDeviceID。
 */
data class RecorderNote(
    val id: String,
    val title: String,
    val createdAt: Double,
    val duration: Double,
    val audioFileName: String,
    val transcript: String,
    val asrStatus: String,
    val sourceDeviceID: String?,
)

/**
 * 录音笔记本地库（应用私有 SharedPreferences，音频在 `files/recordings/`）。
 *
 * 同步语义与桌面 `DurnRecorderSyncBridge` 对齐：
 *  - 导出：`SyncRecord(id = "recorder:<noteID>", scope = recorder, updatedAt = createdAt)`；
 *  - 接收：去掉 `recorder:` 前缀按 id 合并；`deleted` 删除；同时间戳时以远端为准
 *    （桌面编辑转录后 createdAt 不变，仍能落地到手机）。
 * 音频文件首期不跨端传输，只同步文本与元数据。
 */
object RecorderStore {
    private const val PREFS = "durn_recorder_notes"
    private const val KEY_NOTES = "notes"
    private const val PREFIX = "recorder:"

    private var cache: MutableList<RecorderNote>? = null

    @Volatile
    var generation: Int = 0
        private set

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    @Synchronized
    fun notes(context: Context): List<RecorderNote> {
        cache?.let { return it.toList() }
        val raw = prefs(context).getString(KEY_NOTES, null)
        val loaded = if (raw.isNullOrEmpty()) {
            mutableListOf()
        } else {
            runCatching {
                val arr = JSONArray(raw)
                (0 until arr.length()).mapTo(mutableListOf()) { i -> fromJson(arr.getJSONObject(i)) }
            }.getOrDefault(mutableListOf())
        }.sortedByDescending { it.createdAt }.toMutableList()
        cache = loaded
        return loaded.toList()
    }

    @Synchronized
    fun save(context: Context, note: RecorderNote) {
        val list = notes(context).toMutableList()
        val idx = list.indexOfFirst { it.id == note.id }
        if (idx >= 0) list[idx] = note else list.add(note)
        persist(context, list)
    }

    @Synchronized
    fun updateTranscript(context: Context, id: String, transcript: String): Boolean {
        val list = notes(context).toMutableList()
        val idx = list.indexOfFirst { it.id == id }
        if (idx < 0) return false
        val old = list[idx]
        list[idx] = old.copy(
            transcript = transcript,
            asrStatus = if (transcript.isNotEmpty() && old.asrStatus == "unavailable") {
                "manual"
            } else {
                old.asrStatus
            },
        )
        persist(context, list)
        return true
    }

    /** 导出待同步记录（与桌面 id 规则一致，带 recorder: 前缀）。 */
    fun exportRecords(context: Context, deviceID: String): List<SyncRecord> =
        notes(context).map { note ->
            SyncRecord(
                id = PREFIX + note.id,
                scope = SyncScopes.RECORDER,
                content = toJson(note).toString(),
                updatedAt = note.createdAt,
                deviceID = deviceID,
            )
        }

    /**
     * 落地远端录音记录，返回实际变更条数。
     * deleted 记录删除本地笔记；其余按 id 合并，较新的 createdAt 覆盖，同时间戳以远端为准。
     */
    @Synchronized
    fun applyRecords(context: Context, records: List<SyncRecord>, localDeviceID: String): Int {
        val list = notes(context).toMutableList()
        var changed = 0
        for (record in records) {
            if (record.scope != SyncScopes.RECORDER) continue
            val id = if (record.id.startsWith(PREFIX)) record.id.substring(PREFIX.length) else record.id
            val idx = list.indexOfFirst { it.id == id }
            if (record.deleted) {
                if (idx >= 0) {
                    list.removeAt(idx)
                    changed += 1
                }
                continue
            }
            val incoming = runCatching { fromJson(JSONObject(record.content)) }.getOrNull() ?: continue
            val note = incoming.copy(
                id = id,
                // 记录回到本机时（deviceID == 本机）不算「来自他端」。
                sourceDeviceID = when {
                    record.deviceID.isEmpty() -> incoming.sourceDeviceID
                    record.deviceID == localDeviceID -> null
                    else -> record.deviceID
                },
            )
            if (idx < 0) {
                list.add(note)
                changed += 1
            } else {
                val existing = list[idx]
                if (existing.createdAt > note.createdAt) continue
                list[idx] = note
                changed += 1
            }
        }
        if (changed > 0) persist(context, list)
        return changed
    }

    fun audioFile(context: Context, fileName: String): File? {
        if (fileName.isEmpty()) return null
        val f = File(File(context.filesDir, "recordings"), fileName)
        return if (f.exists()) f else null
    }

    // MARK: - 序列化（键名与桌面 DurnRecorderNote 一致）

    private fun toJson(note: RecorderNote): JSONObject = JSONObject().apply {
        put("id", note.id)
        put("title", note.title)
        put("createdAt", note.createdAt)
        put("duration", note.duration)
        put("audioFileName", note.audioFileName)
        put("transcript", note.transcript)
        put("asrStatus", note.asrStatus)
        if (note.sourceDeviceID != null) put("sourceDeviceID", note.sourceDeviceID)
    }

    private fun fromJson(o: JSONObject): RecorderNote = RecorderNote(
        id = o.optString("id", ""),
        title = o.optString("title", "录音笔记"),
        createdAt = o.optDouble("createdAt", 0.0),
        duration = o.optDouble("duration", 0.0),
        audioFileName = o.optString("audioFileName", ""),
        transcript = o.optString("transcript", ""),
        asrStatus = o.optString("asrStatus", "manual"),
        sourceDeviceID = if (o.isNull("sourceDeviceID")) null else o.optString("sourceDeviceID"),
    )

    private fun persist(context: Context, list: List<RecorderNote>) {
        val sorted = list.sortedByDescending { it.createdAt }
        val arr = JSONArray()
        for (n in sorted) arr.put(toJson(n))
        prefs(context).edit().putString(KEY_NOTES, arr.toString()).apply()
        cache = sorted.toMutableList()
        generation += 1
    }
}
