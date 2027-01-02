package com.durn.mobile.ime

/** 键盘候选来源：内置基础词 / 同步来的个人词库。 */
data class ImeWord(
    val text: String,
    val pinyin: String,
    val abbreviation: String = "",
    val weight: Double = 1.0,
    val frequency: Int = 0,
)

/** 同步来的常用语：trigger 为触发拼音，content 为上屏文本。 */
data class ImePhrase(
    val title: String,
    val content: String,
    val trigger: String,
    val usageCount: Int = 0,
)

data class ImeCandidate(
    val text: String,
    val commitText: String,
    val hint: String,
    val isPhrase: Boolean,
    val score: Int,
    val reading: String = "",
    /** 词典静态词频（引擎原始值）；近键层排序只用它，不掺学习 / 点击权重。 */
    val frequency: Int = 0,
    /** 引擎召回策略（0 exact / 1 prefix / 2 abbreviation / 3 fuzzy / 4 composition）。 */
    val strategy: Int = 0,
    /** 近键纠错召回的结果：不写入学习库，避免纠错自我强化。 */
    val corrected: Boolean = false,
    /**
     * 辅助候选（简称展开 / 模糊召回）：可以作为候选展示与点击，
     * 但不抢默认首位、不抢空格——字面优先，只有用户主动点击才上屏。
     */
    val auxiliary: Boolean = false,
)

/**
 * 纯 Kotlin 拼音候选引擎（无 Android 依赖，便于 JVM 单测）。
 *
 * 召回规则与桌面语料字段对齐：
 *  - dictionary: reading（全拼）/ abbreviation（缩写）/ frequency / weight
 *  - phrases: triggerCode（触发拼音）/ usageCount
 * 排序：完全匹配 > 缩写匹配 > 前缀匹配；同分按本地使用次数、语料权重、文本排序。
 */
object PinyinEngine {
    private const val MAX_PREFIX_PENALTY = 120

    /** 内置基础词库：保证未同步任何语料时也能完成常用中文输入。 */
    val builtinWords: List<ImeWord> = listOf(
        w("你好", "nihao"), w("您好", "ninhao"), w("我们", "women"), w("你们", "nimen"),
        w("他们", "tamen"), w("今天", "jintian"), w("明天", "mingtian"), w("现在", "xianzai"),
        w("谢谢", "xiexie"), w("不客气", "bukeqi"), w("可以", "keyi"), w("时间", "shijian"),
        w("中国", "zhongguo"), w("手机", "shouji"), w("电脑", "diannao"), w("输入", "shuru"),
        w("测试", "ceshi"), w("语音", "yuyin"), w("录音", "luyin"), w("文件", "wenjian"),
        w("同步", "tongbu"), w("设备", "shebei"), w("键盘", "jianpan"), w("桌面", "zhuomian"),
        w("工作", "gongzuo"), w("生活", "shenghuo"), w("学习", "xuexi"), w("会议", "huiyi"),
        w("项目", "xiangmu"), w("客户", "kehu"), w("完成", "wancheng"), w("开始", "kaishi"),
        w("结束", "jieshu"), w("问题", "wenti"), w("方案", "fangan"), w("数据", "shuju"),
        w("系统", "xitong"), w("搜索", "sousuo"), w("浏览器", "liulanqi"), w("短信", "duanxin"),
        w("发送", "fasong"), w("接收", "jieshou"), w("复制", "fuzhi"), w("粘贴", "zhantie"),
        w("历史", "lishi"), w("设置", "shezhi"), w("打开", "dakai"), w("关闭", "guanbi"),
        w("确定", "queding"), w("取消", "quxiao"), w("一个", "yige"), w("这个", "zhege"),
        w("那个", "nage"), w("什么", "shenme"), w("怎么", "zenme"), w("没有", "meiyou"),
        w("知道", "zhidao"), w("已经", "yijing"), w("还是", "haishi"), w("因为", "yinwei"),
        w("所以", "suoyi"), w("但是", "danshi"), w("然后", "ranhou"), w("需要", "xuyao"),
        w("分析", "fenxi"), w("推进", "tuijin"), w("落地", "luodi"), w("生产", "shengchan"),
        w("日志", "rizhi"), w("打包", "dabao"), w("部署", "bushu"), w("版本", "banben"),
        w("功能", "gongneng"), w("体验", "tiyan"), w("用户", "yonghu"), w("产品", "chanpin"),
        w("设计", "sheji"), w("开发", "kaifa"), w("测试环境", "ceshihuanjing"), w("发布", "fabu"),
        w("觉得", "juede"), w("感觉", "ganjue"), w("非常", "feichang"), w("特别", "tebie"),
        w("可能", "keneng"), w("应该", "yinggai"), w("希望", "xiwang"), w("建议", "jianyi"),
        w("支持", "zhichi"), w("更新", "gengxin"), w("内容", "neirong"), w("信息", "xinxi"),
        w("电话", "dianhua"), w("地址", "dizhi"), w("名字", "mingzi"), w("朋友", "pengyou"),
        w("公司", "gongsi"), w("部门", "bumen"), w("领导", "lingdao"), w("同事", "tongshi"),
        w("上午", "shangwu"), w("下午", "xiawu"), w("晚上", "wanshang"), w("周末", "zhoumo"),
        w("你好吗", "nihaoma"), w("没问题", "meiwenti"), w("辛苦了", "xinkule"),
        // 单字兜底
        w("你", "ni"), w("我", "wo"), w("他", "ta"), w("她", "ta"), w("的", "de"),
        w("了", "le"), w("是", "shi"), w("在", "zai"), w("有", "you"), w("和", "he"),
        w("不", "bu"), w("人", "ren"), w("这", "zhe"), w("那", "na"), w("中", "zhong"),
        w("国", "guo"), w("好", "hao"), w("吗", "ma"), w("吧", "ba"), w("呢", "ne"),
        w("就", "jiu"), w("都", "dou"), w("也", "ye"), w("很", "hen"), w("要", "yao"),
        w("会", "hui"), w("能", "neng"), w("说", "shuo"), w("去", "qu"), w("来", "lai"),
        w("到", "dao"), w("看", "kan"), w("听", "ting"), w("写", "xie"), w("读", "du"),
        w("女", "nv"), w("绿", "lv"), w("吃", "chi"), w("喝", "he"), w("买", "mai"),
        w("做", "zuo"), w("给", "gei"), w("让", "rang"), w("对", "dui"), w("从", "cong"),
    )

    private fun w(text: String, pinyin: String) = ImeWord(text, pinyin)

    /** 字母 → 九宫格数字（2=abc … 9=wxyz），用于折叠外屏的 T9 拼音输入。 */
    fun toDigits(pinyin: String): String {
        val out = StringBuilder(pinyin.length)
        for (ch in pinyin) {
            out.append(
                when (ch) {
                    in "abc" -> '2'
                    in "def" -> '3'
                    in "ghi" -> '4'
                    in "jkl" -> '5'
                    in "mno" -> '6'
                    in "pqrs" -> '7'
                    in "tuv" -> '8'
                    in "wxyz" -> '9'
                    else -> return ""
                },
            )
        }
        return out.toString()
    }

    /**
     * 九宫格（T9）候选：输入数字序列，与词/短语的拼音数字串做完全或前缀匹配。
     * 排序规则与 candidates 一致。
     */
    fun candidatesT9(
        digits: String,
        words: List<ImeWord>,
        phrases: List<ImePhrase>,
        usage: Map<String, Int> = emptyMap(),
        limit: Int = 24,
    ): List<ImeCandidate> {
        val query = digits.filter { it in '2'..'9' }
        if (query.isEmpty()) return emptyList()

        val ranked = ArrayList<Pair<Int, ImeCandidate>>()
        for (word in words) {
            val pinyin = toDigits(normalize(word.pinyin))
            if (pinyin.isEmpty()) continue
            val abbreviation = toDigits(normalize(word.abbreviation))
            val base = when {
                pinyin == query -> 1000
                abbreviation.isNotEmpty() && abbreviation == query -> 920
                pinyin.startsWith(query) ->
                    700 - (pinyin.length - query.length).coerceAtMost(MAX_PREFIX_PENALTY)
                abbreviation.isNotEmpty() && abbreviation.startsWith(query) ->
                    600 - (abbreviation.length - query.length).coerceAtMost(MAX_PREFIX_PENALTY)
                else -> -1
            }
            if (base < 0) continue
            val usageBoost = (usage[word.text] ?: 0) * 8
            val bonus = word.frequency / 30 + (word.weight * 10).toInt() + usageBoost
            ranked.add(
                base + bonus to ImeCandidate(
                    text = word.text,
                    commitText = word.text,
                    hint = "词",
                    isPhrase = false,
                    score = base + bonus,
                ),
            )
        }

        for (phrase in phrases) {
            if (phrase.content.isBlank()) continue
            val trigger = toDigits(normalize(phrase.trigger))
            if (trigger.isEmpty()) continue
            val base = when {
                trigger == query -> 2000
                trigger.startsWith(query) ->
                    1500 - (trigger.length - query.length).coerceAtMost(MAX_PREFIX_PENALTY)
                else -> -1
            }
            if (base < 0) continue
            val bonus = phrase.usageCount * 10 + (usage[phrase.content] ?: 0) * 8
            ranked.add(
                base + bonus to ImeCandidate(
                    text = phrase.title.ifBlank { phrase.content.take(8) },
                    commitText = phrase.content,
                    hint = "短语",
                    isPhrase = true,
                    score = base + bonus,
                ),
            )
        }

        return ranked
            .sortedWith(
                compareByDescending<Pair<Int, ImeCandidate>> { it.first }
                    .thenByDescending { usage[it.second.commitText] ?: 0 }
                    .thenBy { it.second.commitText },
            )
            .distinctBy { it.second.commitText }
            .take(limit)
            .map { it.second }
    }

    /** 去音调、去分隔符，ü 统一为 v（与桌面 reading 的 ASCII 表示一致）。 */
    fun normalize(raw: String): String {
        val lower = raw.lowercase()
        val out = StringBuilder(lower.length)
        for (ch in lower) {
            when {
                ch in 'a'..'z' -> out.append(ch)
                ch == 'ü' -> out.append('v')
                ch == ':' -> Unit // 兼容 "u:" 写法
                ch == '\'' || ch == ' ' || ch == '-' || ch == '|' -> Unit
                else -> Unit
            }
        }
        return out.toString()
    }

    fun candidates(
        input: String,
        words: List<ImeWord>,
        phrases: List<ImePhrase>,
        usage: Map<String, Int> = emptyMap(),
        limit: Int = 24,
    ): List<ImeCandidate> {
        val query = normalize(input)
        if (query.isEmpty()) return emptyList()
        // 底层音韵键：让 celue≡celve、liou≡liu 等等价拼写也能召回词库标准读音，
        // 与桌面引擎一致；同时要求音节边界对齐（zhangwei ≠ zhangui），
        // 近音（an/ang、lu/lv）不会被折叠。
        val queryKey = PinyinOrthography.phonemicKey(query)

        val ranked = ArrayList<Pair<Int, ImeCandidate>>()
        for (word in words) {
            val pinyin = normalize(word.pinyin)
            if (pinyin.isEmpty()) continue
            val abbreviation = normalize(word.abbreviation)
            val exactAbbreviation = abbreviation.isNotEmpty() && abbreviation == query
            val prefixAbbreviation = abbreviation.isNotEmpty() &&
                abbreviation != query && abbreviation.startsWith(query)
            val base = when {
                pinyin == query -> 1000
                PinyinOrthography.phonemicKey(pinyin) == queryKey &&
                    PinyinOrthography.syllablesEquivalent(query, pinyin) -> 985
                exactAbbreviation -> 920
                pinyin.startsWith(query) ->
                    700 - (pinyin.length - query.length).coerceAtMost(MAX_PREFIX_PENALTY)
                prefixAbbreviation ->
                    600 - (abbreviation.length - query.length).coerceAtMost(MAX_PREFIX_PENALTY)
                else -> -1
            }
            if (base < 0) continue
            val usageBoost = (usage[word.text] ?: 0) * 8
            val bonus = word.frequency / 30 + (word.weight * 10).toInt() + usageBoost
            ranked.add(
                base + bonus to ImeCandidate(
                    text = word.text,
                    commitText = word.text,
                    hint = "词",
                    isPhrase = false,
                    score = base + bonus,
                    // 简称展开只出候选：不占默认首位、不抢空格。
                    auxiliary = exactAbbreviation || prefixAbbreviation,
                ),
            )
        }

        for (phrase in phrases) {
            if (phrase.content.isBlank()) continue
            val trigger = normalize(phrase.trigger)
            if (trigger.isEmpty()) continue
            val base = when {
                trigger == query -> 2000
                trigger.startsWith(query) ->
                    1500 - (trigger.length - query.length).coerceAtMost(MAX_PREFIX_PENALTY)
                else -> -1
            }
            if (base < 0) continue
            val bonus = phrase.usageCount * 10 + (usage[phrase.content] ?: 0) * 8
            ranked.add(
                base + bonus to ImeCandidate(
                    text = phrase.title.ifBlank { phrase.content.take(8) },
                    commitText = phrase.content,
                    hint = "短语",
                    isPhrase = true,
                    score = base + bonus,
                ),
            )
        }

        return ranked
            .sortedWith(
                compareByDescending<Pair<Int, ImeCandidate>> { it.first }
                    .thenByDescending { usage[it.second.commitText] ?: 0 }
                    .thenBy { it.second.commitText },
            )
            .distinctBy { it.second.commitText }
            .take(limit)
            .map { it.second }
    }
}
