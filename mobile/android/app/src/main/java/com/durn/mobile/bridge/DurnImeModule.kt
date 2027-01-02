package com.durn.mobile.bridge

import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReactContextBaseJavaModule
import com.facebook.react.bridge.ReactMethod

/**
 * 系统键盘的 App 侧控制：查询启用/选中状态、打开系统输入法设置、弹出切换器，
 * 以及键盘按键音效/震动开关（与 IME 共用 durn_ime SharedPreferences）。
 * 键盘本体是原生 InputMethodService（`ime/DurnImeService`），不经过 RN。
 */
class DurnImeModule(reactContext: ReactApplicationContext) :
    ReactContextBaseJavaModule(reactContext) {

    /** 与 DurnImeService 同一份偏好文件/键名，改动即时在按键反馈路径生效。 */
    private val prefs by lazy {
        reactApplicationContext.getSharedPreferences("durn_ime", Context.MODE_PRIVATE)
    }

    override fun getName(): String = "DurnIme"

    @ReactMethod
    fun getStatus(promise: Promise) {
        try {
            val context = reactApplicationContext
            val imm = context.getSystemService(InputMethodManager::class.java)
            val enabled = imm.enabledInputMethodList.any {
                it.packageName == context.packageName &&
                    it.serviceName.contains("DurnImeService")
            }
            val selectedId = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.DEFAULT_INPUT_METHOD,
            ) ?: ""
            promise.resolve(Arguments.createMap().apply {
                putBoolean("enabled", enabled)
                putBoolean("selected", selectedId.contains("DurnImeService"))
                putString("selectedId", selectedId)
            })
        } catch (e: Exception) {
            promise.reject("IME_STATUS_ERROR", e)
        }
    }

    /** 按键反馈偏好：平台常规默认开启（系统按键音 + 键盘触感）。 */
    @ReactMethod
    fun getKeyFeedback(promise: Promise) {
        promise.resolve(Arguments.createMap().apply {
            putBoolean("keySound", prefs.getBoolean("key_sound", true))
            putBoolean("keyHaptic", prefs.getBoolean("key_haptic", true))
        })
    }

    @ReactMethod
    fun setKeySound(enabled: Boolean) {
        prefs.edit().putBoolean("key_sound", enabled).apply()
    }

    @ReactMethod
    fun setKeyHaptic(enabled: Boolean) {
        prefs.edit().putBoolean("key_haptic", enabled).apply()
    }

    /** 输入行为偏好：出厂默认半角（与桌面一致），开启后中文模式输出全角标点（英文始终半角）。 */
    @ReactMethod
    fun getInputPrefs(promise: Promise) {
        promise.resolve(Arguments.createMap().apply {
            putBoolean("chinesePunctuation", prefs.getBoolean("chinese_punctuation", false))
        })
    }

    @ReactMethod
    fun setChinesePunctuation(enabled: Boolean) {
        prefs.edit().putBoolean("chinese_punctuation", enabled).apply()
    }

    /**
     * 「策略」页的纠错开关：近键纠错（召回 + 排序）与主动纠错（纠错词抢空格默认位）。
     * 与键盘共用 durn_ime 偏好，键盘侧监听这两个键即时重建候选，改动立即生效。
     */
    @ReactMethod
    fun getCorrectionPrefs(promise: Promise) {
        promise.resolve(Arguments.createMap().apply {
            putBoolean("nearKeyCorrection", prefs.getBoolean("near_key_correction", true))
            putBoolean("proactiveCorrection", prefs.getBoolean("proactive_correction", true))
        })
    }

    @ReactMethod
    fun setNearKeyCorrection(enabled: Boolean) {
        prefs.edit().putBoolean("near_key_correction", enabled).apply()
    }

    @ReactMethod
    fun setProactiveCorrection(enabled: Boolean) {
        prefs.edit().putBoolean("proactive_correction", enabled).apply()
    }

    /**
     * 外观三态（system / light / dark）：App 与键盘共用同一个值。
     * 键盘侧由 DurnImeService 监听该键即时重建输入视图，不会出现「App 浅色、键盘深色」。
     */
    @ReactMethod
    fun getAppearance(promise: Promise) {
        promise.resolve(Arguments.createMap().apply {
            putString("mode", prefs.getString("appearance_mode", "system"))
        })
    }

    @ReactMethod
    fun setAppearance(mode: String) {
        val value = if (mode == "light" || mode == "dark") mode else "system"
        prefs.edit().putString("appearance_mode", value).apply()
    }

    /** 版本号来自 AndroidManifest 的 versionName / versionCode（构建时由 scripts/VERSION 注入）。 */
    @ReactMethod
    fun getAppInfo(promise: Promise) {
        try {
            val context = reactApplicationContext
            val info = context.packageManager.getPackageInfo(context.packageName, 0)
            val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                info.versionCode.toLong()
            }
            promise.resolve(Arguments.createMap().apply {
                putString("versionName", info.versionName ?: "")
                putDouble("versionCode", code.toDouble())
            })
        } catch (e: Exception) {
            promise.reject("APP_INFO_ERROR", e)
        }
    }

    @ReactMethod
    fun openSettings() {
        val intent = Intent(Settings.ACTION_INPUT_METHOD_SETTINGS).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        reactApplicationContext.startActivity(intent)
    }

    @ReactMethod
    fun showPicker() {
        val imm = reactApplicationContext.getSystemService(InputMethodManager::class.java)
        imm.showInputMethodPicker()
    }
}
