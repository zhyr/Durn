package com.durn.mobile.ime

/**
 * 数字/符号页与中文逗号的标点映射。
 *
 * 全半角只由「当前输入模式 + 中文标点开关」决定：
 *  - 中文模式且「中文标点」开启 → 全角（，。？！、…）；
 *  - 英文模式或关闭「中文标点」→ 半角（,.?!:;'"() 等）；
 *  - 数字 0–9 始终半角。
 *
 * 布局键帽与上屏文本共用这一份映射，避免出现「键帽全角、上屏半角」或
 * 「切到英文后符号页没跟着变」这类模式与行为脱节的问题。
 * 两种模式每行键数完全一致，切换模式不会改变键宽，长按/滑动命中区域保持稳定。
 */
object PunctuationMap {

    private const val FULL_ROW1 = "-/:;()&@¥%"
    private const val FULL_ROW2 = "，。？！、…'\"~="
    private const val HALF_ROW1 = "-/:;()&@$%"
    private const val HALF_ROW2 = ",.?!'\"+_~="

    private const val SPLIT_LEFT1 = "-/:;("
    private const val SPLIT_FULL_LEFT2 = "，。？！="
    private const val SPLIT_FULL_RIGHT1 = ")&@¥%"
    private const val SPLIT_FULL_RIGHT2 = "、…'\"~"
    private const val SPLIT_HALF_LEFT2 = ",.?!'"
    private const val SPLIT_HALF_RIGHT1 = ")&@$%"
    private const val SPLIT_HALF_RIGHT2 = "\"+_~="

    /** 当前是否输出全角标点。 */
    fun fullWidth(english: Boolean, chinesePunctuation: Boolean): Boolean =
        !english && chinesePunctuation

    /** 整幅数字/符号页的两行符号（每行 10 键 + 右侧 1 格空白）。 */
    fun fullRows(fullWidth: Boolean): List<String> =
        if (fullWidth) listOf(FULL_ROW1, FULL_ROW2) else listOf(HALF_ROW1, HALF_ROW2)

    /** 分栏数字/符号页：index 0 为左半两行、index 1 为右半两行（每行 5 键 + 1 格空白）。 */
    fun splitRows(fullWidth: Boolean): Pair<List<String>, List<String>> =
        if (fullWidth) {
            listOf(SPLIT_LEFT1, SPLIT_FULL_LEFT2) to listOf(SPLIT_FULL_RIGHT1, SPLIT_FULL_RIGHT2)
        } else {
            listOf(SPLIT_LEFT1, SPLIT_HALF_LEFT2) to listOf(SPLIT_HALF_RIGHT1, SPLIT_HALF_RIGHT2)
        }

    /** 分栏字母行里的逗号键（n m 之后）。 */
    fun comma(fullWidth: Boolean): String = if (fullWidth) "，" else ","
}
