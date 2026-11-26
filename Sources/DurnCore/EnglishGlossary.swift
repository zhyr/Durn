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
    private var entries: [String: EnglishGloss]
    private var reverse: [String: EnglishGloss]

    /// 默认构造会额外合并随包分发的 `english-glossary.json`（学单词模式的
    /// 开放语料通道）。显式传入 entries 时保持调用方语义，不自动合并。
    /// 这样用户或后续构建只要把 CC-CEDICT 等自有释义数据放进 Resources，
    /// 竖向候选右侧的横向英文扩展就能直接覆盖全部词库，而无需改代码。
    public init(entries: [String: EnglishGloss]? = nil) {
        var base = EnglishGlossary.builtIn
        if entries == nil,
           let url = Bundle.main.url(forResource: "english-glossary", withExtension: "json"),
           let custom = try? EnglishGlossary.loadCustom(from: url) {
            for (key, value) in custom { base[key] = value }
        }
        if let explicit = entries { base = explicit }
        self.entries = base
        var reverse: [String: EnglishGloss] = [:]
        for gloss in base.values {
            reverse[gloss.primary.lowercased()] = EnglishGloss(
                primary: gloss.primary,
                partOfSpeech: gloss.partOfSpeech,
                meaning: gloss.meaning,
                examples: gloss.examples,
                extensions: gloss.extensions
            )
        }
        self.reverse = reverse
    }

    /// 中文候选 → 英文释义；英文候选 → 该词本身（详情区展示中文释义与例句）。
    public func gloss(for text: String) -> EnglishGloss? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if let exact = entries[trimmed] { return exact }
        if let exact = reverse[trimmed.lowercased()] { return exact }
        // 长词回退：去掉尾部标点再查一次。
        let cleaned = trimmed.trimmingCharacters(in: .punctuationCharacters)
        return entries[cleaned] ?? reverse[cleaned.lowercased()]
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

    /// 合并用户自定义词表；自定义项优先于内置项。
    public func merge(_ custom: [String: EnglishGloss]) {
        for (key, value) in custom {
            entries[key] = value
            reverse[value.primary.lowercased()] = value
        }
    }

    public static func loadCustom(from url: URL) throws -> [String: EnglishGloss] {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([String: EnglishGloss].self, from: data)
    }

    public func exportEntries() -> [String: EnglishGloss] { entries }

    /// 内置常用中英对照。覆盖产品文档示例与中文输入高频词，用户可在设置中扩充。
    public static let builtIn: [String: EnglishGloss] = [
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
        "提示词": EnglishGloss(primary: "prompt", meaning: "AI 提示词", extensions: ["prompt template", "system prompt"]),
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
}
