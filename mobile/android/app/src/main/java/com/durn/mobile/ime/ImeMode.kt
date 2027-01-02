package com.durn.mobile.ime

/**
 * 键盘三态（互斥）：中文 / 英文 / 数字符号。
 *
 * 手机端与桌面端不同：桌面的中英切换是宿主级输入法状态，手机这里是同一块键盘的
 * 三个页面，必须严格互斥——同一时刻只有一种状态、只显示一套主键区。
 * 语音面板是临时覆盖层，不属于这三种状态。
 */
enum class ImeState {
    CHINESE,
    ENGLISH,
    SYMBOL;

    /** 语言键键帽：中文态显示「中」，英文态显示「EN」；符号态没有语言键。 */
    val languageLabel: String get() = if (this == ENGLISH) "EN" else "中"

    /** 中文态才显示候选栏；英文直出、数字符号页都不显示候选栏。 */
    val showsCandidates: Boolean get() = this == CHINESE

    /** 英文直出：字母原样上屏，不走候选 / 组合串。 */
    val isEnglish: Boolean get() = this == ENGLISH

    /** 数字符号态：整个字母区被数字/符号页替换。 */
    val isSymbol: Boolean get() = this == SYMBOL
}

/**
 * 三态切换规则（纯函数，便于 JVM 单测）：
 *  - 语言键只在「中文 ↔ 英文」之间切换；
 *  - 「123」从任一字母态进入数字符号态；
 *  - 「ABC / 完成」回到进入符号页之前的那一种字母态，不会丢失中英文选择；
 *  - 符号态不再接受语言键切换，保证三种状态互斥。
 */
object ImeModeSwitch {

    fun toggleLanguage(current: ImeState): ImeState = when (current) {
        ImeState.CHINESE -> ImeState.ENGLISH
        ImeState.ENGLISH -> ImeState.CHINESE
        // 符号态没有语言键；真被调用时保持原状态，不产生第四种组合。
        ImeState.SYMBOL -> ImeState.SYMBOL
    }

    fun enterSymbol(current: ImeState): ImeState = ImeState.SYMBOL

    /** 从符号页返回字母页：恢复进入前的语种（默认中文）。 */
    fun backToLetters(lastLetterState: ImeState): ImeState =
        if (lastLetterState == ImeState.ENGLISH) ImeState.ENGLISH else ImeState.CHINESE

    /**
     * 记录「进入符号页前的字母态」：只有当前处于字母态时才更新，
     * 避免在符号页里反复点 ABC 把记忆覆盖成符号态。
     */
    fun rememberLetterState(current: ImeState, lastLetterState: ImeState): ImeState =
        if (current == ImeState.SYMBOL) lastLetterState else current
}
