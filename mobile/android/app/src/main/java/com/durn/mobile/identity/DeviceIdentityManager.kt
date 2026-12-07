package com.durn.mobile.identity

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import com.durn.sync.DeviceCode
import com.durn.sync.PairSecurity
import java.util.UUID

/**
 * 手机端设备身份：deviceID / 串码 / 设备名 / 硬件型号 / X25519 密钥对，
 * 持久化在 [DurnSecureStore]（私钥加密存储，不暴露给 JS）。
 *
 * 与桌面端 `Sources/DurnSync/DeviceIdentity.swift` 对齐：
 *  - pairCode = DeviceCode.generate(deviceID)
 *  - pairDigest = DeviceCode.digest(pairCode)
 *  - 密钥对算法 X25519（与桌面 PairSecurity 同一套）
 */
data class DeviceIdentity(
    val deviceID: String,
    val pairCode: String,
    val pairDigest: String,
    val deviceName: String,
    val hardwareModel: String,
    val publicKeyBase64: String,
    internal val privateKeyBase64: String,
)

object DeviceIdentityManager {
    private const val KEY_DEVICE_ID = "device_id"
    private const val KEY_PAIR_CODE = "pair_code"
    private const val KEY_DEVICE_NAME = "device_name"
    private const val KEY_MODEL = "hardware_model"
    private const val KEY_PUB = "public_key"
    private const val KEY_PRIV = "private_key"

    @Synchronized
    fun get(context: Context): DeviceIdentity {
        val store = DurnSecureStore.get(context)
        val existingId = store.getString(KEY_DEVICE_ID, null)
        val priv = store.getString(KEY_PRIV, null)
        val pub = store.getString(KEY_PUB, null)
        if (existingId != null && priv != null && pub != null) {
            val pairCode = store.getString(KEY_PAIR_CODE, null) ?: DeviceCode.generate(existingId)
            return DeviceIdentity(
                deviceID = existingId,
                pairCode = pairCode,
                pairDigest = DeviceCode.digest(pairCode),
                deviceName = store.getString(KEY_DEVICE_NAME, null) ?: defaultDeviceName(),
                hardwareModel = store.getString(KEY_MODEL, null) ?: defaultModel(),
                publicKeyBase64 = pub,
                privateKeyBase64 = priv,
            )
        }
        return generateAndPersist(store)
    }

    private fun generateAndPersist(store: SharedPreferences): DeviceIdentity {
        val kp = PairSecurity.generateKeyPair()
        val deviceID = UUID.randomUUID().toString()
        val pairCode = DeviceCode.generate(deviceID)
        val name = defaultDeviceName()
        val model = defaultModel()
        store.edit()
            .putString(KEY_DEVICE_ID, deviceID)
            .putString(KEY_PAIR_CODE, pairCode)
            .putString(KEY_DEVICE_NAME, name)
            .putString(KEY_MODEL, model)
            .putString(KEY_PUB, kp.publicKeyBase64)
            .putString(KEY_PRIV, kp.privateKeyBase64)
            .apply()
        return DeviceIdentity(
            deviceID = deviceID,
            pairCode = pairCode,
            pairDigest = DeviceCode.digest(pairCode),
            deviceName = name,
            hardwareModel = model,
            publicKeyBase64 = kp.publicKeyBase64,
            privateKeyBase64 = kp.privateKeyBase64,
        )
    }

    private fun defaultDeviceName(): String {
        val manu = Build.MANUFACTURER?.trim()?.takeIf { it.isNotEmpty() } ?: "Android"
        val model = Build.MODEL?.trim()?.takeIf { it.isNotEmpty() } ?: "设备"
        return "$manu $model"
    }

    private fun defaultModel(): String = Build.MODEL ?: ""
}
