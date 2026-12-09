package com.durn.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 撤销配对后的闸门回归：清除旧连接记录，重新配对并重连时应能再次自动同步。
 */
class AutoSyncGateForgetTest {

    @Test
    fun forget_allows_auto_sync_again_after_repair() {
        val gate = AutoSyncGate()
        val online = mapOf("device" to "192.168.1.9:51888")
        assertEquals(listOf("device"), gate.begin(online))
        gate.finish("device", "192.168.1.9:51888", delivered = true)
        assertTrue(gate.begin(online).isEmpty())

        gate.forget("device")
        assertEquals("重新配对后同一端点应再同步一次", listOf("device"), gate.begin(online))
    }
}
