package com.durn.sync

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File

/**
 * AC-1 / TR-1.x 证据：Kotlin 实现与桌面端 Swift 实现的字节级协议兼容性。
 * 所有期望向量来自 `mobile/fixtures/protocol-vectors.json`（由真实 Swift 代码生成，非手写）。
 */
class ProtocolCompatibilityTest {

    private val fixture: JsonObject by lazy { loadFixture() }

    private fun loadFixture(): JsonObject {
        val candidates = listOfNotNull(
            System.getenv("DURN_PROTOCOL_FIXTURE"),
            "../../fixtures/protocol-vectors.json",
            "src/test/resources/fixtures/protocol-vectors.json",
        )
        for (p in candidates) {
            val f = File(p)
            if (f.exists()) return Json.parseToJsonElement(f.readText()).jsonObject
        }
        // 兜底：从 classpath 读取（gradle test 会把 src/test/resources 放进 classpath）
        val stream = javaClass.classLoader.getResourceAsStream("fixtures/protocol-vectors.json")
        if (stream != null) return Json.parseToJsonElement(stream.readBytes().decodeToString()).jsonObject
        throw AssertionError("protocol-vectors.json fixture not found (set DURN_PROTOCOL_FIXTURE)")
    }

    @Test
    fun fnv_matchesSwift() {
        val fnv = fixture["fnv"]!!.jsonObject
        // "hello"
        val helloHex = fnv["hello_hex"]!!.jsonPrimitive.content
        val helloDec = fnv["hello_decimal"]!!.jsonPrimitive.content
        val h = SyncChecksum.fnv("hello")
        assertEquals(helloHex, h.toString(16))
        assertEquals(helloDec, h.toString())
        // empty → offset basis
        assertEquals(fnv["empty_hex"]!!.jsonPrimitive.content, SyncChecksum.fnv("").toString(16))
        assertEquals(fnv["empty_hex"]!!.jsonPrimitive.content, SyncChecksum.fnv(ByteArray(0)).toString(16))
    }

    @Test
    fun doubleFormatting_matchesSwiftAllSamples() {
        // 锁死 Swift `String(Double)` 与 Kotlin 的 32 个边界样本，含科学计数法 e±NN。
        val samples = fixture["double_samples"]!!.jsonArray
        var count = 0
        for (el in samples) {
            val expected = el.jsonObject["str"]!!.jsonPrimitive.content
            val parsed = expected.toDouble()
            assertEquals("format mismatch for input '$expected'", expected, parsed.swiftString())
            count++
        }
        assertTrue("expected at least 30 samples, got $count", count >= 30)

        // 额外校验 fixture 里 checksum seed 用到的两个时间戳
        val df = fixture["double_formatting"]!!.jsonObject
        assertEquals(df["timestamp_str"]!!.jsonPrimitive.content, 1700000000.0.swiftString())
        assertEquals(df["record_updatedAt_str"]!!.jsonPrimitive.content, 1700000001.0.swiftString())
    }

    @Test
    fun sharedKey_matchesSwift_bothDirectionsEqual() {
        val keys = fixture["keys"]!!.jsonObject
        val idA = keys["idA"]!!.jsonPrimitive.content
        val idB = keys["idB"]!!.jsonPrimitive.content
        val privA = keys["privA_b64"]!!.jsonPrimitive.content
        val privB = keys["privB_b64"]!!.jsonPrimitive.content
        val pubA = keys["pubA_b64"]!!.jsonPrimitive.content
        val pubB = keys["pubB_b64"]!!.jsonPrimitive.content
        val sharedA = keys["sharedKey_A_b64"]!!.jsonPrimitive.content
        val sharedB = keys["sharedKey_B_b64"]!!.jsonPrimitive.content

        assertEquals(sharedA, PairSecurity.sharedKey(privA, pubB, idA, idB))
        assertEquals(sharedB, PairSecurity.sharedKey(privB, pubA, idB, idA))
        assertEquals(sharedA, sharedB) // 对称性
    }

    @Test
    fun sharedKey_returnsNullForMalformedInput() {
        assertNull(PairSecurity.sharedKey("not-base64!!!", "x", "a", "b"))
        assertNull(PairSecurity.sharedKey("", "", "a", "b"))
    }

    @Test
    fun envelope_parsesAndIsValid() {
        val env = fixture["envelope"]!!.jsonObject
        val jsonText = env["json"]!!.jsonPrimitive.content
        val envelope = SyncEnvelope.fromJson(jsonText)

        assertEquals("fixed-message-id-0001", envelope.messageID)
        assertEquals("pairRequest", envelope.kind)
        assertEquals("device-AAAA", envelope.deviceID)
        assertEquals("Phone A", envelope.deviceName)
        assertEquals("Pixel", envelope.deviceModel)
        assertEquals("5fc194509b89e6c7", envelope.pairDigest)
        assertEquals("fixture-note", envelope.note)
        assertEquals(listOf("dictionary", "phrases"), envelope.scopes)
        assertEquals(1, envelope.records.size)
        assertEquals("rec-1", envelope.records[0].id)
        assertEquals("clipboard", envelope.records[0].scope)
        assertEquals("hello world", envelope.records[0].content)

        // checksum 字节级匹配（十进制 + 十六进制）
        assertEquals(env["checksum_hex"]!!.jsonPrimitive.content, envelope.checksum.toString(16))
        assertEquals(env["checksum"]!!.jsonPrimitive.content, envelope.checksum.toString())
        assertTrue("envelope.isValid must be true", envelope.isValid)

        // canonicalPayload 字节级匹配
        val expectedCanonicalHex = env["canonicalPayload_hex"]!!.jsonPrimitive.content
        val actualHex = PairSecurity.canonicalPayload(envelope).joinToString("") { "%02x".format(it) }
        assertEquals(expectedCanonicalHex, actualHex)
    }

    @Test
    fun envelope_auth_matchesSwift() {
        val env = fixture["envelope"]!!.jsonObject
        val keys = fixture["keys"]!!.jsonObject
        val sharedKey = keys["sharedKey_A_b64"]!!.jsonPrimitive.content
        val expectedAuth = env["auth_b64"]!!.jsonPrimitive.content

        val envelope = SyncEnvelope.fromJson(env["json"]!!.jsonPrimitive.content)

        // 用共享密钥重新签名应得到相同 auth（fixture 的 json 字段不含 auth，故在 signed 上验签）
        val signed = PairSecurity.authenticate(envelope.copy(auth = null), sharedKey)
        assertEquals(expectedAuth, signed.auth)
        // verify 应通过
        assertTrue(PairSecurity.verify(signed, sharedKey))
        // 错误密钥应失败（构造一把与正确密钥不同的密钥）
        assertFalse(PairSecurity.verify(signed, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="))
    }

    @Test
    fun envelope_tamperedFailsValidation() {
        val env = fixture["envelope"]!!.jsonObject
        val envelope = SyncEnvelope.fromJson(env["json"]!!.jsonPrimitive.content)
        val keys = fixture["keys"]!!.jsonObject
        val sharedKey = keys["sharedKey_A_b64"]!!.jsonPrimitive.content

        // 先对原始信封签名，得到带正确 auth 的副本
        val signed = PairSecurity.authenticate(envelope, sharedKey)
        assertTrue("original must be checksum-valid", signed.isValid)
        assertTrue("signed must verify with correct key", PairSecurity.verify(signed, sharedKey))

        // 篡改记录内容 → checksum 失效（记录在 seed 内）+ auth 失效（记录在 canonicalPayload 内）
        val tamperedRecord = signed.copy(records = signed.records.map { it.copy(content = "tampered") })
        assertFalse("tampered record must break checksum", tamperedRecord.isValid)
        assertFalse("tampered record must break auth", PairSecurity.verify(tamperedRecord, sharedKey))

        // deviceName 不在 checksum seed 内，但在 canonicalPayload 内：
        // 改 deviceName → checksum 仍有效，auth 失效（与桌面端语义严格对齐）
        val renamed = signed.copy(deviceName = "Other")
        assertTrue("deviceName not in checksum seed → isValid stays true", renamed.isValid)
        assertFalse("deviceName in canonicalPayload → auth must break",
            PairSecurity.verify(renamed, sharedKey))

        // 篡改 kind → checksum 失效（kind 在 seed 内）
        assertFalse("kind in checksum seed → tampering breaks isValid",
            signed.copy(kind = SyncKinds.SNAPSHOT).isValid)
    }

    @Test
    fun envelope_withNils_omitsNullFields_andChecksumExceedsLongMax() {
        val jsonText = fixture["envelope_with_nils_json"]!!.jsonPrimitive.content
        val envelope = SyncEnvelope.fromJson(jsonText)
        // 该信封的 checksum = 11593828869488898701 > Long.MAX，证明 ULong 解析路径正确
        assertEquals("11593828869488898701", envelope.checksum.toString())
        assertTrue("envelope with nils must be valid", envelope.isValid)
        // 可选字段为 null（Swift 端不发 null，直接省略）
        assertNull(envelope.deviceModel)
        assertNull(envelope.note)
        assertNull(envelope.senderPublicKey)
        assertNull(envelope.auth)
        assertEquals("nil-fields-msg", envelope.messageID)
        assertEquals("hello", envelope.kind)
        assertTrue(envelope.records.isEmpty())
        assertTrue(envelope.scopes.isEmpty())
    }

    @Test
    fun envelope_serializeRoundTrip_isStable() {
        val env = fixture["envelope"]!!.jsonObject
        val original = SyncEnvelope.fromJson(env["json"]!!.jsonPrimitive.content)
        val reserialized = SyncEnvelope.fromJson(original.toJson())
        assertEquals(original, reserialized)
        assertTrue(reserialized.isValid)
        assertEquals(original.checksum, reserialized.checksum)
        assertEquals(
            PairSecurity.canonicalPayload(original).toList(),
            PairSecurity.canonicalPayload(reserialized).toList(),
        )
    }

    @Test
    fun envelope_withComputedChecksum_matches() {
        // 构造时 checksum 传占位 0uL，withComputedChecksum 应算出与 fixture 相同的值
        val env = fixture["envelope"]!!.jsonObject
        val e = SyncEnvelope.fromJson(env["json"]!!.jsonPrimitive.content)
        val rebuilt = e.copy(checksum = 0uL).withComputedChecksum()
        assertEquals(e.checksum, rebuilt.checksum)
        assertTrue(rebuilt.isValid)
    }

    @Test
    fun deviceCode_digest_matchesSwift() {
        val d = fixture["digest"]!!.jsonObject
        val input = d["input"]!!.jsonPrimitive.content
        assertEquals(d["input_normalized"]!!.jsonPrimitive.content, DeviceCode.normalize(input))
        assertEquals(d["digest_hex"]!!.jsonPrimitive.content, DeviceCode.digest(input))
        // 长度恒为 16
        assertEquals(16, DeviceCode.digest(input).length)
        assertTrue(DeviceCode.isValid(input))
        assertFalse(DeviceCode.isValid("DURN-XXXX"))
    }

    @Test
    fun deviceCode_generate_isDeterministicAndWellFormed() {
        val a = DeviceCode.generate("fixed-seed-123")
        val b = DeviceCode.generate("fixed-seed-123")
        val c = DeviceCode.generate("different-seed")
        assertEquals("same seed must produce same code", a, b)
        assertTrue("code must match DURN-XXXX-XXXX: $a", a.matches(Regex("^DURN-[2-9A-HJ-NP-Z]{4}-[2-9A-HJ-NP-Z]{4}$")))
        assertTrue(DeviceCode.isValid(a))
        assertFalse("different seeds should differ", a == c)
        // digest 是合法 16 位十六进制
        assertTrue(DeviceCode.digest(a).matches(Regex("^[0-9a-f]{16}$")))
    }

    @Test
    fun framing_roundTripsMessage() {
        val body = "hello durn".toByteArray()
        val framed = Framing.encode(body)
        assertEquals(4 + body.size, framed.size)
        val parsed = Framing.readMessage(ByteArrayInputStream(framed))
        assertNotNull(parsed)
        assertEquals(body.toList(), parsed!!.toList())
    }

    @Test
    fun framing_rejectsOversize() {
        val huge = ByteArray(Framing.MAX_MESSAGE_SIZE + 1)
        try {
            Framing.encode(huge)
            org.junit.Assert.fail("expected IllegalArgumentException for oversized message")
        } catch (_: IllegalArgumentException) {
            // expected
        }
    }

    @Test
    fun framing_handlesMultipleMessages() {
        val b1 = "first".toByteArray()
        val b2 = "second-message".toByteArray()
        val combined = ByteArrayOutputStream()
        combined.write(Framing.encode(b1))
        combined.write(Framing.encode(b2))
        val input = ByteArrayInputStream(combined.toByteArray())
        assertEquals(b1.toList(), Framing.readMessage(input)!!.toList())
        assertEquals(b2.toList(), Framing.readMessage(input)!!.toList())
        assertNull(Framing.readMessage(input)) // EOF
    }

    @Test
    fun scopesConstant_includesRecorder_forDesktopExtension() {
        // recorder scope 由桌面端 Task 6 新增；移动端常量先行对齐，避免后续硬编码分叉
        assertEquals("recorder", SyncScopes.RECORDER)
        assertEquals("clipboard", SyncScopes.CLIPBOARD)
    }
}
