package com.durn.mobile.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 近键纠错门控、变体生成与近键层排序。
 *
 * 核心约束：
 *  - 合法拼音（含未打完的合法前缀）永不纠错 → 正常输入零影响；
 *  - 变体生成即过滤非法拼音，靠前位置的误击也能到达；
 *  - 近键层按静态词频 → 变体顺序 → 引擎次序稳定排序；
 *  - DP 拼接与低质简称不阻断近键，个人词条 / 显式简称 / 英文整词仍优先。
 */
class NearKeyCorrectionTest {

    @Test
    fun `合法拼音不触发纠错`() {
        val legal = listOf(
            "ni", "nihao", "nihai", "zhong", "zhonggu", "zhongguo",
            "jintian", "women", "xianzai", "lv", "celue", "shang", "xiexie",
        )
        for (query in legal) {
            assertTrue("$query 应为合法拼音", PinyinOrthography.isLegal(query))
            assertFalse(
                "$query 是合法输入（或合法前缀），不应纠错",
                NearKeyCorrection.isEligible(query),
            )
        }
    }

    @Test
    fun `非法拼音才进入近键通道`() {
        for (query in listOf("zhonggup", "nihso", "nihap", "jintiap")) {
            assertFalse("$query 应判定为非法拼音", PinyinOrthography.isLegal(query))
            assertTrue("$query 非法，应允许近键纠错", NearKeyCorrection.isEligible(query))
        }
        // 兼容旧入口：候选非空时旧调用方依然拿不到纠错。
        assertFalse(NearKeyCorrection.shouldCorrect("zhonggup", directCandidatesEmpty = false))
    }

    @Test
    fun `过短或非字母输入不纠错`() {
        // 2 个字母在手机上是英文缩写 / 版本号开头（ok / fe / hr），不参与近键。
        for (query in listOf("z", "ok", "fe", "hr", "zhong1", "")) {
            assertFalse(query, NearKeyCorrection.isEligible(query))
        }
    }

    @Test
    fun `末位误击变体排在最前`() {
        // zhonggu[p] → zhonggu[o]：p 的左邻键就是 o。
        assertEquals("zhongguo", NearKeyCorrection.variants("zhonggup").first())
    }

    @Test
    fun `左右邻键变体覆盖典型误击`() {
        val nihso = NearKeyCorrection.variants("nihso")
        assertTrue("nihso 的变体应包含 nihao，实际=$nihso", nihso.contains("nihao"))

        val nihap = NearKeyCorrection.variants("nihap")
        assertTrue("nihap 的变体应包含 nihao，实际=$nihap", nihap.contains("nihao"))

        // hsha → haha（s 的左邻键是 a），中文里应召回「哈哈」。
        val hsha = NearKeyCorrection.variants("hsha")
        assertTrue("hsha 的变体应包含 haha，实际=$hsha", hsha.contains("haha"))
    }

    @Test
    fun `变体只改一个字符且不重复`() {
        val query = "zhonggup"
        val variants = NearKeyCorrection.variants(query)
        assertTrue(variants.isNotEmpty())
        assertTrue("变体数量应受上限约束", variants.size <= NearKeyCorrection.MAX_VARIANTS)
        assertEquals("变体不应重复", variants.size, variants.toSet().size)
        for (variant in variants) {
            assertEquals("变体长度必须与原串一致", query.length, variant.length)
            val diff = query.indices.count { query[it] != variant[it] }
            assertEquals("变体只能替换一个字符：$variant", 1, diff)
        }
    }

    @Test
    fun `替换只发生在同排左右邻键`() {
        val rows = listOf("qwertyuiop", "asdfghjkl", "zxcvbnm")
        fun neighbors(ch: Char): Set<Char> {
            for (row in rows) {
                val index = row.indexOf(ch)
                if (index < 0) continue
                return buildSet {
                    if (index > 0) add(row[index - 1])
                    if (index + 1 < row.length) add(row[index + 1])
                }
            }
            return emptySet()
        }
        val query = "zhonggup"
        for (variant in NearKeyCorrection.variants(query)) {
            val index = query.indices.single { query[it] != variant[it] }
            assertTrue(
                "${query[index]} → ${variant[index]} 不是同排邻键",
                variant[index] in neighbors(query[index]),
            )
        }
    }

    @Test
    fun `生成即过滤非法变体`() {
        // 只有末位 p→o 的 zhongguo 是合法读音，其余变体（zhonghuq 等）在生成时就丢掉。
        assertEquals(listOf("zhongguo"), NearKeyCorrection.variants("zhonggup"))
        assertTrue(NearKeyCorrection.variants("nihso").contains("nihao"))
    }

    @Test
    fun `靠前位置的误击也能生成变体`() {
        // monzhengju → minzhengju（i 是 o 的左邻键）：误击在第 2 位，
        // 若非法变体占名额就会被末位变体挤掉，这里必须可达。
        assertTrue(
            "靠前位置变体应可达，实际=${NearKeyCorrection.variants("monzhengju")}",
            NearKeyCorrection.variants("monzhengju").contains("minzhengju"),
        )
    }

    @Test
    fun `未打完的合法前缀不会产生合法变体`() {
        // 这些是正常输入途中的非法串：候选为空时也不应触发任何 native 纠错查询。
        for (prefix in listOf("zhongg", "jintiantianq", "shurufaq")) {
            assertTrue("$prefix 不应产生变体，实际=${NearKeyCorrection.variants(prefix)}",
                NearKeyCorrection.variants(prefix).isEmpty())
        }
    }

    // MARK: - 近键层排序

    private fun candidate(
        text: String,
        reading: String,
        frequency: Int,
        strategy: Int = 0,
        score: Int = 900,
    ) = ImeCandidate(
        text = text,
        commitText = text,
        hint = "词",
        isPhrase = false,
        score = score,
        reading = reading,
        frequency = frequency,
        strategy = strategy,
    )

    @Test
    fun `近键层按静态词频排序`() {
        // 同一读音下的同音词：人和 543,450 / 任何 868,341。
        val hits = listOf(
            NearKeyHit("人和", "renhe", 543_450, 0.84, 0, 0),
            NearKeyHit("任何", "renhe", 868_341, 0.84, 0, 1),
        )
        assertEquals(listOf("任何", "人和"), rankNearKeyHits(hits).map { it.text })
    }

    @Test
    fun `跨变体也按词频竞争`() {
        // shujuki 可修复为 shujuku / shujuji：数据库词频高于数据机。
        val hits = listOf(
            NearKeyHit("数据机", "shujuji", 589_274, 0.84, 0, 0),
            NearKeyHit("数据库", "shujuku", 1_048_742, 0.84, 1, 0),
        )
        assertEquals("数据库", rankNearKeyHits(hits).first().text)
    }

    @Test
    fun `词频相同再按变体顺序与引擎次序`() {
        val hits = listOf(
            NearKeyHit("乙", "yi", 100, 0.84, 3, 0),
            NearKeyHit("甲", "jia", 100, 0.84, 0, 2),
            NearKeyHit("丙", "bing", 100, 0.84, 0, 1),
        )
        assertEquals(listOf("丙", "甲", "乙"), rankNearKeyHits(hits).map { it.text })
    }

    // MARK: - 阻断与插入位置

    @Test
    fun `DP 拼接与低质简称不阻断近键`() {
        val composition = candidate("Monday政局", "monzhengju", 0, strategy = 4, score = 595)
        assertFalse(
            "DP 拼接产物不是词典真词，不应阻断近键",
            NearKeyCorrection.blocksRecall("monzhengju", listOf(composition)),
        )
        val lowQualityAbbrev = candidate("忽闪忽暗", "hushanhuoan", 200_837, strategy = 2, score = 800)
        assertFalse(
            "引擎自动简拼不应阻断近键",
            NearKeyCorrection.blocksRecall("hsha", listOf(lowQualityAbbrev)),
        )
        // 普通简拼叠加学习加成后实测 0.857（hsha → 或肃或艾）：仍属自动简拼，不能阻断。
        val learnedAbbrev = candidate("或肃或艾", "huosuhuoai", 200_837, strategy = 2, score = 857)
        assertFalse(
            "带学习加成的自动简拼不应阻断近键",
            NearKeyCorrection.blocksRecall("hsha", listOf(learnedAbbrev)),
        )
    }

    @Test
    fun `个人词条与显式简称阻断近键`() {
        val english = candidate("node", "node", 70_000, strategy = 0)
        assertTrue(
            "英文整词不能被改成中文",
            NearKeyCorrection.blocksRecall("node", listOf(english)),
        )
        val explicit = candidate("人工智能转型", "rengongzhinengzhuanxing", 5000, strategy = 2, score = 900)
        assertTrue(
            "用户显式简称 / 快捷码优先",
            NearKeyCorrection.blocksRecall("aif", listOf(explicit)),
        )
        val exactWord = candidate("中国", "zhongguo", 1_000_000, strategy = 0)
        assertTrue(
            "整串词典真词优先",
            NearKeyCorrection.blocksRecall("zhongguo", listOf(exactWord)),
        )
    }

    @Test
    fun `近键插在 exact 层之后、前缀与 DP 之前`() {
        val exact = candidate("策略", "celve", 900_000)
        val prefix = candidate("测", "ce", 800_000, strategy = 1)
        val composition = candidate("Monday政局", "monzhengju", 0, strategy = 4)
        val direct = listOf(exact, composition, prefix)
        // exact 占第 0 位之后；DP 组句与前缀词都在近键之后。
        assertEquals(1, NearKeyCorrection.insertionIndex("celve", direct))
        assertEquals(0, NearKeyCorrection.insertionIndex("monzhengju", direct))
    }
}
