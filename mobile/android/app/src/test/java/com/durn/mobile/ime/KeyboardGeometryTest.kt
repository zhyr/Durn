package com.durn.mobile.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 键盘几何回归：把「等宽 + 阶梯错位」固化为可执行断言，拦截曾经靠人眼才发现的回归：
 *  - 同一容器各行总权重相等（否则主键宽度不一致）
 *  - Z 落在 A、S 正中间
 *  - H 落在 Y、U 之间且偏 Y 一侧
 *  - N 落在 H、J 之间
 *  - 底部功能行与字母行等宽，空格占比落在主流区间（不是被挤窄的小键）
 */
class KeyboardGeometryTest {

    private val eps = 1e-4f

    @Test
    fun split_left_rows_are_equal_width_and_standard_stagger() {
        val rows = KeyboardGeometry.splitLeftRows()
        for (r in rows) {
            assertEquals("${r.name} 行总权重应等于分栏单元，保证主键等宽",
                KeyboardGeometry.SPLIT_TOTAL, r.total, eps)
        }
        // Z（zxcvb 首键）严格落在 A、S 之间。
        val a = rows[1].center(0) // asdfg 的 a
        val s = rows[1].center(1) // asdfg 的 s
        val z = rows[2].center(0) // zxcvb 的 z
        assertTrue("Z($z) 应在 A($a) 与 S($s) 之间", a < z && z < s)
    }

    @Test
    fun split_right_rows_equal_width_and_h_between_y_u_leaning_y() {
        val top = KeyboardGeometry.splitRightTopRow()
        assertEquals(KeyboardGeometry.SPLIT_TOTAL, top.total, eps)

        val lower = KeyboardGeometry.splitRightLowerRows()
        for (r in lower) {
            assertEquals("${r.name} 行总权重应等于 SPLIT_LOWER_TOTAL",
                KeyboardGeometry.SPLIT_LOWER_TOTAL, r.total, eps)
        }
        // 右半含回车后与左半等宽：lowerRows + 回车 = 分栏总单元。
        assertEquals("lowerRows : 回车 = 5 : 1 才能与左半等宽",
            KeyboardGeometry.SPLIT_TOTAL,
            KeyboardGeometry.SPLIT_LOWER_TOTAL + KeyboardGeometry.ENTER_WEIGHT, eps)

        // H 落在 Y、U 之间，且偏 Y（到 Y 的距离 < 到 U 的距离）。
        val y = top.center(0)
        val u = top.center(1)
        val h = lower[0].center(0)
        assertTrue("H($h) 应在 Y($y) 与 U($u) 之间", y < h && h < u)
        assertTrue("H 应偏 Y 一侧：|H-Y| < |U-H|", (h - y) < (u - h))

        // N 落在 H、J 之间。
        val j = lower[0].center(1)
        val n = lower[1].center(0)
        assertTrue("N($n) 应在 H($h) 与 J($j) 之间", h < n && n < j)
    }

    @Test
    fun full_layout_rows_equal_width_and_z_between_a_s() {
        val rows = KeyboardGeometry.fullRows()
        for (r in rows) {
            assertEquals("${r.name} 行总权重应等于 FULL_TOTAL，保证主键等宽",
                KeyboardGeometry.FULL_TOTAL, r.total, eps)
        }
        val a = rows[1].center(0)
        val s = rows[1].center(1)
        val z = rows[2].center(0)
        assertTrue("Z($z) 应在 A($a) 与 S($s) 之间", a < z && z < s)
    }

    @Test
    fun full_backspace_is_wider_than_letter_like_mainstream() {
        // Gboard / iOS / 搜狗 / 微信的退格约为 1.3–1.5 个字母宽；Durn 取 1.5。
        assertTrue(
            "退格权重应明显大于字母键",
            KeyboardGeometry.FULL_BACKSPACE >= 1.4f,
        )
        assertEquals(
            "首行 = 10 字母 + 退格",
            KeyboardGeometry.FULL_TOTAL,
            10f + KeyboardGeometry.FULL_BACKSPACE,
            eps,
        )
    }

    @Test
    fun numeric_and_symbol_rows_have_same_key_width_as_letters() {
        // 整幅：数字 10 键 + 退格、两条符号行 10 键 + 右侧空白，必须与字母行同宽。
        for (r in KeyboardGeometry.fullNumericRows()) {
            assertEquals("${r.name} 行总权重应等于 FULL_TOTAL（长按/滑动命中宽度一致）",
                KeyboardGeometry.FULL_TOTAL, r.total, eps)
        }
        // 分栏：每半 5 键 + 1 格空白，必须与字母行同为 6 格。
        for (r in KeyboardGeometry.splitNumericRows()) {
            assertEquals("${r.name} 行总权重应等于 SPLIT_TOTAL（长按/滑动命中宽度一致）",
                KeyboardGeometry.SPLIT_TOTAL, r.total, eps)
        }
    }

    @Test
    fun bottom_row_fills_width_and_space_is_the_widest_key() {
        // 四种组合：中文窄屏（9键切换开/关）× 是否带回车（分栏时回车在字母区）。
        for (hasT9 in listOf(true, false)) {
            for (hasEnter in listOf(true, false)) {
                val space = KeyboardGeometry.bottomSpaceWeight(hasT9, hasEnter)
                val total = space + KeyboardGeometry.BOTTOM_MODE + KeyboardGeometry.BOTTOM_LAYOUT +
                    KeyboardGeometry.BOTTOM_MIC +
                    (if (hasT9) KeyboardGeometry.BOTTOM_T9 else 0f) +
                    (if (hasEnter) KeyboardGeometry.BOTTOM_ENTER else 0f)
                assertEquals(
                    "底部行（hasT9=$hasT9, hasEnter=$hasEnter）应与字母行等宽",
                    KeyboardGeometry.FULL_TOTAL,
                    total,
                    eps,
                )
                assertTrue("空格不能小于最小权重", space >= KeyboardGeometry.SPACE_MIN)
                val ratio = space / KeyboardGeometry.FULL_TOTAL
                assertTrue(
                    "空格占比 $ratio 应落在主流区间 0.36–0.68",
                    ratio in 0.36f..0.68f,
                )
            }
        }
    }
}
