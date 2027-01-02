package com.durn.mobile.ime

/**
 * 字面优先策略（手机端移植桌面 0.1.36 的选词 / 字面边界）。
 *
 * 手机与桌面的差异，以及为什么不照搬键盘快捷键逻辑：
 *  - 26 键没有数字键行，数字在独立符号页，候选靠手指点击：因此这里不实现
 *    「数字 = 候选序号」的键盘动作，只在符号 / 空格 / 回车路径上保证整串字面。
 *  - 手机已有「中 / EN」一键切换：EN 模式本身就是字面模式（字母、数字、符号
 *    原样上屏、无候选），不需要再发明三击 Shift 这类隐藏手势；长按已经留给
 *    符号副符号。字母口令、全大写密码（P@ssw0rd-123）用 EN 输入最直接。
 *  - 中文态下无法输入大写字母，所以「含大写口令」天然只会走 EN 字面路径。
 *
 * 判定规则与桌面 isPinyinKeyContext / isChineseSpaceContext 对齐：
 *  - 只有「纯小写字母 + 仍可能继续拼成合法拼音」的组合串才让空格参与选词；
 *  - 组合串一旦含数字 / 符号，或不是拼音前缀（www / npm / usr / xyfx），
 *    空格、回车、后续数字与符号都按整串字面上屏；
 *  - 近键纠错、简称展开等辅助候选只能点击，不占默认首位、不抢空格。
 */
object LiteralPolicy {

    /** 组合串里是否已经出现数字 / 符号 / 大写等「非拼音字符」。 */
    fun isLiteralComposition(composing: String): Boolean =
        composing.any { it !in 'a'..'z' }

    /**
     * 26 键中文候选语境：≥2 个字符、纯小写 ASCII 字母、完整合法拼音序列。
     * 保留给「数字才是候选序号」的判定口径（桌面键盘用）；手机 26 键没有编号
     * 候选，数字始终字面，但空格/纠错仍复用这条边界。
     */
    fun isPinyinCandidateContext(composing: String, english: Boolean): Boolean =
        !english && composing.length >= 2 &&
            composing.all { it in 'a'..'z' } &&
            PinyinOrthography.isLegal(composing)

    /** 组合串是否仍可能是在输入拼音（含未打完的最后一个音节，如 zhongg / aif）。 */
    fun isPinyinInputContext(composing: String, english: Boolean): Boolean =
        !english && composing.isNotEmpty() &&
            composing.all { it in 'a'..'z' } &&
            PinyinOrthography.isPinyinPrefix(composing)

    /** 中文文本判定：至少一个字符落在 CJK 统一表意区。 */
    fun isChineseText(text: String): Boolean =
        text.any { it.code in 0x4E00..0x9FFF }

    /**
     * 符号键是否应继续累积到整串里（而不是先提交原文再接符号）。
     * 字面串（www.baidu.com / v2ex / user@example.com）必须保持一整串，
     * 这样空格与后续按键都不会把中间段改写成候选。
     */
    fun shouldAccumulateSymbol(composing: String, english: Boolean): Boolean =
        composing.isNotEmpty() && !isPinyinInputContext(composing, english)

    /**
     * 空格 / 回车是否必须按整串字面上屏：
     *  - 英文模式或空串：不涉及候选；
     *  - 简称展开 / 模糊召回等辅助候选：只能点击，不能抢空格；
     *  - 近键纠错候选：仅在「主动纠错」开启时允许占默认位、由空格上屏；
     *    关闭时退回辅助候选（点击上屏，空格保持原文）；
     *  - 首候选仍是 ASCII（引擎没找到中文）：保持字面；
     *  - 组合串不是合法拼音前缀：标识串、口令、版本号整串原样。
     */
    fun shouldCommitLiterallyOnSpace(
        composing: String,
        english: Boolean,
        first: ImeCandidate?,
        proactiveCorrection: Boolean = false,
    ): Boolean {
        if (english || composing.isEmpty()) return true
        if (first == null) return true
        if (first.auxiliary) return true
        if (first.corrected) return !proactiveCorrection
        if (!isChineseText(first.commitText)) return true
        return !isPinyinInputContext(composing, english)
    }

    /**
     * 字面串里的全角符号还原为 ASCII 半角。
     * 用户在「中文标点」开启时按下的 ，。？！：； 与全角 ASCII 都要落成半角，
     * 避免网址 / 邮箱 / 口令里混入全角字符。
     */
    fun asciiSymbol(symbol: String): String {
        val out = StringBuilder(symbol.length)
        for (ch in symbol) {
            out.append(
                when {
                    ch == '。' -> '.'
                    ch == '、' -> ','
                    ch == '“' || ch == '”' -> '"'
                    ch == '‘' || ch == '’' -> '\''
                    ch == '…' -> '.'
                    ch.code == 0x3000 -> ' '
                    ch.code in 0xFF01..0xFF5E -> (ch.code - 0xFEE0).toChar()
                    else -> ch
                },
            )
        }
        return out.toString()
    }
}
