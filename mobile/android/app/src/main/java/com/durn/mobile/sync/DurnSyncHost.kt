package com.durn.mobile.sync

import android.content.Context

/**
 * 同步是否由用户明确开启过。
 *
 * 之前只存在 JS 侧状态里：进程重建后原生没有任何依据判断该不该恢复同步，
 * 于是 App 被划掉 / 进程被系统回收后，广播与剪贴板监听一起消失。
 */
object SyncEnabledStore {
    private const val PREFS = "durn_sync_state"
    private const val KEY = "enabled"

    fun enabled(context: Context): Boolean =
        prefs(context).getBoolean(KEY, false)

    fun setEnabled(context: Context, enabled: Boolean) {
        prefs(context).edit().putBoolean(KEY, enabled).apply()
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}

/**
 * 进程级同步宿主：输入法服务与 RN 页面共用同一个 coordinator。
 *
 * 根因：coordinator 以前只由 RN 模块创建。App 退到后台 / 被回收后，
 * 广播（NsdAdvertiser）与剪贴板监听（OnPrimaryClipChangedListener）随之消失：
 * - 桌面端发现不到手机 → 本机复制的内容推不过去；
 * - 手机端读不到剪贴板（Android 10+ 只有前台或默认输入法可读）→ 手机复制的内容发不出去。
 * 输入法服务是常驻的，而且作为默认输入法拥有剪贴板读取豁免，因此由它来托管。
 */
object DurnSyncHost {
    @Volatile private var instance: DurnSyncCoordinator? = null

    fun shared(context: Context): DurnSyncCoordinator = synchronized(this) {
        instance ?: DurnSyncCoordinator(context.applicationContext).also { instance = it }
    }

    /** 仅当用户明确开启过同步才自启，避免在后台偷偷联网。 */
    fun startIfEnabled(context: Context): Boolean {
        if (!SyncEnabledStore.enabled(context)) return false
        shared(context).start()
        return true
    }
}
