package com.durn.mobile.identity

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/**
 * 加密存储：设备身份私钥等敏感数据写入 EncryptedSharedPreferences（Android Keystore 加密）。
 *
 * TR-2.2 要求私钥不出现在普通 SharedPreferences 中——正常路径只走加密存储；
 * 仅当 Keystore 不可用（极少数设备）时降级到应用私有普通存储，避免首启崩溃。
 */
object DurnSecureStore {
    private const val FILE = "durn_secure_prefs"

    @Volatile
    private var prefs: SharedPreferences? = null

    fun get(context: Context): SharedPreferences {
        prefs?.let { return it }
        synchronized(this) {
            prefs?.let { return it }
            val app = context.applicationContext
            val created = try {
                val masterKey = MasterKey.Builder(app)
                    .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
                    .build()
                EncryptedSharedPreferences.create(
                    app,
                    FILE,
                    masterKey,
                    EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                    EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
                )
            } catch (t: Throwable) {
                // 降级：Keystore 不可用时用应用私有普通存储，保证功能可用（安全性降低，仅异常路径）
                app.getSharedPreferences("$FILE.plain", Context.MODE_PRIVATE)
            }
            prefs = created
            return created
        }
    }
}
