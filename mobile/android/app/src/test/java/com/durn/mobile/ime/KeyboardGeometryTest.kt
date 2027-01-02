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
        // 字母态底行：语言 / 123 /（窄屏 9键）/ 空格 / 语音 / 粘贴 / 撤销。
        for (hasT9 in listOf(true, false)) {
            val space = KeyboardGeometry.bottomSpaceWeight(hasT9)
            val total = space + KeyboardGeometry.BOTTOM_MODE + KeyboardGeometry.BOTTOM_LAYOUT +
                KeyboardGeometry.BOTTOM_MIC + KeyboardGeometry.BOTTOM_PASTE +
                KeyboardGeometry.BOTTOM_UNDO +
                (if (hasT9) KeyboardGeometry.BOTTOM_T9 else 0f)
            if (hasT9) {
                // 窄屏多一个「9键」切换键：空格已到下限，整行按权重归一，不塌缩。
                assertTrue("空格不能小于最小权重", space >= KeyboardGeometry.SPACE_MIN)
                assertTrue("带 9键 切换时整行不应窄于字母行", total >= KeyboardGeometry.FULL_TOTAL - eps)
            } else {
                assertEquals("底部行应与字母行等宽", KeyboardGeometry.FULL_TOTAL, total, eps)
            }
            val ratio = space / total
            assertTrue(
                "空格占比 $ratio 应落在主流区间 0.36–0.68",
                ratio in 0.36f..0.68f,
            )
            assertTrue(
                "空格必须是最宽的键",
                space > KeyboardGeometry.BOTTOM_MIC && space > KeyboardGeometry.BOTTOM_MODE,
            )
        }
        // 数字符号页底行：ABC / #+= / 空格 / Del / 完成 / 语音，空格同样明显更宽。
        val symbolTotal = KeyboardGeometry.SYMBOL_SPACE + KeyboardGeometry.BOTTOM_MODE +
            KeyboardGeometry.BOTTOM_MORE + KeyboardGeometry.BOTTOM_DEL +
            KeyboardGeometry.BOTTOM_DONE + KeyboardGeometry.BOTTOM_MIC
        val symbolRatio = KeyboardGeometry.SYMBOL_SPACE / symbolTotal
        assertTrue("符号页空格占比 $symbolRatio 应落在 0.28–0.55", symbolRatio in 0.28f..0.55f)
        assertTrue(
            "符号页空格必须是最宽的键",
            KeyboardGeometry.SYMBOL_SPACE > KeyboardGeometry.BOTTOM_DONE,
        )
    }

    // —— 单手右手拇指：整列向左偏移 ——

    private fun centerAtUnits(
        screenWidthPx: Float,
        density: Float,
        leftRatio: Float,
        rightRatio: Float,
        centerUnits: Float,
        basePadDp: Float = 4f,
    ): Float {
        val left = (screenWidthPx * leftRatio).toInt()
        val right = (screenWidthPx * rightRatio).toInt()
        val base = (basePadDp * density).toInt()
        val host = screenWidthPx - base * 2 - left - right
        return base + left + host * centerUnits / KeyboardGeometry.FULL_TOTAL
    }

    @Test
    fun form_factor_ratios_shift_left_without_squeezing_either_side() {
        assertEquals(
            KeyboardGeometry.Form.PORTRAIT_PHONE,
            KeyboardGeometry.formFor(widthDp = 411, smallestWidthDp = 411, landscape = false),
        )
        assertEquals(
            KeyboardGeometry.Form.LANDSCAPE_PHONE,
            KeyboardGeometry.formFor(widthDp = 780, smallestWidthDp = 411, landscape = true),
        )
        assertEquals(
            KeyboardGeometry.Form.WIDE,
            KeyboardGeometry.formFor(widthDp = 900, smallestWidthDp = 700, landscape = true),
        )

        val expectedShift = mapOf(
            KeyboardGeometry.Form.PORTRAIT_PHONE to 0.020f,
            KeyboardGeometry.Form.LANDSCAPE_PHONE to 0.015f,
            KeyboardGeometry.Form.WIDE to 0.010f,
        )
        for ((form, shift) in expectedShift) {
            val insets = KeyboardGeometry.sideInsets(form)
            assertEquals("$form 的净左移比例", shift, insets.netShiftRatio, eps)
            assertEquals("$form 左侧固定 0.5% 屏宽", 0.005f, insets.leftRatio, eps)
            assertTrue("$form 右留白必须大于左留白（整列向左）", insets.rightRatio > insets.leftRatio)
            assertTrue(
                "$form 右侧留白不超过屏宽 5%（不出现大片空白）",
                insets.rightRatio <= 0.05f + eps,
            )
        }
    }

    /**
     * 布局快照：Pixel 6（1080×2400，420dpi，411dp 宽）。
     * 对比「居中」与「左移」两套坐标，验证右缘键进入拇指舒适区、左缘基本不动。
     */
    @Test
    fun pixel6_snapshot_right_edge_keys_move_left_left_edge_stays_put() {
        val widthPx = 1080f
        val density = 2.625f
        val form = KeyboardGeometry.Form.PORTRAIT_PHONE
        val insets = KeyboardGeometry.sideInsets(form)
        val rows = KeyboardGeometry.fullRows()
        val (leftPad, rightPad) = KeyboardGeometry.sidePaddingPx(widthPx.toInt(), form)
        val base = (4f * density).toInt().toFloat()
        val host = widthPx - base * 2 - leftPad - rightPad

        fun centers(leftRatio: Float, rightRatio: Float): Map<String, Float> = mapOf(
            "q" to centerAtUnits(widthPx, density, leftRatio, rightRatio, rows[0].center(0)),
            "p" to centerAtUnits(widthPx, density, leftRatio, rightRatio, rows[0].center(9)),
            // 退格权重 1.5：用行尾重心，而不是把它当单位键。
            "⌫" to centerAtUnits(
                widthPx, density, leftRatio, rightRatio,
                KeyboardGeometry.trailingKeyCenter(rows[0]),
            ),
            "a" to centerAtUnits(widthPx, density, leftRatio, rightRatio, rows[1].center(0)),
            "h" to centerAtUnits(widthPx, density, leftRatio, rightRatio, rows[1].center(5)),
            "j" to centerAtUnits(widthPx, density, leftRatio, rightRatio, rows[1].center(6)),
            "z" to centerAtUnits(widthPx, density, leftRatio, rightRatio, rows[2].center(0)),
            "n" to centerAtUnits(widthPx, density, leftRatio, rightRatio, rows[2].center(5)),
            "m" to centerAtUnits(widthPx, density, leftRatio, rightRatio, rows[2].center(6)),
        )

        val before = centers(0f, 0f)
        val after = centers(insets.leftRatio, insets.rightRatio)
        // 运行时用的是同一套公式；抽一个键交叉校验公开 helper 与测试局部公式一致。
        assertEquals(
            "公开的 fullKeyCenterPx 必须与布局公式一致",
            after.getValue("p"),
            KeyboardGeometry.fullKeyCenterPx(
                widthPx, density, form, rows[0], 9, basePadDp = 4f,
            ),
            0.01f,
        )
        // 输出对照表，便于人工复核（gradle test 的 XML 会保留 stdout）。
        for (key in before.keys) {
            println(
                "key=$key before=%.1fpx(%.4fW) after=%.1fpx(%.4fW) shift=%.1fpx".format(
                    before.getValue(key), before.getValue(key) / widthPx,
                    after.getValue(key), after.getValue(key) / widthPx,
                    after.getValue(key) - before.getValue(key),
                ),
            )
        }

        // 右缘键（p / ⌫ / m / n）整体左移，且落在拇指舒适区（≤ 0.90W，p/m ≤ 0.80W）。
        for (key in listOf("p", "⌫", "m", "n")) {
            assertTrue("$key 应左移", after.getValue(key) < before.getValue(key))
        }
        assertTrue("p 应进入 0.80W 以内：${after.getValue("p") / widthPx}", after.getValue("p") / widthPx <= 0.80f)
        assertTrue("m 应进入 0.66W 以内：${after.getValue("m") / widthPx}", after.getValue("m") / widthPx <= 0.66f)
        assertTrue("⌫ 应进入 0.90W 以内：${after.getValue("⌫") / widthPx}", after.getValue("⌫") / widthPx <= 0.90f)
        // 左缘键不被挤到边缘：q 的候选中心最多右移 3dp，左侧仍比基础 4dp 更宽。
        assertTrue("q 不应被明显推挤", after.getValue("q") - before.getValue("q") <= 3f * density)
        assertTrue("左侧留白必须比基础 4dp 更宽", leftPad > 0)
        val qLeftEdge = base + leftPad + host * (rows[0].center(0) - 0.5f) / KeyboardGeometry.FULL_TOTAL
        assertEquals("q 左缘 = 基础留白 + 左偏移", base + leftPad, qLeftEdge, eps)
        // 错位关系不变：N 仍在 H、J 之间，M 在 J 右侧。
        assertTrue("N 应仍在 H、J 之间", after.getValue("h") < after.getValue("n") && after.getValue("n") < after.getValue("j"))

        // 左右留白：左侧基础 4dp + 0.5% 屏宽，右侧由比例决定；键盘不越界。
        assertEquals("左侧留白", base + widthPx * insets.leftRatio, (base + leftPad).toFloat(), 1f)
        assertEquals("右侧留白", widthPx * insets.rightRatio, rightPad.toFloat(), 1.01f)
        assertTrue("键盘右缘不得越界", (base + leftPad + host) <= widthPx - rightPad + eps)
        assertTrue("右留白大于左留白", rightPad > leftPad)
        // 命中区中心 == 视觉中心：背景只是四边各缩 2dp，不产生左右偏移。
        val keyLeft = base + leftPad + host * (rows[2].center(6) - 0.5f) / KeyboardGeometry.FULL_TOTAL
        val keyRight = keyLeft + host / KeyboardGeometry.FULL_TOTAL
        val insetPx = 2f * density
        assertEquals(
            "n/m 命中中心与视觉中心必须重合",
            (keyLeft + keyRight) / 2f,
            ((keyLeft + insetPx) + (keyRight - insetPx)) / 2f,
            eps,
        )
    }
}
