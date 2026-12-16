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
