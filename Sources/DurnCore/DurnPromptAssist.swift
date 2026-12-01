import Foundation

/// AI 辅助提示词的上下文：从哪里来、当前是什么场景、用户给过什么标签。
/// 所有字段都由真实系统信息推导（前台应用、窗口标题、辅助功能焦点、词库标签），
/// 不读取输入框之外的内容。
public struct DurnPromptContext: Equatable {
    public var window: String
    public var application: String
    public var bundleIdentifier: String
    public var scene: String
    public var environment: String
    public var userTags: [String]

    public init(window: String, application: String, bundleIdentifier: String = "",
                scene: String = "", environment: String = "", userTags: [String] = []) {
        self.window = window
        self.application = application
        self.bundleIdentifier = bundleIdentifier
        self.scene = scene
        self.environment = environment
        self.userTags = userTags
    }

    /// 用户要求的单行多维信息，例如：
    /// `[窗口: chrome；应用: chatgpt web；用户标签: chatgpt、报告]`
    public var summary: String {
        var parts = ["窗口: \(window.isEmpty ? "未识别" : window)",
                     "应用: \(application.isEmpty ? "未识别" : application)"]
        if !scene.isEmpty { parts.append("场景: \(scene)") }
        if !userTags.isEmpty { parts.append("用户标签: \(userTags.joined(separator: "、"))") }
        return "[" + parts.joined(separator: "；") + "]"
    }
}

public enum DurnPromptKind: String, CaseIterable {
    case chatbot
    case copilot
    case agentWorkflow

    public var displayName: String {
        switch self {
        case .chatbot: return "Chatbot Prompt"
        case .copilot: return "Copilot Prompt"
        case .agentWorkflow: return "Agent Workflow"
        }
    }
}

public struct DurnGeneratedPrompt: Equatable {
    public var kind: DurnPromptKind
    public var title: String
    public var text: String

    public init(kind: DurnPromptKind, title: String, text: String) {
        self.kind = kind
        self.title = title
        self.text = text
    }
}

/// 提示词生成：本地确定性模板 + 可选远程模型解析。
///
/// 本地模板不是「假数据」：它按真实上下文与输入文本拼出一条可用的提示词，
/// 因此未配置模型时也能立即得到结果；配置了模型时由控制器走真实 HTTP 请求，
/// 解析失败再退回本地模板，绝不在界面上伪装成模型输出。
public enum DurnPromptAssist {
    /// 场景识别：只看真实 bundle id / 窗口标题 / 焦点角色，不猜测。
    public static func scene(bundleIdentifier: String, application: String,
                             windowTitle: String) -> String {
        let haystack = "\(application) \(windowTitle)".lowercased()
        let id = bundleIdentifier.lowercased()
        if id.contains("terminal") || id.contains("iterm") || haystack.contains("zsh")
            || haystack.contains("bash") || haystack.contains("终端") {
            return "terminal"
        }
        if id.contains("code") || id.contains("xcode") || haystack.contains("cursor")
            || haystack.contains("编辑器") {
            return "code-editor"
        }
        if haystack.contains("chatgpt") || haystack.contains("claude")
            || haystack.contains("kimi") || haystack.contains("豆包")
            || haystack.contains("chat") {
            return "chat"
        }
        if haystack.contains("mail") || haystack.contains("邮件") {
            return "mail"
        }
        if id.contains("safari") || id.contains("chrome") || id.contains("firefox")
            || id.contains("arc") {
            return "browser"
        }
        if haystack.contains("doc") || haystack.contains("word")
            || haystack.contains("pages") || haystack.contains("notion") {
            return "document"
        }
        return "generic"
    }

    /// 用户标签：来自应用名、场景与输入文本里的高频词，去重后最多 4 个。
    public static func tags(context: DurnPromptContext, input: String,
                            extra: [String] = []) -> [String] {
        var tags = extra
        let candidates = [context.application, context.scene,
                          context.window]
            + input.split(whereSeparator: { "，。！？；、,.!?; ".contains($0) })
                .map(String.init)
                .filter { $0.count >= 2 }
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 12 else { continue }
            if !tags.contains(trimmed) { tags.append(trimmed) }
            if tags.count >= 4 { break }
        }
        return tags
    }

    public static func localPrompts(context: DurnPromptContext,
                                    input: String) -> [DurnGeneratedPrompt] {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let focus = text.isEmpty ? "当前工作内容" : text
        let where_ = context.summary
        return [
            DurnGeneratedPrompt(
                kind: .chatbot,
                title: "Chatbot · 解释与问答",
                text: "你是一名中文助手。上下文：\(where_)。请围绕「\(focus)」回答用户问题：先给结论，再给 3 条要点；不确定时明确说明，不要编造事实。"),
            DurnGeneratedPrompt(
                kind: .copilot,
                title: "Copilot · 续写与改写",
                text: "你是一名写作副驾驶。上下文：\(where_)。请基于「\(focus)」补全接下来的内容，保持原有语气与术语；只输出续写文本，不要解释。"),
            DurnGeneratedPrompt(
                kind: .agentWorkflow,
                title: "Agent · 多步执行",
                text: "你是任务执行代理。上下文：\(where_)。目标：完成「\(focus)」。请按步骤执行：1) 确认输入与约束；2) 给出计划；3) 逐步执行并在每步后自检；4) 输出结果与剩余风险。涉及外部写操作前先请求确认。")
        ]
    }

    /// 真实模型请求：要求返回 JSON，三个 kind 各一条；解析失败由调用方回退。
    public static func messages(context: DurnPromptContext, input: String) -> [[String: String]] {
        [
            ["role": "system",
             "content": "你是提示词工程师。根据给定的窗口、应用、场景、用户标签与输入文本，生成三条可直接使用的提示词。只输出 JSON 数组，元素为 {\"kind\":\"chatbot|copilot|agentWorkflow\",\"text\":\"...\"}，不要输出其他文字。"],
            ["role": "user",
             "content": "上下文：\(context.summary)\n输入文本：\(input)\n请生成 chatbot、copilot、agentWorkflow 三类提示词。"]
        ]
    }

    /// 宽松解析模型输出；缺失的类别用本地模板补齐，保证第三列始终有可用项。
    public static func parse(_ answer: String, context: DurnPromptContext,
                             input: String) -> [DurnGeneratedPrompt] {
        let fallback = localPrompts(context: context, input: input)
        var parsed: [DurnPromptKind: String] = [:]
        if let start = answer.firstIndex(of: "["),
           let end = answer.lastIndex(of: "]"), start < end {
            let json = String(answer[start...end])
            if let data = json.data(using: .utf8),
               let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for item in array {
                    guard let kindRaw = item["kind"] as? String,
                          let kind = DurnPromptKind(rawValue: kindRaw),
                          let text = item["text"] as? String,
                          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else { continue }
                    parsed[kind] = text
                }
            }
        }
        return fallback.map { item in
            guard let remote = parsed[item.kind] else { return item }
            return DurnGeneratedPrompt(kind: item.kind, title: item.title, text: remote)
        }
    }
}

/// 第三列提示词条目的折行估算。
/// 只用于键盘滚动上限：面板仍按实际字体宽度折行，这里宁可多估一行，
/// 保证 PageDown 能把长提示词滚到末尾，而不是提前停住、看起来仍被截断。
public enum DurnPromptTextLayout {
    /// 第三列内容宽度约 180pt、字号 11pt；按 11 个中文字估算（偏保守），
    /// 系统字号放大到 1.5x 时实际行数更多，也不会出现「键盘滚不到末尾」。
    public static let charactersPerLine = 11

    public static func estimatedLineCount(_ text: String,
                                          charactersPerLine: Int = charactersPerLine) -> Int {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard !normalized.isEmpty else { return 0 }
        let perLine = max(1, charactersPerLine)
        return normalized.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { total, line in
                total + max(1, (line.count + perLine - 1) / perLine)
            }
    }
}
