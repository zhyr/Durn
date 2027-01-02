package com.durn.mobile.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 键盘三态互斥：中文 / 英文 / 数字符号。
 *
 * 三种状态只能处于一种，切换即替换主键区；语言键只在中文↔英文之间切换，
 * 「ABC / 完成」回到进入符号页之前的那一种字母态。
 */
class ImeModeTest {

    @Test
    fun `语言键只在中文与英文之间切换`() {
        assertEquals(ImeState.ENGLISH, ImeModeSwitch.toggleLanguage(ImeState.CHINESE))
        assertEquals(ImeState.CHINESE, ImeModeSwitch.toggleLanguage(ImeState.ENGLISH))
        // 符号态没有语言键；即使被误调用也不会产生第四种组合。
        assertEquals(ImeState.SYMBOL, ImeModeSwitch.toggleLanguage(ImeState.SYMBOL))
    }

    @Test
    fun `123 进入符号态并从任一字母态可回收`() {
        assertEquals(ImeState.SYMBOL, ImeModeSwitch.enterSymbol(ImeState.CHINESE))
        assertEquals(ImeState.SYMBOL, ImeModeSwitch.enterSymbol(ImeState.ENGLISH))
        assertEquals(ImeState.CHINESE, ImeModeSwitch.backToLetters(ImeState.CHINESE))
        assertEquals(ImeState.ENGLISH, ImeModeSwitch.backToLetters(ImeState.ENGLISH))
    }

    @Test
    fun `进入符号页前的字母态不会被覆盖`() {
        val remembered = ImeModeSwitch.rememberLetterState(ImeState.ENGLISH, ImeState.CHINESE)
        assertEquals(ImeState.ENGLISH, remembered)
        // 在符号页里反复点 ABC / 完成：记忆仍是进入前的字母态。
        assertEquals(ImeState.ENGLISH, ImeModeSwitch.rememberLetterState(ImeState.SYMBOL, remembered))
    }

    @Test
    fun `只有中文态显示候选栏`() {
        assertTrue(ImeState.CHINESE.showsCandidates)
        assertFalse(ImeState.ENGLISH.showsCandidates)
        assertFalse(ImeState.SYMBOL.showsCandidates)
    }

    @Test
    fun `语言键键帽与状态互斥`() {
        assertEquals("中", ImeState.CHINESE.languageLabel)
        assertEquals("EN", ImeState.ENGLISH.languageLabel)
        assertTrue(ImeState.ENGLISH.isEnglish)
        assertTrue(ImeState.SYMBOL.isSymbol)
        // 英文与符号不会同时成立。
        assertFalse(ImeState.SYMBOL.isEnglish)
        assertFalse(ImeState.ENGLISH.isSymbol)
    }
}
