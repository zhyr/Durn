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

    @Test
    fun zhangwei_prefers_name_over_cross_syllable_zhangui() {
        // zhangwei = zhang+wei，zhangui = zhan+gui：扁平音韵键相同，但音节边界不同。
        // 展柜词频更高也不能靠等价召回压过精确匹配的张伟（真机冷启动曾复现）。
        val words = listOf(
            ImeWord("张伟", "zhangwei", frequency = 610558, weight = 1.0),
            ImeWord("展柜", "zhangui", frequency = 650025, weight = 1.0),
        )
        val result = PinyinEngine.candidates("zhangwei", words, emptyList())
        assertEquals("zhangwei 首候选应为张伟", "张伟", result.firstOrNull()?.commitText)
        assertFalse(
            "zhangui 与 zhangwei 跨音节，不得作为等价候选：$result",
            result.any { it.commitText == "展柜" },
        )
    }

    @Test
    fun zhangui_must_not_equivalently_recall_zhangwei() {
        // 反向同样成立：输入 zhangui 不得靠扁平音韵键召回 zhangwei 的张伟。
        val words = listOf(
            ImeWord("张伟", "zhangwei", frequency = 610558, weight = 1.0),
            ImeWord("展柜", "zhangui", frequency = 650025, weight = 1.0),
        )
        val result = PinyinEngine.candidates("zhangui", words, emptyList())
        assertEquals("zhangui 首候选应为展柜", "展柜", result.firstOrNull()?.commitText)
        assertFalse(
            "zhangwei 与 zhangui 跨音节，不得作为等价候选：$result",
            result.any { it.commitText == "张伟" },
        )
        assertFalse(
            "zhangwei 与 zhangui 不构成正字法等价",
            PinyinOrthography.areEquivalent("zhangwei", "zhangui"),
        )
    }

    @Test
    fun syllable_boundary_keeps_legal_equivalences() {
        // 合法 ü/v、韵母缩写等价仍必须按音节对齐命中，不能被边界校验误伤。
        val legal = listOf(
            "celue" to "celve", "lue" to "lve", "nue" to "nve",
            "liou" to "liu", "guei" to "gui", "luen" to "lun",
        )
        for ((lhs, rhs) in legal) {
            assertTrue("$lhs 与 $rhs 应保持音节对齐等价", PinyinOrthography.areEquivalent(lhs, rhs))
        }
        val word = ImeWord("策略", "celve")
        assertEquals(
            "celue 应通过 ü/v 等价召回策略",
            "策略",
            PinyinEngine.candidates("celue", listOf(word), emptyList()).firstOrNull()?.commitText,
        )
    }
}
