package com.durn.mobile.ime

/**
 * 键盘几何：把「阶梯错位 + 等宽」的布局约定收敛成纯数据，供 JVM 单测断言，
 * 避免再次出现「键宽不一致 / Z 不在 A、S 中间 / H 不在 Y、U 之间偏 Y」这类只能靠
 * 人眼截图发现的回归。DurnImeService 直接用这里的常量构造 LinearLayout 权重。
 *
 * 坐标均以「一格 = 1.0」为单位；同一容器内每行总权重必须相等，主键 weight=1 才等宽。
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
    const val SPLIT_L3_LEAD = 1f    // zxcvb（品牌/Shift 占左侧一格，Z 落 A、S 中间）
    const val SPLIT_L3_TRAIL = 0f

    // —— 分栏右半首行（5 字母 + 退格一格）——
    const val SPLIT_RT_LEAD = 0f
    const val SPLIT_RT_TRAIL = 1f

    // —— 分栏右半 lowerRows（4 字母/行，容器内总权重 5）——
    const val SPLIT_RL2_LEAD = 0.3f // hjkl：H 落在 Y、U 之间偏 Y
    const val SPLIT_RL2_TRAIL = 0.7f
    const val SPLIT_RL3_LEAD = 0.8f // nm，标点
    const val SPLIT_RL3_TRAIL = 0.2f

    // —— 整幅（宽屏）——
    const val FULL_TOTAL = 11f
    const val FULL_R2_LEAD = 0.5f   // asdfghjkl
    const val FULL_R2_TRAIL = 1.5f
    const val FULL_R3_LEAD = 1f     // zxcvbnm（品牌/Shift 占左侧一格）
    const val FULL_R3_TRAIL = 3f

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

    // 整幅三行（每行总权重应为 FULL_TOTAL）。
    fun fullRows(): List<KeyRow> = listOf(
        KeyRow("qwertyuiop+⌫", 0f, 10, 1f),
        KeyRow("asdfghjkl", FULL_R2_LEAD, 9, FULL_R2_TRAIL),
        KeyRow("zxcvbnm", FULL_R3_LEAD, 7, FULL_R3_TRAIL),
    )

    // 整幅数字/符号页：数字行 10 键 + 退格 1 格；两条符号行各 10 键 + 右侧 1 格空白。
    fun fullNumericRows(): List<KeyRow> = listOf(
        KeyRow("1234567890+⌫", 0f, 10, 1f),
        KeyRow("符号行1", 0f, 10, 1f),
        KeyRow("符号行2", 0f, 10, 1f),
    )

    // 分栏数字/符号页：左右各 5 键 + 1 格空白；右半首行的空白由退格占据。
    fun splitNumericRows(): List<KeyRow> = listOf(
        KeyRow("12345", 0f, 5, 1f),
        KeyRow("符号L1", 0f, 5, 1f),
        KeyRow("符号L2", 0f, 5, 1f),
        KeyRow("67890+⌫", 0f, 5, 1f),
        KeyRow("符号R1", 0f, 5, 1f),
        KeyRow("符号R2", 0f, 5, 1f),
    )
}
