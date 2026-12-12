package com.durn.mobile.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 近键纠错门控与变体生成。
 *
 * 核心约束：
 *  - 合法拼音（含未打完的合法前缀）永不纠错 → 正常输入零影响；
 *  - 直接候选非空时永不纠错 → 逐键热路径零额外查询；
 *  - 变体只在同排左右邻键内替换，末位优先。
 */
class NearKeyCorrectionTest {

    @Test
    fun `合法拼音不触发纠错`() {
        val legal = listOf(
            "ni", "nihao", "nihai", "zhong", "zhonggu", "zhongguo",
            "jintian", "women", "xianzai", "lv", "celue", "shang", "xiexie",
        )
        for (query in legal) {
            assertTrue("$query 应为合法拼音", PinyinOrthography.isLegal(query))
            assertFalse(
                "$query 是合法输入（或合法前缀），不应纠错",
                NearKeyCorrection.shouldCorrect(query, directCandidatesEmpty = true),
            )
        }
    }

    @Test
    fun `非法拼音且候选为空才触发`() {
        for (query in listOf("zhonggup", "nihso", "nihap", "jintiap")) {
            assertFalse("$query 应判定为非法拼音", PinyinOrthography.isLegal(query))
            assertTrue(
                "$query 非法且无候选，应允许纠错",
                NearKeyCorrection.shouldCorrect(query, directCandidatesEmpty = true),
            )
        }
        // 候选非空时即使非法也不触发：保证逐键路径不叠加查询。
        assertFalse(
            "候选非空时不得纠错",
            NearKeyCorrection.shouldCorrect("zhonggup", directCandidatesEmpty = false),
        )
    }

    @Test
    fun `过短或非字母输入不纠错`() {
        assertFalse(NearKeyCorrection.shouldCorrect("z", true))
        assertFalse(NearKeyCorrection.shouldCorrect("zhong1", true))
        assertFalse(NearKeyCorrection.shouldCorrect("", true))
    }

    @Test
    fun `末位误击变体排在最前`() {
        // zhonggu[p] → zhonggu[o]：p 的左邻键就是 o。
        assertEquals("zhongguo", NearKeyCorrection.variants("zhonggup").first())
    }

    @Test
    fun `左右邻键变体覆盖典型误击`() {
        val nihso = NearKeyCorrection.variants("nihso")
        assertTrue("nihso 的变体应包含 nihao，实际=$nihso", nihso.contains("nihao"))

        val nihap = NearKeyCorrection.variants("nihap")
        assertTrue("nihap 的变体应包含 nihao，实际=$nihap", nihap.contains("nihao"))
    }

    @Test
    fun `变体只改一个字符且不重复`() {
        val query = "zhonggup"
        val variants = NearKeyCorrection.variants(query)
        assertTrue(variants.isNotEmpty())
        assertTrue("变体数量应受上限约束", variants.size <= NearKeyCorrection.MAX_VARIANTS)
        assertEquals("变体不应重复", variants.size, variants.toSet().size)
        for (variant in variants) {
            assertEquals("变体长度必须与原串一致", query.length, variant.length)
            val diff = query.indices.count { query[it] != variant[it] }
            assertEquals("变体只能替换一个字符：$variant", 1, diff)
        }
    }

    @Test
    fun `边缘键只有一侧邻键`() {
        // q 无左邻键、p 无右邻键、m 在 zxcvbnm 末尾。
        assertTrue(NearKeyCorrection.variants("qs").contains("ws"))
        assertTrue(NearKeyCorrection.variants("pg").contains("og"))
        assertFalse(NearKeyCorrection.variants("mp").contains("mq"))
    }

    @Test
    fun `非法变体过滤后只保留可成词的合法读音`() {
        // 只有末位 p→o 的 zhongguo 是合法读音，其余变体（zhonghuq 等）不进引擎。
        assertEquals(
            listOf("zhongguo"),
            NearKeyCorrection.variants("zhonggup").filter { PinyinOrthography.isLegal(it) },
        )
        assertTrue(
            NearKeyCorrection.variants("nihso").filter { PinyinOrthography.isLegal(it) }
                .contains("nihao"),
        )
    }

    @Test
    fun `未打完的合法前缀不会产生合法变体`() {
        // 这些是正常输入途中的非法串：候选为空时也不应触发任何 native 纠错查询。
        for (prefix in listOf("zhongg", "jintiantianq", "shurufaq")) {
            val legal = NearKeyCorrection.variants(prefix).filter { PinyinOrthography.isLegal(it) }
            assertTrue("$prefix 不应产生合法变体，实际=$legal", legal.isEmpty())
        }
    }
}
