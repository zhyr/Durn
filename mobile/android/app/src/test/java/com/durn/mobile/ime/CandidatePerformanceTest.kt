package com.durn.mobile.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 召回热路径性能门禁：输入线程逐键调用 candidates()，词典可能含大量同步词条。
 * 用 5000 词 + 2s 超时兜底，捕捉 O(n²)/重复重算等灾难性退化（如未缓存的逐词计算）。
 * 不做严格的毫秒断言，避免机器差异导致门禁抖动。
 */
class CandidatePerformanceTest {

    private fun largeDict(n: Int): List<ImeWord> =
        (0 until n).map { i -> ImeWord("词$i", "ci" + i.toString().padStart(4, '0')) }

    @Test(timeout = 2000)
    fun candidates_over_large_dictionary_is_fast_and_correct() {
        val words = largeDict(5000) + ImeWord("策略", "celve")
        // 精确命中稳定正确。
        assertEquals("策略", PinyinEngine.candidates("celve", words, emptyList()).firstOrNull()?.commitText)
        // 正字法等价（celue≡celve）在大词库下仍然生效，且整体不退化。
        assertTrue(
            PinyinEngine.candidates("celue", words, emptyList()).any { it.commitText == "策略" },
        )
        // 连续多次查询（模拟逐键）也必须在门禁内完成。
        repeat(50) { PinyinEngine.candidates("ce", words, emptyList()) }
    }
}
