package com.durn.mobile.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 标点全半角映射回归：中文全角 / 英文半角 / 中文标点开关关闭半角，
 * 并锁定两种模式符号页每行键数一致（切换模式不改变键宽）。
 */
class PunctuationMapTest {

    @Test
    fun full_width_only_for_chinese_mode_with_setting_on() {
        assertTrue(PunctuationMap.fullWidth(english = false, chinesePunctuation = true))
        assertFalse(PunctuationMap.fullWidth(english = false, chinesePunctuation = false))
        assertFalse(PunctuationMap.fullWidth(english = true, chinesePunctuation = true))
        assertFalse(PunctuationMap.fullWidth(english = true, chinesePunctuation = false))
    }

    @Test
    fun english_symbol_rows_are_ascii_half_width() {
        val rows = PunctuationMap.fullRows(fullWidth = false)
        assertEquals(2, rows.size)
        for (row in rows) assertEquals("英文符号行键数应为 10", 10, row.length)
        val all = rows.joinToString("")
        for (expected in listOf(',', '.', '?', '!', ':', ';', '\'', '"', '(', ')')) {
            assertTrue("英文符号页缺少半角 $expected：$all", all.contains(expected))
        }
        for (fullWidth in listOf('，', '。', '？', '！', '、', '…', '¥')) {
            assertFalse("英文符号页不应出现全角 $fullWidth：$all", all.contains(fullWidth))
        }
    }

    @Test
    fun chinese_symbol_rows_use_full_width_punctuation() {
        val rows = PunctuationMap.fullRows(fullWidth = true)
        for (row in rows) assertEquals("中文符号行键数应与英文一致", 10, row.length)
        val all = rows.joinToString("")
        for (expected in listOf('，', '。', '？', '！', '、', '…')) {
            assertTrue("中文符号页缺少全角 $expected：$all", all.contains(expected))
        }
    }

    @Test
    fun split_symbol_rows_have_same_width_in_both_modes() {
        val full = PunctuationMap.splitRows(fullWidth = true)
        val half = PunctuationMap.splitRows(fullWidth = false)
        for (side in listOf(full.first, full.second, half.first, half.second)) {
            assertEquals("每半应有两行", 2, side.size)
            for (row in side) assertEquals("分栏每行固定 5 键，保证键宽一致", 5, row.length)
        }
        assertEquals(",", PunctuationMap.comma(fullWidth = false))
        assertEquals("，", PunctuationMap.comma(fullWidth = true))
    }
}
