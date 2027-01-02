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
    private const val CORPUS_CACHE_FILE = "durn-corpus-cache.bin"
    private const val TYPE_WORD = 1
    private const val TYPE_PHRASE = 2

    // 与 Sources/DurnEngineC/include/DurnEngineC.h 的 DURN_STRATEGY_* 对齐。
    private const val STRATEGY_ABBREVIATION = 2
    private const val STRATEGY_FUZZY = 3
    private const val STRATEGY_COMPOSITION = 4

    @Volatile
    private var handle: Long = 0L
    @Volatile
    private var warmed = false
    private var loading = false
    private var injectedGeneration = Int.MIN_VALUE

    private var cachedGeneration = Int.MIN_VALUE
    private var cachedWords: List<ImeWord> = emptyList()
    private var cachedPhrases: List<ImePhrase> = emptyList()

    /** 语料解析缓存（按内容签名复用，避免重复解析 JSON）。 */
    private var loadedCorpusSignature = Int.MIN_VALUE
    private var loadedWords: List<ImeWord> = emptyList()
    private var loadedPhrases: List<ImePhrase> = emptyList()
    private var loadedEntries: List<CorpusCache.Entry> = emptyList()

    /** 学习与词频落盘串行后台执行，避免在按键主线程做文件 IO。 */
    private val learnExecutor = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
        Thread(r, "durn-ime-learn").apply { isDaemon = true }
    }

    /** 原生引擎是否已加载完成（用于区分「加载中」与真正的「无匹配」）。 */
    val isReady: Boolean get() = handle != 0L

    fun candidates(
        context: Context,
        input: String,
        limit: Int = 40,
        nearKey: Boolean = true,
    ): List<ImeCandidate> {
        val query = PinyinEngine.normalize(input)
        val direct = directCandidates(context, query, limit)
        return if (nearKey) withNearKey(context, query, direct, limit) else direct
    }

    private fun directCandidates(context: Context, query: String, limit: Int): List<ImeCandidate> {
        val engine = ensureEngine(context)
        if (engine != 0L) {
            val mapped = synchronized(this) {
                refreshUserEntries(context, engine)
                runCatching { queryWithPrefixFallback(engine, query) }.getOrNull()
            }
            if (!mapped.isNullOrEmpty()) return mapped.take(limit)
        }
        return kotlinFallback(context, query, limit)
    }

    /**
     * 近键纠错并入直接候选：
     *  - 只在「26 键中文 + 纯小写 + 非法整串」时执行，合法拼音零影响；
     *  - 直接候选里已有可信完整原词（个人词条 / 显式简称 / 英文整词）时不插入；
     *  - 插入位置在 exact 层之后、前缀回退与 DP 组句之前；
     *  - 近键词与已有候选按文本去重，绝不覆盖个人词库 / 快捷码。
     */
    private fun withNearKey(
        context: Context,
        query: String,
        direct: List<ImeCandidate>,
        limit: Int,
    ): List<ImeCandidate> {
        if (!NearKeyCorrection.isEligible(query)) return direct
        if (NearKeyCorrection.blocksRecall(query, direct)) return direct
        val corrected = runCatching { correctedCandidates(context, query) }
            .getOrElse { emptyList() }
        if (corrected.isEmpty()) return direct
        val existing = direct.mapTo(HashSet()) { it.commitText }
        val added = corrected.filter { existing.add(it.commitText) }
        if (added.isEmpty()) return direct
        val index = NearKeyCorrection.insertionIndex(query, direct)
        return ArrayList<ImeCandidate>(direct.size + added.size).apply {
            addAll(direct.subList(0, index))
            addAll(added)
            addAll(direct.subList(index, direct.size))
        }.take(limit)
    }

    /**
     * 近键纠错召回：只在「26 键中文 + 非法整串」时由 [withNearKey] 触发。
     *
     * 只接受**整串完全匹配**的变体（reading == 变体），保证点选纠错候选后
     * 整段输入一次上屏、不残留半截拼音；DP 拼接组句（策略 4）不是词典真词，
     * 不作为纠错结果。结果按「静态词频 → 变体顺序 → 引擎次序」稳定排序，
     * 与桌面端近键层同口径。
     * 引擎未就绪时直接返回空（不走 Kotlin 兜底扫描），避免冷启动放大延迟。
     */
    fun correctedCandidates(context: Context, input: String, limit: Int = 6): List<ImeCandidate> {
        val query = PinyinEngine.normalize(input)
        if (!NearKeyCorrection.isEligible(query)) return emptyList()
        val variants = NearKeyCorrection.variants(query)
        if (variants.isEmpty()) return emptyList()
        val engine = handle
        if (engine == 0L) return emptyList()

        val hits = LinkedHashMap<String, NearKeyHit>()
        synchronized(this) {
            refreshUserEntries(context, engine)
            variants.forEachIndexed { order, variant ->
                val rows = runCatching { DurnEngineBridge.nativeQuery(engine, variant, 8) }
                    .getOrNull()
                    .orEmpty()
                rows.forEachIndexed { rank, row ->
                    val candidate = toCandidate(row) ?: return@forEachIndexed
                    // 只收整串命中，避免把「变体前缀」的短词当成纠错结果上屏。
                    if (candidate.reading != variant) return@forEachIndexed
                    // DP 拼接产物（读音被强行写成变体）不是词典真词，不参与纠错。
                    if (candidate.strategy == STRATEGY_COMPOSITION) return@forEachIndexed
                    // 引擎回显的纯字母占位（commitText == 变体本身）不是纠错结果，过滤掉。
                    if (candidate.commitText.equals(variant, ignoreCase = true)) return@forEachIndexed
                    hits.putIfAbsent(
                        candidate.commitText,
                        NearKeyHit(
                            text = candidate.commitText,
                            reading = candidate.reading,
                            frequency = candidate.frequency,
                            score = candidate.score / 1000.0,
                            variantOrder = order,
                            engineRank = rank,
                        ),
                    )
                }
            }
        }
        return rankNearKeyHits(hits.values.toList()).take(limit).map { hit ->
            ImeCandidate(
                text = hit.text,
                commitText = hit.text,
                hint = "纠错",
                isPhrase = false,
                score = (hit.score * 1000).toInt(),
                reading = hit.reading,
                frequency = hit.frequency,
                strategy = 0,
                corrected = true,
            )
        }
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
        //    DP 拼接组句的读音也被引擎写成整串，但它不是词典真词，不占 exact 层。
        for (c in full.filter { it.reading == query && it.strategy != STRATEGY_COMPOSITION }) {
            ordered.putIfAbsent(c.commitText, c)
        }
        val rest = full.filter { it.reading != query || it.strategy == STRATEGY_COMPOSITION }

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
        val strategy = row[3].toIntOrNull() ?: 0
        val score = row[4].toDoubleOrNull() ?: 0.0
        val frequency = row[5].toIntOrNull() ?: 0
        return ImeCandidate(
            text = word,
            commitText = word,
            hint = if (type == TYPE_PHRASE) "句" else "词",
            isPhrase = type == TYPE_PHRASE,
            score = (score * 1000).toInt(),
            reading = row[1],
            frequency = frequency,
            strategy = strategy,
            // 简称展开（2）/ 模糊召回（3）只能点击，不占默认首位、不抢空格。
            auxiliary = strategy == STRATEGY_ABBREVIATION || strategy == STRATEGY_FUZZY,
        )
    }

    private fun ensureEngine(context: Context): Long {
        if (handle != 0L) return handle
        if (loading) return 0L
        synchronized(this) {
            if (handle != 0L || loading) return handle
            loading = true
        }
        // 词典 30MB 级：直接 mmap APK 内 asset（或回退复制），全程在后台线程。
        // 引擎创建后完成「语料注入 → 首次索引构建」，handle 最后才发布——期间
        // 用户按键走 Kotlin 兜底（含缓存）不受影响，发布后 native 查询即就绪。
        // 创建路径不建索引（延迟到注入后的首次查询），整个启动只构建一遍索引。
        Thread({
            try {
                val loadStarted = System.nanoTime()
                val created = createEngine(context)
                val loadMs = (System.nanoTime() - loadStarted) / 1_000_000
                if (created != 0L) {
                    runCatching {
                        DurnEngineBridge.nativeLoadUserFreq(
                            created,
                            userFreqFile(context).absolutePath,
                        )
                    }
                    var injectMs = 0L
                    var sortMs = 0L
                    synchronized(this) {
                        val injectStarted = System.nanoTime()
                        runCatching { refreshUserEntries(context, created) }
                        injectMs = (System.nanoTime() - injectStarted) / 1_000_000
                        val sortStarted = System.nanoTime()
                        runCatching { queryWithPrefixFallback(created, "a") }
                        sortMs = (System.nanoTime() - sortStarted) / 1_000_000
                        handle = created
                    }
                    Log.i(
                        "DurnIme",
                        "native engine ready entries=${DurnEngineBridge.nativeEntryCount(created)}" +
                            " load=${loadMs}ms inject=${injectMs}ms sort=${sortMs}ms",
                    )
                } else {
                    Log.w("DurnIme", "native engine create failed: ${DurnEngineBridge.nativeLastError()}")
                }
            } finally {
                loading = false
            }
        }, "durn-ime-engine").start()
        return handle
    }

    /**
     * 创建原生引擎：优先直接 mmap APK 内未压缩 asset（省掉 33MB 复制与首装等待），
     * asset 被压缩或旧安装包时回退到「复制到 filesDir 再按路径加载」。
     */
    private fun createEngine(context: Context): Long {
        val descriptor = runCatching { context.assets.openFd(DICT_ASSET) }.getOrNull()
        if (descriptor != null) {
            descriptor.use {
                val length = if (it.length >= 0) {
                    it.length
                } else {
                    it.parcelFileDescriptor.statSize - it.startOffset
                }
                if (length > 0) {
                    val handle = runCatching {
                        DurnEngineBridge.nativeCreateFd(
                            it.parcelFileDescriptor.fd,
                            it.startOffset,
                            length,
                        )
                    }.getOrDefault(0L)
                    if (handle != 0L) {
                        Log.i("DurnIme", "dict=apk-asset mmap ${length / 1024 / 1024}MB")
                        // 旧版本复制到 filesDir 的 33MB 词典不再需要，顺手回收。
                        runCatching { File(context.filesDir, DICT_FILE).delete() }
                        return handle
                    }
                }
            }
        }
        Log.w("DurnIme", "openFd unavailable, fallback to copied dictionary")
        val file = runCatching { ensureDictCopied(context) }.getOrNull() ?: return 0L
        return runCatching { DurnEngineBridge.nativeCreate(file.absolutePath) }.getOrDefault(0L)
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
        val entries = buildCorpus(context)
        DurnEngineBridge.nativeClearUserEntries(engine)
        if (entries.isNotEmpty()) {
            val words = ArrayList<String>(entries.size)
            val readings = ArrayList<String>(entries.size)
            val abbrevs = ArrayList<String?>(entries.size)
            val freqs = IntArray(entries.size)
            val types = IntArray(entries.size)
            for (index in entries.indices) {
                val e = entries[index]
                if (e.kind == TYPE_PHRASE) {
                    words.add(e.s2)     // 短语内容
                    readings.add(e.s3)  // 触发码
                    abbrevs.add(null)
                } else {
                    words.add(e.s1)     // 词
                    readings.add(e.s2)  // 读音
                    abbrevs.add(e.s3.ifBlank { null })
                }
                freqs[index] = e.i1
                types[index] = e.kind
            }
            runCatching {
                DurnEngineBridge.nativeAddEntries(
                    engine,
                    words.toTypedArray(),
                    readings.toTypedArray(),
                    abbrevs.toTypedArray(),
                    freqs,
                    types,
                )
            }
        }
        cachedWords = loadedWords
        cachedPhrases = loadedPhrases
        cachedGeneration = generation
        injectedGeneration = generation
    }

    private fun corpusCacheFile(context: Context): File = File(context.filesDir, CORPUS_CACHE_FILE)

    /**
     * 读二进制缓存或解析同步语料（按 generation 校验），并重建兜底列表。
     * 调用方需持有本对象锁（refreshUserEntries / ensureLoaded 均在 synchronized(this) 内）。
     */
    private fun buildCorpus(context: Context): List<CorpusCache.Entry> {
        // 用内容签名（跨进程稳定、不解析 JSON）作为缓存键，而非易失的 generation。
        val signature = CorpusStore.contentSignature(context)
        if (signature == loadedCorpusSignature) return loadedEntries
        val file = corpusCacheFile(context)
        val entries = CorpusCache.load(file, signature)
            ?: parseCorpus(context).also { CorpusCache.save(file, signature, it) }
        val words = ArrayList<ImeWord>(PinyinEngine.builtinWords.size + entries.size)
        words.addAll(PinyinEngine.builtinWords)
        val phrases = ArrayList<ImePhrase>()
        for (e in entries) {
            if (e.kind == TYPE_PHRASE) {
                phrases.add(ImePhrase(title = e.s1, content = e.s2, trigger = e.s3, usageCount = e.i1))
            } else {
                words.add(ImeWord(text = e.s1, pinyin = e.s2, abbreviation = e.s3, weight = e.d1, frequency = e.i1))
            }
        }
        loadedWords = words
        loadedPhrases = phrases
        loadedEntries = entries
        loadedCorpusSignature = signature
        return entries
    }

    /** 逐条解析同步语料 JSON（仅在缓存未命中时执行），过滤删除/禁用/空项。 */
    private fun parseCorpus(context: Context): List<CorpusCache.Entry> {
        val entries = ArrayList<CorpusCache.Entry>()
        for (record in CorpusStore.records(context)) {
            if (record.deleted) continue
            val obj = runCatching { JSONObject(record.content) }.getOrNull() ?: continue
            when (record.scope) {
                SyncScopes.DICTIONARY -> {
                    val word = obj.optString("word", "")
                    val reading = obj.optString("reading", "")
                    if (word.isBlank() || reading.isBlank()) continue
                    entries.add(
                        CorpusCache.Entry(
                            kind = TYPE_WORD,
                            s1 = word,
                            s2 = reading,
                            s3 = obj.optString("abbreviation", ""),
                            d1 = obj.optDouble("weight", 1.0),
                            i1 = obj.optInt("frequency", 0),
                        ),
                    )
                }
                SyncScopes.PHRASES -> {
                    if (!obj.optBoolean("enabled", true)) continue
                    val content = obj.optString("content", "")
                    val trigger = obj.optString("triggerCode", "")
                    if (content.isBlank() || trigger.isBlank()) continue
                    entries.add(
                        CorpusCache.Entry(
                            kind = TYPE_PHRASE,
                            s1 = obj.optString("title", ""),
                            s2 = content,
                            s3 = trigger,
                            d1 = 0.0,
                            i1 = obj.optInt("usageCount", 0),
                        ),
                    )
                }
                else -> Unit
            }
        }
        return entries
    }

    /**
     * 键盘弹出即预热：后台触发 native 引擎加载（31MB 词典）并预解析同步语料，
     * 避免首次按键时才冷启动导致 ~500ms 候选延迟（真机实测）。
     */
    fun warmUp(context: Context) {
        if (warmed) return
        warmed = true
        Thread {
            runCatching { ensureEngine(context) }
            runCatching { ensureLoaded(context) }
            // 预热 Kotlin 兜底路径：类初始化/JIT + 大词表首次扫描约 600ms，
            // 若引擎尚未就绪，首个真实按键会走兜底并吃下这次性开销；提前在后台跑一次抹平。
            runCatching { PinyinEngine.candidates("n", cachedWords, cachedPhrases) }
        }.apply {
            name = "durn-ime-lexicon-warmup"
            isDaemon = true
        }.start()
    }

    private fun ensureLoaded(context: Context) {
        val generation = CorpusStore.generation
        if (generation == cachedGeneration) return
        synchronized(this) {
            if (generation == cachedGeneration) return
            buildCorpus(context)
            cachedWords = loadedWords
            cachedPhrases = loadedPhrases
            cachedGeneration = generation
        }
    }
}
