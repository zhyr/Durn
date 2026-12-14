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

    /** 常驻键 + 同键长按，能输入的全部符号。 */
    private fun reachable(fullWidth: Boolean): Set<String> {
        val rows = PunctuationMap.fullRows(fullWidth)
        return rows.flatMap { row ->
            row.map { it.toString() } + row.flatMap { PunctuationMap.longPressOptions(it.toString()) }
        }.toSet()
    }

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
        for (expected in listOf('，', '。', '？', '！', '：', '、')) {
            assertTrue("中文符号页缺少全角 $expected：$all", all.contains(expected))
        }
    }

    @Test
    fun hash_key_is_resident_in_both_modes() {
        for (fullWidth in listOf(true, false)) {
            val rows = PunctuationMap.fullRows(fullWidth)
            assertEquals("`#` 应固定在符号页首格（fullWidth=$fullWidth）", '#', rows[0][0])
        }
    }

    @Test
    fun arithmetic_symbols_are_adjacent_in_one_run() {
        for (fullWidth in listOf(true, false)) {
            val row = PunctuationMap.fullRows(fullWidth)[0]
            val start = row.indexOf('+')
            assertTrue("符号页缺少 `+`（fullWidth=$fullWidth）：$row", start >= 0)
            assertEquals("`+ - * /` 必须连续相邻：$row", "+-*/", row.substring(start, start + 4))
            assertEquals("`=` 应紧随运算块：$row", '=', row[start + 4])
        }
    }

    @Test
    fun mainstream_symbols_are_all_reachable() {
        // 用户点名的常用符号：常驻或同键长按，二者必居其一。
        val demanded = listOf(
            "#", "@", "&", "*", "(", ")", "-", "_", "+", "=", "/", "\\",
            "%", "~", "^", "\"", "'", "<", ">", "[", "]", "{", "}", "|", "$",
        )
        for (fullWidth in listOf(true, false)) {
            val set = reachable(fullWidth)
            for (symbol in demanded) {
                assertTrue("符号页无法输入 $symbol（fullWidth=$fullWidth）", set.contains(symbol))
            }
        }
    }

    @Test
    fun chinese_only_symbols_are_reachable() {
        val full = reachable(fullWidth = true)
        for (expected in listOf("，", "。", "？", "！", "：", "；", "、", "…")) {
            assertTrue("中文符号页无法输入 $expected", full.contains(expected))
        }
        val half = reachable(fullWidth = false)
        for (expected in listOf("，", "。", "、", "…")) {
            assertTrue("半角符号页无法输入 $expected（长按应给出全角）", half.contains(expected))
        }
    }

    @Test
    fun no_duplicate_symbol_within_a_row() {
        for (fullWidth in listOf(true, false)) {
            for (row in PunctuationMap.fullRows(fullWidth)) {
                assertEquals("同一行不应出现重复键：$row", row.length, row.toSet().size)
            }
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
        // 分栏只是把整幅两行对半拆开，符号集合必须与整幅完全一致。
        for (fullWidth in listOf(true, false)) {
            val (left, right) = PunctuationMap.splitRows(fullWidth)
            assertEquals(PunctuationMap.fullRows(fullWidth), left.zip(right).map { it.first + it.second })
        }
        assertEquals(",", PunctuationMap.comma(fullWidth = false))
        assertEquals("，", PunctuationMap.comma(fullWidth = true))
    }
}
