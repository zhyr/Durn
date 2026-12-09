package com.durn.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 自动同步闸门回归：同一条连接只放行一次，重连才再次放行。
 * 对应「Mac 接收确认弹窗每 60 秒重复弹出」的根因修复。
 */
class AutoSyncGateTest {

    @Test
    fun same_connection_only_syncs_once() {
        val gate = AutoSyncGate()
        val online = mapOf("phone" to "192.168.1.8:51888")
        assertEquals(listOf("phone"), gate.begin(online))
        gate.finish("phone", "192.168.1.8:51888", delivered = true)
        // 后续任意多次 discovery 回调/定时轮询都不再放行。
        repeat(5) {
            assertTrue(gate.begin(online).isEmpty())
        }
    }

    @Test
    fun disconnect_then_reconnect_same_endpoint_syncs_again() {
        val gate = AutoSyncGate()
        val online = mapOf("phone" to "192.168.1.8:51888")
        gate.begin(online)
        gate.finish("phone", "192.168.1.8:51888", delivered = true)
        assertTrue(gate.begin(mapOf()).isEmpty())
        gate.updateOnline(emptyMap())
        assertEquals("真正断开再重连应再提示一次", listOf("phone"), gate.begin(online))
    }

    @Test
    fun endpoint_change_or_failed_delivery_allows_retry() {
        val gate = AutoSyncGate()
        gate.begin(mapOf("phone" to "192.168.1.8:51888"))
        gate.finish("phone", "192.168.1.8:51888", delivered = true)
        // 端点变化（重连到新端口）视为新连接，再放行一次。
        assertEquals(listOf("phone"), gate.begin(mapOf("phone" to "192.168.1.8:51999")))
        // 同一连接正在进行中时，重复回调不并发发送。
        assertTrue(gate.begin(mapOf("phone" to "192.168.1.8:51999")).isEmpty())
        // 首次发送失败：允许重试。
        gate.finish("phone", "192.168.1.8:51999", delivered = false)
        assertEquals(listOf("phone"), gate.begin(mapOf("phone" to "192.168.1.8:51999")))
    }
}
