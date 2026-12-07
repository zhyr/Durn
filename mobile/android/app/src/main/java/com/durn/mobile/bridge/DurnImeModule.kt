package com.durn.mobile.bridge

import android.content.Intent
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReactContextBaseJavaModule
import com.facebook.react.bridge.ReactMethod

/**
 * 系统键盘的 App 侧控制：查询启用/选中状态、打开系统输入法设置、弹出切换器。
 * 键盘本体是原生 InputMethodService（`ime/DurnImeService`），不经过 RN。
 */
class DurnImeModule(reactContext: ReactApplicationContext) :
    ReactContextBaseJavaModule(reactContext) {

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
