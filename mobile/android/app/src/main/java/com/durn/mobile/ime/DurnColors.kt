package com.durn.mobile.ime

import android.graphics.Color

/**
 * 移动端语义色板，与桌面端 `Sources/DurnInputService/DurnDesignSystem.swift` 同源：
 * 科技蓝 #165DFF / 蒂芙尼蓝 #0ABAB5 · #81D8D0 / 灰 #F3F3F3 /
 * 深色 #10141C · #1A1F2B / 浅色 #FFFFFF · #F7F8FA / 警告橙红。
 *
 * 约束与桌面端一致：
 * 1. 原始色值只允许出现在本文件，键盘与页面只消费语义 token；
 * 2. 深色不是浅色反转，品牌色取提亮变体，双主题正文对比度均 >= 4.5:1；
 * 3. 录音 / 成功属于状态语义，单独给 token，避免各处写 systemRed / systemGreen。
 */
object DurnColors {

    data class Palette(
        val window: Int,
        val surface: Int,
        val surfaceAlt: Int,
        val key: Int,
        val funcKey: Int,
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

    /** 浅色：窗口 / 键帽都是白，靠 #F3F3F3 功能键与 #D8DCE5 边界分层。 */
    val light = Palette(
        window = 0xFFFFFFFF.toInt(),
        surface = 0xFFFFFFFF.toInt(),
        surfaceAlt = 0xFFF7F8FA.toInt(),
        key = 0xFFFFFFFF.toInt(),
        funcKey = 0xFFF3F3F3.toInt(),
        text = 0xFF10141C.toInt(),
        textSecondary = 0xFF4A5262.toInt(),
        textTertiary = 0xFF667085.toInt(),
        brand = 0xFF165DFF.toInt(),
        onBrand = 0xFFFFFFFF.toInt(),
        brandSubtle = 0xFFE9F0FF.toInt(),
        teal = 0xFF0A8F8A.toInt(),
        tealText = 0xFF0A7C78.toInt(),
        tealSubtle = 0xFFE3F7F6.toInt(),
        warning = 0xFFC2300A.toInt(),
        onWarning = 0xFFFFFFFF.toInt(),
        border = 0xFFD8DCE5.toInt(),
        recording = 0xFFD92D20.toInt(),
        success = 0xFF067647.toInt(),
    )

    /** 深色：品牌色提亮到 #6E9BFF，键帽 #232A38 上正文 5.34:1 起步。 */
    val dark = Palette(
        window = 0xFF10141C.toInt(),
        surface = 0xFF1A1F2B.toInt(),
        surfaceAlt = 0xFF232A38.toInt(),
        key = 0xFF232A38.toInt(),
        funcKey = 0xFF2C3342.toInt(),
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

    /** 品牌色的半透明覆盖（首候选浅底 / 水波纹 / 按压态），不引入新的原始色值。 */
    fun brandAlpha(palette: Palette, alpha: Int): Int =
        Color.argb(alpha, Color.red(palette.brand), Color.green(palette.brand), Color.blue(palette.brand))
}
