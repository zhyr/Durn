package com.durn.mobile.ime

/**
 * 拼音正字法等价：把「原始拼写」折叠成「底层音韵表示」（内部统一用 v 代表 ü），
 * 只用于判断「是不是同一个音」，不写回候选、不改 composition。
 *
 * 与桌面 Sources/DurnCore/PinyinOrthography.swift 的 phonemicKey 逐行对齐，
 * 供 Android 冷启动阶段的纯 Kotlin 召回使用，保证与 native 引擎（tests/replay 已验证）一致：
 *  - 输入法 ü/v：celue ≡ celve、jv ≡ ju、lve ≡ lue
 *  - 韵母缩写：liou ≡ liu、guei ≡ gui、luen ≡ lun
 *  - 零声母：yi ≡ i、wu ≡ u、yue ≡ ve、yuan ≡ van
 * 刻意**不**折叠近音（an/ang、zh/z、lu/lv），这些差异由单测守住。
 */
object PinyinOrthography {

    /** 零声母还原表（按顺序最长匹配优先），把 y/w 补写形式拆回裸韵母，统一 ü 为 v。 */
    private val zeroInitialPhonemic: List<Pair<String, String>> = listOf(
        "ueng" to "ueng", "iang" to "iang", "uang" to "uang",
        "iong" to "iong", "ying" to "ing", "yang" to "iang", "wang" to "uang",
        "iao" to "iao", "ian" to "ian", "uai" to "uai", "wan" to "uan",
        "you" to "iou", "wei" to "uei", "wen" to "uen", "weng" to "ueng",
        "yvan" to "van", "yve" to "ve", "yvn" to "vn",
        "yuan" to "van", "yue" to "ve", "yun" to "vn",
        "yao" to "iao", "yan" to "ian", "wai" to "uai",
        "yin" to "in", "yi" to "i", "ya" to "ia", "ye" to "ie", "yu" to "v",
        "wu" to "u", "wo" to "uo", "wa" to "ua",
    )

    /** 音韵键记忆化：同一读音在每次按键都会被查询，缓存后避免在输入线程重复计算。 */
    private val keyCache = java.util.concurrent.ConcurrentHashMap<String, String>(4096)

    /** 音韵键：同一音位的不同拼写折叠到同一串。处理顺序不可调换（见 Swift 注释）。 */
    fun phonemicKey(value: String): String {
        val s = value.lowercase()
        val cached = keyCache[s]
        if (cached != null) return cached
        // 防止任意输入把缓存撑爆：超过上限时直接计算、不写入。
        if (keyCache.size > 20000) return computePhonemicKey(s)
        val key = computePhonemicKey(s)
        keyCache[s] = key
        return key
    }

    private fun computePhonemicKey(value: String): String {
        val s = value
        val out = StringBuilder(s.length + 2)
        var i = 0
        while (i < s.length) {
            val rest = s.substring(i)
            // 1) 零声母 / 条件 ü：最长匹配优先。
            val hit = zeroInitialPhonemic.firstOrNull { rest.startsWith(it.first) }
            if (hit != null) {
                out.append(hit.second)
                i += hit.first.length
                continue
            }
            val ch = s[i]
            // 2) j/q/x 后的 u(ü) 还原为 v；j/q/x + uen 实际是 ün。
            if (ch == 'j' || ch == 'q' || ch == 'x') {
                if (i + 3 < s.length && s.substring(i + 1, i + 4) == "uen") {
                    out.append(ch).append("vn")
                    i += 4
                    continue
                }
                if (i + 1 < s.length && s[i + 1] == 'u') {
                    out.append(ch).append('v')
                    i += 2
                    continue
                }
            }
            // 3) n/l + ue 是 üe（lue≡lve、nue≡nve）；luen 例外（属 uen 缩写）。
            if ((ch == 'l' || ch == 'n') && i + 2 < s.length &&
                s.substring(i + 1, i + 3) == "ue" &&
                (i + 3 >= s.length || s[i + 3] != 'n')
            ) {
                out.append(ch).append("ve")
                i += 3
                continue
            }
            // 4) 韵母缩写展开：iu→iou、ui→uei、un→uen。
            if (ch == 'i' && i + 1 < s.length && s[i + 1] == 'u') {
                out.append("iou")
                i += 2
                continue
            }
            if (ch == 'u' && i + 1 < s.length && s[i + 1] == 'i') {
                out.append("uei")
                i += 2
                continue
            }
            if (ch == 'u' && i + 1 < s.length && s[i + 1] == 'n') {
                out.append("uen")
                i += 2
                continue
            }
            out.append(ch)
            i += 1
        }
        return out.toString()
    }

    /** 严格等价：底层音韵键相同且原始串不同。相同串不算「等价变体」。 */
    fun areEquivalent(lhs: String, rhs: String): Boolean {
        val l = lhs.lowercase()
        val r = rhs.lowercase()
        if (l == r) return false
        return phonemicKey(l) == phonemicKey(r)
    }
}
