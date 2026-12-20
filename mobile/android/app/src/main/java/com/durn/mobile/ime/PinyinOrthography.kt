package com.durn.mobile.ime

/**
 * 拼音正字法等价：把「原始拼写」折叠成「底层音韵表示」（内部统一用 v 代表 ü），
 * 只用于判断「是不是同一个音」，不写回候选、不改 composition。
 *
 * 与桌面 Sources/DurnCore/PinyinOrthography.swift 的 phonemicKey 逐行对齐，
 * 供 Android 冷启动阶段的纯 Kotlin 召回使用，保证与 native 引擎一致：
 *  - 输入法 ü/v：celue ≡ celve、jv ≡ ju、lve ≡ lue
 *  - 韵母缩写：liou ≡ liu、guei ≡ gui、luen ≡ lun
 *  - 零声母：yi ≡ i、wu ≡ u、yue ≡ ve、yuan ≡ van
 * 刻意**不**折叠近音（an/ang、zh/z、lu/lv），这些差异由单测守住。
 *
 * 与 native 引擎一样，等价还必须在**音节边界**上对齐：`zhangwei`（zhang+wei）
 * 与 `zhangui`（zhan+gui）的扁平音韵键相同，但音节数/音节内容不同，不能互相召回。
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

    /** 普通话标准音节表，与 Sources/DurnEngineC/durn_engine.cpp 的 kSyllableText 同源。 */
    private val standardSyllables: Set<String> = (
        "a ai an ang ao " +
            "ba bai ban bang bao bei ben beng bi bian biao bie bin bing bo bu " +
            "ca cai can cang cao ce cen ceng cha chai chan chang chao che chen cheng chi chong chou chu " +
            "chuai chuan chuang chui chun chuo ci cong cou cu cuan cui cun cuo " +
            "da dai dan dang dao de dei den deng di dia dian diao die ding diu dong dou du duan dui dun duo " +
            "e ei en eng er " +
            "fa fan fang fei fen feng fo fou fu " +
            "ga gai gan gang gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo " +
            "ha hai han hang hao he hei hen heng hong hou hu hua huai huan huang hui hun huo " +
            "ji jia jian jiang jiao jie jin jing jiong jiu ju juan jue jun " +
            "ka kai kan kang kao ke kei ken keng kong kou ku kua kuai kuan kuang kui kun kuo " +
            "la lai lan lang lao le lei leng li lia lian liang liao lie lin ling liu long lou lu luan lun luo lv lve " +
            "ma mai man mang mao me mei men meng mi mian miao mie min ming miu mo mou mu " +
            "na nai nan nang nao ne nei nen neng ni nian niang niao nie nin ning niu nong nou nu nuan nuo nv nve " +
            "o ou " +
            "pa pai pan pang pao pei pen peng pi pian piao pie pin ping po pou pu " +
            "qi qia qian qiang qiao qie qin qing qiong qiu qu quan que qun " +
            "ran rang rao re ren reng ri rong rou ru ruan rui run ruo " +
            "sa sai san sang sao se sen seng sha shai shan shang shao she shei shen sheng shi shou shu " +
            "shua shuai shuan shuang shui shun shuo si song sou su suan sui sun suo " +
            "ta tai tan tang tao te teng ti tian tiao tie ting tong tou tu tuan tui tun tuo " +
            "wa wai wan wang wei wen weng wo wu " +
            "xi xia xian xiang xiao xie xin xing xiong xiu xu xuan xue xun " +
            "ya yan yang yao ye yi yin ying yo yong you yu yuan yue yun " +
            "za zai zan zang zao ze zei zen zeng zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong zhou zhu " +
            "zhua zhuai zhuan zhuang zhui zhun zhuo zi zong zou zu zuan zui zun zuo"
        ).split(' ').filter { it.isNotEmpty() }.toSet()

    /**
     * 正字法切分表：标准音节 + 每个音节的正字法变体（jue→jve、liu→liou、
     * gui→guei、lun→luen、yue→ve……），让变体拼法按单个音节对齐。
     * 额外补入 lue/nue：用户常用 u 代替 ü，而 l/n 后的 ue 只能读 üe，
     * 补进切分表后 celue 与 celve 音节数一致，合法等价不会被边界校验误伤
     * （对应桌面 rime algebra 的 ü/v 派生）。
     */
    private val orthographicSyllables: Set<String> = run {
        val set = HashSet<String>(standardSyllables.size * 2)
        set.addAll(standardSyllables)
        for (syllable in standardSyllables) {
            val key = computePhonemicKey(syllable)
            if (key != syllable) set.add(key)
        }
        set.add("lue")
        set.add("nue")
        set
    }

    /**
     * 全部标准音节的「真前缀」串：用于判断一个还没打完的输入（zhongg / aif / nih）
     * 是否仍有可能继续拼成合法拼音。只收录前缀，不收录完整音节本身。
     */
    private val syllablePrefixes: Set<String> = run {
        val set = HashSet<String>(orthographicSyllables.size * 3)
        for (syllable in orthographicSyllables) {
            for (length in 1 until syllable.length) set.add(syllable.substring(0, length))
        }
        set
    }

    private const val MAX_SYLLABLE_LENGTH = 6  // zhuang / chuang
    private const val MAX_SPLIT_RESULTS = 24
    private const val MAX_SPLIT_INPUT_LENGTH = 128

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

    /**
     * 全部音节切分（长音节优先，与 native splitWithTable 一致，最多 24 种）。
     * 无法切分时返回空列表，调用方按旧行为退回扁平音韵键比较。
     */
    private fun splitSyllables(value: String): List<List<String>> {
        if (value.isEmpty() || value.length > MAX_SPLIT_INPUT_LENGTH) return emptyList()
        val results = ArrayList<List<String>>()
        val current = ArrayList<String>()
        fun dfs(position: Int) {
            if (results.size >= MAX_SPLIT_RESULTS) return
            if (position == value.length) {
                results.add(ArrayList(current))
                return
            }
            val upper = minOf(MAX_SYLLABLE_LENGTH, value.length - position)
            for (length in upper downTo 1) {
                val syllable = value.substring(position, position + length)
                if (syllable !in orthographicSyllables) continue
                current.add(syllable)
                dfs(position + length)
                current.removeAt(current.size - 1)
                if (results.size >= MAX_SPLIT_RESULTS) return
            }
        }
        dfs(0)
        return results
    }

    /**
     * 音节边界等价：两侧各自切分，只要存在一对「音节数相同且逐音节音韵键相等」
     * 即视为同一读音。任一侧无法切分时返回 true（保留扁平音韵键的旧行为）。
     * 跨音节近似（zhangwei: zhang+wei vs zhangui: zhan+gui）会被拒绝。
     */
    fun syllablesEquivalent(lhs: String, rhs: String): Boolean {
        val leftSplits = splitSyllables(lhs)
        if (leftSplits.isEmpty()) return true
        val rightSplits = splitSyllables(rhs)
        if (rightSplits.isEmpty()) return true
        for (left in leftSplits) {
            for (right in rightSplits) {
                if (left.size != right.size) continue
                var same = true
                for (i in left.indices) {
                    if (phonemicKey(left[i]) != phonemicKey(right[i])) {
                        same = false
                        break
                    }
                }
                if (same) return true
            }
        }
        return false
    }

    /** 严格等价：底层音韵键相同、原始串不同，且在音节边界上对齐。 */
    fun areEquivalent(lhs: String, rhs: String): Boolean {
        val l = lhs.lowercase()
        val r = rhs.lowercase()
        if (l == r) return false
        if (phonemicKey(l) != phonemicKey(r)) return false
        return syllablesEquivalent(l, r)
    }

    /**
     * 是否能被完整切分为标准音节（「明确非法」判定）。
     *
     * 只用于近键纠错的前置门控：正常输入（含 `zhongg` 这类未打完的合法前缀）在
     * 候选非空时不会走到这里；只有候选为空才会调用，因此不进入逐键热路径。
     * 纯 ASCII 小写字母才参与判定（v 代表 ü，与 normalize 一致）。
     */
    fun isLegal(value: String): Boolean {
        if (value.isEmpty() || value.length > 64) return false
        for (ch in value) if (ch !in 'a'..'z') return false
        return splitSyllables(value).isNotEmpty()
    }

    /**
     * 是否是「还能继续输入」的拼音串：纯小写字母，且能切成
     * 「若干完整音节 + 至多一个未完成的音节前缀」。
     *
     * 与 [isLegal] 的区别：isLegal 要求每个音节都完整（nihao ✓ / zhongg ✗），
     * 这里允许最后一个音节还没打完（zhongg / aif / nih）。近键纠错仍只看
     * isLegal，不受影响。手机端用它做空格选词门控：zhongg 可以选「中国」，
     * www / npm / hello / xyfx 这类标识串不会被简称或纠错借空格改写。
     */
    fun isPinyinPrefix(value: String): Boolean {
        if (value.isEmpty() || value.length > 64) return false
        for (ch in value) if (ch !in 'a'..'z') return false
        val n = value.length
        // reachable[i]：前 i 个字符能切成若干完整音节。
        val reachable = BooleanArray(n + 1)
        reachable[0] = true
        for (i in 0 until n) {
            if (!reachable[i]) continue
            val upper = minOf(MAX_SYLLABLE_LENGTH, n - i)
            for (length in 1..upper) {
                if (value.substring(i, i + length) in orthographicSyllables) reachable[i + length] = true
            }
        }
        // 完整音节之后剩下的部分，必须仍是一个音节的前缀（未打完的最后一个音节）。
        for (i in 0..n) {
            if (!reachable[i]) continue
            if (i == n) return true
            if (value.substring(i) in syllablePrefixes) return true
        }
        return false
    }
}
