package com.durn.mobile.ime

import android.content.Context
import com.durn.mobile.corpus.CorpusStore
import com.durn.sync.SyncScopes
import org.json.JSONObject

/**
 * IME 词典：内置基础词 + 手机本地语料库中同步来的 dictionary / phrases。
 *
 * 语料 JSON 与桌面同构，直接读取 word/reading/abbreviation/frequency/weight
 * 与 title/content/triggerCode/usageCount；任何字段缺失都按默认值降级，不阻塞按键。
 */
object ImeLexicon {
    private var cachedGeneration = Int.MIN_VALUE
    private var cachedWords: List<ImeWord> = emptyList()
    private var cachedPhrases: List<ImePhrase> = emptyList()

    fun candidates(context: Context, input: String, limit: Int = 24): List<ImeCandidate> {
        ensureLoaded(context)
        return PinyinEngine.candidates(
            input = input,
            words = cachedWords,
            phrases = cachedPhrases,
            usage = ImeUsageStore.counts(context),
            limit = limit,
        )
    }

    /** 九宫格（T9）：输入为数字序列，按拼音数字串匹配。 */
    fun candidatesT9(context: Context, digits: String, limit: Int = 24): List<ImeCandidate> {
        ensureLoaded(context)
        return PinyinEngine.candidatesT9(
            digits = digits,
            words = cachedWords,
            phrases = cachedPhrases,
            usage = ImeUsageStore.counts(context),
            limit = limit,
        )
    }

    private fun ensureLoaded(context: Context) {
        val generation = CorpusStore.generation
        if (generation == cachedGeneration) return
        synchronized(this) {
            if (generation == cachedGeneration) return
            val words = ArrayList<ImeWord>(PinyinEngine.builtinWords)
            val phrases = ArrayList<ImePhrase>()
            for (record in CorpusStore.records(context)) {
                if (record.deleted) continue
                val obj = runCatching { JSONObject(record.content) }.getOrNull() ?: continue
                when (record.scope) {
                    SyncScopes.DICTIONARY -> {
                        val word = obj.optString("word", "")
                        if (word.isBlank()) continue
                        words.add(
                            ImeWord(
                                text = word,
                                pinyin = obj.optString("reading", ""),
                                abbreviation = obj.optString("abbreviation", ""),
                                weight = obj.optDouble("weight", 1.0),
                                frequency = obj.optInt("frequency", 0),
                            ),
                        )
                    }
                    SyncScopes.PHRASES -> {
                        if (!obj.optBoolean("enabled", true)) continue
                        val content = obj.optString("content", "")
                        val trigger = obj.optString("triggerCode", "")
                        if (content.isBlank() || trigger.isBlank()) continue
                        phrases.add(
                            ImePhrase(
                                title = obj.optString("title", ""),
                                content = content,
                                trigger = trigger,
                                usageCount = obj.optInt("usageCount", 0),
                            ),
                        )
                    }
                    else -> Unit
                }
            }
            cachedWords = words
            cachedPhrases = phrases
            cachedGeneration = generation
        }
    }
}
