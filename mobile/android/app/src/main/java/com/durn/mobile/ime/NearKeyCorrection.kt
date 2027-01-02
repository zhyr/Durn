package com.durn.mobile.ime

/**
 * 近键误击纠正（纯 Kotlin，无 Android 依赖，便于 JVM 单测）。
 *
 * 只做「单个字符 → 同排左右相邻键」的替换，与搜狗手机输入法公开的「按键纠错」
 * 定义一致；不生成上下邻键、不做顺序颠倒、不做模糊音。
 *
 * 手机端与桌面端的差异（刻意不照搬）：
 *  - 手机是「中 / 英 / 数字符号」互斥状态，只有 26 键中文态才处理近键；
 *    九宫格、英文直出、数字符号页都不进入这里。
 *  - 手机没有数字候选序号，近键结果是否抢空格由「主动纠错」开关单独决定。
 *
 * 触发条件（全部满足）：
 *  - 当前是 26 键中文态、组合串纯小写字母、长度 3..16；
 *  - 原串**不是合法拼音**（`PinyinOrthography.isLegal` 为 false）；
 *  - 直接候选里没有「可信的完整原词」（个人词条 / 用户简称 / 英文整词 /
 *    正字法等价词）。DP 拼接产物与引擎自动生成的低质简称**不算**，
 *    避免像桌面端那样把它们误当成完整原词而整体关掉近键通道。
 *
 * 变体顺序：从输入串末尾往前逐位替换（最后一次按键最可能按错），
 * 同一位先左邻键、后右邻键；**生成时就丢掉非法拼音**，不占用名额
 * （monzhengju 这类靠前位置的误击才能被覆盖）。
 *
 * 排序：先静态词频（跨变体也按同一个词频比较），再变体生成顺序、
 * 引擎原始次序；与桌面 `CandidatePolicy` 的近键层同口径。
 */
object NearKeyCorrection {

    /** 与 26 键字母区一致的三排，用于推导左右邻键。 */
    private val rows = arrayOf("qwertyuiop", "asdfghjkl", "zxcvbnm")

    private val neighbors: Map<Char, List<Char>> = HashMap<Char, List<Char>>().apply {
        for (row in rows) {
            for (index in row.indices) {
                val list = ArrayList<Char>(2)
                if (index > 0) list.add(row[index - 1])
                if (index + 1 < row.length) list.add(row[index + 1])
                if (list.isNotEmpty()) put(row[index], list)
            }
        }
    }

    /** 单次纠错最多尝试的变体数：末位优先，正常在 1–3 个内命中。 */
    const val MAX_VARIANTS = 12

    /** 最长参与纠错的输入串，超出直接放弃（避免异常长串放大查询次数）。 */
    private const val MAX_INPUT_LENGTH = 16

    /**
     * 最短参与纠错的输入串。
     *
     * 手机 26 键里 2 个字母往往是英文缩写 / 验证码 / 版本号开头（ok / fe / hr），
     * 单键替换的高置信度太低；3 个字母起才做近键召回，避免把 `fe` 改写成「的」。
     */
    const val MIN_INPUT_LENGTH = 3

    /** 引擎策略：缩写召回。 */
    private const val STRATEGY_ABBREVIATION = 2

    /** 引擎策略：DP 拼接组句（读音被强行写成整串，不是词典真词）。 */
    private const val STRATEGY_COMPOSITION = 4

    /**
     * 用户显式简称 / 快捷码的引擎分界线。
     *
     * 内核给自定义缩写 / 快捷码 0.90，普通简拼 0.80；普通简拼叠加学习加成后实测可到
     * 0.857（hsha → 或肃或艾），因此阈值取 0.88 而不是 0.85——既保护显式编码，
     * 也不把自动简拼误当成完整原词而整体关掉近键。与桌面 `isExplicitShorthand` 同口径。
     */
    private const val EXPLICIT_ABBREVIATION_SCORE = 880

    /**
     * 是否值得做近键纠错：纯小写字母、长度 3..16、整串不是合法拼音。
     * 合法拼音（nihao / zhonggu / jintian）与合法前缀一律不纠错。
     */
    fun isEligible(query: String): Boolean {
        if (query.length !in MIN_INPUT_LENGTH..MAX_INPUT_LENGTH) return false
        for (ch in query) if (ch !in 'a'..'z') return false
        return !PinyinOrthography.isLegal(query)
    }

    /**
     * 兼容旧调用：额外要求「直接候选为空」。
     * 新链路请直接用 [isEligible] + [blocksRecall]，因为 DP 拼接产物不应阻断近键。
     */
    fun shouldCorrect(query: String, directCandidatesEmpty: Boolean): Boolean =
        directCandidatesEmpty && isEligible(query)

    /**
     * 现有的直接候选里是否有「可信的完整原词」，需要保留其优先级、不插入近键。
     *
     * 阻断条件与桌面一致：
     *  - 读音就是整串的词典真词 / 英文整词 / 用户简称（策略为 exact 或显式缩写）；
     *  - 用户显式维护的简称、快捷码（引擎分 ≥ 0.85）。
     *
     * 明确**不阻断**：
     *  - DP 拼接组句（读音被引擎写成整串，但不是词典真词）；
     *  - 引擎自动生成的低质简拼（分 < 0.85，如 hsha → 忽闪忽暗）；
     *  - 只覆盖前缀的短词 / 单字（本来就应该排在近键之后）。
     */
    fun blocksRecall(query: String, candidates: List<ImeCandidate>): Boolean {
        for (candidate in candidates) {
            if (candidate.strategy == STRATEGY_COMPOSITION) continue
            val explicitShorthand = candidate.strategy == STRATEGY_ABBREVIATION &&
                candidate.score >= EXPLICIT_ABBREVIATION_SCORE
            // 用户显式简称 / 快捷码：不管读音是否等于整串，都保留在近键之前。
            if (explicitShorthand) return true
            if (candidate.reading != query) continue
            // 引擎自动生成的普通简拼不阻断（非法整串下按词频与近键同层竞争）。
            if (candidate.strategy == STRATEGY_ABBREVIATION) continue
            return true
        }
        return false
    }

    /**
     * 近键候选在直接候选里的插入位置：exact 层（个人词条 / 词典整词 / 英文整词）
     * 与用户显式简称之后，前缀回退、DP 组句、模糊扩展之前。
     */
    fun insertionIndex(query: String, direct: List<ImeCandidate>): Int {
        var index = 0
        while (index < direct.size) {
            val candidate = direct[index]
            val exactLayer = candidate.reading == query &&
                candidate.strategy != STRATEGY_COMPOSITION
            val explicitShorthand = candidate.strategy == STRATEGY_ABBREVIATION &&
                candidate.score >= EXPLICIT_ABBREVIATION_SCORE
            if (!exactLayer && !explicitShorthand) break
            index += 1
        }
        return index
    }

    /**
     * 生成左右邻键替换变体（去重、末位优先、生成即过滤非法拼音，最多 [max] 个）。
     */
    fun variants(query: String, max: Int = MAX_VARIANTS): List<String> {
        if (query.length < MIN_INPUT_LENGTH || query.length > MAX_INPUT_LENGTH) return emptyList()
        val out = LinkedHashSet<String>()
        for (index in query.indices.reversed()) {
            for (replacement in neighbors[query[index]].orEmpty()) {
                val variant = buildString(query.length) {
                    append(query, 0, index)
                    append(replacement)
                    append(query, index + 1, query.length)
                }
                if (variant == query) continue
                // 合法性过滤放在生成里：非法变体不占名额，靠前位置的误击才可达。
                if (!PinyinOrthography.isLegal(variant)) continue
                out.add(variant)
                if (out.size >= max) return out.toList()
            }
        }
        return out.toList()
    }
}

/**
 * 一条近键命中（引擎原始字段 + 变体来源），排序只用这些静态信息，
 * 不掺入点击调权 / 学习词频，避免一次误点长期污染近键层。
 */
data class NearKeyHit(
    val text: String,
    val reading: String,
    val frequency: Int,
    val score: Double,
    val variantOrder: Int,
    val engineRank: Int,
)

/**
 * 近键层排序：静态词频降序 → 变体生成顺序（末位优先）→ 引擎原始次序 → 文本稳定。
 * 与桌面 `CandidatePolicy.order` 的 nearKey 分支同口径。
 */
fun rankNearKeyHits(hits: List<NearKeyHit>): List<NearKeyHit> = hits.sortedWith(
    compareByDescending<NearKeyHit> { it.frequency }
        .thenBy { it.variantOrder }
        .thenBy { it.engineRank }
        .thenBy { it.text },
)
