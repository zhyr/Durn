import Foundation
import DurnProtocol

/// 选中候选后的英文扩展内容（PRD 4.2 / readme「学单词模式」）。
/// 数据完全本地：内置词表 + 用户自定义 JSON，不发起任何网络请求。
public struct EnglishGloss: Codable, Equatable {
    public var primary: String
    public var partOfSpeech: String?
    public var meaning: String?
    public var examples: [String]
    public var extensions: [String]

    public init(
        primary: String,
        partOfSpeech: String? = nil,
        meaning: String? = nil,
        examples: [String] = [],
        extensions: [String] = []
    ) {
        self.primary = primary
        self.partOfSpeech = partOfSpeech
        self.meaning = meaning
        self.examples = examples
        self.extensions = extensions
    }
}

public final class EnglishGlossary {
    /// 用户自定义词表（或显式 entries）；默认构造时为空，查词时再叠加随包数据。
    private var customEntries: [String: EnglishGloss] = [:]
    private var customReverse: [String: EnglishGloss] = [:]
    private let usesBundled: Bool

    /// 默认构造 = 随包中英词表 + 内置手工词条。随包词表由
    /// `scripts/data/build-english-glossary.py` 从 hallelujahIM 分发的
    /// CC-CEDICT（dictionary/cedict.json）生成，覆盖 11 万条中文词/短语的
    /// 真实英文释义；内置手工词条带真实例句，优先于随包数据。
    /// 用户也可把自有 JSON 放到 `~/Library/Application Support/Durn/glossary.json`，
    /// 由控制器 `merge` 覆盖以上两项。显式传入 entries 时保持调用方语义。
    ///
    /// 随包词表是 10MB JSON：这里只做静态懒加载，控制器 init / 输入法切换
    /// 绝不解析；`preload()` 在进程启动后后台预解析，避免第一次选词时卡主线程。
    private static let bundled: (entries: [String: EnglishGloss], reverse: [String: EnglishGloss]) = {
        var merged: [String: EnglishGloss] = [:]
        if let url = resourceURL(name: "english-glossary", ext: "json"),
           let loaded = try? EnglishGlossary.loadCustom(from: url) {
            merged = loaded
        }
        for (key, value) in EnglishGlossary.builtIn { merged[key] = value }
        return (merged, makeReverse(merged))
    }()

    /// 资源定位：安装包内走 Bundle.main；命令行回放 / 单元测试没有 App bundle 时，
    /// 退化到 `DURN_ASSETS_DIR` 或仓库 `assets/`，保证回放使用与生产相同的词表与词频。
    private static func resourceURL(name: String, ext: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext) { return url }
        var candidates: [URL] = []
        if let dir = ProcessInfo.processInfo.environment["DURN_ASSETS_DIR"] {
            candidates.append(URL(fileURLWithPath: dir).appendingPathComponent("\(name).\(ext)"))
        }
        candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("assets/\(name).\(ext)"))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static let preloadLock = NSLock()
    private static var didPreload = false

    /// 后台预解析随包词表；失败/缺少资源时静默退化为内置词条。
    /// 进程内只触发一次：控制器会随客户端反复创建，不能每次 init 都排队解析。
    public static func preload() {
        preloadLock.lock()
        if didPreload {
            preloadLock.unlock()
            return
        }
        didPreload = true
        preloadLock.unlock()
        DispatchQueue.global(qos: .utility).async { _ = EnglishGlossary.bundled }
    }

    private static func makeReverse(_ source: [String: EnglishGloss]) -> [String: EnglishGloss] {
        var reverse: [String: EnglishGloss] = [:]
        for gloss in source.values {
            reverse[gloss.primary.lowercased()] = gloss
        }
        return reverse
    }

    public init(entries: [String: EnglishGloss]? = nil) {
        if let explicit = entries {
            customEntries = explicit
            customReverse = EnglishGlossary.makeReverse(explicit)
            usesBundled = false
        } else {
            usesBundled = true
        }
    }

    /// 自定义项 > 内置手工词条 > 随包 CC-CEDICT。
    /// 内置词条先查，命中时不会触发 10MB 随包词表解析。
    private func lookup(_ key: String) -> EnglishGloss? {
        if let hit = customEntries[key] { return hit }
        if let hit = customReverse[key.lowercased()] { return hit }
        guard usesBundled else { return nil }
        if let hit = EnglishGlossary.builtIn[key] { return hit }
        let bundle = EnglishGlossary.bundled
        if let hit = bundle.entries[key] { return hit }
        return bundle.reverse[key.lowercased()]
    }

    /// 中文候选 → 英文释义；英文候选 → 该词本身（详情区展示中文释义与例句）。
    /// 未收录的纯 ASCII 候选（prompt / report.md 这类中英混输串）会合成一条
    /// 可读的英文词条；未收录的中文词返回 nil，由 UI 明确提示未收录，
    /// 绝不编造英文单词，也不补占位例句。
    public func gloss(for text: String) -> EnglishGloss? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if let exact = lookup(trimmed) { return exact }
        // 长词回退：去掉尾部标点再查一次。
        let cleaned = trimmed.trimmingCharacters(in: .punctuationCharacters)
        if let exact = lookup(cleaned) { return exact }
        // 英文 / 中英混输串：本地词表没有对应中文词条时，至少给出英文原词与例句。
        if !cleaned.isEmpty, cleaned.unicodeScalars.allSatisfy({ $0.value < 0x80 }) {
            return EnglishGloss(
                primary: cleaned,
                partOfSpeech: "English / mixed token",
                meaning: "英文原词 · 原样上屏",
                examples: ["Type \"\(cleaned)\" directly, or press Space to commit it."],
                extensions: []
            )
        }
        return nil
    }

    /// 候选行右侧的简短扩展；detailOnly 样式返回 nil（只在右侧详情区展示）。
    public func brief(for text: String, style: DurnGlossStyle) -> String? {
        guard style != .detailOnly, let gloss = gloss(for: text) else { return nil }
        switch style {
        case .parentheses: return "(\(gloss.primary))"
        case .plain: return gloss.primary
        case .detailOnly: return nil
        }
    }

    /// 合并用户自定义词表；自定义项优先于内置项与随包词表。
    public func merge(_ custom: [String: EnglishGloss]) {
        for (key, value) in custom {
            customEntries[key] = value
            customReverse[value.primary.lowercased()] = value
        }
    }

    // MARK: - 英文输入模式候选源

    /// `assets/english-extra.tsv` 的一行：人工补充的缩写 / 专有名词 / 技术词。
    public struct EnglishExtraEntry: Equatable {
        /// 小写匹配键。
        public let key: String
        /// 展示与上屏用的规范拼写（OpenAI / NASA / I've）。
        public let canonical: String
        public let frequency: Int
        public let gloss: String?
        public let category: String
    }

    /// 随包补充词库。Google 词频表只有前 10 万「纯小写字母」词，天然不含
    /// 撇号缩写与大小写专名；这份人工表补的就是那块缺口。
    /// 同一单词只取第一行；缺少资源时返回空表，行为退化为旧版。
    public static let englishExtraEntries: [EnglishExtraEntry] = {
        guard let url = resourceURL(name: "english-extra", ext: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var seen = Set<String>()
        var entries: [EnglishExtraEntry] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let parts = trimmed.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { continue }
            let word = parts[0].trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty, let frequency = Int(parts[1]), frequency > 0 else { continue }
            let key = word.lowercased()
            guard seen.insert(key).inserted else { continue }
            let category = parts.count >= 3 ? String(parts[2]) : ""
            let gloss = parts.count >= 4
                ? parts[3].trimmingCharacters(in: .whitespaces) : ""
            entries.append(EnglishExtraEntry(
                key: key,
                canonical: word,
                frequency: frequency,
                gloss: gloss.isEmpty ? nil : gloss,
                category: category))
        }
        return entries
    }()

    /// 规范拼写映射（小写键 → 展示形式）；用于 OpenAI / NASA / I've 这类大小写。
    public static let sharedEnglishCanonical: [String: String] = {
        var table: [String: String] = [:]
        for entry in englishExtraEntries where entry.canonical != entry.key {
            table[entry.key] = entry.canonical
        }
        return table
    }()

    /// 英文输入模式共享词表（英文词 → 中文释义），随包 11 万词 + 内置词条。
    /// 进程内只解析一次；字典按引用共享（COW），引擎每次组装都是 O(1)。
    /// 引擎位于 DurnEngines，不能反向依赖 DurnCore，所以只导出纯数据。
    public static let sharedEnglishLexicon: [String: String] = {
        var table: [String: String] = [:]
        for (key, gloss) in bundled.reverse {
            // CC-CEDICT 反查里的多词 key 绝大多数是释义注解（"according to belief"、
            // "such things as ..."、"sucheng district of suqian city"），不是固定搭配：
            // 它们召不回真实短语，却会在首词前缀下堆满候选，还会参与编辑距离计算。
            // 多词条目只保留 english-extra.tsv 里人工确认的搭配（phrase 行）。
            if key.contains(" ") { continue }
            table[key] = gloss.meaning ?? ""
        }
        for entry in englishExtraEntries {
            guard let gloss = entry.gloss, table[entry.key] == nil else { continue }
            table[entry.key] = gloss
        }
        return table
    }()

    /// Google 词频表（前 10 万高频词，word → count），随包 1.7MB JSON。
    /// 英文候选按词频降序；缺失资源时为空表，引擎退化为词长 / 字母序。
    /// 补充词库只填 Google 表没有的键，绝不覆盖真实语料词频。
    public static let sharedEnglishFrequency: [String: Int] = {
        var table: [String: Int] = [:]
        if let url = resourceURL(name: "english-frequency", ext: "json"),
           let data = try? Data(contentsOf: url),
           let loaded = try? JSONDecoder().decode([String: Int].self, from: data) {
            table = loaded
        }
        for entry in englishExtraEntries where table[entry.key] == nil {
            table[entry.key] = entry.frequency
        }
        return table
    }()

    public static func loadCustom(from url: URL) throws -> [String: EnglishGloss] {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([String: EnglishGloss].self, from: data)
    }

    /// 供设置页导出的当前生效词表；只有显式要求导出时才合并随包数据。
    public func exportEntries() -> [String: EnglishGloss] {
        guard usesBundled else { return customEntries }
        var merged = EnglishGlossary.bundled.entries
        for (key, value) in customEntries { merged[key] = value }
        return merged
    }

    /// 基础中英对照：产品文档示例与 Prompt 词条。用户可在设置中扩充。
    private static let baseEntries: [String: EnglishGloss] = [
        "输入法": EnglishGloss(primary: "input method", meaning: "把按键转换为文字的系统组件",
            examples: ["Durn is a personalized input method."], extensions: ["input source", "input method editor (IME)", "switch input method"]),
        "输入": EnglishGloss(primary: "input", meaning: "输入；录入",
            examples: ["Type your input here."], extensions: ["input text", "user input", "input event"]),
        "启椟": EnglishGloss(primary: "Durn", meaning: "产品名称：开启个人知识之椟", extensions: ["启椟 Durn", "Personalized Input Agent"]),
        "书": EnglishGloss(primary: "book", meaning: "书籍", examples: ["Read a book."], extensions: ["books", "e-book", "bookmark"]),
        "你好": EnglishGloss(primary: "hello", meaning: "问候语", examples: ["Hello, world!"], extensions: ["hi", "greetings", "say hello"]),
        "中国": EnglishGloss(primary: "China", meaning: "国家名", extensions: ["Chinese", "zh-CN"]),
        "中文": EnglishGloss(primary: "Chinese", meaning: "中文；汉语", extensions: ["Simplified Chinese", "Mandarin"]),
        "我们": EnglishGloss(primary: "we / us", meaning: "第一人称复数", extensions: ["our", "ours"]),
        "开发者": EnglishGloss(primary: "developer", meaning: "开发者", extensions: ["development", "develop"]),
        "世界": EnglishGloss(primary: "world", meaning: "世界", extensions: ["global", "worldwide"]),
        "方案": EnglishGloss(primary: "solution", meaning: "方案；解决方案", extensions: ["proposal", "approach", "plan"]),
        "技术": EnglishGloss(primary: "technology", meaning: "技术", extensions: ["technical", "tech stack"]),
        "架构": EnglishGloss(primary: "architecture", meaning: "架构", examples: ["system architecture"], extensions: ["system design", "architect"]),
        "数据": EnglishGloss(primary: "data", meaning: "数据", extensions: ["database", "dataset", "metadata"]),
        "本地": EnglishGloss(primary: "local", meaning: "本地的", extensions: ["local-first", "offline", "on-device"]),
        "优先": EnglishGloss(primary: "priority", meaning: "优先级", extensions: ["prioritize", "high priority"]),
        "意图": EnglishGloss(primary: "intent", meaning: "意图", extensions: ["intention", "intent matching"]),
        "提示词": EnglishGloss(primary: "prompt", meaning: "AI 提示词", examples: ["Write a clear prompt before calling the model."], extensions: ["prompt template", "system prompt"]),
        "上屏": EnglishGloss(primary: "commit text", meaning: "把候选写入目标应用", extensions: ["commit", "insert text"]),
        "组合": EnglishGloss(primary: "composition", meaning: "未上屏的预编辑串", extensions: ["composing", "preedit"]),
        "文本": EnglishGloss(primary: "text", meaning: "文本", extensions: ["plain text", "rich text"]),
        "候选": EnglishGloss(primary: "candidate", meaning: "候选词", extensions: ["candidates", "candidate list"]),
        "候选词": EnglishGloss(primary: "candidate word", meaning: "候选词", extensions: ["candidate list", "select a candidate"]),
        "测试": EnglishGloss(primary: "test", meaning: "测试", extensions: ["unit test", "integration test", "regression"]),
        "研究": EnglishGloss(primary: "research", meaning: "研究", extensions: ["research report", "analysis"]),
        "企业": EnglishGloss(primary: "enterprise", meaning: "企业", extensions: ["business", "organization"]),
        "转型": EnglishGloss(primary: "transformation", meaning: "转型", extensions: ["digital transformation", "AI transformation"]),
        "人工智能": EnglishGloss(primary: "artificial intelligence", meaning: "人工智能", extensions: ["AI", "machine learning", "LLM"]),
        "人工智能转型": EnglishGloss(primary: "AI transformation", meaning: "企业 AI 转型", extensions: ["enterprise AI adoption"]),
        "企业 AI 转型研究": EnglishGloss(primary: "Enterprise AI Transformation Research", meaning: "研究主题 Prompt", extensions: ["strategy", "process", "agent"]),
        "请提供技术架构方案": EnglishGloss(primary: "Please provide a technical architecture proposal", meaning: "完整句子候选", extensions: ["Please share the design."]),
        "词库": EnglishGloss(primary: "dictionary", meaning: "词库", extensions: ["user dictionary", "custom lexicon"]),
        "短语": EnglishGloss(primary: "phrase", meaning: "短语", extensions: ["shortcut phrase", "snippet"]),
        "句子": EnglishGloss(primary: "sentence", meaning: "句子", extensions: ["full sentence", "sentence candidate"]),
        "翻译": EnglishGloss(primary: "translation", meaning: "翻译", extensions: ["translate", "bilingual"]),
        "知识": EnglishGloss(primary: "knowledge", meaning: "知识", extensions: ["knowledge base", "personal knowledge"]),
        "上下文": EnglishGloss(primary: "context", meaning: "上下文", extensions: ["context window", "prompt context"]),
        "命令": EnglishGloss(primary: "command", meaning: "命令", extensions: ["shortcut command", "action"]),
        "语音": EnglishGloss(primary: "voice", meaning: "语音", extensions: ["speech input", "dictation"]),
        "智能体": EnglishGloss(primary: "agent", meaning: "智能体", extensions: ["AI agent", "agent workflow"]),
        "设置": EnglishGloss(primary: "settings", meaning: "偏好设置", extensions: ["preferences", "configuration"]),
        "同步": EnglishGloss(primary: "sync", meaning: "同步", extensions: ["synchronization", "WebDAV sync"]),
        "剪贴板": EnglishGloss(primary: "clipboard", meaning: "剪贴板", extensions: ["copy", "paste"]),
        "部署": EnglishGloss(primary: "deploy", meaning: "数据部署", extensions: ["deployment", "rollback"]),
        "快捷键": EnglishGloss(primary: "shortcut", meaning: "快捷键", extensions: ["hotkey", "key binding"]),
    ]

    /// 右侧详情区「学单词模式」的扩展词条。
    /// 2026-11-26 用户反馈：输入 xiufu 选中「修复」时右侧只显示
    /// `xiufu / 单词 · durn.native · zh-CN` 这类元数据，没有英文单词和例句。
    /// 根因是内置词表只有 ~50 条产品术语，真实词库候选几乎全部 miss。
    /// 这里补齐高频汉语词（含用户点名的个性化词），每条都带真实例句，
    /// 依旧是纯本地数据、不联网；用户还能在「偏好设置 → 数据管理」导入自己的表。
    /// 格式：(中文词, 英文单词, 中文释义, 英文例句, 扩展词)
    private static let extendedEntries: [(String, String, String, String, [String])] = [
        ("修复", "repair", "修理；修复（软件缺陷 / 系统）", "We shipped a fix to repair the input panel.", ["fix", "repair tool", "bugfix"]),
        ("修复工具", "repair tool", "修复工具", "Open the repair tool to rebuild the index.", ["fix utility", "recovery tool"]),
        ("修复专家", "repair specialist", "修复专家", "Ask a repair specialist to check the device.", ["support engineer"]),
        ("脩脯", "dried meat", "干肉（古语）", "Dried meat was stored for the winter.", ["archaic word"]),
        ("朽腐", "decayed", "腐朽", "The decayed wood crumbled at a touch.", ["rotten", "decay"]),
        ("策略", "strategy", "策略；计策", "Our strategy is to keep all data on device.", ["tactic", "policy", "strategic"]),
        ("策略性", "strategic", "策略性的", "This is a strategic decision, not a quick fix.", ["strategy", "tactical"]),
        ("意义", "meaning", "意义；含义", "What is the meaning of this candidate word?", ["sense", "significance", "meaningful"]),
        ("异议", "objection", "不同意见", "She raised an objection to the new ranking.", ["dissent", "disagree"]),
        ("一一", "one by one", "逐个地", "Check the candidates one by one.", ["one at a time"]),
        ("一亿", "one hundred million", "数量一亿", "The corpus has one hundred million entries.", ["100 million"]),
        ("依依", "reluctantly", "依依不舍", "They parted reluctantly at the station.", ["unwilling to part"]),
        ("阅历", "experience", "阅历；经历", "His experience shows in every design decision.", ["background", "life experience"]),
        ("乐理", "music theory", "音乐理论", "She teaches music theory on weekends.", ["harmony", "notation"]),
        ("月历", "monthly calendar", "月历", "Pin the monthly calendar near the desk.", ["calendar"]),
        ("月亮", "moon", "月亮", "The moon was bright above the city.", ["lunar", "moonlight"]),
        ("阅粒", "Yueli", "产品名称：阅粒电子书阅读器", "Yueli is an e-book reader built with ArkTS.", ["YueliLibrary", "reader"]),
        ("哈希泰格", "HaxiTAG", "公司 / 产品名称：哈希泰格", "HaxiTAG builds AI-native software tools.", ["haxitag.com", "HaxiTAG Forge"]),
        ("U盘", "USB flash drive", "U 盘 / 优盘", "Copy the build to a USB flash drive.", ["thumb drive", "USB drive"]),
        ("点击", "click", "点击", "Click a candidate to expand its detail.", ["tap", "click through"]),
        ("点击调权", "click-to-reorder", "点击候选后按习惯重新调序", "Click-to-reorder learns only from explicit selections.", ["ranking", "reorder"]),
        ("调序", "reorder", "调整顺序", "Reorder the list without touching the dictionary.", ["sort", "rank"]),
        ("调权", "reweight", "调整权重", "We reweight candidates by local usage only.", ["weight tuning"]),
        ("混输", "mixed input", "中英文混合输入", "Mixed input lets you type U盘 without switching modes.", ["bilingual input"]),
        ("大写", "uppercase", "大写字母", "Shift plus a letter inserts an uppercase letter.", ["capital letter", "caps"]),
        ("模糊音", "fuzzy pinyin", "模糊音（平翘舌 / 前后鼻音等）", "Fuzzy pinyin handles zh/z and in/ing confusions.", ["speller algebra", "fuzzy spelling"]),
        ("平翘舌", "retroflex initials", "zh/ch/sh 与 z/c/s", "Retroflex initials are a common source of typos.", ["zh.z", "ch.c", "sh.s"]),
        ("词频", "word frequency", "词频", "Word frequency alone cannot fix initial ranking.", ["frequency", "unigram count"]),
        ("词库", "dictionary", "词库", "The dictionary is compiled into a memory-mapped binary.", ["lexicon", "user dictionary"]),
        ("语料", "corpus", "语料", "The default corpus merges three open-source lexicons.", ["training data", "lexicon source"]),
        ("面板", "panel", "候选面板", "The candidate panel stays at the bottom center of the screen.", ["window", "candidate window"]),
        ("弹窗", "alert", "系统弹窗", "An outdated-app alert means the binary is Intel-only.", ["dialog", "warning"]),
        ("版本", "version", "版本号", "The version string comes from scripts/VERSION.", ["build number", "release"]),
        ("签名", "code signing", "代码签名", "Code signing must use a Developer ID certificate.", ["signature", "codesign"]),
        ("公证", "notarization", "Apple 公证", "Notarization must report status: Accepted.", ["notarytool", "staple"]),
        ("芯片", "chip", "芯片", "Apple silicon chips need an arm64 slice.", ["Apple silicon", "arm64"]),
        ("构架", "architecture", "架构", "A universal binary contains both architectures.", ["system design", "arch"]),
        ("窗口", "window", "窗口", "Keep the window clear of the bottom 123 pixels.", ["panel", "frame"]),
        ("例句", "example sentence", "例句", "Each gloss carries at least one example sentence.", ["example", "usage sample"]),
        ("英文", "English", "英文", "English words are committed as typed.", ["ASCII", "Latin script"]),
        ("中文", "Chinese", "中文", "Chinese candidates are ranked by the native engine.", ["zh-CN", "Simplified Chinese"]),
        ("简体", "Simplified Chinese", "简体中文", "Simplified Chinese is the default output script.", ["zh-CN"]),
        ("繁体", "Traditional Chinese", "繁体中文", "Traditional Chinese uses the system ICU transform.", ["zh-TW"]),
        ("拼音", "pinyin", "汉语拼音", "Pinyin corrections are validated against a syllable table.", ["romanization", "spelling"]),
        ("音节", "syllable", "音节", "Every generated spelling must form valid syllables.", ["phoneme", "initial", "final"]),
        ("习惯", "habit", "输入习惯", "Habit words are learned locally and never uploaded.", ["custom", "personalization"]),
        ("学习", "learning", "学习", "Learning happens only after an explicit commit.", ["adaptation", "training"]),
        ("组合串", "composition", "预编辑串", "A composition is text that has not been committed yet.", ["preedit", "marked text"]),
        ("候选窗", "candidate window", "候选窗口", "The candidate window no longer follows the caret.", ["candidate panel"]),
        ("相关候选", "related candidates", "相关性排序前三候选", "Related candidates occupy the right-hand column.", ["top-3", "suggestions"]),
        ("上屏", "commit text", "把候选写入目标应用", "Press Space or a number key to commit text.", ["insert text", "commit"]),
        ("标点", "punctuation", "标点符号", "Punctuation splits a composition into segments.", ["full stop", "period"]),
        ("网址", "URL", "网址", "A URL needs half-width punctuation to stay valid.", ["link", "web address"]),
        ("文件名", "filename", "文件名", "A filename keeps its original extension.", ["file name", "suffix"]),
        ("连续输入", "continuous input", "连续输入", "Continuous input bonds single characters into new words.", ["bonding", "segment"]),
        ("删除", "delete", "删除", "Delete and retype counts as a stronger confirmation.", ["backspace", "erase"]),
        ("确认", "confirm", "二次确认", "A second confirmation injects the new word.", ["verify", "approve"]),
        ("权重", "weight", "排序权重", "Weight changes apply only to the current input string.", ["score", "ranking"]),
        ("排序", "ranking", "候选排序", "Ranking combines frequency, tier and local feedback.", ["ordering", "sort"]),
        ("高频", "high frequency", "高频词", "High-frequency words should not be crowded out by rare ones.", ["common word"]),
        ("生僻字", "rare character", "生僻字", "Rare characters are down-weighted in the exact group.", ["uncommon glyph"]),
        ("离线", "offline", "离线；本机", "Everything runs offline on this Mac.", ["on-device", "local-first"]),
        ("本机", "on-device", "本机", "On-device data never leaves the machine.", ["local", "private"]),
        ("同步", "sync", "同步", "Sync is optional and disabled by default.", ["Localbase", "LAN sync"]),
        ("插件", "plug-in", "插件 / 扩展", "Plug-ins can be toggled from the input source menu.", ["extension", "provider"]),
        ("设置", "settings", "偏好设置", "Open settings to change the panel anchor.", ["preferences"]),
        ("帮助", "help", "支持与帮助", "Help and feedback links live on the About page.", ["support", "feedback"]),
        ("社区", "community", "社区", "Join the Durn community for discussions.", ["forum"]),
        ("反馈", "feedback", "反馈", "Send feedback from the About page.", ["report an issue"]),
        ("更新", "update", "更新", "Update checks are local-first and opt-in.", ["appcast", "release"]),
        ("测试", "test", "测试", "Run the unit and replay suites before packaging.", ["unit test", "regression"]),
        ("日志", "log", "日志", "Simulation replay logs never contain private input text.", ["event log", "trace"]),
        ("数据", "data", "数据", "Data management lives under Preferences.", ["dataset", "storage"]),
        ("权限", "permission", "权限", "Explicit confirmation is required for agent actions.", ["consent", "privacy"]),
        ("代码", "code", "代码", "The engine is Durn's own C++17 code.", ["source", "implementation"]),
        ("算法", "algorithm", "算法", "The ranking algorithm is documented in the reports folder.", ["policy", "model"]),
        ("策略对齐", "strategy alignment", "策略对齐", "Strategy alignment keeps thresholds in one parameter set.", ["parameters"]),
        ("例句补充", "example", "例句", "Add examples through the custom glossary JSON.", ["usage note"])
    ]

    /// 完整内置词表 = 基础表 + 扩展表；显式传入 entries 的构造仍可覆盖。
    public static let builtIn: [String: EnglishGloss] = {
        var table = baseEntries
        for (word, primary, meaning, example, extensions) in extendedEntries {
            table[word] = EnglishGloss(
                primary: primary,
                partOfSpeech: nil,
                meaning: meaning,
                examples: [example],
                extensions: extensions
            )
        }
        return table
    }()
}
