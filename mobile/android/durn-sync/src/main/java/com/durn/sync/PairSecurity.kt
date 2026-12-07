package com.durn.sync

import java.math.BigInteger
import javax.crypto.KeyAgreement
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.spec.PKCS8EncodedKeySpec
import java.security.spec.X509EncodedKeySpec
import java.security.spec.XECPrivateKeySpec
import java.security.spec.XECPublicKeySpec
import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * 设备间身份鉴权，与桌面端 Sources/DurnSync/PairSecurity.swift 字节级一致：
 * X25519 密钥协商 → HKDF-SHA256 派生每对设备独立共享密钥 → 每个信封带 HMAC-SHA256 签名。
 *
 * 共享密钥 = HKDF-SHA256(
 *     salt = "durn-pair-v1",
 *     info = "durn-pair-v1|" + [localDeviceID, peerDeviceID].sorted().joined("|"),
 *     ikm  = X25519(私钥, 对端公钥),
 *     output = 32 字节
 * )
 */
object PairSecurity {
    const val PROTOCOL_LABEL = "durn-pair-v1"

    /** 最近一次 sharedKey 失败的原因（诊断用，不影响协议行为）。 */
    @Volatile
    var lastError: String? = null
        private set

    data class KeyPair(val privateKeyBase64: String, val publicKeyBase64: String)

    fun generateKeyPair(): KeyPair {
        val kpg = KeyPairGenerator.getInstance("X25519")
        val kp = kpg.generateKeyPair()
        // 跨平台提取：Android Conscrypt 的 X25519 密钥不实现 XECPrivateKey/XECPublicKey，
        // 强转会抛 ClassCastException（真机验证过）。改用 KeyFactory.getKeySpec 取 XEC*Spec
        // （JVM 与 Android Conscrypt 均支持），输出字节与原强转路径完全一致，保证与桌面 fixture 字节级兼容。
        val kf = KeyFactory.getInstance("X25519")
        val privSpec = kf.getKeySpec(kp.private, XECPrivateKeySpec::class.java) as XECPrivateKeySpec
        val priv = privSpec.scalar
        val pubSpec = kf.getKeySpec(kp.public, XECPublicKeySpec::class.java) as XECPublicKeySpec
        val pub = uToRaw32(pubSpec.u)
        return KeyPair(
            privateKeyBase64 = Base64.getEncoder().encodeToString(pad32(priv)),
            publicKeyBase64 = Base64.getEncoder().encodeToString(pub),
        )
    }

    /**
     * 派生每对设备的共享密钥。两侧 local/peer 互换结果必须一致（deviceID 字典序绑定）。
     */
    fun sharedKey(
        privateKeyBase64: String,
        peerPublicKeyBase64: String,
        localDeviceID: String,
        peerDeviceID: String,
    ): String? {
        val privBytes = runCatching { Base64.getDecoder().decode(privateKeyBase64) }.getOrNull()
            ?: run { lastError = "private key base64 decode failed"; return null }
        val peerBytes = runCatching { Base64.getDecoder().decode(peerPublicKeyBase64) }.getOrNull()
            ?: run { lastError = "peer public key base64 decode failed"; return null }
        if (privBytes.isEmpty() || peerBytes.isEmpty()) {
            lastError = "empty key material (priv=${privBytes.size} peer=${peerBytes.size})"
            return null
        }
        val attempt = runCatching {
            // 真机（Android Conscrypt）的 generatePrivate 对 XECPrivateKeySpec 做 instanceof
            // 校验会失败（InvalidKeySpecException，报“was XECPrivateKeySpec”）。改用错误信息
            // 里明确接受的 PKCS#8（私钥）/ SPKI（公钥）编码构造密钥，跨 JVM 与 Android 一致。
            val kf = KeyFactory.getInstance("X25519")
            val priv = kf.generatePrivate(PKCS8EncodedKeySpec(pkcs8X25519(privBytes)))
            val pub = kf.generatePublic(X509EncodedKeySpec(spkiX25519(peerBytes)))
            val ka = keyAgreement()
            ka.init(priv)
            ka.doPhase(pub, true)
            ka.generateSecret()
        }
        attempt.exceptionOrNull()?.let {
            lastError = "${it.javaClass.simpleName}: ${it.message}"
        }
        val secret = attempt.getOrNull() ?: return null
        lastError = null

        val ids = listOf(localDeviceID, peerDeviceID).sorted().joinToString("|")
        val salt = PROTOCOL_LABEL.toByteArray(Charsets.UTF_8)
        val info = "$PROTOCOL_LABEL|$ids".toByteArray(Charsets.UTF_8)
        val derived = hkdf(secret, salt, info, 32)
        return Base64.getEncoder().encodeToString(derived)
    }

    fun canonicalPayload(envelope: SyncEnvelope): ByteArray {
        val parts = mutableListOf(
            envelope.protocolVersion.toString(),
            envelope.messageID,
            envelope.kind,
            envelope.deviceID,
            envelope.deviceName,
            envelope.deviceModel ?: "",
            envelope.pairDigest,
            envelope.channel,
            envelope.scopes.sorted().joinToString(","),
            envelope.note ?: "",
            envelope.timestamp.toRawBits().toULong().toString(16),
            envelope.senderPublicKey ?: "",
        )
        for (r in envelope.records) {
            parts.add(
                listOf(
                    r.id,
                    r.scope,
                    r.updatedAt.toRawBits().toULong().toString(16),
                    r.deviceID,
                    if (r.deleted) "1" else "0",
                    SyncChecksum.fnv(r.content).toString(16),
                ).joinToString(":")
            )
        }
        return parts.joinToString("\u001F").toByteArray(Charsets.UTF_8)
    }

    fun authenticate(envelope: SyncEnvelope, securityKey: String): SyncEnvelope {
        return envelope.copy(auth = hmac(securityKey, canonicalPayload(envelope)))
    }

    fun verify(envelope: SyncEnvelope, securityKey: String): Boolean {
        val auth = envelope.auth ?: return false
        if (auth.isEmpty()) return false
        val expected = hmac(securityKey, canonicalPayload(envelope)) ?: return false
        return constantTimeEquals(auth, expected)
    }

    private fun hmac(securityKey: String, payload: ByteArray): String? {
        val keyData = runCatching { Base64.getDecoder().decode(securityKey) }.getOrNull() ?: return null
        if (keyData.isEmpty()) return null
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(keyData, "HmacSHA256"))
        return Base64.getEncoder().encodeToString(mac.doFinal(payload))
    }

    /** RFC 5869 HKDF（与 CryptoKit HKDF<SHA256> 等价）。 */
    private fun hkdf(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        val prk = hmacRaw(salt, ikm)
        val okm = ByteArray(length)
        var t = ByteArray(0)
        var pos = 0
        var counter = 1
        while (pos < length) {
            val block = hmacRaw(prk, t + info + byteArrayOf(counter.toByte()))
            val n = minOf(block.size, length - pos)
            System.arraycopy(block, 0, okm, pos, n)
            pos += n
            t = block
            counter++
        }
        return okm
    }

    private fun hmacRaw(key: ByteArray, data: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(data)
    }

    private fun constantTimeEquals(lhs: String, rhs: String): Boolean {
        val a = lhs.toByteArray(Charsets.UTF_8)
        val b = rhs.toByteArray(Charsets.UTF_8)
        if (a.size != b.size) return false
        var diff = 0
        for (i in a.indices) diff = diff or (a[i].toInt() xor b[i].toInt())
        return diff == 0
    }

    /** XECPublicKey.u (BigInteger 大端幅值) → 32 字节小端线上格式（对齐 CryptoKit rawRepresentation）。 */
    private fun uToRaw32(u: BigInteger): ByteArray {
        var mag = u.toByteArray()
        if (mag.size > 1 && mag[0] == 0.toByte()) mag = mag.copyOfRange(1, mag.size)
        val out = ByteArray(32)
        val off = 32 - mag.size
        if (off < 0) System.arraycopy(mag, mag.size - 32, out, 0, 32)
        else System.arraycopy(mag, 0, out, off, mag.size)
        return out.reversedArray()
    }

    private fun pad32(bytes: ByteArray): ByteArray {
        if (bytes.size >= 32) return bytes
        val out = ByteArray(32)
        System.arraycopy(bytes, 0, out, 32 - bytes.size, bytes.size)
        return out
    }

    /** RFC 8410 PKCS#8：SEQUENCE{ INTEGER 0, AlgorithmIdentifier(1.3.101.110), OCTET STRING 32B }。 */
    private fun pkcs8X25519(raw32: ByteArray): ByteArray {
        val prefix = byteArrayOf(
            0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06,
            0x03, 0x2b, 0x65, 0x6e, 0x04, 0x22, 0x04, 0x20,
        )
        return prefix + pad32(raw32)
    }

    /** RFC 8410 SPKI：SEQUENCE{ AlgorithmIdentifier(1.3.101.110), BIT STRING 00 + 32B }。 */
    private fun spkiX25519(raw32: ByteArray): ByteArray {
        val prefix = byteArrayOf(
            0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65,
            0x6e, 0x03, 0x21, 0x00,
        )
        return prefix + pad32(raw32)
    }

    /** Android 用 "X25519" 别名，桌面 JDK 用 "XDH"；两者都可用时优先 X25519。 */
    private fun keyAgreement(): KeyAgreement =
        runCatching { KeyAgreement.getInstance("X25519") }
            .getOrElse { KeyAgreement.getInstance("XDH") }
}
