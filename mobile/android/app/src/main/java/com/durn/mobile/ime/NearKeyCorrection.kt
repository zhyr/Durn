package com.durn.mobile.ime

/**
 * 近键误击纠正（纯 Kotlin，无 Android 依赖，便于 JVM 单测）。
 *
 * 只做「单个字符 → 同排左右相邻键」的替换，与搜狗手机输入法公开的「按键纠错」
 * 定义一致；不生成上下邻键、不做顺序颠倒、不做模糊音。
 *
 * 触发条件很严：
 *  - 调用方保证**直接候选为空**（正常输入不会触发，不进逐键热路径）；
 *  - 原串**不是合法拼音**（`PinyinOrthography.isLegal` 为 false）。
 *
 * 变体顺序：从输入串末尾往前逐位替换（最后一次按键最可能按错），
 * 同一位先左邻键、后右邻键，最多 [MAX_VARIANTS] 个。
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
     * 是否值得做近键纠错。调用前必须已确认「直接候选为空」。
     * 合法拼音一律不纠错：`nihao`、`zhonggu`、`jintian` 等正常输入必须零影响。
     */
    fun shouldCorrect(query: String, directCandidatesEmpty: Boolean): Boolean {
        if (!directCandidatesEmpty) return false
        if (query.length !in 2..MAX_INPUT_LENGTH) return false
        for (ch in query) if (ch !in 'a'..'z') return false
        return !PinyinOrthography.isLegal(query)
    }

    /** 生成左右邻键替换变体（去重、末位优先，最多 [max] 个）。 */
    fun variants(query: String, max: Int = MAX_VARIANTS): List<String> {
        if (query.length < 2 || query.length > MAX_INPUT_LENGTH) return emptyList()
        val out = LinkedHashSet<String>()
        for (index in query.indices.reversed()) {
            for (replacement in neighbors[query[index]].orEmpty()) {
                val variant = buildString(query.length) {
                    append(query, 0, index)
                    append(replacement)
                    append(query, index + 1, query.length)
                }
                if (variant != query) out.add(variant)
                if (out.size >= max) return out.toList()
            }
        }
        return out.toList()
    }
}
