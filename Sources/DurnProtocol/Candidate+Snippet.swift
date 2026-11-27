import Foundation

/// K-033：提示词 / 常用语的「显示名」与「正文全文」不是同一个东西。
///
/// `CandidateValidator` 与大量既有回归都依赖 `content.primary` 是稳定的候选栏显示文本
/// （去重键、点击调权词、学单词模式都用它），因此这里**不修改 primary**，而是把
/// 「真正要插入输入框 / 复制到剪贴板的文本」抽成唯一真源 `commitText`。
///
/// 两条硬约束（见 reports/KNOWN_ISSUES.md）：
/// ① `content.raw` 已被拼音习惯纠正复用为「原始输入串」，DDB 候选更把 raw 写成编码，
///    所以绝不能全局按 raw 取全文，必须按 `metadata.source` 判定。
/// ② `durn.native` 的 prompt/phrase 候选 primary 本身已是整句正文，不能再取 raw。
public extension Candidate {

    /// 这一条是不是「指令 / 常用语」类候选（决定右侧详情要不要显示全文区）。
    var isSnippet: Bool {
        switch metadata.source {
        case "personal_prompt_library", "phrase_library":
            return true
        case "durn.native":
            return type == .prompt || type == .phrase || type == .sentence
        default:
            return false
        }
    }

    /// 选中候选后真正插入宿主输入框（或复制到剪贴板）的文本。
    ///
    /// - `personal_prompt_library`：`primary` 只是名称，全文在 `context.template`；
    ///   `content.raw` 作为兼容回退（历史数据可能没有 context）。
    /// - 其余（含 `phrase_library`、`durn.native`、引擎中文词）：`primary` 就是正文。
    var commitText: String {
        guard metadata.source == "personal_prompt_library" else {
            return content.primary
        }
        if let template = context?.template, !template.isEmpty {
            return template
        }
        if let raw = content.raw, !raw.isEmpty {
            return raw
        }
        return content.primary
    }

    /// 详情区显示的全文。与 `commitText` 同源，保证「看到什么就插入什么」。
    var detailText: String { commitText }

    /// 需要多行全文区的两种情况：
    /// ① 显示名 ≠ 正文（提示词库候选，primary 只是名称）；
    /// ② 随包内置的 prompt/phrase/sentence 正文较长（输入缩写码由 DDB 召回时
    ///    primary 已是整句，但 240pt 的单行标签会截断，仍要显示完整指令）。
    /// 普通中文词（type = .word/text）不进这个分支，
    /// 以免破坏 --diagnose-panel / test-panel.sh 的既有视觉门禁。
    var needsFullTextDetail: Bool {
        guard isSnippet else { return false }
        if commitText != content.primary { return true }
        return metadata.source == "durn.native" && commitText.count > 12
    }
}
