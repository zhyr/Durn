package com.durn.mobile.sync

import android.content.Context
import com.durn.mobile.identity.DurnSecureStore
import org.json.JSONArray
import org.json.JSONObject

/**
 * 已配对设备：与桌面端 `PairedDevice`（LocalSyncCoordinator）同构的关键字段。
 * securityKey（base64 共享密钥）写入 EncryptedSharedPreferences（Android Keystore 加密），
 * 与设备身份私钥同等保护，不暴露给 JS。
 */
data class PairedDevice(
    val deviceID: String,
    val name: String,
    val model: String? = null,
    val pairDigest: String,
    val securityKey: String,
    val trusted: Boolean = true,
    val lastSeen: Double = 0.0,
)

/**
 * 已配对设备持久化。用 Android 内置 org.json，避免给 :app 额外引入序列化插件。
 */
object PairedDeviceStore {
    private const val KEY = "paired_devices"

    @Synchronized
    fun all(context: Context): List<PairedDevice> {
        val raw = DurnSecureStore.get(context).getString(KEY, null) ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            (0 until arr.length()).map { i -> fromJson(arr.getJSONObject(i)) }
        }.getOrDefault(emptyList())
    }

    @Synchronized
    fun upsert(context: Context, device: PairedDevice) {
        val list = all(context).toMutableList()
        val idx = list.indexOfFirst { it.deviceID == device.deviceID }
        if (idx >= 0) list[idx] = device else list.add(device)
        persist(context, list)
    }

    @Synchronized
    fun remove(context: Context, deviceID: String) {
        persist(context, all(context).filter { it.deviceID != deviceID })
    }

    @Synchronized
    fun clear(context: Context) {
        DurnSecureStore.get(context).edit().remove(KEY).apply()
    }

    private fun persist(context: Context, list: List<PairedDevice>) {
        val arr = JSONArray()
        for (d in list) arr.put(toJson(d))
        DurnSecureStore.get(context).edit().putString(KEY, arr.toString()).apply()
    }

    private fun toJson(d: PairedDevice): JSONObject = JSONObject().apply {
        put("deviceID", d.deviceID)
        put("name", d.name)
        put("model", d.model)
        put("pairDigest", d.pairDigest)
        put("securityKey", d.securityKey)
        put("trusted", d.trusted)
        put("lastSeen", d.lastSeen)
    }

    private fun fromJson(o: JSONObject): PairedDevice = PairedDevice(
        deviceID = o.getString("deviceID"),
        name = o.getString("name"),
        model = if (o.isNull("model")) null else o.optString("model", null),
        pairDigest = o.optString("pairDigest", ""),
        securityKey = o.getString("securityKey"),
        trusted = o.optBoolean("trusted", true),
        lastSeen = o.optDouble("lastSeen", 0.0),
    )
}
