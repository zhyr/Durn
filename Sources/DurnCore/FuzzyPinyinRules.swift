import Foundation
import DurnProtocol

// MARK: - 模糊音规则

/// 一组可开关的模糊音规则：把容易混淆的声母 / 韵母视为等价拼写。
/// 实现是音节级变换：先按 `PinyinSyllables.segmentation` 切成合法音节，
/// 再逐音节替换，最后整串重新做音节切分校验。这样不会像全局字符串替换
/// 那样把 `zhang` 里的 `ang` 和别的音节粘成一个非法拼写。
///
/// 与「拼音习惯纠错」的关系：
/// - `PinyinHabitCorrector` 里原有的规则是 Durn 自有的键盘/拼写错误习惯；
/// - 这里补充的是汉语母语者成体系的模糊音（平翘舌、前后鼻音、n/l、f/h…），
///   每组都可以由用户在「偏好设置 → 常规 → 模糊音」单独开关，
///   且优先级低于用户已经确认过的修正（habitCounts 加成）。
public struct FuzzyPinyinGroup: Codable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var note: String
    public var defaultEnabled: Bool
    /// 这一组在 `PinyinHabitCorrector` 里对应的历史 rule id，用于统一开关。
    public var legacyRuleIDs: [String]

    public init(id: String, name: String, note: String,
                defaultEnabled: Bool, legacyRuleIDs: [String]) {
        self.id = id
        self.name = name
        self.note = note
        self.defaultEnabled = defaultEnabled
        self.legacyRuleIDs = legacyRuleIDs
    }
}

public enum FuzzyPinyinRules {
    public static let groups: [FuzzyPinyinGroup] = [
        FuzzyPinyinGroup(
            id: "retroflex", name: "平翘舌 zh/z · ch/c · sh/s",
            note: "zh 与 z、ch 与 c、sh 与 s 互认，例如 zhang 也能打出 zang。",
            defaultEnabled: true,
            legacyRuleIDs: ["retroflex-flat", "retroflex-insert"]
        ),
        FuzzyPinyinGroup(
            id: "nasal", name: "前后鼻音 in/ing · en/eng · an/ang",
            note: "in 与 ing、en 与 eng、an 与 ang 互认，例如 zheng 也能打出 zhen。",
            defaultEnabled: true,
            legacyRuleIDs: ["nasal-flat", "nasal-add"]
        ),
        FuzzyPinyinGroup(
            id: "umlaut", name: "ü/v/u 输入习惯",
            note: "用 v 输入 ü，例如 celue 也能打出策略；lü 与 lu 互认。",
            defaultEnabled: true,
            legacyRuleIDs: ["u-to-v", "v-to-u"]
        ),
        FuzzyPinyinGroup(
            id: "umlaut-context", name: "条件省略 j/q/x/y + ü",
            note: "j、q、x、y 后的 ü 写作 u，键入 jv/qv/xv/yv 也能打出对应汉字。",
            defaultEnabled: true,
            legacyRuleIDs: ["orthography-contextual"]
        ),
        FuzzyPinyinGroup(
            id: "zero-initial", name: "零声母 i/u/ü 补写",
            note: "键入 in、ue、ve 等裸韵母时，按 yin、yue、yuan 等标准拼写找词。",
            defaultEnabled: true,
            legacyRuleIDs: ["orthography-zero-initial"]
        ),
        FuzzyPinyinGroup(
            id: "contraction", name: "韵母缩写 iou/uei/uen",
            note: "键入 liou、guei、luen 完整韵母时，按 liu、gui、lun 找词。",
            defaultEnabled: true,
            legacyRuleIDs: ["orthography-contraction"]
        ),
        FuzzyPinyinGroup(
            id: "vowel", name: "韵母混淆 iu/ui · ie/ei · ou/uo",
            note: "iu 与 ui、ie 与 ei、ou 与 uo 互认，例如 dou 也能打出 duo。",
            defaultEnabled: true,
            legacyRuleIDs: ["vowel-confusion"]
        ),
        FuzzyPinyinGroup(
            id: "initial-nl", name: "声母 n/l 模糊",
            note: "n 与 l 互认，例如 lan 也能打出 nan。",
            defaultEnabled: true,
            legacyRuleIDs: []
        ),
        FuzzyPinyinGroup(
            id: "initial-rl", name: "声母 r/l 模糊",
            note: "r 与 l 互认，例如 le 也能打出 re。",
            defaultEnabled: false,
            legacyRuleIDs: []
        ),
        FuzzyPinyinGroup(
            id: "initial-fh", name: "声母 f/h、hu/fu 模糊",
            note: "f 与 h 互认，例如 hang 也能打出 fang。",
            defaultEnabled: false,
            legacyRuleIDs: []
        ),
        FuzzyPinyinGroup(
            id: "final-o", name: "韵母 o/uo/ou 模糊",
            note: "o、uo、ou 互认，例如 dou 也能打出 duo。",
            defaultEnabled: false,
            legacyRuleIDs: []
        ),
        FuzzyPinyinGroup(
            id: "adjacent-key", name: "QWERTY 相邻键误触",
            note: "按相邻键打错时，仍尝试给出原本想输入的候选。",
            defaultEnabled: true,
            legacyRuleIDs: ["adjacent-key"]
        ),
        FuzzyPinyinGroup(
            id: "typo", name: "漏字 / 换位 / 多打元音",
            note: "漏字母、字母顺序颠倒或多打元音时，仍尝试给出候选。",
            defaultEnabled: true,
            legacyRuleIDs: ["missing-letter", "transposition", "extra-vowel"]
        )
    ]

    /// 默认开关以 DurnProtocol 的设置模型为准，避免 UI 与算法各存一份。
    public static var defaultEnabledIDs: Set<String> {
        DurnFuzzyPinyin.defaultEnabledRules.intersection(Set(groups.map { $0.id }))
    }

    /// nil → 使用默认启用组；空集合 → 全部关闭；未知 id 直接忽略。
    /// 这样旧版本 settings JSON 没有该键时会走 `decodeIfPresent` 的默认值，
    /// 不会把用户已有偏好清空。
    public static func resolved(_ configured: Set<String>?) -> Set<String> {
        guard let configured = configured else { return defaultEnabledIDs }
        return configured.intersection(Set(groups.map { $0.id }))
    }

    public static func groupID(forRule rule: String) -> String? {
        if rule.hasPrefix("fuzzy-") { return String(rule.dropFirst("fuzzy-".count)) }
        return groups.first { $0.legacyRuleIDs.contains(rule) }?.id
    }

    /// 单音节模糊变换。返回的每个结果都必须仍是合法音节；
    /// `PinyinHabitCorrector.add` 还会对整串再做一次音节切分校验。
    /// - 返回：(新拼写, rule id, 置信度)
    public static func variants(for syllable: String, enabled: Set<String>) -> [(String, String, Double)] {
        guard !syllable.isEmpty else { return [] }
        var out: [(String, String, Double)] = []
        var seen = Set<String>()

        func emit(_ value: String, _ group: String, _ confidence: Double) {
            guard enabled.contains(group), value != syllable, !seen.contains(value),
                  PinyinSyllables.all.contains(value) else { return }
            seen.insert(value)
            out.append((value, "fuzzy-\(group)", confidence))
        }

        // 声母替换（双向）。
        func replaceInitial(_ from: String, _ to: String, group: String, confidence: Double) {
            guard syllable.hasPrefix(from) else { return }
            emit(to + syllable.dropFirst(from.count), group, confidence)
        }
        if enabled.contains("retroflex") {
            for (flat, retro) in [("z", "zh"), ("c", "ch"), ("s", "sh")] {
                replaceInitial(retro, flat, group: "retroflex", confidence: 0.82)
                if !syllable.hasPrefix(retro) {
                    replaceInitial(flat, retro, group: "retroflex", confidence: 0.80)
                }
            }
        }
        if enabled.contains("initial-nl") {
            replaceInitial("n", "l", group: "initial-nl", confidence: 0.74)
            replaceInitial("l", "n", group: "initial-nl", confidence: 0.74)
        }
        if enabled.contains("initial-rl") {
            replaceInitial("r", "l", group: "initial-rl", confidence: 0.70)
            replaceInitial("l", "r", group: "initial-rl", confidence: 0.70)
        }
        if enabled.contains("initial-fh") {
            replaceInitial("f", "h", group: "initial-fh", confidence: 0.70)
            replaceInitial("h", "f", group: "initial-fh", confidence: 0.70)
        }

        // 韵母替换（双向）。长后缀优先，避免 iang 先被 ang 命中。
        let finals: [(String, String, String, Double)] = [
            ("iang", "ian", "nasal", 0.80), ("uang", "uan", "nasal", 0.80),
            ("ing", "in", "nasal", 0.80), ("eng", "en", "nasal", 0.80),
            ("ang", "an", "nasal", 0.80),
            ("iu", "ui", "vowel", 0.74), ("ie", "ei", "vowel", 0.74),
            ("ou", "uo", "final-o", 0.68), ("uo", "o", "final-o", 0.68),
            ("v", "u", "umlaut", 0.89), ("u", "v", "umlaut", 0.89)
        ]
        for (from, to, group, confidence) in finals where enabled.contains(group) {
            guard syllable.hasSuffix(from) else { continue }
            let prefix = syllable.dropLast(from.count)
            emit(prefix + to, group, confidence)
        }
        // lu/lv、nu/nv 这类整体替换，后缀规则已覆盖；再补 lve→lue 之类的
        // 由音节表校验，非法拼写（lue）会被自动丢弃，不会污染候选。
        return out
    }

    /// 模糊音归一化键：用于「同音跨串泛化」的放宽比较。
    /// 比 `PinyinHabitCorrector.readingKey` 更激进，只在用户显式开启相应组时才折叠。
    public static func fuzzyReadingKey(_ value: String, enabled: Set<String>) -> String {
        guard let parts = PinyinSyllables.segmentation(value.lowercased()) else {
            return PinyinHabitCorrector.readingKey(value)
        }
        let collapsed: [String] = parts.map { syllable in
            var result = syllable
            if enabled.contains("retroflex") {
                for (retro, flat) in [("zh", "z"), ("ch", "c"), ("sh", "s")] {
                    if result.hasPrefix(retro) { result = flat + result.dropFirst(2); break }
                }
            }
            if enabled.contains("nasal"), result.hasSuffix("ng") { result.removeLast(2); result += "n" }
            if enabled.contains("umlaut") { result = result.replacingOccurrences(of: "v", with: "u") }
            if enabled.contains("initial-nl") {
                if result.hasPrefix("l") { result = "n" + result.dropFirst() }
            }
            return result
        }
        return collapsed.joined()
    }
}
