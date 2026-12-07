package com.durn.sync

import java.math.BigInteger
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.add
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

/** 与桌面端 SyncScope rawValue 对齐。 */
object SyncScopes {
    const val DICTIONARY = "dictionary"
    const val PHRASES = "phrases"
    const val PROMPTS = "prompts"
    const val PREFERENCES = "preferences"
    const val CLIPBOARD = "clipboard"
    const val GLOSSARY = "glossary"
    const val RECORDER = "recorder" // 桌面端 Task 6 新增
}

/** 与桌面端 SyncChannel rawValue 对齐。 */
object SyncChannels {
    const val LAN = "lan"
    const val BLUETOOTH = "bluetooth"
}

/** 与桌面端 SyncMessageKind rawValue 对齐。 */
object SyncKinds {
    const val HELLO = "hello"
    const val PAIR_REQUEST = "pairRequest"
    const val PAIR_ACCEPT = "pairAccept"
    const val PAIR_REJECT = "pairReject"
    const val SNAPSHOT = "snapshot"
    const val DELTA = "delta"
    const val ACK = "ack"
    const val TRANSFER_REQUEST = "transferRequest"
    const val TRANSFER_ACCEPT = "transferAccept"
    const val TRANSFER_REJECT = "transferReject"
    const val PING = "ping"
}

private val DurnJson = Json {
    ignoreUnknownKeys = true // 容忍桌面端未来新增字段
    explicitNulls = false
}

/**
 * 一条同步记录。content 在 Swift 端是 String（JSON 字符串或纯文本）。
 */
data class SyncRecord(
    val id: String,
    val scope: String,
    val content: String,
    val updatedAt: Double,
    val deviceID: String,
    val deleted: Boolean = false,
) {
    internal fun toJsonObject(): JsonObject = buildJsonObject {
        put("id", id)
        put("scope", scope)
        put("content", content)
        put("updatedAt", updatedAt)
        put("deviceID", deviceID)
        put("deleted", deleted)
    }

    internal companion object {
        fun fromJson(o: JsonObject): SyncRecord = SyncRecord(
            id = o["id"]!!.jsonPrimitive.content,
            scope = o["scope"]!!.jsonPrimitive.content,
            content = o["content"]!!.jsonPrimitive.content,
            updatedAt = o["updatedAt"]!!.jsonPrimitive.doubleOrNull ?: 0.0,
            deviceID = o["deviceID"]?.jsonPrimitive?.content ?: "",
            deleted = o["deleted"]?.jsonPrimitive?.booleanOrNull ?: false,
        )
    }
}

/**
 * 统一同步信封，与桌面端 SyncEnvelope 字段完全一致。
 * 可选字段（deviceModel/note/senderPublicKey/auth）为 null 时在线上 JSON 中省略（与 Swift 一致）。
 */
data class SyncEnvelope(
    val protocolVersion: Int = 1,
    val messageID: String,
    val kind: String,
    val deviceID: String,
    val deviceName: String,
    val deviceModel: String? = null,
    val pairDigest: String = "",
    val channel: String = SyncChannels.LAN,
    val scopes: List<String> = emptyList(),
    val records: List<SyncRecord> = emptyList(),
    val note: String? = null,
    val timestamp: Double,
    val checksum: ULong,
    val senderPublicKey: String? = null,
    val auth: String? = null,
) {
    /** 与桌面端 `envelope.isValid` 一致：按自身字段重算 checksum 比较。 */
    val isValid: Boolean
        get() = SyncChecksum.compute(
            kind = kind, deviceID = deviceID, records = records,
            scopes = scopes, note = note, timestamp = timestamp,
        ) == checksum

    /** 重新计算并写入 checksum（构造后必须调用，或用 [build] 辅助）。 */
    fun withComputedChecksum(): SyncEnvelope =
        copy(checksum = SyncChecksum.compute(kind, deviceID, records, scopes, note, timestamp))

    fun toJson(): String = DurnJson.encodeToString(JsonObject.serializer(), toJsonObject())

    private fun toJsonObject(): JsonObject = buildJsonObject {
        put("protocolVersion", protocolVersion)
        put("messageID", messageID)
        put("kind", kind)
        put("deviceID", deviceID)
        put("deviceName", deviceName)
        deviceModel?.let { put("deviceModel", it) }
        put("pairDigest", pairDigest)
        put("channel", channel)
        putJsonArray("scopes") { for (s in scopes) add(s) }
        putJsonArray("records") { for (r in records) add(r.toJsonObject()) }
        note?.let { put("note", it) }
        put("timestamp", timestamp)
        // ULong 可能超过 Long.MAX，用 BigInteger 序列化为纯数字（与 Swift UInt64 一致）
        put("checksum", BigInteger(checksum.toString()))
        senderPublicKey?.let { put("senderPublicKey", it) }
        auth?.let { put("auth", it) }
    }

    companion object {
        fun fromJson(text: String): SyncEnvelope = fromJson(DurnJson.parseToJsonElement(text).jsonObject)

        fun fromJson(o: JsonObject): SyncEnvelope {
            val primitive = o["checksum"]!!.jsonPrimitive
            val checksum = primitive.content.toULong()
            return SyncEnvelope(
                protocolVersion = o["protocolVersion"]?.jsonPrimitive?.intOrNull ?: 1,
                messageID = o["messageID"]!!.jsonPrimitive.content,
                kind = o["kind"]!!.jsonPrimitive.content,
                deviceID = o["deviceID"]!!.jsonPrimitive.content,
                deviceName = o["deviceName"]?.jsonPrimitive?.content ?: "",
                deviceModel = o["deviceModel"]?.jsonPrimitive?.contentOrNull,
                pairDigest = o["pairDigest"]?.jsonPrimitive?.content ?: "",
                channel = o["channel"]?.jsonPrimitive?.content ?: SyncChannels.LAN,
                scopes = o["scopes"]?.jsonArray?.map { it.jsonPrimitive.content } ?: emptyList(),
                records = o["records"]?.jsonArray?.map { SyncRecord.fromJson(it.jsonObject) } ?: emptyList(),
                note = o["note"]?.jsonPrimitive?.contentOrNull,
                timestamp = o["timestamp"]?.jsonPrimitive?.doubleOrNull ?: 0.0,
                checksum = checksum,
                senderPublicKey = o["senderPublicKey"]?.jsonPrimitive?.contentOrNull,
                auth = o["auth"]?.jsonPrimitive?.contentOrNull,
            )
        }
    }
}
