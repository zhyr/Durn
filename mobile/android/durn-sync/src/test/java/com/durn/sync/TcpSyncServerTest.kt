package com.durn.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.Socket
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.TimeUnit

/**
 * 验证 [TcpSyncServer] 的入站读取与桌面端对齐：
 *  - 4 字节大端长度前缀帧能被正确解析为 [SyncEnvelope]
 *  - 配对后的签名帧：用共享密钥验证通过，用错误密钥验证被拒（TR-3.2 的手机侧逻辑）
 *
 * 纯 JVM（java.net 回环），不依赖 Android 框架。
 */
class TcpSyncServerTest {

    @Test
    fun receivesFramedEnvelopeOverLoopback() {
        val received = SynchronousQueue<SyncEnvelope>()
        val server = TcpSyncServer()
        val port = server.start { env, _ -> received.offer(env) }
        try {
            val env = SyncEnvelope(
                messageID = "m1",
                kind = SyncKinds.PING,
                deviceID = "devA",
                deviceName = "Device A",
                timestamp = 1234.5,
                checksum = 0uL,
            ).withComputedChecksum()

            Socket("127.0.0.1", port).use { s ->
                s.getOutputStream().use { out ->
                    out.write(Framing.encode(env.toJson().toByteArray(Charsets.UTF_8)))
                    out.flush()
                }
            }

            val got = received.poll(2, TimeUnit.SECONDS)
            assertNotNull("server should receive the framed envelope", got)
            assertEquals("m1", got!!.messageID)
            assertEquals(SyncKinds.PING, got.kind)
            assertEquals("devA", got.deviceID)
        } finally {
            server.stop()
        }
    }

    @Test
    fun signedEnvelopeVerifiesWithSharedKeyButNotWrongKey() {
        val a = PairSecurity.generateKeyPair()
        val b = PairSecurity.generateKeyPair()
        val keyAB = PairSecurity.sharedKey(a.privateKeyBase64, b.publicKeyBase64, "devA", "devB")!!
        val keyBA = PairSecurity.sharedKey(b.privateKeyBase64, a.publicKeyBase64, "devB", "devA")!!
        assertEquals("shared key must match both directions", keyAB, keyBA)

        val env = SyncEnvelope(
            messageID = "m2",
            kind = SyncKinds.SNAPSHOT,
            deviceID = "devA",
            deviceName = "A",
            timestamp = 1.0,
            checksum = 0uL,
        ).withComputedChecksum()

        val signed = PairSecurity.authenticate(env, keyAB)
        assertTrue("correct shared key verifies", PairSecurity.verify(signed, keyAB))

        val wrong = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        assertFalse("wrong key must be rejected", PairSecurity.verify(signed, wrong))
    }
}
