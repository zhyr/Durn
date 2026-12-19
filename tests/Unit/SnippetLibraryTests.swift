import AppKit
import Foundation
import DurnCore
import DurnEngines
import DurnInputService
import DurnProtocol
import DurnRuntime
import DurnSession
import DurnStorage

// K-033 回归：锁死「提示词 / 常用语」的四条真链路——
// ① 内置清单由 durn-base.tsv 派生；② CRUD 真写 SQLite；
// ③ 标题 / 编码走生产 CandidateManager 召回；④ 上屏 / 复制 / 详情都是正文全文而不是名称。

private func snippetTempRoot() -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("durn-snippet-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func snippetLibrary(_ root: URL? = nil) throws -> DurnSnippetLibrary {
    let runtime = try DurnRuntime(paths: DurnPaths(root: (root ?? snippetTempRoot()).path))
    return DurnSnippetLibrary(runtime: runtime)
}

/// CoreTests.swift 里的 StaticPromptLookup 是 fileprivate，这里用独立桩名避免跨文件访问。
private final class SnippetPromptLookup: PromptLookup {
    private let records: [PromptRecord]
    init(records: [PromptRecord]) { self.records = records }
    func lookupPrompts(input: String, limit: Int) -> [PromptRecord] { records }
}

private func promptCandidate(name: String = "写作助手", template: String = "请帮我写一篇完整的文章") -> Candidate {
    Candidate(
        candidateID: "cand_prompt_test", sessionID: "s", type: .prompt, subtype: "task_template",
        content: CandidateContent(primary: name, raw: template),
        metadata: CandidateMetadata(title: name, source: "personal_prompt_library"),
        match: CandidateMatch(strategy: .exact, trigger: "x", score: 1.0),
        context: CandidateContext(template: template),
        actions: [.insertTextDefault,
                  CandidateAction(actionID: "copy", label: "复制", kind: .copyText)])
}

let snippetLibrarySuite = TestSuite(name: "SnippetLibrary", cases: [
    TestCase(name: "builtin_manifest_is_derived_from_durn_base_tsv") {
        try expectEqual(DurnSnippetBuiltins.sourceFile, "assets/durn-base.tsv", "内置清单唯一真源")
        try expectEqual(DurnSnippetBuiltins.all.count, 14, "durn-base.tsv 中带缩写码的 prompt/phrase/sentence 行")
        let codes = DurnSnippetBuiltins.all.map(\.code)
        try expectEqual(Set(codes).count, codes.count, "内置编码不能重复")
        for item in DurnSnippetBuiltins.all {
            try expect(!item.content.isEmpty && !item.title.isEmpty, "内置条目正文与名称必须非空")
            try expect(DurnSnippetLibrary.isValidCode(item.code), "内置编码必须可输入：\(item.code)")
        }
        try expect(DurnSnippetBuiltins.all.contains { $0.code == "code" && $0.kind == .prompt },
                   "代码审查应归到 AI 提示词")
        try expect(DurnSnippetBuiltins.all.contains { $0.code == "durn" && $0.kind == .phrase },
                   "启椟 Durn 应归到常用语")
    },

    TestCase(name: "commit_text_resolves_prompt_template_and_never_uses_native_raw") {
        let prompt = promptCandidate()
        try expectEqual(prompt.content.primary, "写作助手", "候选栏仍显示名称，不能改")
        try expectEqual(prompt.commitText, "请帮我写一篇完整的文章", "上屏必须是正文全文")
        try expectEqual(prompt.detailText, prompt.commitText, "详情与上屏同源")
        try expect(prompt.needsFullTextDetail, "提示词需要右侧全文区")

        // DDB 候选：primary 已是整句正文，raw 是输入编码，绝对不能把编码插进输入框。
        let native = Candidate(
            candidateID: "cand_native", sessionID: "s", type: .prompt,
            content: CandidateContent(primary: "请审查以下代码并给出改进建议", raw: "daimashencha"),
            metadata: CandidateMetadata(source: "durn.native"),
            match: CandidateMatch(strategy: .exact, trigger: "daimashencha", score: 1.0))
        try expectEqual(native.commitText, "请审查以下代码并给出改进建议", "DDB 正文不能被 raw 编码覆盖")
        try expect(native.needsFullTextDetail, "输入缩写码召回的长指令也要在右侧显示全文")

        let shortNative = Candidate(
            candidateID: "cand_native_short", sessionID: "s", type: .word,
            content: CandidateContent(primary: "你好", raw: "nihao"),
            metadata: CandidateMetadata(source: "durn.native"),
            match: CandidateMatch(strategy: .engine, trigger: "nihao", score: 1.0))
        try expect(!shortNative.needsFullTextDetail, "普通中文词保持原单行布局")

        // 拼音纠正候选也用 raw 承载原始串，来源不是提示词库，不能误判。
        let correction = Candidate(
            candidateID: "cand_correction", sessionID: "s", type: .word,
            content: CandidateContent(primary: "策略", raw: "celve"),
            metadata: CandidateMetadata(source: "durn.native", tags: ["pinyin-correction"]),
            match: CandidateMatch(strategy: .engine, trigger: "celue", score: 0.9))
        try expectEqual(correction.commitText, "策略", "拼音纠正候选不能被 raw 覆盖")
        try expect(!correction.isSnippet, "普通中文词不是指令候选")

        let plain = Candidate(
            candidateID: "cand_plain", sessionID: "s", type: .word,
            content: CandidateContent(primary: "你好", raw: "nihao"),
            metadata: CandidateMetadata(source: "durn.native"),
            match: CandidateMatch(strategy: .engine, trigger: "nihao", score: 1.0))
        try expectEqual(plain.commitText, "你好", "普通候选不受影响")
    },

    TestCase(name: "action_dispatcher_and_session_commit_the_template") {
        let candidate = promptCandidate()
        let dispatcher = ActionDispatcher()
        let inserted = try dispatcher.execute(candidate: candidate, action: .insertTextDefault,
                                             confirmation: .explicit)
        try expectEqual(inserted.text, "请帮我写一篇完整的文章", "commitText 动作返回正文")
        let copyAction = CandidateAction(actionID: "copy", label: "复制", kind: .copyText)
        let copied = try dispatcher.execute(candidate: candidate, action: copyAction)
        try expectEqual(copied.text, "请帮我写一篇完整的文章", "复制动作也返回正文")

        let runtime = try DurnRuntime(paths: DurnPaths(root: snippetTempRoot().path))
        let output = runtime.makeSession().commit(candidate)
        try expectEqual(output.committedText, "请帮我写一篇完整的文章", "空格 / 数字 / 双击统一走 commitText")
    },

    TestCase(name: "library_add_edit_delete_restore_and_duplicate_are_real_writes") {
        let library = try snippetLibrary()
        try expectEqual(library.all().count, 0, "隔离临时库初始为空")
        let seeded = try library.seedBuiltinsIfNeeded()
        try expectEqual(seeded, 14, "首次打开播种 14 条内置")
        try expectEqual(try library.seedBuiltinsIfNeeded(), 0, "重复打开不重复播种")
        try expectEqual(try library.all().count, 14, "内置项真的写进了 SQLite")

        let saved = try library.save(DurnSnippetItem(
            rowID: "", code: "review_fix", title: "审查并修复",
            content: "## Goal\n最小 diff 落地", kind: .prompt, builtin: false))
        try expectEqual(saved.rowID, "prompt:user.review_fix", "rowID 带类型与用户标记")
        try expectEqual(try library.all().count, 15, "新增真写库")

        let edited = try library.save(DurnSnippetItem(
            rowID: "", code: "review_fix", title: "审查并修复",
            content: "## Goal\n最小 diff 落地 + 回归", kind: .prompt, builtin: false),
            replacing: saved)
        try expectEqual(edited.rowID, saved.rowID, "编辑保留原 ID")
        let editedRow = try library.all().first { $0.code == "review_fix" }
        try expectEqual(editedRow?.content, "## Goal\n最小 diff 落地 + 回归", "编辑真的覆盖了正文")
        try expectEqual(try library.all().count, 15, "编辑不产生重复行")

        let builtin = try library.all().first { $0.builtin && $0.code == "code" }!
        let duplicated = try library.duplicateAsUser(builtin)
        try expect(!duplicated.builtin, "复制出来的副本是自定义项")
        try expectEqual(duplicated.content, builtin.content, "副本正文与内置一致")

        try library.delete(edited)
        try expect(try library.all().first(where: { $0.code == "review_fix" }) == nil, "删除真删库")

        try library.delete(builtin)
        try expectEqual(try library.restoreBuiltins(), 1, "恢复内置只补回被删的一条")
        try expectEqual(try library.all().count, 15, "恢复后总数正确")
    },

    TestCase(name: "library_rejects_invalid_and_duplicate_codes") {
        let library = try snippetLibrary()
        let draft = DurnSnippetItem(rowID: "", code: "ok", title: "名称",
                                    content: "正文", kind: .prompt, builtin: false)
        _ = try library.save(draft)
        try expectThrows(DurnSnippetLibraryError.self, "重复编码") {
            _ = try library.save(draft)
        }
        try expectThrows(DurnSnippetLibraryError.self, "非法编码") {
            _ = try library.save(DurnSnippetItem(rowID: "", code: "中文 编码", title: "名称",
                                                 content: "正文", kind: .prompt, builtin: false))
        }
        try expectThrows(DurnSnippetLibraryError.self, "空正文") {
            _ = try library.save(DurnSnippetItem(rowID: "", code: "empty", title: "名称",
                                                 content: "  \n ", kind: .phrase, builtin: false))
        }
        try expect(DurnSnippetLibrary.isValidCode("review.fix_2"), "点 / 下划线 / 数字都允许")
        try expect(!DurnSnippetLibrary.isValidCode("a/b"), "斜杠不允许")
    },

    TestCase(name: "title_and_code_recall_goes_through_production_candidate_manager") {
        let library = try snippetLibrary()
        _ = try library.seedBuiltinsIfNeeded()
        let body = "请对以下代码做一次完整审查并给出最小 diff"
        _ = try library.save(DurnSnippetItem(rowID: "", code: "review_fix", title: "审查并修复",
                                             content: body, kind: .prompt, builtin: false))
        _ = try library.save(DurnSnippetItem(rowID: "", code: "signoff", title: "邮件落款",
                                             content: "此致\n敬礼", kind: .phrase, builtin: false))

        func hasBody(_ input: String) -> Bool {
            library.recall(input: input).contains { $0.commitText == body }
        }
        try expect(hasBody("review_fix"), "输入编码要召回提示词正文")
        try expect(hasBody("审查并修复"), "输入标题要召回提示词正文")
        let phraseHits = library.recall(input: "signoff")
        try expect(phraseHits.contains { $0.commitText == "此致\n敬礼" }, "输入编码要召回常用语全文")

        // 内置项按标题召回（缩写 / 拼音仍由 DDB 负责），不重复出现在候选栏。
        let builtinTitle = DurnSnippetBuiltins.all.first { $0.code == "code" }!.title
        let builtinHits = library.recall(input: builtinTitle)
        try expect(builtinHits.contains { $0.commitText.contains("请审查以下代码") },
                   "内置项也要支持标题召回")
    },

    TestCase(name: "single_letter_input_does_not_default_to_builtin_brand_phrase") {
        // 默认配置下打开过「提示词 / 常用语」后，内置品牌短语已经播种进 SQLite；
        // 单字母不能因为「标题里恰好有这个字符」整条命中并借个人层抢首位。
        let root = snippetTempRoot()
        let runtime = try DurnRuntime(paths: DurnPaths(root: root.path))
        let library = DurnSnippetLibrary(runtime: runtime)
        try expectEqual(try library.seedBuiltinsIfNeeded(), 14, "内置常用语已播种到 SQLite")
        let engine = DurnNativeEngine(userFrequencyURL: root.appendingPathComponent("user-freq.tsv"))
        try expect(engine.isAvailable, "单字母回归需要真实 DDB")

        func makeSession() -> InputSession {
            InputSession(
                configuration: SessionConfiguration(sessionID: "brand-phrase", mode: .chinese),
                chineseEngine: engine,
                candidateManager: runtime.candidateManager)
        }
        func type(_ text: String, into session: InputSession) -> [Candidate] {
            var output: SessionOutput?
            for character in text {
                output = session.handle(KeyInput(key: String(character)))
            }
            return output?.candidates ?? session.candidates
        }

        for letter in ["t", "l", "r", "c", "o", "i", "u", "n", "d"] {
            let candidates = type(letter, into: makeSession())
            try expect(!candidates.isEmpty, "单字母 \(letter) 必须有拼音候选")
            try expect(candidates.first?.metadata.source != "phrase_library",
                       "单字母 \(letter) 不能把品牌短语顶到首位：\(candidates.first?.content.primary ?? "nil")")
            try expect(candidates.allSatisfy { $0.metadata.source != "phrase_library" },
                       "单字母 \(letter) 不应召回标题片段：\(candidates.map(\.content.primary))")
        }

        // 合理语境不受影响：完整快捷码仍能召回品牌短语。
        try expectEqual(type("localfirst", into: makeSession()).first?.content.primary,
                        "Local-first 本地优先", "完整快捷码 localfirst 仍置顶品牌短语")
        try expectEqual(type("durn", into: makeSession()).first?.content.primary,
                        "启椟 Durn 输入法", "完整快捷码 durn 仍置顶品牌短语")
        try expectEqual(try library.recall(input: "Local-first").first?.content.primary,
                        "Local-first 本地优先", "完整标题仍是个人置顶")

        // 标题片段保留弱召回：还能选到，但只能落在扩展层。
        let fragment = try library.recall(input: "ca")
            .first { $0.content.primary == "Local-first 本地优先" }
        try expect(fragment != nil, "标题片段 ca 仍保留弱召回")
        if let fragment {
            try expectEqual(CandidatePolicy.tier(for: fragment, input: "ca"), .extended,
                            "标题片段只能落在扩展层")
        }
    },

    TestCase(name: "search_filters_code_title_and_body") {
        let library = try snippetLibrary()
        _ = try library.seedBuiltinsIfNeeded()
        _ = try library.save(DurnSnippetItem(rowID: "", code: "review_fix", title: "审查并修复",
                                             content: "unique-body-token-9527", kind: .prompt, builtin: false))
        let byCode = try library.search("review_fix").count
        let byTitle = try library.search("审查").count
        let byBody = try library.search("unique-body-token-9527").count
        try expectEqual(byCode, 1, "按编码搜")
        try expect(byTitle >= 1, "按标题搜")
        try expectEqual(byBody, 1, "按正文搜")
        try expectEqual(try library.search("").count, 15, "空关键词返回全部")
    },

    TestCase(name: "menu_has_one_snippet_entry_with_real_action") {
        let menu = DurnMenuActions.makeMenu(settings: .default, version: "0.1.0")
        var count = 0
        var real = false
        // K-041 后旧入口在「数据与个性化」子菜单里，必须递归收集，
        // 只在顶层找会误报「旧入口仍在」失败。
        var phraseEntry: NSMenuItem?
        func scan(_ target: NSMenu) {
            for item in target.items {
                if item.title == "提示词 / 常用语…" {
                    count += 1
                    real = item.action == #selector(DurnMenuActions.openSnippetLibrary(_:))
                }
                if item.title == "编辑自定义短语…" { phraseEntry = item }
                if let sub = item.submenu { scan(sub) }
            }
        }
        scan(menu)
        try expectEqual(count, 1, "菜单只能有一个提示词 / 常用语入口")
        try expect(real, "入口必须指向真实窗口动作")
        // 旧的「编辑自定义短语…」不能是空壳，也指向同一个管理窗口（由 scan 递归收集）。
        try expect(phraseEntry?.action == #selector(DurnMenuActions.openPhrases(_:)), "旧入口仍在")
        try expect((phraseEntry?.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared,
                   "诊断菜单树旧入口 target 必须指向进程内端点")
    },

    TestCase(name: "intent_matcher_name_recall_does_not_break_existing_strategies") {
        let lookup = SnippetPromptLookup(records: [
            PromptRecord(id: "p1", name: "写作助手", triggerTerms: ["写作", "写"], template: "请帮我写作"),
            PromptRecord(id: "p2", name: "翻译助手", triggerTerms: ["翻译"], template: "请翻译"),
            PromptRecord(id: "p3", name: "English Prompt", triggerTerms: ["prompt"], template: "Do it")
        ])
        let matcher = IntentMatcher(lookup: lookup)
        let exact = matcher.match(request: MatchRequest(sessionID: "s", input: "写"), limit: 5)
        try expectEqual(exact.first?.content.primary, "写作助手")
        try expectEqual(exact.first?.match.strategy, MatchStrategy.exact, "新增名称匹配不能抢走 exact")
        let prefix = matcher.match(request: MatchRequest(sessionID: "s", input: "写作方案"), limit: 5)
        try expectEqual(prefix.first?.match.strategy, MatchStrategy.prefix)
        let fuzzy = matcher.match(request: MatchRequest(sessionID: "s", input: "promt"), limit: 5)
        try expectEqual(fuzzy.first?.content.primary, "English Prompt")
        try expectEqual(fuzzy.first?.match.strategy, MatchStrategy.fuzzy)
        let byName = matcher.match(request: MatchRequest(sessionID: "s", input: "写作助手"), limit: 5)
        try expectEqual(byName.first?.content.primary, "写作助手", "输入完整名称要能召回")
        try expectEqual(byName.first?.match.strategy, MatchStrategy.exact, "名称精确匹配")
    }
])
