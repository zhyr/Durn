package com.durn.mobile.ime

import android.content.Context
import android.util.Log
import com.durn.mobile.corpus.CorpusStore
import com.durn.sync.SyncScopes
import org.json.JSONObject
import java.io.File

/**
 * IME 词典：优先使用与桌面端同源的 C++17 引擎（音节切分 / 整串组词 / 学习），
 * 引擎尚未就绪或不可用时回退到纯 Kotlin 前缀匹配。
 *
 * 引擎词库：assets/durn-base.ddb（tier<=1，与桌面同一编译工具产出），
 * 首次使用时复制到 filesDir 并 mmap 加载；同步来的 dictionary / phrases
 * 通过 add_entry 注入，选词通过 learn 落盘到用户词频。
 */
object ImeLexicon {
    private const val DICT_ASSET = "durn-base.ddb"
    private const val DICT_FILE = "durn-base.ddb"
    private const val USER_FREQ_FILE = "durn-user-freq.tsv"
    private const val TYPE_WORD = 1
    private const val TYPE_PHRASE = 2

    private var handle: Long = 0L
    private var loading = false
    private var injectedGeneration = Int.MIN_VALUE

    private var cachedGeneration = Int.MIN_VALUE
    private var cachedWords: List<ImeWord> = emptyList()
    private var cachedPhrases: List<ImePhrase> = emptyList()

    /** 学习与词频落盘串行后台执行，避免在按键主线程做文件 IO。 */
    private val learnExecutor = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
        Thread(r, "durn-ime-learn").apply { isDaemon = true }
    }

    /** 原生引擎是否已加载完成（用于区分「加载中」与真正的「无匹配」）。 */
    val isReady: Boolean get() = handle != 0L

    fun candidates(context: Context, input: String, limit: Int = 40): List<ImeCandidate> {
        val engine = ensureEngine(context)
        if (engine != 0L) {
            val mapped = synchronized(this) {
                refreshUserEntries(context, engine)
                runCatching { queryWithPrefixFallback(engine, input) }.getOrNull()
            }
            if (!mapped.isNullOrEmpty()) return mapped.take(limit)
        }
        return kotlinFallback(context, input, limit)
    }

    /** 九宫格（T9）：输入为数字序列，仍走本地词库的数字串匹配。 */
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

    /** 用户选词反馈：提升该词在引擎里的动态词频（桌面同款学习路径）。 */
    fun learn(context: Context, word: String) {
        if (word.isBlank()) return
        val appContext = context.applicationContext
        learnExecutor.execute {
            val engine = handle
            if (engine == 0L) return@execute
            synchronized(this) {
                runCatching {
                    DurnEngineBridge.nativeLearn(engine, word)
                    DurnEngineBridge.nativeSaveUserFreq(engine, userFreqFile(appContext).absolutePath)
                }
            }
        }
    }

    private fun kotlinFallback(context: Context, input: String, limit: Int): List<ImeCandidate> {
        ensureLoaded(context)
        return PinyinEngine.candidates(
            input = input,
            words = cachedWords,
            phrases = cachedPhrases,
            usage = ImeUsageStore.counts(context),
            limit = limit,
        )
    }

    /**
     * 连续输入召回与排序（以「最少删减改写拼音、最长连续匹配、最快上屏」为目标）：
     *
     * 1. 整串完全匹配（reading == 输入）的高频候选永远在最前 —— 默认选中即可上屏；
     * 2. 其余整串召回（简拼 / 前缀扩展）保持引擎原序；
     * 3. 音节前缀逐级回退：zhulianbang → zhulian → zhu，每级只取「完全匹配该前缀」
     *    的高频词追加到后面。这样即使词库没有整词「竹联帮」，用户也能先选「竹联」
     *    再续拼 bang 选「帮」，不必逐字删减重写拼音。
     *
     * 所有候选按词文本去重；回退级保持引擎分数排序（高频优先），与桌面学习同源。
     */
    private fun queryWithPrefixFallback(engine: Long, input: String): List<ImeCandidate> {
        val query = PinyinEngine.normalize(input)
        if (query.isEmpty()) return emptyList()
        val ordered = LinkedHashMap<String, ImeCandidate>()

        val full = runCatching { DurnEngineBridge.nativeQuery(engine, query, 48) }
            .getOrNull()?.mapNotNull(::toCandidate).orEmpty()
        // 1. 整串完全匹配的高频候选最前（默认选中即可上屏）。
        for (c in full.filter { it.reading == query }) ordered.putIfAbsent(c.commitText, c)
        val rest = full.filter { it.reading != query }

        // 2. 音节前缀逐级回退：zhulianbang → zhulian → zhu。
        //    整串召回里属于某级前缀完全匹配的候选归到对应级（而非整串段），
        //    保证「长前缀词 → 短前缀字」的可预测顺序；每级高频优先。
        val syllables = if (query.length > 1) bestSyllables(query) else emptyList()
        for (length in syllables.size - 1 downTo 1) {
            val prefix = syllables.take(length).joinToString("")
            if (prefix.isEmpty() || prefix == query) continue
            for (c in rest.filter { it.reading == prefix }) ordered.putIfAbsent(c.commitText, c)
            val rows = runCatching { DurnEngineBridge.nativeQuery(engine, prefix, 24) }
                .getOrNull()
            for (row in rows.orEmpty()) {
                val c = toCandidate(row) ?: continue
                if (c.reading != prefix) continue
                ordered.putIfAbsent(c.commitText, c)
            }
        }

        // 3. 其余整串召回（简拼 / 前缀扩展等）保持引擎原序垫底。
        for (c in rest) ordered.putIfAbsent(c.commitText, c)
        return ordered.values.toList()
    }

    /**
     * 取最优音节切分（音节数最少 = 最长匹配优先）。
     * 引擎 split 返回多种切分：`|`.分隔方案、空格分隔音节；非法拼音返回空。
     */
    private fun bestSyllables(query: String): List<String> {
        val raw = runCatching { DurnEngineBridge.nativeSplit(query) }.getOrNull().orEmpty()
        if (raw.isBlank()) return emptyList()
        return raw.split("|")
            .map { variant -> variant.trim().split(" ").filter { it.isNotBlank() } }
            .filter { it.isNotEmpty() && it.joinToString("") == query }
            .minByOrNull { it.size }
            .orEmpty()
    }

    private fun toCandidate(row: Array<String>): ImeCandidate? {
        if (row.size < 6) return null
        val word = row[0]
        if (word.isBlank()) return null
        val type = row[2].toIntOrNull() ?: 0
        val score = row[4].toDoubleOrNull() ?: 0.0
        return ImeCandidate(
            text = word,
            commitText = word,
            hint = if (type == TYPE_PHRASE) "句" else "词",
            isPhrase = type == TYPE_PHRASE,
            score = (score * 1000).toInt(),
            reading = row[1],
        )
    }

    private fun ensureEngine(context: Context): Long {
        if (handle != 0L) return handle
        if (loading) return 0L
        synchronized(this) {
            if (handle != 0L || loading) return handle
            loading = true
        }
        // 词典 30MB 级，复制与加载放到后台，避免首次按键卡顿；期间用 Kotlin 词库兜底。
        Thread({
            synchronized(this) {
                val file = runCatching { ensureDictCopied(context) }.getOrNull()
                if (file != null) {
                    val created = runCatching { DurnEngineBridge.nativeCreate(file.absolutePath) }
                        .getOrDefault(0L)
                    if (created != 0L) {
                        runCatching {
                            DurnEngineBridge.nativeLoadUserFreq(
                                created,
                                userFreqFile(context).absolutePath,
                            )
                        }
                        handle = created
                        injectedGeneration = Int.MIN_VALUE
                        Log.i(
                            "DurnIme",
                            "native engine ready entries=${DurnEngineBridge.nativeEntryCount(created)}",
                        )
                    } else {
                        Log.w("DurnIme", "native engine create failed: ${DurnEngineBridge.nativeLastError()}")
                    }
                }
                loading = false
            }
        }, "durn-ime-engine").start()
        return handle
    }

    private fun ensureDictCopied(context: Context): File {
        val target = File(context.filesDir, DICT_FILE)
        if (target.exists() && target.length() > 1024 * 1024) return target
        context.assets.open(DICT_ASSET).use { input ->
            val temp = File(context.filesDir, "$DICT_FILE.tmp")
            temp.outputStream().use { output -> input.copyTo(output) }
            if (!temp.renameTo(target)) {
                temp.copyTo(target, overwrite = true)
                temp.delete()
            }
        }
        return target
    }

    private fun userFreqFile(context: Context): File = File(context.filesDir, USER_FREQ_FILE)

    /** 把同步语料注入引擎（dictionary 词条 / phrases 短语）；语料变更时重建。 */
    private fun refreshUserEntries(context: Context, engine: Long) {
        val generation = CorpusStore.generation
        if (generation == injectedGeneration) return
        DurnEngineBridge.nativeClearUserEntries(engine)
        val words = ArrayList<ImeWord>(PinyinEngine.builtinWords)
        val phrases = ArrayList<ImePhrase>()
        for (record in CorpusStore.records(context)) {
            if (record.deleted) continue
            val obj = runCatching { JSONObject(record.content) }.getOrNull() ?: continue
            when (record.scope) {
                SyncScopes.DICTIONARY -> {
                    val word = obj.optString("word", "")
                    val reading = obj.optString("reading", "")
                    if (word.isBlank() || reading.isBlank()) continue
                    words.add(
                        ImeWord(
                            text = word,
                            pinyin = reading,
                            abbreviation = obj.optString("abbreviation", ""),
                            weight = obj.optDouble("weight", 1.0),
                            frequency = obj.optInt("frequency", 0),
                        ),
                    )
                    runCatching {
                        DurnEngineBridge.nativeAddEntry(
                            engine,
                            word,
                            reading,
                            obj.optString("abbreviation", "").ifBlank { null },
                            obj.optInt("frequency", 0),
                            TYPE_WORD,
                        )
                    }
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
                    runCatching {
                        DurnEngineBridge.nativeAddEntry(
                            engine,
                            content,
                            trigger,
                            null,
                            obj.optInt("usageCount", 0),
                            TYPE_PHRASE,
                        )
                    }
                }
                else -> Unit
            }
        }
        cachedWords = words
        cachedPhrases = phrases
        cachedGeneration = generation
        injectedGeneration = generation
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
