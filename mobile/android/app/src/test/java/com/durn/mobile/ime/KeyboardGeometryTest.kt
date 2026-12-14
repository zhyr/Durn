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
        // 首行 = 10 字母 + 退格；二、三行与右侧回车列合起来才是整幅宽度。
        assertEquals("${rows[0].name} 行总权重应等于 FULL_TOTAL",
            KeyboardGeometry.FULL_TOTAL, rows[0].total, eps)
        for (r in rows.drop(1)) {
            assertEquals("${r.name} + 回车列应等于 FULL_TOTAL，保证主键等宽",
                KeyboardGeometry.FULL_TOTAL, r.total + KeyboardGeometry.FULL_ENTER, eps)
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
        // 整幅：数字行 10 键 + 退格；两条符号行 10 键 + 右侧回车列，主键宽度与字母行一致。
        val full = KeyboardGeometry.fullNumericRows()
        assertEquals(KeyboardGeometry.FULL_TOTAL, full[0].total, eps)
        for (r in full.drop(1)) {
            assertEquals("${r.name} + 回车列应等于 FULL_TOTAL（长按/滑动命中宽度一致）",
                KeyboardGeometry.FULL_TOTAL, r.total + KeyboardGeometry.FULL_ENTER, eps)
        }
        // 分栏：左半 5 键 + 1 格空白 = 6；右半符号行 5 键 + 回车列 = 6。
        val split = KeyboardGeometry.splitNumericRows()
        for (r in split.take(4)) {
            assertEquals("${r.name} 行总权重应等于 SPLIT_TOTAL（长按/滑动命中宽度一致）",
                KeyboardGeometry.SPLIT_TOTAL, r.total, eps)
        }
        for (r in split.drop(4)) {
            assertEquals("${r.name} + 回车列应等于 SPLIT_TOTAL",
                KeyboardGeometry.SPLIT_TOTAL, r.total + KeyboardGeometry.ENTER_WEIGHT, eps)
        }
    }

    /**
     * 回车位置一致性：任何页面/模式/尺寸下，回车都在「首行退格的正下方」那一列，
     * 与退格同列贴齐键盘右缘，且不出现多余的空白键位。
     */
    @Test
    fun enter_key_sits_in_the_right_column_in_every_state() {
        // 整幅：回车与退格同宽同列，右缘都贴齐键盘右缘。
        assertEquals("整幅回车宽度应与退格一致（同一列）",
            KeyboardGeometry.FULL_BACKSPACE, KeyboardGeometry.FULL_ENTER, eps)
        assertEquals("回车列右侧不应再有空白",
            KeyboardGeometry.FULL_TOTAL, KeyboardGeometry.FULL_MAIN + KeyboardGeometry.FULL_ENTER, eps)
        // 字母页与符号页同样式：二、三行 + 回车 = 整幅宽度（符号行末键紧邻回车列，无空键位）。
        for (r in KeyboardGeometry.fullRows().drop(1) + KeyboardGeometry.fullNumericRows().drop(1)) {
            assertEquals("${r.name} 右侧不应留空键位（回车列应贴住末键）",
                0f, KeyboardGeometry.FULL_TOTAL - (r.total + KeyboardGeometry.FULL_ENTER), eps)
            assertEquals("${r.name} 回车列左缘应与整幅主键区右缘对齐",
                KeyboardGeometry.FULL_MAIN, r.total, eps)
        }
        // 分栏：回车 1 格，与字母页 lowerRows(5) + 回车(1) = 6 完全一致。
        assertEquals("分栏回车应与字母键同宽", 1f, KeyboardGeometry.ENTER_WEIGHT, eps)
        assertEquals("分栏回车列右侧不应再有空白",
            KeyboardGeometry.SPLIT_TOTAL,
            KeyboardGeometry.SPLIT_LOWER_TOTAL + KeyboardGeometry.ENTER_WEIGHT, eps)
        for (r in KeyboardGeometry.splitNumericRows().drop(4)) {
            assertEquals("${r.name} 应与分栏字母页 lowerRows 同宽（回车列占第 6 格）",
                KeyboardGeometry.SPLIT_LOWER_TOTAL, r.total, eps)
        }
    }

    @Test
    fun t9_grid_keeps_function_column_on_the_right() {
        // 九宫格：3 列数字 + 右侧功能列（退格 / 空格 / 回车），回车在该列最后一行。
        assertEquals("底行 4 个功能键应与九宫格列同宽",
            KeyboardGeometry.FULL_TOTAL,
            KeyboardGeometry.T9_UNIT * KeyboardGeometry.T9_COLUMNS,
            eps)
        assertEquals("右侧功能列必须是最后一列（退格/空格/回车同列）",
            KeyboardGeometry.T9_COLUMNS - 1, KeyboardGeometry.T9_FUNCTION_COLUMN)
    }

    @Test
    fun bottom_row_fills_width_and_space_is_the_widest_key() {
        // 两种底行（窄屏中文带 9键 切换 / 其它不带）：回车在右侧列，不占底行权重。
        for (hasT9 in listOf(true, false)) {
            val space = KeyboardGeometry.bottomSpaceWeight(hasT9)
            val total = space + KeyboardGeometry.BOTTOM_MODE + KeyboardGeometry.BOTTOM_LAYOUT +
                KeyboardGeometry.BOTTOM_MIC +
                (if (hasT9) KeyboardGeometry.BOTTOM_T9 else 0f)
            assertEquals(
                "底部行（hasT9=$hasT9）应与字母行等宽",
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
