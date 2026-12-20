package com.durn.mobile.ime

/**
 * 移动端语义色板，与桌面端 `Sources/DurnInputService/DurnDesignSystem.swift` 同源：
 * 科技蓝 #165DFF / 蒂芙尼蓝 #0ABAB5 · #81D8D0 / 灰 #F3F3F3 · #F2F2F2 · #F5F5F5 · #F7F7F7 /
 * 深色 #10141C · #1A1F2B / 浅色 #FFFFFF · #F7F8FA / 警告橙红。
 *
 * 约束与桌面端一致：
 * 1. 原始色值只允许出现在本文件，键盘与页面只消费语义 token；
 * 2. 深色不是浅色反转，品牌色取提亮变体，双主题正文对比度均 >= 4.5:1；
 * 3. 录音 / 成功属于状态语义，单独给 token，避免各处写 systemRed / systemGreen。
 * 4. 键帽分「静息 / 按下」两档，并给中文输入态一对专属键色：三处都由语义 token 决定，
 *    键盘代码不再为某个键单独调色，保证每个键位的反馈完全一致。
 */
object DurnColors {

    data class Palette(
        val window: Int,
        val surface: Int,
        val surfaceAlt: Int,
        val key: Int,
        val keyPressed: Int,
        val funcKey: Int,
        val funcKeyPressed: Int,
        val chineseKey: Int,
        val chineseKeyPressed: Int,
        val chineseKeyText: Int,
        val text: Int,
        val textSecondary: Int,
        val textTertiary: Int,
        val brand: Int,
        val onBrand: Int,
        val brandSubtle: Int,
        val teal: Int,
        val tealText: Int,
        val tealSubtle: Int,
        val warning: Int,
        val onWarning: Int,
        val border: Int,
        val recording: Int,
        val success: Int,
    )

    /**
     * 浅色：键盘底（window）取产品灰 #F2F2F2，键帽才是白色。
     * 之前两者都是 #FFFFFF，键帽与缝隙同色，整块键盘只剩字看不见键；
     * 现在键帽比托盘亮 1.19:1，靠 2dp 间隙 + 1dp 投影分层。
     * 功能键 #F3F3F3 比键帽暗、比托盘亮，形成「主键—功能键—底色」三级。
     */
    val light = Palette(
        window = 0xFFF2F2F2.toInt(),
        surface = 0xFFFFFFFF.toInt(),
        surfaceAlt = 0xFFF7F8FA.toInt(),
        key = 0xFFFFFFFF.toInt(),
        // 按下态：白键压暗到 #E8EBF1（1.19:1），清晰但不突兀。
        keyPressed = 0xFFE8EBF1.toInt(),
        funcKey = 0xFFF3F3F3.toInt(),
        funcKeyPressed = 0xFFDDE2E9.toInt(),
        // 中文输入态专属键色：品牌实底 + 白字（5.19:1），与任何灰阶键都明显区分。
        chineseKey = 0xFF165DFF.toInt(),
        chineseKeyPressed = 0xFF0E4ED6.toInt(),
        chineseKeyText = 0xFFFFFFFF.toInt(),
        text = 0xFF10141C.toInt(),
        textSecondary = 0xFF4A5262.toInt(),
        // 辅助文字比桌面端再深一档：键盘托盘改用 #F2F2F2 后，桌面值 #667085 在托盘上
        // 只有 4.44:1，刚好低于 4.5；#5F6979 在托盘 4.96:1、在键帽 5.55:1。
        textTertiary = 0xFF5F6979.toInt(),
        brand = 0xFF165DFF.toInt(),
        onBrand = 0xFFFFFFFF.toInt(),
        brandSubtle = 0xFFE9F0FF.toInt(),
        teal = 0xFF0A8F8A.toInt(),
        // 托盘改灰后 #0A7C78 在 #F2F2F2 上只有 4.50:1（浮点边界），加深到 #0A7672：
        // 托盘 4.88:1、键帽 5.46:1，肉眼仍是同一个蒂芙尼深绿。
        tealText = 0xFF0A7672.toInt(),
        tealSubtle = 0xFFE3F7F6.toInt(),
        warning = 0xFFC2300A.toInt(),
        onWarning = 0xFFFFFFFF.toInt(),
        border = 0xFFD8DCE5.toInt(),
        // 录音红同样按托盘校准：#D92D20 在 #F2F2F2 上 4.32:1，#CC281C 为 4.83:1。
        recording = 0xFFCC281C.toInt(),
        success = 0xFF067647.toInt(),
    )

    /**
     * 深色：品牌色提亮到 #6E9BFF，键帽 #232A38 上正文 13.5:1。
     * 中文态键用提亮品牌实底 + 墨色字（6.85:1），在 #232A38 键帽旁 5.34:1，
     * 既不是浅色反转，也不会在深色下变成一块刺眼的纯蓝。
     */
    val dark = Palette(
        window = 0xFF10141C.toInt(),
        surface = 0xFF1A1F2B.toInt(),
        surfaceAlt = 0xFF232A38.toInt(),
        key = 0xFF232A38.toInt(),
        keyPressed = 0xFF343D4F.toInt(),
        funcKey = 0xFF2C3342.toInt(),
        funcKeyPressed = 0xFF3D4759.toInt(),
        chineseKey = 0xFF6E9BFF.toInt(),
        chineseKeyPressed = 0xFF8FB2FF.toInt(),
        chineseKeyText = 0xFF10141C.toInt(),
        text = 0xFFF7F8FA.toInt(),
        textSecondary = 0xFFC7CDD9.toInt(),
        textTertiary = 0xFF9AA3B2.toInt(),
        brand = 0xFF6E9BFF.toInt(),
        onBrand = 0xFF10141C.toInt(),
        brandSubtle = 0xFF25314F.toInt(),
        teal = 0xFF81D8D0.toInt(),
        tealText = 0xFF81D8D0.toInt(),
        tealSubtle = 0xFF173A3B.toInt(),
        warning = 0xFFFF8A5C.toInt(),
        onWarning = 0xFF10141C.toInt(),
        border = 0xFF394152.toInt(),
        recording = 0xFFFF6B6B.toInt(),
        success = 0xFF4ED8A0.toInt(),
    )

    fun forNight(night: Boolean): Palette = if (night) dark else light

    /**
     * 键帽静息 / 按下 / 中文态三档，按「当前是不是中文输入」解析。
     * 键盘里所有键都走这一个函数，避免某个键忘记处理按下态或中文态。
     */
    data class KeyColors(val fill: Int, val pressed: Int, val glyph: Int)

    fun keyColors(palette: Palette, function: Boolean, chineseActive: Boolean): KeyColors = when {
        chineseActive -> KeyColors(palette.chineseKey, palette.chineseKeyPressed, palette.chineseKeyText)
        function -> KeyColors(palette.funcKey, palette.funcKeyPressed, palette.text)
        else -> KeyColors(palette.key, palette.keyPressed, palette.text)
    }
}
