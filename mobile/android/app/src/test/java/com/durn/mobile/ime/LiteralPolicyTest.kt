package com.durn.mobile.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 字面优先策略回归（手机端）：
 *  - 密码 / 验证码 / 网址 / 邮箱 / 版本号必须整串字面，不被选词、纠错、简称展开改写；
 *  - 合法拼音（含未打完的最后一个音节）仍可用空格选词；
 *  - 近键纠错 / 简称展开只出候选，不抢默认首位、不抢空格；
 *  - 全角符号在字面串里还原为半角。
 */
class LiteralPolicyTest {

    private val chineseCandidate = ImeCandidate(
        text = "中国",
        commitText = "中国",
        hint = "词",
        isPhrase = false,
        score = 1000,
        reading = "zhongguo",
    )

    private val auxiliaryCandidate = chineseCandidate.copy(
        text = "中国",
        corrected = true,
        auxiliary = true,
    )

    @Test
    fun `字面串即使有中文候选也必须整串上屏`() {
        val literals = listOf(
            "P@ssw0rd-123",
            "v2ex",
            "www.baidu.com",
            "user@example.com",
            "123456",
            "fe80",
            "a1",
        )
        for (text in literals) {
            assertTrue("$text 应判定为字面串", LiteralPolicy.isLiteralComposition(text))
            assertTrue(
                "$text 不得被空格改写成候选",
                LiteralPolicy.shouldCommitLiterallyOnSpace(text, english = false, chineseCandidate),
            )
            assertFalse(
                "$text 不应被当成拼音输入",
                LiteralPolicy.isPinyinInputContext(text, english = false),
            )
        }
    }

    @Test
    fun `合法拼音与未打完的合法前缀仍可用空格选词`() {
        for (pinyin in listOf("n", "ni", "nihao", "zhongg", "aif", "women", "celue")) {
            assertTrue("$pinyin 应视为拼音输入", LiteralPolicy.isPinyinInputContext(pinyin, english = false))
            assertFalse(
                "$pinyin 应允许空格选词",
                LiteralPolicy.shouldCommitLiterallyOnSpace(pinyin, english = false, chineseCandidate),
            )
        }
        // 「数字 = 候选序号」的严格边界：只有完整合法拼音才成立（与桌面一致）。
        assertTrue(LiteralPolicy.isPinyinCandidateContext("nihao", english = false))
        assertFalse(LiteralPolicy.isPinyinCandidateContext("n", english = false))
        assertFalse(LiteralPolicy.isPinyinCandidateContext("zhongg", english = false))
        assertFalse(LiteralPolicy.isPinyinCandidateContext("www", english = false))
    }

    @Test
    fun `非拼音标识串不会被简称或纠错借空格改写`() {
        for (identifier in listOf("www", "npm", "usr", "xyfx", "hello", "grpc")) {
            assertFalse("$identifier 不应视为拼音", LiteralPolicy.isPinyinInputContext(identifier, english = false))
            assertTrue(
                "$identifier 应整串字面上屏",
                LiteralPolicy.shouldCommitLiterallyOnSpace(identifier, english = false, chineseCandidate),
            )
        }
    }

    @Test
    fun `辅助候选不抢空格与默认首位`() {
        assertTrue(
            "简称展开候选不能空格上屏",
            LiteralPolicy.shouldCommitLiterallyOnSpace("zhongg", english = false, auxiliaryCandidate),
        )
        assertTrue(
            "首候选是 ASCII 时保持字面",
            LiteralPolicy.shouldCommitLiterallyOnSpace(
                "nihao",
                english = false,
                chineseCandidate.copy(text = "nihao", commitText = "nihao"),
            ),
        )
    }

    @Test
    fun `主动纠错开启时近键纠错候选可以由空格上屏`() {
        val corrected = chineseCandidate.copy(
            text = "中国",
            commitText = "中国",
            reading = "zhongguo",
            corrected = true,
        )
        // 主动纠错关闭（默认参数）：纠错只是候选，空格保持原文。
        assertTrue(
            LiteralPolicy.shouldCommitLiterallyOnSpace("zhonggup", english = false, corrected),
        )
        // 主动纠错开启：非法整串下纠错词占默认位，空格直接上屏纠错词。
        assertFalse(
            LiteralPolicy.shouldCommitLiterallyOnSpace(
                "zhonggup",
                english = false,
                corrected,
                proactiveCorrection = true,
            ),
        )
        // 英文模式仍然是字面，不受主动纠错影响。
        assertTrue(
            LiteralPolicy.shouldCommitLiterallyOnSpace(
                "zhonggup",
                english = true,
                corrected,
                proactiveCorrection = true,
            ),
        )
    }

    @Test
    fun `字面串里的符号继续累积而不是分段提交`() {
        assertTrue(LiteralPolicy.shouldAccumulateSymbol("www", english = false))
        assertTrue(LiteralPolicy.shouldAccumulateSymbol("v2", english = false))
        assertTrue(LiteralPolicy.shouldAccumulateSymbol("user@", english = false))
        assertTrue(LiteralPolicy.shouldAccumulateSymbol("www.baidu", english = false))
        assertFalse(LiteralPolicy.shouldAccumulateSymbol("nihao", english = false))
        assertFalse(LiteralPolicy.shouldAccumulateSymbol("zhongg", english = false))
        assertFalse(LiteralPolicy.shouldAccumulateSymbol("n", english = false))
        // 英文模式本身就是字面模式。
        assertTrue(LiteralPolicy.shouldCommitLiterallyOnSpace("hello", english = true, null))
    }

    @Test
    fun `字面符号统一还原为半角`() {
        val cases = mapOf(
            "，" to ",",
            "。" to ".",
            "？" to "?",
            "！" to "!",
            "：" to ":",
            "；" to ";",
            "、" to ",",
            "“" to "\"",
            "”" to "\"",
            "‘" to "'",
            "’" to "'",
            "…" to ".",
            "＠" to "@",
            "#" to "#",
            "." to ".",
        )
        for ((raw, expected) in cases) {
            assertEquals("$raw 应还原为 $expected", expected, LiteralPolicy.asciiSymbol(raw))
        }
    }

    @Test
    fun `英文模式不进入任何候选路径`() {
        for (text in listOf("nihao", "zhongg", "www")) {
            assertTrue(LiteralPolicy.shouldCommitLiterallyOnSpace(text, english = true, chineseCandidate))
            assertFalse(LiteralPolicy.isPinyinInputContext(text, english = true))
        }
    }
}
