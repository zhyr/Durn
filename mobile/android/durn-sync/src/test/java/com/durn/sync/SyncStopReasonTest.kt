package com.durn.sync

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 锁定「停止同步」的语义边界：
 *  - 页面 / 进程释放运行时资源，不得清除用户开启过同步的持久化意图，
 *    否则常驻输入法服务重建时不会再恢复广播，桌面端永远发现不到手机；
 *  - 只有用户主动关闭才清掉意图。
 */
class SyncStopReasonTest {

    @Test
    fun runtimeReleaseKeepsPersistedIntent() {
        assertFalse(
            "页面卸载 / 运行时释放不能清掉持久化意图",
            SyncStopReason.RuntimeReleased.clearsPersistedIntent
        )
    }

    @Test
    fun userDisabledClearsPersistedIntent() {
        assertTrue(
            "用户主动关闭才允许清掉持久化意图",
            SyncStopReason.UserDisabled.clearsPersistedIntent
        )
    }

    @Test
    fun onlyUserDisabledClearsIntent() {
        val clearing = SyncStopReason.values().filter { it.clearsPersistedIntent }
        assertTrue(
            "只允许 UserDisabled 清意图，实际：$clearing",
            clearing == listOf(SyncStopReason.UserDisabled)
        )
    }
}
