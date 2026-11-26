import Foundation
import DurnProtocol

// MARK: - 鼠须管 / Rime 模糊音策略

/// 一组可开关的模糊音规则。设计对齐 Rime `speller/algebra` 的
/// 派生思路（模糊声母 / 韵母替换），但实现是 Durn 自有的音节级变换：
/// 先按 `PinyinSyllables.segmentation` 切成合法音节，再逐音节替换，
/// 最后整串重新做音节切分校验。这样不会像全局字符串替换那样
/// 把 `zhang` 里的 `ang` 和别的音节粘成一个非法拼写。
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
            note: "南方口音与漏打 h：zhang↔zang、cheng↔ceng、shi↔si",
            defaultEnabled: true,
            legacyRuleIDs: ["retroflex-flat", "retroflex-insert"]
        ),
        FuzzyPinyinGroup(
            id: "nasal", name: "前后鼻音 in/ing · en/eng · an/ang",
            note: "zheng↔zhen、jin↔jing、ian↔iang、uan↔uang",
            defaultEnabled: true,
            legacyRuleIDs: ["nasal-flat", "nasal-add"]
        ),
        FuzzyPinyinGroup(
            id: "umlaut", name: "ü/v/u 输入习惯",
            note: "词库用 v 表示 ü：celue→celve→策略，lü/nü 与 lu/nu 互认",
            defaultEnabled: true,
            legacyRuleIDs: ["u-to-v", "v-to-u"]
        ),
        FuzzyPinyinGroup(
            id: "vowel", name: "韵母混淆 iu/ui · ie/ei · ou/uo",
            note: "汉语母语者高频拼写错误，非任意字母替换",
            defaultEnabled: true,
            legacyRuleIDs: ["vowel-confusion"]
        ),
        FuzzyPinyinGroup(
            id: "initial-nl", name: "声母 n/l 模糊",
            note: "nan↔lan、ni↔li；部分方言区 n、l 不分",
            defaultEnabled: true,
            legacyRuleIDs: []
        ),
        FuzzyPinyinGroup(
            id: "initial-rl", name: "声母 r/l 模糊",
            note: "re↔le、ran↔lan；借鉴 Rime 常见模糊音配置",
            defaultEnabled: false,
            legacyRuleIDs: []
        ),
        FuzzyPinyinGroup(
            id: "initial-fh", name: "声母 f/h（含 hu/fu）模糊",
            note: "fang↔hang、fu↔hu；借鉴 Rime 常见模糊音配置",
            defaultEnabled: false,
            legacyRuleIDs: []
        ),
        FuzzyPinyinGroup(
            id: "final-o", name: "韵母 o/uo/ou 模糊",
            note: "bo↔buo、duo↔dou；部分方言区混淆",
            defaultEnabled: false,
            legacyRuleIDs: []
        ),
        FuzzyPinyinGroup(
            id: "adjacent-key", name: "QWERTY 相邻键误触",
            note: "按物理键位替换，低置信度，只在音节仍合法时保留",
            defaultEnabled: true,
            legacyRuleIDs: ["adjacent-key"]
        ),
        FuzzyPinyinGroup(
            id: "typo", name: "漏字 / 换位 / 多打元音",
            note: "最低置信度兜底，避免把英文缩写误判为拼音",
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
