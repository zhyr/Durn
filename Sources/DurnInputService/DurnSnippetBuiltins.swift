// 自动生成，请勿手工修改。
// 唯一真源：assets/durn-base.tsv 中 type=prompt|phrase|sentence 的行。
// 重新生成：python3 scripts/gen-snippet-builtins.py
// 一致性门禁：python3 scripts/gen-snippet-builtins.py --check

import Foundation

/// 随包内置的提示词 / 常用语条目。DDB 负责按拼音 / 缩写召回，
/// 管理窗口把同一批条目播种进 SQLite，补齐「输入标题」召回与可编辑副本。
public struct DurnSnippetBuiltin: Codable, Equatable, Identifiable {
    public let code: String
    public let title: String
    public let content: String
    public let kind: DurnSnippetKind

    public var id: String { code }

    public init(code: String, title: String, content: String, kind: DurnSnippetKind) {
        self.code = code
        self.title = title
        self.content = content
        self.kind = kind
    }
}

public enum DurnSnippetBuiltins {
    public static let sourceFile = "assets/durn-base.tsv"
    public static let all: [DurnSnippetBuiltin] = [
        DurnSnippetBuiltin(code: "rgzn", title: "人工智能", content: "人工智能", kind: .phrase),
        DurnSnippetBuiltin(code: "aif", title: "人工智能转型", content: "人工智能转型", kind: .phrase),
        DurnSnippetBuiltin(code: "jgf", title: "技术架构方案", content: "请提供技术架构方案", kind: .prompt),
        DurnSnippetBuiltin(code: "qai", title: "企业 AI 转型", content: "企业 AI 转型研究", kind: .phrase),
        DurnSnippetBuiltin(code: "fy", title: "翻译成英文", content: "请将以下内容翻译成英文", kind: .prompt),
        DurnSnippetBuiltin(code: "code", title: "代码审查", content: "请审查以下代码并给出改进建议", kind: .prompt),
        DurnSnippetBuiltin(code: "sj", title: "结构化要点", content: "请把这段内容整理成结构化要点", kind: .prompt),
        DurnSnippetBuiltin(code: "local", title: "本地优先介绍", content: "帮我写一段关于本地优先输入法的介绍", kind: .prompt),
        DurnSnippetBuiltin(code: "eg", title: "概念解释", content: "请解释这个概念并给出三个例子", kind: .prompt),
        DurnSnippetBuiltin(code: "rewrite", title: "简洁改写", content: "把选中文本改写成更简洁的表达", kind: .prompt),
        DurnSnippetBuiltin(code: "sum", title: "总结要点", content: "总结以下内容的要点", kind: .prompt),
        DurnSnippetBuiltin(code: "ctx", title: "上下文补全", content: "请根据上下文补全这段话", kind: .prompt),
        DurnSnippetBuiltin(code: "durn", title: "启椟 Durn", content: "启椟 Durn 输入法", kind: .phrase),
        DurnSnippetBuiltin(code: "localfirst", title: "Local-first", content: "Local-first 本地优先", kind: .phrase),
    ]
}
