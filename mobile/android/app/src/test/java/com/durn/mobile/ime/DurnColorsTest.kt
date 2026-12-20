package com.durn.mobile.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 移动端语义色与桌面端同源的回归：
 * 基准色不得被改走；双主题正文 / 品牌色 / 状态色在键帽与窗口上必须 >= 4.5:1。
 * 对比度用 WCAG 2.1 相对亮度独立复算，不依赖实现里的常量。
 * 注意：本地单测跑在 Android stub jar 上，`android.graphics.Color.red` 未实现，
 * 因此这里直接按 ARGB 位移取通道，不调用 Color 静态方法。
 */
class DurnColorsTest {

    private fun channel(color: Int, shift: Int): Int = (color shr shift) and 0xFF

    private fun luminance(color: Int): Double {
        fun linear(value: Int): Double {
            val c = value / 255.0
            return if (c <= 0.03928) c / 12.92 else Math.pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(channel(color, 16)) +
            0.7152 * linear(channel(color, 8)) +
            0.0722 * linear(channel(color, 0))
    }

    private fun contrast(a: Int, b: Int): Double {
        val x = luminance(a)
        val y = luminance(b)
        return (maxOf(x, y) + 0.05) / (minOf(x, y) + 0.05)
    }

    @Test
    fun brand_palette_matches_desktop_spec() {
        assertEquals(0xFF165DFF.toInt(), DurnColors.light.brand)
        assertEquals(0xFF10141C.toInt(), DurnColors.dark.window)
        assertEquals(0xFF1A1F2B.toInt(), DurnColors.dark.surface)
        assertEquals(0xFFF7F8FA.toInt(), DurnColors.light.surfaceAlt)
        assertEquals(0xFFF3F3F3.toInt(), DurnColors.light.funcKey)
        // 键盘托盘用产品灰 #F2F2F2；键帽才是白色，否则浅色下键帽与缝隙同色、看不见键。
        assertEquals(0xFFF2F2F2.toInt(), DurnColors.light.window)
        assertEquals(0xFFFFFFFF.toInt(), DurnColors.light.key)
    }

    @Test
    fun key_cap_separates_from_tray_in_both_themes() {
        // 键帽与键盘底必须能看出「一格一格的键」，否则等于没有键面（浅色曾是白键白底）。
        for ((label, palette) in listOf("light" to DurnColors.light, "dark" to DurnColors.dark)) {
            val ratio = contrast(palette.key, palette.window)
            assertTrue("$label 键帽/键盘底 ${"%.2f".format(ratio)}:1 < 1.1:1", ratio >= 1.1)
        }
    }

    @Test
    fun pressed_state_differs_without_shouting() {
        // 按下与静息必须可区分（>= 1.10:1），但不能变成另一块色板（<= 1.5:1）；
        // 主键与功能键各自判定，保证每个键位的按压反馈强度一致。
        for ((label, palette) in listOf("light" to DurnColors.light, "dark" to DurnColors.dark)) {
            for ((name, pair) in listOf(
                "主键" to (palette.key to palette.keyPressed),
                "功能键" to (palette.funcKey to palette.funcKeyPressed),
                "中文态键" to (palette.chineseKey to palette.chineseKeyPressed),
            )) {
                val ratio = contrast(pair.first, pair.second)
                assertTrue(
                    "$label/$name 按下/静息 ${"%.2f".format(ratio)}:1 不在 1.10–1.50",
                    ratio in 1.10..1.50,
                )
            }
        }
    }

    @Test
    fun chinese_mode_keys_stand_out_and_stay_readable() {
        for ((label, palette) in listOf("light" to DurnColors.light, "dark" to DurnColors.dark)) {
            val colors = DurnColors.keyColors(palette, function = false, chineseActive = true)
            // 非文本：中文态键底与普通键底 >= 3:1，用户一眼能分辨哪两个键是「中文输入」。
            val fillRatio = contrast(colors.fill, palette.key)
            assertTrue("$label 中文态键底 ${"%.2f".format(fillRatio)}:1 < 3:1", fillRatio >= 3.0)
            // 文本：键帽文字在中文态键底上仍 >= 4.5:1。
            val glyphRatio = contrast(colors.glyph, colors.fill)
            assertTrue("$label 中文态键字 ${"%.2f".format(glyphRatio)}:1 < 4.5:1", glyphRatio >= 4.5)
        }
    }

    @Test
    fun key_states_are_distinct_for_every_key_kind() {
        // 三档（普通 / 功能 / 中文态）不能落到同一个色值，否则键位语义会互相冒充。
        for ((label, palette) in listOf("light" to DurnColors.light, "dark" to DurnColors.dark)) {
            val normal = DurnColors.keyColors(palette, function = false, chineseActive = false)
            val function = DurnColors.keyColors(palette, function = true, chineseActive = false)
            val chinese = DurnColors.keyColors(palette, function = false, chineseActive = true)
            assertTrue("$label 普通键与功能键同色", normal.fill != function.fill)
            assertTrue("$label 普通键与中文态键同色", normal.fill != chinese.fill)
            assertTrue("$label 中文态键未覆盖功能键样式", chinese.fill != function.fill)
        }
    }

    @Test
    fun text_tokens_clear_4_5_on_text_surfaces() {
        // 语义文字只会落在键帽 / 窗口 / 卡片上；功能键（#F3F3F3）只承载键帽字形，
        // 由下面的键帽字形断言单独覆盖，不把两种用途混为一谈。
        for ((label, palette) in listOf("light" to DurnColors.light, "dark" to DurnColors.dark)) {
            for (background in listOf(palette.key, palette.window, palette.surface)) {
                for ((name, foreground) in listOf(
                    "text" to palette.text,
                    "textSecondary" to palette.textSecondary,
                    "textTertiary" to palette.textTertiary,
                    "brand" to palette.brand,
                    "tealText" to palette.tealText,
                    "warning" to palette.warning,
                    "recording" to palette.recording,
                    "success" to palette.success,
                )) {
                    val ratio = contrast(foreground, background)
                    assertTrue(
                        "$label/$name 对比度 ${"%.2f".format(ratio)}:1 < 4.5:1",
                        ratio >= 4.5,
                    )
                }
            }
        }
    }

    @Test
    fun function_key_glyphs_stay_readable() {
        for ((label, palette) in listOf("light" to DurnColors.light, "dark" to DurnColors.dark)) {
            val ratio = contrast(palette.text, palette.funcKey)
            assertTrue("$label 功能键字形 ${"%.2f".format(ratio)}:1 < 4.5:1", ratio >= 4.5)
        }
    }

    @Test
    fun first_candidate_background_keeps_text_readable() {
        for ((label, palette) in listOf("light" to DurnColors.light, "dark" to DurnColors.dark)) {
            val ratio = contrast(palette.text, palette.brandSubtle)
            assertTrue("$label 首候选底上的正文 ${"%.2f".format(ratio)}:1 < 4.5:1", ratio >= 4.5)
        }
    }
}
