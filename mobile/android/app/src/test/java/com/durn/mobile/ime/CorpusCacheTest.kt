package com.durn.mobile.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * 语料二进制缓存回归：确保落盘/读取无损，且内容签名变化会失效。
 * 该缓存是冷启动 ~600ms 解析开销的消除手段，必须正确否则会漏词。
 */
class CorpusCacheTest {

    @get:Rule
    val folder = TemporaryFolder()

    private fun entry(kind: Int, a: String, b: String, c: String, d: Double, i: Int) =
        CorpusCache.Entry(kind, a, b, c, d, i)

    @Test
    fun save_then_load_roundtrips_all_fields() {
        val file = File(folder.root, "corpus.bin")
        val entries = listOf(
            entry(1, "策略", "celve", "cl", 1.5, 120),   // 词
            entry(1, "你好", "nihao", "", 2.0, 0),         // 空简拼
            entry(2, "问候标题", "你好呀，朋友", "nhpy", 0.0, 7), // 短语（含中文标点）
        )
        assertTrue(CorpusCache.save(file, signature = 42, entries = entries))

        val loaded = CorpusCache.load(file, 42)
        assertEquals(entries, loaded)
    }

    @Test
    fun signature_mismatch_invalidates_cache() {
        val file = File(folder.root, "corpus.bin")
        CorpusCache.save(file, signature = 42, entries = listOf(entry(1, "词", "ci", "", 1.0, 0)))
        assertNull("revision 变化应失效", CorpusCache.load(file, 43))
        assertEquals(1, CorpusCache.load(file, 42)?.size)
    }

    @Test
    fun missing_or_corrupt_file_returns_null() {
        assertNull(CorpusCache.load(File(folder.root, "absent.bin"), 1))
        val corrupt = File(folder.root, "corrupt.bin").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        assertNull("损坏文件应安全返回 null", CorpusCache.load(corrupt, 1))
    }
}
