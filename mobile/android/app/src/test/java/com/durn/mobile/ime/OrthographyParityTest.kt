package com.durn.mobile.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 正字法 parity 回归：Android 冷启动走纯 Kotlin PinyinEngine（native 引擎后台加载期间），
 * 其召回必须与桌面引擎（tests/replay + macOS 单测已验证）保持一致：
 *  - 输入法 ü/v：celue ≡ celve（celue 应召回「策略」）
 *  - 韵母缩写：liou ≡ liu（liou 应召回「流」）
 *  - 保留音韵区分：lu（路）≠ lv（绿），不得因等价规则被过度合并
 *
 * 这些断言直接对应 tests/Unit/BehaviorLearningTests.swift 的
 * orthography_are_equivalent_uses_phonemic_key / orthography_preserves_phonetic_distinctions。
 */
class OrthographyParityTest {

    @Test
    fun celue_recalls_celve_word_by_umlaut_equivalence() {
        val word = ImeWord("策略", "celve")
        val result = PinyinEngine.candidates("celue", listOf(word), emptyList())
        assertEquals("celue 应通过 ü/v 等价召回 celve→策略", "策略", result.firstOrNull()?.commitText)
    }

    @Test
    fun liou_recalls_liu_word_by_contraction_equivalence() {
        val word = ImeWord("流", "liu")
        val result = PinyinEngine.candidates("liou", listOf(word), emptyList())
        assertEquals("liou 应通过韵母缩写等价召回 liu→流", "流", result.firstOrNull()?.commitText)
    }

    @Test
    fun lu_query_must_not_recall_lv_word_and_vice_versa() {
        // 路 lu ≠ 绿 lv：等价规则绝不能把它们合并。
        val lu = ImeWord("路", "lu")
        val lv = ImeWord("绿", "lv")
        val byLu = PinyinEngine.candidates("lu", listOf(lu, lv), emptyList())
        assertTrue("lu 应召回路", byLu.any { it.commitText == "路" })
        assertFalse("lu 不得召回绿（lu≠lv，必须保留音韵区分）", byLu.any { it.commitText == "绿" })

        val byLv = PinyinEngine.candidates("lv", listOf(lu, lv), emptyList())
        assertTrue("lv 应召回绿", byLv.any { it.commitText == "绿" })
        assertFalse("lv 不得召回路", byLv.any { it.commitText == "路" })
    }

    @Test
    fun phonemic_key_folds_equivalent_spellings() {
        // 对齐桌面 orthography_are_equivalent_uses_phonemic_key 的配对。
        val pairs = listOf(
            "celue" to "celve", "lve" to "lue", "jv" to "ju",
            "liou" to "liu", "guei" to "gui", "luen" to "lun",
            "ve" to "yue", "van" to "yuan", "you" to "iou",
            "jun" to "jvn", "yi" to "i", "wu" to "u",
        )
        for ((lhs, rhs) in pairs) {
            assertTrue("$lhs 与 $rhs 应等价", PinyinOrthography.areEquivalent(lhs, rhs))
        }
        // 相同串不算「等价变体」。
        assertFalse(PinyinOrthography.areEquivalent("celue", "celue"))
    }

    @Test
    fun phonemic_key_preserves_phonetic_distinctions() {
        // 对齐桌面 orthography_preserves_phonetic_distinctions：近音/前后鼻音绝不合并。
        val distinct = listOf(
            "lu" to "lv", "an" to "ang", "en" to "eng", "in" to "ing",
            "zi" to "zhi", "ci" to "chi", "si" to "shi", "zheng" to "zhen", "lan" to "lang",
        )
        for ((lhs, rhs) in distinct) {
            assertFalse("$lhs 与 $rhs 不得等价", PinyinOrthography.areEquivalent(lhs, rhs))
        }
    }
}
