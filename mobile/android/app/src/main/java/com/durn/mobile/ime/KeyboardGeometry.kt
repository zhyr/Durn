package com.durn.mobile.ime

/**
 * 键盘几何：把「阶梯错位 + 等宽」的布局约定收敛成纯数据，供 JVM 单测断言，
 * 避免再次出现「键宽不一致 / Z 不在 A、S 中间 / H 不在 Y、U 之间偏 Y」这类只能靠
 * 人眼截图发现的回归。DurnImeService 直接用这里的常量构造 LinearLayout 权重。
 *
 * 坐标均以「一格 = 1.0」为单位；同一容器内每行总权重必须相等，主键 weight=1 才等宽。
 *
 * 整幅总权重取 11.5：10 个字母键 + 退格 1.5 格。退格/功能键比字母键宽是 Gboard、
 * iOS、搜狗、微信输入法的共同比例；字母键仍是等宽且保持标准阶梯错位（第二行 +0.5、
 * 第三行 +1.0），因此 Z 仍落在 A、S 中点。
 *
 * 右侧固定一条功能列：首行退格、二/三行跨行回车（分栏为 1 格宽、整幅为 1.5 格宽）。
 * 字母页 / 符号页 / 中文 / 英文 / 横竖屏都用同一结构，回车位置不随页面与状态变化。
 *
 * 底部功能行同样按 FULL_TOTAL 铺满，空格吃掉剩余权重（主流 40–50% 屏宽），
 * 避免「空格只有键宽 3 倍、回车挤在角落」这种与主流比例不一致的观感与误触。
 */
object KeyboardGeometry {

    /** 分栏：每半每行（含退格）总权重，保证主键宽度 = 半宽/6。 */
    const val SPLIT_TOTAL = 6f

    /** 右半「二/三行」竖列容器与回车的权重比 5:1；容器内每行总权重 = 5。 */
    const val SPLIT_LOWER_TOTAL = 5f
    const val ENTER_WEIGHT = 1f

    // —— 分栏左半（5 字母/行）——
    const val SPLIT_L1_LEAD = 0f    // qwert
    const val SPLIT_L1_TRAIL = 1f
    const val SPLIT_L2_LEAD = 0.5f  // asdfg（右移半格）
    const val SPLIT_L2_TRAIL = 0.5f
    const val SPLIT_L3_LEAD = 1f    // zxcvb（Shift 占左侧一格，Z 落 A、S 中间）
    const val SPLIT_L3_TRAIL = 0f

    // —— 分栏右半首行（5 字母 + 退格一格）——
    const val SPLIT_RT_LEAD = 0f
    const val SPLIT_RT_TRAIL = 1f

    // —— 分栏右半 lowerRows（4 字母/行，容器内总权重 5）——
    const val SPLIT_RL2_LEAD = 0.3f // hjkl：H 落在 Y、U 之间偏 Y
    const val SPLIT_RL2_TRAIL = 0.7f
    const val SPLIT_RL3_LEAD = 0.8f // nm，标点
    const val SPLIT_RL3_TRAIL = 0.2f

    // —— 整幅（手机 / 平板 / 折叠屏展开但未分栏）——
    /** 10 字母 + 退格 1.5 = 11.5，与主流输入法的退格比例一致。 */
    const val FULL_TOTAL = 11.5f
    const val FULL_BACKSPACE = 1.5f

    /**
     * 右侧回车列：与退格同宽、同列，跨二、三行显示。
     *
     * 之前回车在底行、「二、三行右侧 1.5 格」留空白，符号页上那两格空白看起来
     * 像多出来的空键，也让回车位置随页面变化。改成固定的右侧列后：
     *  - 首行退格、二/三行回车围成一个右缘贴齐键盘的功能列（与分栏、九宫格同构）；
     *  - 底行不再重复放回车，权重交给空格，空格宽度与分栏字母页一致。
     */
    const val FULL_ENTER = 1.5f
    /** 二、三行所在竖列宽度（回车列之外）：11.5 - 1.5 = 10 格。 */
    const val FULL_MAIN = 10f
    const val FULL_R2_LEAD = 0.5f   // asdfghjkl
    const val FULL_R2_TRAIL = FULL_MAIN - FULL_R2_LEAD - 9f  // 0.5
    const val FULL_R3_LEAD = 1f     // zxcvbnm（Shift/空白占左一格，Z 落 A、S 中间）
    const val FULL_R3_TRAIL = FULL_MAIN - FULL_R3_LEAD - 7f  // 2.0
    /** 符号行 10 键正好铺满 10 格：末键紧邻回车列，与首行「0 紧邻退格」一致。 */
    const val FULL_SYMBOL_TRAIL = 0f

    // —— 底部功能行（与整幅等宽，空格弹性填充）——
    const val BOTTOM_MODE = 1.3f    // 中 / EN
    const val BOTTOM_LAYOUT = 1.3f  // 123
    const val BOTTOM_T9 = 1.1f      // 9键 / 26键（仅窄屏中文）
    const val BOTTOM_MIC = 1.5f     // 语音
    const val BOTTOM_PASTE = 1.1f   // 粘贴
    const val BOTTOM_UNDO = 1.1f    // 撤销
    const val BOTTOM_MORE = 1.2f    // #+=（符号第二页）
    const val BOTTOM_DEL = 1.2f     // Del（符号页底行）
    const val BOTTOM_DONE = 1.4f    // 完成（符号页返回字母）
    /** 符号页底行空格权重：与字母页同一比例口径。 */
    const val SYMBOL_SPACE = 4.0f
    /** 空格最小权重：低于此值拇指落点会明显变差（主流约 4–5 格）。 */
    const val SPACE_MIN = 4.2f

    /**
     * 底部行空格权重 = 总宽 - 其它功能键；保证整行与字母行等宽对齐、
     * 空格始终是最宽的键（主流比例），且不会因为少了某个切换键而塌缩。
     * 字母态底行固定为「语言 / 123 / 空格 / 语音 / 粘贴 / 撤销」。
     */
    fun bottomSpaceWeight(hasT9Toggle: Boolean): Float =
        (FULL_TOTAL - BOTTOM_MODE - BOTTOM_LAYOUT - BOTTOM_MIC -
            BOTTOM_PASTE - BOTTOM_UNDO -
            (if (hasT9Toggle) BOTTOM_T9 else 0f)).coerceAtLeast(SPACE_MIN)

    // —— 九宫格（折叠外屏 / 窄屏中文）——
    /** 每行 4 等列：3 列九宫格 + 右侧功能列，回车就在这一列的最后一行。 */
    const val T9_COLUMNS = 4
    /** 九宫格格宽；底行 4 个功能键也用同一格宽，整块对齐。 */
    const val T9_UNIT = FULL_TOTAL / 4f
    /** 右侧功能列索引（退格 / 空格 / 回车同列）。 */
    const val T9_FUNCTION_COLUMN = 3

    // —— 单手（右手拇指）可达性：整列向左偏移 ——
    /**
     * 键盘形态。偏移量按屏宽比例计算，不写死像素，因此竖屏 / 横屏 / 折叠屏
     * 与不同 DPI 都能得到一致的手感。
     */
    enum class Form { PORTRAIT_PHONE, LANDSCAPE_PHONE, WIDE }

    /**
     * 左右两侧额外留白（占屏幕宽度比例）。右留白大于左留白，键盘列整体左移：
     * 净位移 = (right - left) / 2 * 屏宽。
     */
    data class SideInsets(val leftRatio: Float, val rightRatio: Float) {
        /** 键盘列中心相对屏幕中心的左移比例（>0 表示左移）。 */
        val netShiftRatio: Float get() = (rightRatio - leftRatio) / 2f
    }

    /**
     * 偏移依据（右手拇指单手输入）：
     *  - 拇指自然扫掠的舒适区在屏幕右下方，右缘键（p / ⌫ / m / ↵）靠近伸展极限，
     *    落点偏左就会按到 n / j 这类邻居；把整列左移约「四分之一个键宽」，
     *    右缘键回到舒适弧内，同时不改变行内错位与键宽关系。
     *  - 竖屏：净 2.0% 屏宽（360dp 屏约 7.2dp，411dp 屏约 8.2dp）。
     *  - 横屏：净 1.5% 屏宽（780dp 屏约 11.7dp；横屏多为双手，偏移更小）。
     *  - 宽屏 / 折叠展开：净 1.0% 屏宽（960dp 屏约 9.6dp；分栏双手输入，只做轻微连续）。
     *  - 左侧固定只加 0.5% 屏宽（约 2dp）：左侧仍是「基础 4dp + 2dp」，不会被挤到
     *    屏幕边缘；右侧承担其余位移，留白约为屏宽的 2.5%–4.5%，不出现大片空白。
     */
    fun formFor(widthDp: Int, smallestWidthDp: Int, landscape: Boolean): Form = when {
        smallestWidthDp >= 600 -> Form.WIDE
        landscape -> Form.LANDSCAPE_PHONE
        else -> Form.PORTRAIT_PHONE
    }

    fun sideInsets(form: Form): SideInsets = when (form) {
        Form.PORTRAIT_PHONE -> SideInsets(leftRatio = 0.005f, rightRatio = 0.045f)
        Form.LANDSCAPE_PHONE -> SideInsets(leftRatio = 0.005f, rightRatio = 0.035f)
        Form.WIDE -> SideInsets(leftRatio = 0.005f, rightRatio = 0.025f)
    }

    /** 左右像素留白（在基础 4dp 之外），由 DurnImeService 直接用于 keyboardHost。 */
    fun sidePaddingPx(widthPx: Int, form: Form): Pair<Int, Int> {
        val insets = sideInsets(form)
        return (widthPx * insets.leftRatio).toInt() to (widthPx * insets.rightRatio).toInt()
    }

    /**
     * 整幅（26 键 / 符号页）某个主键中心的屏幕 x 坐标（像素）。
     * 与运行时布局同一公式：可见宽度 = 屏宽 - 2×基础留白 - 左右偏移留白，
     * 行内按 FULL_TOTAL 归一，因此可以直接和 logcat 的 DurnImeLayout 对照。
     * 只适用于单位权重主键；退格等行尾宽键用 [trailingKeyCenter] 计算重心。
     */
    fun fullKeyCenterPx(
        screenWidthPx: Float,
        density: Float,
        form: Form,
        row: KeyRow,
        index: Int,
        basePadDp: Float = 4f,
    ): Float = fullCenterPx(screenWidthPx, density, form, row.center(index), basePadDp)

    /** 行尾功能键（退格 / 回车等非单位权重键）的中心（单位格）。 */
    fun trailingKeyCenter(row: KeyRow): Float = row.leading + row.keyCount + row.trailing / 2f

    /** 按单位格重心换算屏幕 x 像素（与 [fullKeyCenterPx] 同一套留白公式）。 */
    fun fullCenterPx(
        screenWidthPx: Float,
        density: Float,
        form: Form,
        centerUnits: Float,
        basePadDp: Float = 4f,
    ): Float {
        val (left, right) = sidePaddingPx(screenWidthPx.toInt(), form)
        // 运行时 4dp 基础留白经 dp() 取整为像素，这里保持同一取整口径。
        val base = (basePadDp * density).toInt()
        val hostWidth = screenWidthPx - base * 2 - left - right
        return base + left + hostWidth * centerUnits / FULL_TOTAL
    }

    /** 一行：前导空白权重 + N 个等宽主键 + 尾部空白权重。 */
    data class KeyRow(val name: String, val leading: Float, val keyCount: Int, val trailing: Float) {
        val total: Float get() = leading + keyCount + trailing

        /** 第 i 个主键的中心（单位格）。 */
        fun center(i: Int): Float = leading + i + 0.5f
        val firstCenter: Float get() = center(0)
    }

    // 分栏左半三行（每行总权重应为 SPLIT_TOTAL）。
    fun splitLeftRows(): List<KeyRow> = listOf(
        KeyRow("qwert", SPLIT_L1_LEAD, 5, SPLIT_L1_TRAIL),
        KeyRow("asdfg", SPLIT_L2_LEAD, 5, SPLIT_L2_TRAIL),
        KeyRow("zxcvb", SPLIT_L3_LEAD, 5, SPLIT_L3_TRAIL),
    )

    // 分栏右半首行（含退格占 1 格）。
    fun splitRightTopRow(): KeyRow = KeyRow("yuiop+⌫", SPLIT_RT_LEAD, 5, SPLIT_RT_TRAIL)

    // 分栏右半 lowerRows（容器内每行总权重应为 SPLIT_LOWER_TOTAL）。
    fun splitRightLowerRows(): List<KeyRow> = listOf(
        KeyRow("hjkl", SPLIT_RL2_LEAD, 4, SPLIT_RL2_TRAIL),
        KeyRow("nm，标点", SPLIT_RL3_LEAD, 4, SPLIT_RL3_TRAIL),
    )

    // 整幅三行：首行 10 字母 + 退格 = FULL_TOTAL；二、三行 + 右侧回车列 = FULL_TOTAL。
    fun fullRows(): List<KeyRow> = listOf(
        KeyRow("qwertyuiop+⌫", 0f, 10, FULL_BACKSPACE),
        KeyRow("asdfghjkl", FULL_R2_LEAD, 9, FULL_R2_TRAIL),
        KeyRow("zxcvbnm", FULL_R3_LEAD, 7, FULL_R3_TRAIL),
    )

    // 整幅数字/符号页：数字行 10 键 + 退格 1.5 格；两条符号行 10 键 + 右侧回车列。
    fun fullNumericRows(): List<KeyRow> = listOf(
        KeyRow("1234567890+⌫", 0f, 10, FULL_BACKSPACE),
        KeyRow("符号行1", 0f, 10, FULL_SYMBOL_TRAIL),
        KeyRow("符号行2", 0f, 10, FULL_SYMBOL_TRAIL),
    )

    // 分栏数字/符号页：左半 5 键 + 1 格空白；右半首行退格占第 6 格，
    // 二、三行 5 键 + 右侧回车列（跨两行、1 格宽），与分栏字母页完全同构。
    fun splitNumericRows(): List<KeyRow> = listOf(
        KeyRow("12345", 0f, 5, 1f),
        KeyRow("符号L1", 0f, 5, 1f),
        KeyRow("符号L2", 0f, 5, 1f),
        KeyRow("67890+⌫", 0f, 5, 1f),
        KeyRow("符号R1", 0f, 5, 0f),
        KeyRow("符号R2", 0f, 5, 0f),
    )
}
