import Foundation

// MARK: - 拼音正字法等价与变换表

/// 汉语拼音里「同一个音、多种写法」的五种关系。
/// 参考 GB/T 16159—2012 的正字法规则与主流输入法的 speller algebra。
///
/// 与「模糊音」的边界：这里只处理**等价表示**（同一个音位的两种/多种拼写），
/// 绝不合并音韵上不同的音。`distinction` 一项专门记录必须保留的差异，
/// 由单测守住，防止后续有人把 an/ang、zi/zhi 也塞进等价表。
public enum PinyinOrthographyKind: String, CaseIterable {
    /// 输入法层面的 ü/v 替代：nv ≡ nü，lve ≡ lüe。
    case equivalent
    /// 条件性省略：j/q/x/y 后的 ü 写作 u（ju ≡ jv），n/l 后必须保留两点。
    case contextual
    /// 韵母缩写：iou→iu、uei→ui、uen→un（liou ≡ liu、guei ≡ gui、luen ≡ lun）。
    case contraction
    /// 零声母补写：i→yi、u→wu、ü→yu、iou→you、uei→wei、uen→wen。
    case zeroInitial
    /// 必须保留的音韵差异（an/ang、en/eng、ong/iong、zi/zhi、n/ng…）。不生成等价。
    case distinction
}

/// 一条正字法等价结果。
/// `original` 始终保留用户真实敲入的串，`standard` 才是拿去查词典的读音，
/// 二者不会互相覆盖——这与用户「保留原始拼写/标准拼写/音韵表示三种形式」的口径一致。
public struct PinyinOrthographyVariant: Equatable {
    public var original: String
    public var standard: String
    public var kind: PinyinOrthographyKind
    public var rule: String
    public var confidence: Double
    public var note: String

    public init(original: String, standard: String, kind: PinyinOrthographyKind,
                rule: String, confidence: Double, note: String) {
        self.original = original
        self.standard = standard
        self.kind = kind
        self.rule = rule
        self.confidence = confidence
        self.note = note
    }
}

public enum PinyinOrthography {
    // MARK: 规则数据

    /// j/q/x/y 后 ü 省略两点后写成的 u，与输入法 v 写法互认。
    /// 注意 n/l 后的 u 与 ü **不是**等价（lu「路」≠ lü「绿」），
    /// 所以这里只列 j/q/x/y，不把 n/l 收进来。
    private static let contextualUmlaut: [(String, String)] = [
        ("jv", "ju"), ("qv", "qu"), ("xv", "xu"), ("yv", "yu"),
        ("jve", "jue"), ("qve", "que"), ("xve", "xue"), ("yve", "yue"),
        ("jvan", "juan"), ("qvan", "quan"), ("xvan", "xuan"), ("yvan", "yuan"),
        ("jvn", "jun"), ("qvn", "qun"), ("xvn", "xun"), ("yvn", "yun")
    ]

    /// 音韵键用的零声母还原表：把 y/w 补写形式拆回裸韵母，统一 ü 为 v。
    /// 按长度降序匹配，保证 yuan 先于 yu、weng 先于 wen 命中。
    private static let zeroInitialPhonemic: [(String, String)] = [
        ("ueng", "ueng"), ("iang", "iang"), ("uang", "uang"),
        ("iong", "iong"), ("ying", "ing"), ("yang", "iang"), ("wang", "uang"),
        ("iao", "iao"), ("ian", "ian"), ("uai", "uai"), ("wan", "uan"),
        ("you", "iou"), ("wei", "uei"), ("wen", "uen"), ("weng", "ueng"),
        ("yvan", "van"), ("yve", "ve"), ("yvn", "vn"),
        ("yuan", "van"), ("yue", "ve"), ("yun", "vn"),
        ("yao", "iao"), ("yan", "ian"), ("wai", "uai"),
        ("yin", "in"), ("yi", "i"), ("ya", "ia"), ("ye", "ie"), ("yu", "v"),
        ("wu", "u"), ("wo", "uo"), ("wa", "ua")
    ]

    /// 标准拼写生成表：裸韵母 / 完整韵母补上 y、w 后才是词典里的标准读音。
    /// 只在音节起始位置生效，避免把 liu 里的 iu 改成 you。
    private static let zeroInitialVariants: [(String, String)] = [
        ("iou", "you"), ("uei", "wei"), ("uen", "wen"),
        ("ve", "yue"), ("van", "yuan"), ("vn", "yun"),
        ("in", "yin"), ("ie", "ye"), ("iu", "you"), ("uo", "wo"), ("ue", "yue"),
        ("i", "yi"), ("u", "wu"), ("v", "yu")
    ]

    /// 韵母缩写。iou/uei/uen 是完整韵母，单独写时不是合法音节，
    /// 所以不能走 `FuzzyPinyinRules.variants` 的音节表校验，必须在这里按串处理。
    private static let contractions: [(String, String)] = [
        ("iou", "iu"), ("uei", "ui"), ("uen", "un")
    ]

    /// 必须保留的音韵差异。这里只是显式声明边界，供诊断与单测核对；
    /// 任何等价规则都不得产出把左侧折叠成右侧的映射。
    public static let phoneticDistinctions: [(String, String, String)] = [
        ("an", "ang", "前鼻音与后鼻音是不同韵母：山 shān ≠ 商 shāng"),
        ("en", "eng", "前鼻音与后鼻音是不同韵母：人 rén ≠ 仍 réng"),
        ("in", "ing", "前鼻音与后鼻音是不同韵母：民 mín ≠ 明 míng"),
        ("ong", "iong", "不同韵母：东 dōng ≠ 穷 qióng"),
        ("zi", "zhi", "舌尖前/后元音不同：字 zì ≠ 治 zhì"),
        ("ci", "chi", "舌尖前/后元音不同：次 cì ≠ 赤 chì"),
        ("si", "shi", "舌尖前/后元音不同：四 sì ≠ 是 shì"),
        ("n", "ng", "n 是声母，ng 是韵尾：蓝 lán ≠ 狼 láng"),
        ("lu", "lv", "n/l 后 ü 必须保留两点：路 lù ≠ 绿 lǜ")
    ]

    // MARK: 等价判定

    /// 音韵键：把「原始拼写」折叠到「底层音韵表示」，内部统一用 `v` 代表 ü。
    /// 这是第三层表示，只用于比较是否同一个音，**不写回候选、不改 composition**。
    ///
    /// 处理顺序不能调换：先还原零声母与条件 ü，再展开韵母缩写，
    /// 否则 jun（j+ün）会被误当成 j+uen、you（iou）会被误当成 yu+o。
    public static func phonemicKey(_ value: String) -> String {
        let chars = Array(value.lowercased())
        var out = ""
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            let rest = String(chars[index...])

            // 1) 零声母 / 条件 ü：最长匹配优先。
            //    表里的 yvan/yve/yvn 是「y + 输入法 v」写法，直接落到 ü 音韵形式。
            if let hit = zeroInitialPhonemic.first(where: { rest.hasPrefix($0.0) }) {
                out += hit.1
                index += hit.0.count
                continue
            }
            // 2) j/q/x 后的 u(ü) 还原为 v；j/q/x + uen 实际是 ün。
            if ch == "j" || ch == "q" || ch == "x" {
                if index + 3 < chars.count,
                   String(chars[index + 1...index + 3]) == "uen" {
                    out.append(ch); out += "vn"; index += 4; continue
                }
                if index + 1 < chars.count, chars[index + 1] == "u" {
                    out.append(ch); out.append("v"); index += 2; continue
                }
            }
            // 3) n/l + ue 是 üe（lue≡lve、nue≡nve），n/l 后两点不能省。
            //    lue 不是合法单音节，只有按 üe 解释才说得通。
            //    luen 例外：它是 uen 缩写形式（luen≡lun），ue 后的 n 属于韵尾。
            if (ch == "l" || ch == "n"), index + 2 < chars.count,
               String(chars[index + 1...index + 2]) == "ue",
               (index + 3 >= chars.count || chars[index + 3] != "n") {
                out.append(ch); out += "ve"; index += 3; continue
            }
            // 4) 韵母缩写展开。j/q/x 后的 un 已在步骤 2 变成 ün，不会走到这里。
            if ch == "i", index + 1 < chars.count, chars[index + 1] == "u" {
                out += "iou"; index += 2; continue
            }
            if ch == "u", index + 1 < chars.count, chars[index + 1] == "i" {
                out += "uei"; index += 2; continue
            }
            if ch == "u", index + 1 < chars.count, chars[index + 1] == "n" {
                out += "uen"; index += 2; continue
            }
            out.append(ch)
            index += 1
        }
        return out
    }

    /// 严格等价：只有底层音韵键相同才算等价。
    /// 刻意**不**折叠 zh/z、ng/n，避免把「近似音」当成「同一个音」。
    public static func areEquivalent(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.lowercased()
        let right = rhs.lowercased()
        guard left != right else { return false }
        return phonemicKey(left) == phonemicKey(right)
    }

    /// 哪些规则的产出属于「等价」而不是「纠错」，用于候选分层。
    public static func isEquivalenceRule(_ rule: String) -> Bool {
        rule == "u-to-v" || rule == "v-to-u" || rule.hasPrefix("orthography-")
    }

    // MARK: 等价读音生成

    /// 按启用的规则组生成等价标准拼写。输入允许是非标准串（liou / van / vn），
    /// 本函数不要求它本身是合法音节序列；产出则是可以直接查词典的标准拼写。
    public static func variants(
        for input: String,
        enabled: Set<String>
    ) -> [PinyinOrthographyVariant] {
        let value = input.lowercased()
        guard !value.isEmpty,
              value.unicodeScalars.allSatisfy({ $0.value >= 97 && $0.value <= 122 }) else { return [] }
        var out: [PinyinOrthographyVariant] = []
        var seen = Set<String>()

        func emit(_ standard: String, kind: PinyinOrthographyKind,
                  rule: String, confidence: Double, note: String) {
            guard standard != value, !seen.contains(standard),
                  PinyinSyllables.isValidSequence(standard) else { return }
            seen.insert(standard)
            out.append(PinyinOrthographyVariant(
                original: value, standard: standard, kind: kind,
                rule: rule, confidence: confidence, note: note))
        }

        // ① 条件性 ü 省略：j/q/x/y + v → j/q/x/y + u。
        if enabled.contains("umlaut-context") {
            // 长串优先，避免 jv 先命中 jve 的前缀。
            let ordered = contextualUmlaut.sorted { $0.0.count > $1.0.count }
            for (from, to) in ordered where value.contains(from) {
                emit(value.replacingOccurrences(of: from, with: to),
                     kind: .contextual, rule: "orthography-contextual",
                     confidence: 0.90, note: "条件省略：\(from) → \(to)（j/q/x/y 后 ü 写作 u）")
            }
        }

        // ② 零声母补写：只在音节起始位置，避免 liu → you 这类误伤。
        if enabled.contains("zero-initial") {
            let ordered = zeroInitialVariants.sorted { $0.0.count > $1.0.count }
            for (from, to) in ordered where value.hasPrefix(from) {
                let standard = to + value.dropFirst(from.count)
                emit(standard, kind: .zeroInitial, rule: "orthography-zero-initial",
                     confidence: 0.88, note: "零声母：\(from) → \(to)")
            }
        }

        // ③ 韵母缩写：iou→iu、uei→ui、uen→un（可出现在任意音节）。
        if enabled.contains("contraction") {
            for (from, to) in contractions where value.contains(from) {
                emit(value.replacingOccurrences(of: from, with: to),
                     kind: .contraction, rule: "orthography-contraction",
                     confidence: 0.86, note: "韵母缩写：\(from) → \(to)")
            }
        }

        return out.sorted { $0.confidence > $1.confidence }
    }
}
