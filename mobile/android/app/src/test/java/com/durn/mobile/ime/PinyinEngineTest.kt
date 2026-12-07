package com.durn.mobile.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * TR-5 候选引擎单测：内置词、同步个人词（全拼/缩写）、同步短语（触发码）、
 * 使用频次排序与 ü→v 归一化。纯 JVM，无 Android 依赖。
 */
class PinyinEngineTest {

    @Test
    fun nihao_recalls_builtin_word_first() {
        val result = PinyinEngine.candidates("nihao", PinyinEngine.builtinWords, emptyList())
        assertTrue(result.isNotEmpty())
        assertEquals("你好", result.first().commitText)
    }

    @Test
    fun prefix_input_still_recalls_word() {
        val result = PinyinEngine.candidates("nih", PinyinEngine.builtinWords, emptyList())
        assertTrue(result.any { it.commitText == "你好" })
    }

    @Test
    fun synced_personal_word_matches_reading_and_abbreviation() {
        val word = ImeWord("需要分析", "xuyaofenxi", "xyfx", weight = 2.0, frequency = 900)
        val byReading = PinyinEngine.candidates("xuyaofenxi", listOf(word), emptyList())
        assertEquals("需要分析", byReading.first().commitText)
        val byAbbreviation = PinyinEngine.candidates("xyfx", listOf(word), emptyList())
        assertEquals("需要分析", byAbbreviation.first().commitText)
    }

    @Test
    fun synced_phrase_matches_trigger_and_commits_content() {
        val phrase = ImePhrase("督办提醒", "请尽快督办此事项", "duban", usageCount = 3)
        val exact = PinyinEngine.candidates("duban", emptyList(), listOf(phrase))
        assertEquals(1, exact.size)
        assertTrue(exact.first().isPhrase)
        assertEquals("请尽快督办此事项", exact.first().commitText)
        assertEquals("督办提醒", exact.first().text)

        val prefix = PinyinEngine.candidates("dub", emptyList(), listOf(phrase))
        assertTrue(prefix.any { it.commitText == "请尽快督办此事项" })
    }

    @Test
    fun phrase_outranks_dictionary_word_for_same_trigger() {
        val word = ImeWord("督促", "duban")
        val phrase = ImePhrase("督办提醒", "请尽快督办此事项", "duban")
        val result = PinyinEngine.candidates("duban", listOf(word), listOf(phrase))
        assertEquals("请尽快督办此事项", result.first().commitText)
        assertTrue(result.first().isPhrase)
    }

    @Test
    fun local_usage_boosts_candidate_order() {
        val hao = ImeWord("好", "hao")
        val haoNum = ImeWord("号", "hao")
        val result = PinyinEngine.candidates(
            "hao",
            listOf(hao, haoNum),
            emptyList(),
            usage = mapOf("号" to 10),
        )
        assertEquals("号", result.first().commitText)
    }

    @Test
    fun u_umlaut_is_normalized_to_v() {
        val word = ImeWord("女", "nü")
        val result = PinyinEngine.candidates("nv", listOf(word), emptyList())
        assertEquals("女", result.first().commitText)
    }

    @Test
    fun empty_input_returns_no_candidates() {
        assertTrue(PinyinEngine.candidates("", PinyinEngine.builtinWords, emptyList()).isEmpty())
        assertTrue(PinyinEngine.candidates("  '", PinyinEngine.builtinWords, emptyList()).isEmpty())
    }

    @Test
    fun result_respects_limit_and_is_deduplicated() {
        val limited = PinyinEngine.candidates("n", PinyinEngine.builtinWords, emptyList(), limit = 5)
        assertEquals(5, limited.size)

        val duplicate = ImeWord("你好", "nihao")
        val deduped = PinyinEngine.candidates(
            "nihao",
            PinyinEngine.builtinWords + duplicate,
            emptyList(),
        )
        assertEquals(1, deduped.count { it.commitText == "你好" })
    }

    @Test
    fun t9_digits_recall_word_by_full_pinyin() {
        // 你好 = nihao → 64426
        val exact = PinyinEngine.candidatesT9("64426", PinyinEngine.builtinWords, emptyList())
        assertTrue(exact.any { it.commitText == "你好" })
        // 前缀：64 = ni 开头
        val prefix = PinyinEngine.candidatesT9("64", PinyinEngine.builtinWords, emptyList())
        assertTrue(prefix.any { it.commitText == "你好" })
    }

    @Test
    fun t9_digits_match_phrase_trigger() {
        // 督办 duban → 38226
        val phrase = ImePhrase("督办提醒", "请尽快督办此事项", "duban")
        val result = PinyinEngine.candidatesT9("38226", emptyList(), listOf(phrase))
        assertEquals(1, result.size)
        assertTrue(result.first().isPhrase)
        assertEquals("请尽快督办此事项", result.first().commitText)
    }

    @Test
    fun t9_ignores_invalid_digits_and_empty() {
        assertTrue(PinyinEngine.candidatesT9("", PinyinEngine.builtinWords, emptyList()).isEmpty())
        assertTrue(PinyinEngine.candidatesT9("01", PinyinEngine.builtinWords, emptyList()).isEmpty())
    }

    @Test
    fun to_digits_maps_letters() {
        assertEquals("64426", PinyinEngine.toDigits("nihao"))
        assertEquals("38226", PinyinEngine.toDigits("duban"))
    }
}
