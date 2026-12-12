import Foundation

// MARK: - 普通话音节表

/// 与 `Sources/DurnEngineC/durn_engine.cpp` 的 kSyllableText 保持一致（不含声调）。
/// Swift 侧独立一份是为了让纠错算法可脱离 C++ 引擎单测；两份表都只包含标准
/// 音节，新增音节必须同步修改，否则 `isPinyinSequence` 会误判合法拼写为错误。
public enum PinyinSyllables {
    public static let all: Set<String> = {
        let table = """
        a ai an ang ao
        ba bai ban bang bao bei ben beng bi bian biao bie bin bing bo bu
        ca cai can cang cao ce cen ceng cha chai chan chang chao che chen cheng chi chong chou chu
        chuai chuan chuang chui chun chuo ci cong cou cu cuan cui cun cuo
        da dai dan dang dao de dei den deng di dia dian diao die ding diu dong dou du duan dui dun duo
        e ei en eng er
        fa fan fang fei fen feng fo fou fu
        ga gai gan gang gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo
        ha hai han hang hao he hei hen heng hong hou hu hua huai huan huang hui hun huo
        ji jia jian jiang jiao jie jin jing jiong jiu ju juan jue jun
        ka kai kan kang kao ke kei ken keng kong kou ku kua kuai kuan kuang kui kun kuo
        la lai lan lang lao le lei leng li lia lian liang liao lie lin ling liu long lou lu luan lun luo lv lve
        ma mai man mang mao me mei men meng mi mian miao mie min ming miu mo mou mu
        na nai nan nang nao ne nei nen neng ni nian niang niao nie nin ning niu nong nou nu nuan nuo nv nve
        o ou
        pa pai pan pang pao pei pen peng pi pian piao pie pin ping po pou pu
        qi qia qian qiang qiao qie qin qing qiong qiu qu quan que qun
        ran rang rao re ren reng ri rong rou ru ruan rui run ruo
        sa sai san sang sao se sen seng sha shai shan shang shao she shei shen sheng shi shou shu
        shua shuai shuan shuang shui shun shuo si song sou su suan sui sun suo
        ta tai tan tang tao te teng ti tian tiao tie ting tong tou tu tuan tui tun tuo
        wa wai wan wang wei wen weng wo wu
        xi xia xian xiang xiao xie xin xing xiong xiu xu xuan xue xun
        ya yan yang yao ye yi yin ying yo yong you yu yuan yue yun
        za zai zan zang zao ze zei zen zeng zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong zhou zhu
        zhua zhuai zhuan zhuang zhui zhun zhuo zi zong zou zu zuan zui zun zuo
        """
        return Set(table.split(whereSeparator: { $0.isWhitespace }).map(String.init))
    }()

    /// 返回首个合法音节切分；无解返回 nil。长音节优先（xian 先于 xi|an），
    /// 与 C++ 切分器保持一致，避免同一串在两侧得到不同读音解释。
    public static func segmentation(_ text: String) -> [String]? {
        let value = text.lowercased()
        guard !value.isEmpty, value.count <= ContinuousInputParameters.sharedMaxInputLength,
              value.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 }) else { return nil }
        let chars = Array(value)
        var previous: [[String]?] = Array(repeating: nil, count: chars.count + 1)
        previous[0] = []
        for index in 0..<chars.count {
            guard let prefix = previous[index] else { continue }
            let upper = min(6, chars.count - index)
            for length in (1...upper).reversed() {
                let syllable = String(chars[index..<(index + length)])
                guard all.contains(syllable) else { continue }
                if previous[index + length] == nil {
                    previous[index + length] = prefix + [syllable]
                }
            }
        }
        return previous[chars.count]
    }

    public static func isValidSequence(_ text: String) -> Bool {
        segmentation(text) != nil
    }

    // MARK: - 显式音节边界（隔音符）

    /// 按用户敲入的隔音符切出音节段。`boundaries` 是相对输入串的字母偏移，
    /// 例如 `xian` + `[2]`（`xi'an`）→ `["xi", "an"]`；越界 / 空段视为无效。
    /// 输入串保持扁平形式，其他所有既有逻辑（纠错、回退链、学习键）都不受影响。
    public static func explicitSegments(_ text: String, boundaries: [Int]) -> [String]? {
        let value = text.lowercased()
        guard !value.isEmpty,
              value.unicodeScalars.allSatisfy({ 97...122 ~= $0.value }) else { return nil }
        let chars = Array(value)
        let offsets = Set(boundaries.filter { $0 > 0 && $0 < chars.count }).sorted()
        guard !offsets.isEmpty else { return nil }
        var segments: [String] = []
        var start = 0
        for offset in offsets {
            segments.append(String(chars[start..<offset]))
            start = offset
        }
        segments.append(String(chars[start...]))
        guard segments.count >= 2, segments.allSatisfy({ !$0.isEmpty }) else { return nil }
        return segments
    }
}

// MARK: - 拼音习惯纠错

public struct PinyinCorrection: Codable, Equatable {
    /// 修正后的合法拼音串（用它去查词库）。
    public var input: String
    /// 触发的规则标识，用于日志与单测。
    public var rule: String
    /// 置信度 0…1；由规则先验 + 本机习惯计数加成得到。
    public var confidence: Double
    public var note: String

    public init(input: String, rule: String, confidence: Double, note: String) {
        self.input = input
        self.rule = rule
        self.confidence = confidence
        self.note = note
    }
}

/// 按「中文拼音的实际错误习惯」生成修正候选，而不是通用编辑距离。
///
/// 为什么不能用 Levenshtein：拼音串本来就是音节拼接，`celue` 与 `celve`
/// 只差一个字母，但两者在汉语音节表里都合法（ce|lu|e 与 ce|lv|e），
/// 通用编辑距离会给出一堆合法却没有词条的拼写，把候选栏塞满噪音。
/// 本机 DDB 以 `v` 表示 ü（`celve` → 策略），用户按 `u` 输入习惯敲出的
/// `celue` 查不到词；因此需要明确的语言学规则把它修正成 `celve`。
/// 每条规则都有明确的汉语/键盘成因，且结果必须通过
/// `PinyinSyllables.isValidSequence` 的音节切分校验。
///
/// 典型规则：v/u(ü) 输入习惯（celue → celve → 策略，以及反向容错）、平翘舌、
/// 前后鼻音、韵母混淆、QWERTY 相邻键误触、漏字、相邻换位，以及
/// `FuzzyPinyinRules` 提供的音节级模糊音组（n/l、r/l、f/h、o/uo、iang/ian…）。
/// 另有 `PinyinOrthography` 提供的正字法等价（jv→ju、ve→yue、liou→liu），
/// 它们表示同一个音的不同写法，优先级高于纠错。全部规则按组可配置，
/// 开关见「偏好设置 → 常规 → 模糊音」。
public enum PinyinHabitCorrector {
    /// 同音归一化键：用于「同音跨串泛化」与模糊音比较。
    /// zh→z、ch→c、sh→s、ng→n、v→u，不区分音节边界。
    public static func readingKey(_ value: String) -> String {
        let lowered = value.lowercased()
        let chars = Array(lowered)
        var out = ""
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if (ch == "z" || ch == "c" || ch == "s"),
               index + 1 < chars.count, chars[index + 1] == "h" {
                out.append(ch)
                index += 2
                continue
            }
            out.append(ch == "v" ? "u" : ch)
            index += 1
        }
        return out.replacingOccurrences(of: "ng", with: "n")
    }

    /// 生成修正候选。`habitCounts` 的键格式是 `原始串|修正串`，由
    /// `PinyinHabitStore` 提供；传入空字典即为纯规则模式（单测用）。
    public static func corrections(
        for raw: String,
        limit: Int = 4,
        habitCounts: [String: Int] = [:],
        enabled: Set<String>? = nil,
        guessRulesEnabled: Bool = true
    ) -> [PinyinCorrection] {
        let active = FuzzyPinyinRules.resolved(enabled)
        let input = raw.lowercased()
        guard limit > 0, input.count >= 3,
              input.count <= ContinuousInputParameters.sharedMaxInputLength,
              input.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 }) else { return [] }
        let chars = Array(input)
        var seen = Set<String>()
        var generated: [PinyinCorrection] = []

        func add(_ value: String, rule: String, confidence: Double, note: String) {
            // 每组模糊音可独立开关；历史规则与新增 fuzzy-* 规则共用同一套开关。
            if let group = FuzzyPinyinRules.groupID(forRule: rule), !active.contains(group) { return }
            guard generated.count < 192, value != input, !seen.contains(value),
                  PinyinSyllables.isValidSequence(value) else { return }
            seen.insert(value)
            let habit = habitCounts["\(input)|\(value)"] ?? 0
            let bonus = min(0.18, Double(max(0, habit)) * 0.04)
            generated.append(PinyinCorrection(
                input: value, rule: rule,
                confidence: min(0.98, confidence + bonus), note: note
            ))
        }

        // ⓪ 正字法等价：条件 ü 省略（jv→ju）、零声母补写（ve→yue）、
        //   韵母缩写（liou→liu）。必须最先生成——liou 删一个字母也正好是 liu，
        //   若让 typo 规则先占用 seen，等价读音会被错标成「漏打字母」而降级。
        //   产出仍是合法标准拼写，走同一个 add() 校验与组开关。
        for variant in PinyinOrthography.variants(for: input, enabled: active) {
            add(variant.standard, rule: variant.rule,
                confidence: variant.confidence, note: variant.note)
        }

        // ① v / u(ü) 输入习惯：本机词库用 v 表示 ü（lve / nve），
        //    用户按普通 u 敲出 celue 时查不到「策略」，需修正成 celve。
        //    反向把 v 还原成 u 也保留，用于词库采用 u 拼写的情况。
        for (index, ch) in chars.enumerated() where ch == "u" && index > 0
                    && (chars[index - 1] == "l" || chars[index - 1] == "n") {
            var replaced = chars
            replaced[index] = "v"
            add(String(replaced), rule: "u-to-v", confidence: 0.90,
                note: "l/n 后的 u 常对应词库里的 v，即 ü")
        }
        if input.contains("v") {
            add(input.replacingOccurrences(of: "v", with: "u"), rule: "v-to-u",
                confidence: 0.86, note: "ü 输入习惯：v 还原为 u")
        }

        // ② 平翘舌：zh/z、ch/c、sh/s。全局收敛 + 逐处插入 h，覆盖部分误触。
        let flattened = input
            .replacingOccurrences(of: "zh", with: "z")
            .replacingOccurrences(of: "ch", with: "c")
            .replacingOccurrences(of: "sh", with: "s")
        add(flattened, rule: "retroflex-flat", confidence: 0.80, note: "平翘舌：翘舌收敛为平舌")
        var insertions = 0
        for (index, ch) in chars.enumerated() where insertions < 4
                    && (ch == "z" || ch == "c" || ch == "s")
                    && (index + 1 >= chars.count || chars[index + 1] != "h") {
            var inserted = chars
            inserted.insert("h", at: index + 1)
            add(String(inserted), rule: "retroflex-insert", confidence: 0.78,
                note: "平翘舌：漏打 h")
            insertions += 1
        }

        // ③ 前后鼻音：zh eng / zh en、in/ing、an/ang。
        add(input.replacingOccurrences(of: "ng", with: "n"), rule: "nasal-flat",
            confidence: 0.78, note: "前后鼻音：ng 收敛为 n")
        for (plain, nasal) in [("in", "ing"), ("en", "eng"), ("an", "ang")] {
            if input.contains(plain) {
                add(input.replacingOccurrences(of: plain, with: nasal), rule: "nasal-add",
                    confidence: 0.76, note: "前后鼻音：\(plain) → \(nasal)")
            }
        }

        // ④ 韵母混淆：都是汉语母语者实际高频的拼写错误，不是任意字母替换。
        let vowelPairs: [(String, String)] = [
            ("iu", "ui"), ("ui", "iu"),
            ("ian", "iang"), ("iang", "ian"),
            ("uan", "uang"), ("uang", "uan"),
            ("ie", "ei"), ("ei", "ie"),
            ("ou", "uo"), ("uo", "ou")
        ]
        for (from, to) in vowelPairs where input.contains(from) {
            add(input.replacingOccurrences(of: from, with: to), rule: "vowel-confusion",
                confidence: 0.72, note: "韵母习惯：\(from) → \(to)")
        }

        // ⑤ QWERTY 相邻键误触。只覆盖常见字母，避免组合爆炸。
        //    「猜测式纠错」只在整串不可切分时启用：合法拼音（nihai / zhonggu）
        //    已有完整读音，不应再被邻键变体猜测；正字法等价与模糊音不受此限。
        if guessRulesEnabled {
            let neighbors: [Character: String] = [
                "a": "qws", "b": "vgn", "c": "xdv", "d": "sfc", "e": "wrd", "f": "dgt",
                "g": "fht", "h": "gjy", "i": "uok", "j": "hkn", "k": "jlm", "l": "kmo",
                "m": "njk", "n": "bhj", "o": "ipl", "p": "ol", "q": "wa", "r": "etf",
                "s": "awed", "t": "rfg", "u": "yij", "v": "cfb", "w": "qea", "x": "zsc",
                "y": "tuh", "z": "xsa"
            ]
            for (index, ch) in chars.enumerated() {
                guard let alternatives = neighbors[ch] else { continue }
                for replacement in alternatives.prefix(3) {
                    var replaced = chars
                    replaced[index] = replacement
                    add(String(replaced), rule: "adjacent-key", confidence: 0.60,
                        note: "键位相邻：\(ch) → \(replacement)")
                }
            }

            // ⑥ 漏字 / 相邻换位 / 多打一个元音。这些是低置信度兜底，
            //    只在音节切分仍然成立时才保留（否则会把英文缩写误判成拼音）。
            //    旧实现只对 <= 16 字符生效，长串输入时整组规则静默失效；
            //    现在统一到 sharedMaxInputLength，并用生成数量上限控制每键开销。
            for index in chars.indices {
                guard generated.count < 192 else { break }
                var removed = chars
                removed.remove(at: index)
                add(String(removed), rule: "missing-letter", confidence: 0.56,
                    note: "漏打一个字母")
            }
            for index in 0..<max(0, chars.count - 1) {
                guard generated.count < 192 else { break }
                var swapped = chars
                swapped.swapAt(index, index + 1)
                if swapped == chars { continue }
                add(String(swapped), rule: "transposition", confidence: 0.60,
                    note: "相邻字母换位")
            }
            outer: for index in 0...chars.count {
                for vowel in "aeiou" {
                    guard generated.count < 192 else { break outer }
                    var inserted = chars
                    inserted.insert(vowel, at: index)
                    add(String(inserted), rule: "extra-vowel", confidence: 0.52,
                        note: "多打一个元音")
                }
            }
        }

        // ⑦ 鼠须管 / Rime 风格的音节级模糊音。按音节切分后逐音节替换，
        //    覆盖 n/l、r/l、f/h、o/uo、ang/an、iang/ian、lu/lv 等成体系规则。
        //    置信度低于用户已确认的拼写习惯，且每组都可在偏好设置里关闭。
        if let syllables = PinyinSyllables.segmentation(input) {
            for (index, syllable) in syllables.enumerated() {
                guard generated.count < 192 else { break }
                let alternatives = FuzzyPinyinRules.variants(for: syllable, enabled: active)
                for (variant, rule, confidence) in alternatives {
                    var parts = syllables
                    parts[index] = variant
                    add(parts.joined(), rule: rule, confidence: confidence,
                        note: "模糊音：\(syllable) → \(variant)")
                }
            }
        }

        return generated.sorted { lhs, rhs in
            if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
            let leftDelta = abs(lhs.input.count - input.count)
            let rightDelta = abs(rhs.input.count - input.count)
            if leftDelta != rightDelta { return leftDelta < rightDelta }
            return lhs.input < rhs.input
        }.prefix(limit).map { $0 }
    }

    /// QWERTY 同排左右邻键变体：从输入串末尾往前、每个位置先左后右，
    /// 最多返回 `max` 个合法拼音串。只用于「整串不可切分」的明显误击，
    /// 与 `corrections()` 里混合了上下/斜向、漏字换位的通用规则分开，
    /// 便于会话层把「经过校验的邻键修正」单独分层排序。
    public static func nearKeyVariants(for raw: String, max: Int = 8) -> [String] {
        let input = raw.lowercased()
        guard max > 0, input.count >= 2,
              input.count <= ContinuousInputParameters.sharedMaxInputLength,
              input.unicodeScalars.allSatisfy({ 97...122 ~= $0.value }) else { return [] }
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        var neighbors: [Character: [Character]] = [:]
        for row in rows {
            let chars = Array(row)
            for (index, ch) in chars.enumerated() {
                var list: [Character] = []
                if index > 0 { list.append(chars[index - 1]) }
                if index + 1 < chars.count { list.append(chars[index + 1]) }
                if !list.isEmpty { neighbors[ch] = list }
            }
        }
        let chars = Array(input)
        var seen = Set<String>()
        var out: [String] = []
        for index in chars.indices.reversed() {
            for replacement in neighbors[chars[index]] ?? [] {
                var variant = chars
                variant[index] = replacement
                let value = String(variant)
                guard value != input, !seen.contains(value),
                      PinyinSyllables.isValidSequence(value) else { continue }
                seen.insert(value)
                out.append(value)
                if out.count >= max { return out }
            }
        }
        return out
    }
}

// MARK: - 本机习惯计数（Local-first）

/// 记录 `原始串|修正串` 被用户上屏确认的次数。只写本机 Application Support，
/// 不联网、不随同步上传；`snapshot()` 带进程内缓存，避免每次按键读盘。
public enum PinyinHabitStore {
    private static let lock = NSLock()
    private static var cached: [String: Int]?

    public static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn/pinyin-habit.json", isDirectory: false)
    }

    public static func key(raw: String, corrected: String) -> String {
        "\(raw.lowercased())|\(corrected.lowercased())"
    }

    public static func snapshot() -> [String: Int] {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cached { return cached }
        let loaded = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
        cached = loaded
        return loaded
    }

    public static func record(raw: String, corrected: String) {
        guard !raw.isEmpty, !corrected.isEmpty, raw != corrected else { return }
        lock.lock()
        defer { lock.unlock() }
        var counts = cached ?? snapshotUnlocked()
        let entry = key(raw: raw, corrected: corrected)
        counts[entry] = min(999, (counts[entry] ?? 0) + 1)
        cached = counts
        guard let data = try? JSONEncoder().encode(counts) else { return }
        let url = fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                  withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private static func snapshotUnlocked() -> [String: Int] {
        (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
    }
}
