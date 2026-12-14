package com.durn.mobile.ime

/**
 * 数字/符号页与中文逗号的标点映射。
 *
 * 全半角只由「当前输入模式 + 中文标点开关」决定：
 *  - 中文模式且「中文标点」开启 → 全角（，。？！：、）；
 *  - 英文模式或关闭「中文标点」→ 半角（,.?!:;'"() 等）；
 *  - 数字 0–9 始终半角。
 *
 * 布局键帽与上屏文本共用这一份映射，避免出现「键帽全角、上屏半角」或
 * 「切到英文后符号页没跟着变」这类模式与行为脱节的问题。
 * 两种模式每行键数完全一致、同格位语义一一对应，切换模式不改变键宽与位置。
 *
 * 符号集对照 Gboard（?123 首屏）、iOS 数字符号页、搜狗/微信常驻符号：
 *  - 第一行：`# @ 货币 % &` + 运算块 `+ - * / =`（运算块四个符号严格相邻，`=` 紧随其后）；
 *  - 第二行：标点组 `，。？！：、`（半角 `,.?!:;`）+ 括号 `（）` + 引号 `"'`；
 *  - `_ ~ \ ^ [ ] { } < > |` 等次高频符号由「同键长按」给出，不新增页面层级。
 */
object PunctuationMap {

    /** 分栏时每半每行键数（整幅每行 10 键对半分）。 */
    private const val SPLIT_KEYS = 5

    // 整幅符号页两行（每行 10 键 + 右侧 1 格空白）。两组键位位置一一对应：
    // 只有货币与中文标点按模式换字形，键的位置不变，切换中英不会改变肌肉记忆。
    private const val ROW1_HALF = "#@\$%&+-*/="
    private const val ROW1_FULL = "#@¥%&+-*/="
    private const val ROW2_HALF = ",.?!:;()\"'"
    private const val ROW2_FULL = "，。？！：、（）\"'"

    /**
     * 长按副符号：常驻键放不下的常用符号按「同键分组」挂在对应键上。
     * 顺序与主流输入法一致（同类字符在前，标点变体在后）。
     */
    private val ALTERNATES: Map<String, List<String>> = mapOf(
        "-" to listOf("—", "–", "_", "~", "^"),
        "/" to listOf("\\", "|"),
        "(" to listOf("[", "{", "<"),
        ")" to listOf("]", "}", ">"),
        "（" to listOf("(", "[", "{", "<"),
        "）" to listOf(")", "]", "}", ">"),
        "=" to listOf("≠", "≈", "≡"),
        "+" to listOf("±", "×", "÷"),
        "*" to listOf("×", "÷", "•"),
        "%" to listOf("‰"),
        "$" to listOf("¥", "€", "£", "¢"),
        "¥" to listOf("$", "€", "£", "¢"),
        "\"" to listOf("“", "”", "«", "»"),
        "'" to listOf("‘", "’", "‹", "›"),
        "?" to listOf("¿"),
        "!" to listOf("¡"),
        ":" to listOf("：", "；"),
        ";" to listOf("；", "："),
        "," to listOf("，", "、"),
        "." to listOf("。", "…"),
        "，" to listOf("、", "；", ","),
        "。" to listOf("…", "."),
        "：" to listOf("；", ":", ";"),
        "、" to listOf("，", ","),
        "？" to listOf("?", "¿"),
        "！" to listOf("!", "¡"),
        "…" to listOf("、", "。", "."),
    )

    /** 当前是否输出全角标点。 */
    fun fullWidth(english: Boolean, chinesePunctuation: Boolean): Boolean =
        !english && chinesePunctuation

    /** 整幅数字/符号页的两行符号（每行 10 键 + 右侧 1 格空白）。 */
    fun fullRows(fullWidth: Boolean): List<String> =
        if (fullWidth) listOf(ROW1_FULL, ROW2_FULL) else listOf(ROW1_HALF, ROW2_HALF)

    /** 分栏数字/符号页：index 0 为左半两行、index 1 为右半两行（每行 5 键 + 1 格空白）。 */
    fun splitRows(fullWidth: Boolean): Pair<List<String>, List<String>> {
        val rows = fullRows(fullWidth)
        return rows.map { it.take(SPLIT_KEYS) } to rows.map { it.drop(SPLIT_KEYS) }
    }

    /** 某个符号键长按可选的副符号；空闲键返回空列表（不挂长按）。 */
    fun longPressOptions(symbol: String): List<String> = ALTERNATES[symbol].orEmpty()

    /** 分栏字母行里的逗号键（n m 之后）。 */
    fun comma(fullWidth: Boolean): String = if (fullWidth) "，" else ","
}
