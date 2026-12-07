package com.durn.sync

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * TcpSyncClient 传输契约测试（纯 JVM，用本地 ServerSocket 对端）。
 * 验证与桌面 LANTransport.connectAndSend 对齐：整帧投递、失败返回 false、
 * 首包失败 0.3s 后重试一次、单帧 >8MB 拒绝、endpoint 解析。
 */
class TcpSyncClientTest {

    @Test
    fun sendSync_deliversFullFrameToLocalServer() {
        val server = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
        val port = server.localPort
        val received = AtomicReference<ByteArray?>(null)
        val latch = CountDownLatch(1)
        val t = Thread {
            try {
                server.accept().use { s ->
                    // 客户端写完即关连接 → 读到 EOF 即拿到完整帧（4 字节头 + 正文）。
                    received.set(s.getInputStream().readAllBytes())
                }
            } catch (_: Exception) {
                // ignore teardown races
            } finally {
                latch.countDown()
            }
        }.also { it.isDaemon = true; it.start() }

        try {
            val payload = "hello-启椟".toByteArray(Charsets.UTF_8)
            val ok = TcpSyncClient.sendSync("127.0.0.1", port, payload)
            assertTrue("send should succeed", ok)
            assertTrue("server should receive a frame", latch.await(2, TimeUnit.SECONDS))
            assertArrayEquals(Framing.encode(payload), received.get())
        } finally {
            server.close()
            t.interrupt()
        }
    }

    @Test
    fun sendSync_returnsFalseWhenNoListener() {
        val port = ServerSocket(0).use { it.localPort } // bind then close → port free
        val ok = TcpSyncClient.sendSync("127.0.0.1", port, "x".toByteArray())
        assertFalse(ok)
    }

    @Test
    fun sendSync_retriesOnceWithDelayOnPersistentFailure() {
        val port = ServerSocket(0).use { it.localPort }
        val start = System.nanoTime()
        val ok = TcpSyncClient.sendSync("127.0.0.1", port, "x".toByteArray())
        val elapsedMs = (System.nanoTime() - start) / 1_000_000
        assertFalse(ok)
        // 恰好重试一次 → 一次 300ms 间隔：0 次约 0ms，2 次约 600ms。
        assertTrue("expected one 300ms retry (elapsed=$elapsedMs ms)", elapsedMs in 200..600)
    }

    @Test
    fun sendSync_oversizePayloadReturnsFalseWithoutConnecting() {
        // encode 阶段就失败（>8MB），返回 false，不会真正建连。
        val payload = ByteArray(Framing.MAX_MESSAGE_SIZE + 1)
        val ok = TcpSyncClient.sendSync("127.0.0.1", 1, payload)
        assertFalse(ok)
    }

    @Test
    fun sendSync_rejectsMalformedEndpoint() {
        val payload = "x".toByteArray()
        assertFalse(TcpSyncClient.sendSync("no-colon", payload))
        assertFalse(TcpSyncClient.sendSync(":1234", payload))
        assertFalse(TcpSyncClient.sendSync("host:notaport", payload))
    }
}
