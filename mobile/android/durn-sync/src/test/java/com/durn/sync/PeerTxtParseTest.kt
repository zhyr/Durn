package com.durn.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * 验证 [parseTxtPeer] 与桌面端 `LANTransport.netServiceDidResolveAddress` 的解析行为一致。
 * 纯 JVM 测试，不依赖 android.*，确保 TXT → SyncPeer 的字段映射在没有真机时也有证据。
 */
class PeerTxtParseTest {
    private fun attrs(vararg pairs: Pair<String, String>): Map<String, ByteArray> =
        pairs.associate { (k, v) -> k to v.toByteArray(Charsets.UTF_8) }

    @Test
    fun parsesAllTxtFieldsIntoPeer() {
        val peer = parseTxtPeer(
            "Durn-abcd1234", "192.168.1.10", 51234,
            attrs("id" to "dev-1", "n" to "MyMac", "m" to "MacBookPro18,3", "d" to "abc123", "v" to "1"),
        )
        assertEquals("lan|dev-1", peer.key)
        assertEquals("dev-1", peer.deviceID)
        assertEquals("MyMac", peer.name)
        assertEquals(SyncChannels.LAN, peer.channel)
        assertEquals("192.168.1.10:51234", peer.endpoint)
        assertEquals("MacBookPro18,3", peer.model)
        assertEquals("abc123", peer.pairDigest)
        assertEquals("MyMac · MacBookPro18,3", peer.displayName)
    }

    @Test
    fun missingIdAndNameFallBackToServiceName() {
        val peer = parseTxtPeer("Durn-abcd1234", "10.0.0.2", 9, attrs("n" to "Host"))
        assertEquals("Durn-abcd1234", peer.deviceID)
        assertEquals("lan|Durn-abcd1234", peer.key)
        assertEquals("Host", peer.name)
        assertNull(peer.model)
        assertNull(peer.pairDigest)
        assertEquals("Host", peer.displayName)
    }

    @Test
    fun emptyModelAndDigestBecomeNull() {
        val peer = parseTxtPeer("svc", "h", 1, attrs("id" to "x", "n" to "y", "m" to "", "d" to ""))
        assertEquals("x", peer.deviceID)
        assertNull(peer.model)
        assertNull(peer.pairDigest)
    }

    @Test
    fun missingAttributesProducesFallbackPeer() {
        val peer = parseTxtPeer("anon", "127.0.0.1", 8080, emptyMap())
        assertEquals("anon", peer.deviceID)
        assertEquals("anon", peer.name)
        assertEquals("127.0.0.1:8080", peer.endpoint)
        assertNull(peer.model)
        assertNull(peer.pairDigest)
    }
}
