import AppKit
import Foundation
import DurnCore
import DurnProtocol
import DurnRuntime
import DurnSession
import DurnStorage

// K-033 自检：全部走隔离临时目录下的真实 SQLite + 真实 AppKit 窗口 +
// 真实 CandidateManager / ActionDispatcher / InputSession 链路，不伪造数据。
public struct DurnSnippetDiagnosticsReport: Codable, Equatable {
    public var page: String
    public var windowMapped: Bool
    public var listScreenshotSource: String
    public var listScreenshotUsable: Bool
    public var editorScreenshotSource: String
    public var editorScreenshotUsable: Bool

    public var builtinSource: String
    public var builtinCount: Int
    public var builtinCodes: [String]
    public var statsText: String
    public var actionButtons: [String]

    public var editorPage: String
    public var editorCode: String
    public var editorTitleText: String
    public var editorContent: String
    public var addedCode: String
    public var afterAddCount: Int
    public var editedContent: String
    public var editKeepsSameID: Bool
    public var duplicateCode: String
    public var afterDeleteCount: Int
    public var restoredCount: Int

    public var recallByCode: Bool
    public var recallByTitle: Bool
    public var recallPhraseByCode: Bool
    public var recalledPrimary: String
    public var recalledCommitText: String
    public var detailFullText: String
    public var nativeDetailFullText: String
    public var detailMatchesCommitText: Bool
    public var dispatcherCommitText: String
    public var sessionCommitText: String
    public var commitNotificationText: String

    public var menuHasSingleEntry: Bool
    public var menuActionIsReal: Bool
    public var searchHits: Int
    public var healthy: Bool
}

/// 捕获「上屏选中」发出的真实通知文本，确认不是只改了界面文字。
private final class SnippetCommitObserver {
    var text = ""
    private var token: NSObjectProtocol?

    init() {
        token = NotificationCenter.default.addObserver(
            forName: DurnRecorderActions.sendTextNotification, object: nil, queue: nil) { [weak self] note in
                self?.text = note.userInfo?[DurnRecorderActions.textKey] as? String ?? ""
        }
    }

    deinit {
        if let token = token { NotificationCenter.default.removeObserver(token) }
    }
}

public enum DurnSnippetDiagnostics {
    public static func probe(listScreenshotPath: String? = nil,
                             editorScreenshotPath: String? = nil) -> DurnSnippetDiagnosticsReport {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-snippet-diag-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let runtime = try? DurnRuntime(paths: DurnPaths(root: root.path))
        guard let runtime else {
            return DurnSnippetDiagnosticsReport(
                page: "error", windowMapped: false,
                listScreenshotSource: "none", listScreenshotUsable: false,
                editorScreenshotSource: "none", editorScreenshotUsable: false,
                builtinSource: "", builtinCount: 0, builtinCodes: [], statsText: "",
                actionButtons: [], editorPage: "error", editorCode: "", editorTitleText: "",
                editorContent: "", addedCode: "", afterAddCount: 0, editedContent: "",
                editKeepsSameID: false, duplicateCode: "", afterDeleteCount: 0, restoredCount: 0,
                recallByCode: false, recallByTitle: false, recallPhraseByCode: false,
                recalledPrimary: "", recalledCommitText: "", detailFullText: "",
                nativeDetailFullText: "",
                detailMatchesCommitText: false, dispatcherCommitText: "", sessionCommitText: "",
                commitNotificationText: "", menuHasSingleEntry: false, menuActionIsReal: false,
                searchHits: 0, healthy: false)
        }
        let library = DurnSnippetLibrary(runtime: runtime)
        let seeded = (try? library.seedBuiltinsIfNeeded()) ?? -1
        let controller = DurnSnippetLibraryWindowController(library: library)
        controller.showForDiagnostics()
        controller.applySearchForDiagnostics("")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        // ① 列表页：内置清单、统计、按钮、截图。
        let first = controller.stateForDiagnostics()
        let listCapture = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let listScreenshotPath {
            _ = DurnWindowCapture.writePNG(listCapture.image, to: listScreenshotPath)
        }

        // ② 表单页：真填、真保存，断言「新增快捷指令」两页确实存在。
        let promptBody = "请对以下代码做一次完整审查：\n1. 找出潜在缺陷\n2. 给出最小修改建议"
        controller.openEditorForDiagnostics(code: "review_fix", title: "审查并修复",
                                            content: promptBody, kind: .prompt)
        let editorState = controller.stateForDiagnostics()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let editorCapture = DurnWindowCapture.capture(
            windowNumber: controller.windowNumberForDiagnostics,
            contentView: controller.diagnosticsContentView)
        if let editorScreenshotPath {
            _ = DurnWindowCapture.writePNG(editorCapture.image, to: editorScreenshotPath)
        }
        controller.saveEditorForDiagnostics()
        let afterAdd = controller.stateForDiagnostics()

        // ③ 编辑：改正文，ID 不变，列表预览跟随真实数据库变化。
        let addedIndex = afterAdd.rowCodes.firstIndex(of: "review_fix") ?? -1
        if addedIndex >= 0 {
            controller.openEditorForDiagnostics(code: "review_fix", title: "审查并修复",
                                                content: promptBody + "\n3. 补充回归用例",
                                                kind: .prompt, originalIndex: addedIndex)
            controller.saveEditorForDiagnostics()
        }
        let afterEdit = controller.stateForDiagnostics()
        let editedContent = (try? library.all().first(where: { $0.code == "review_fix" })?.content) ?? ""
        let editKeepsSameID = afterEdit.rowCodes.filter { $0 == "review_fix" }.count == 1
        // 表单的保存按钮在「新增」态叫「添加」、在「编辑」态叫「保存」，
        // 两个标题都必须是真实按钮，不能靠界面其他文案里的同名字样蒙混过关。
        let allActionButtons = Array(Set(first.actionButtons
            + editorState.actionButtons + afterEdit.actionButtons)).sorted()

        // ④ 常用语：另一张表也要真写、真召回。
        _ = try? library.save(DurnSnippetItem(
            rowID: "", code: "signoff", title: "邮件落款",
            content: "此致\n敬礼\nRye", kind: .phrase, builtin: false))
        controller.applySearchForDiagnostics("")

        // ⑤ 输入标题 / 编码召回：走生产 CandidateManager，不是列表过滤。
        let byCode = library.recall(input: "review_fix")
        let byTitle = library.recall(input: "审查并修复")
        let phraseByCode = library.recall(input: "signoff")
        func hasPromptBody(_ candidates: [Candidate]) -> Bool {
            candidates.contains { $0.commitText.hasPrefix("请对以下代码做一次完整审查") }
        }
        let recallByCode = hasPromptBody(byCode)
        let recallByTitle = hasPromptBody(byTitle)
        let recallPhraseByCode = phraseByCode.contains { $0.commitText == "此致\n敬礼\nRye" }
        let recalled = byCode.first { $0.metadata.source == "personal_prompt_library" }
            ?? byTitle.first { $0.metadata.source == "personal_prompt_library" }

        var detailFullText = ""
        var nativeDetailFullText = ""
        var dispatcherText = ""
        var sessionText = ""

        // 输入内置缩写码走 DDB：primary 已是整句正文，但长指令仍要在右侧完整显示。
        let builtinNative = Candidate(
            candidateID: "cand_native_builtin", sessionID: "s", type: .prompt,
            content: CandidateContent(primary: "请审查以下代码并给出改进建议", raw: "code"),
            metadata: CandidateMetadata(source: "durn.native"),
            match: CandidateMatch(strategy: .exact, trigger: "code", score: 1.0))
        let nativeView = CandidateDetailView(
            detail: CandidateDetail(candidate: builtinNative, availableActions: builtinNative.actions),
            gloss: nil, appearance: CandidatePanelAppearance(), width: 240, height: 280)
        nativeDetailFullText = nativeView.renderedFullText ?? ""

        if let recalled {
            // ⑥ 右侧详情真的渲染全文，且「看到的正文 == 上屏的正文」。
            let view = CandidateDetailView(
                detail: CandidateDetail(candidate: recalled, availableActions: recalled.actions),
                gloss: nil, appearance: CandidatePanelAppearance(), width: 240, height: 280)
            detailFullText = view.renderedFullText ?? ""
            let insert = recalled.actions.first { $0.kind == .commitText } ?? .insertTextDefault
            dispatcherText = (try? ActionDispatcher().execute(
                candidate: recalled, action: insert, confirmation: .explicit).text) ?? ""
            sessionText = runtime.makeSession().commit(recalled).committedText ?? ""
        }

        // ⑦ 复制内置为自定义 / 删除 / 恢复内置，每个动作都真写库。
        let builtinIndex = controller.stateForDiagnostics().rowBuiltin.firstIndex(of: true) ?? -1
        let duplicateCode = builtinIndex >= 0
            ? controller.duplicateBuiltinForDiagnostics(builtinIndex) : ""
        let beforeDelete = controller.stateForDiagnostics().renderedRowCount
        // 编码可能与内置项同名，必须按「自定义」标记定位刚复制出来的那一条。
        let duplicatedRow = Array(zip(controller.stateForDiagnostics().rowCodes,
                                     controller.stateForDiagnostics().rowBuiltin))
            .firstIndex(where: { $0.0 == duplicateCode && !$0.1 })
        if let deleteIndex = duplicatedRow {
            controller.deleteRowForDiagnostics(deleteIndex)
        }
        let afterDelete = controller.stateForDiagnostics().renderedRowCount

        // 删一条内置，再用「恢复内置」补回，验证按钮不是摆设。
        let beforeRestore = controller.stateForDiagnostics().builtinCount
        if let builtinDelete = controller.stateForDiagnostics().rowBuiltin.firstIndex(of: true) {
            controller.deleteRowForDiagnostics(builtinDelete)
        }
        controller.restoreBuiltinsForDiagnostics()
        let afterRestore = controller.stateForDiagnostics().builtinCount
        let restoredCount = afterRestore - (beforeRestore - 1)

        // ⑧ 「上屏选中」真的把「用户选中的那一行」正文发到 IMK 通知通道：
        // 先选第一行发一次，再切到另一行发一次，两次文本必须不同。
        let observer = SnippetCommitObserver()
        controller.selectRowForDiagnostics(0)
        let firstBody = controller.commitSelectedForDiagnostics()
        let firstNotification = observer.text
        controller.selectRowForDiagnostics(1)
        let selectedBody = controller.commitSelectedForDiagnostics()
        let commitNotificationText = observer.text
        let commitNotificationWorks = !firstNotification.isEmpty
            && firstNotification == firstBody
            && !commitNotificationText.isEmpty
            && commitNotificationText == selectedBody
            && firstBody != selectedBody

        // ⑨ 搜索是本机真过滤。
        controller.applySearchForDiagnostics("review_fix")
        let searchHits = controller.stateForDiagnostics().renderedRowCount
        controller.applySearchForDiagnostics("")

        // ⑩ 菜单唯一入口 + 真实 action。
        var menuCount = 0
        var menuActionIsReal = false
        func scan(_ menu: NSMenu) {
            for item in menu.items {
                if item.title == "提示词 / 常用语…" {
                    menuCount += 1
                    menuActionIsReal = item.action == #selector(DurnMenuActions.openSnippetLibrary(_:))
                        && (item.target as? DurnMenuCommandEndpoint) === DurnMenuCommandEndpoint.shared
                }
                if let sub = item.submenu { scan(sub) }
            }
        }
        scan(DurnMenuActions.makeMenu(settings: .default, version: "0.1.0"))

        let healthy =
            seeded == DurnSnippetBuiltins.all.count
            && first.page == "list" && first.builtinCount == DurnSnippetBuiltins.all.count
            && first.statsText.contains("内置 \(DurnSnippetBuiltins.all.count) 条")
            && allActionButtons.contains("新增…")
            && allActionButtons.contains("恢复内置")
            && allActionButtons.contains("编辑")
            && allActionButtons.contains("删除")
            && allActionButtons.contains("添加")
            && allActionButtons.contains("保存")
            && listCapture.windowMapped && listCapture.isUsable
            && editorState.page == "editor" && editorState.editorCode == "review_fix"
            && editorState.editorContent == promptBody
            && editorCapture.isUsable
            && afterAdd.renderedRowCount == first.renderedRowCount + 1
            && editedContent.hasSuffix("3. 补充回归用例") && editKeepsSameID
            && !duplicateCode.isEmpty && afterDelete == beforeDelete - 1
            && restoredCount == 1
            && recallByCode && recallByTitle && recallPhraseByCode
            && recalled?.content.primary == "审查并修复"
            && recalledCommitTextIs(recalled, expectedPrefix: "请对以下代码做一次完整审查")
            && !detailFullText.isEmpty && detailFullText.hasPrefix("请对以下代码")
            && nativeDetailFullText == "请审查以下代码并给出改进建议"
            && dispatcherText.hasPrefix("请对以下代码")
            && sessionText.hasPrefix("请对以下代码")
            && detailMatches(detailFullText, dispatcherText)
            && commitNotificationWorks
            && menuCount == 1 && menuActionIsReal
            && searchHits == 1

        return DurnSnippetDiagnosticsReport(
            page: first.page,
            windowMapped: listCapture.windowMapped,
            listScreenshotSource: listCapture.source,
            listScreenshotUsable: listCapture.isUsable,
            editorScreenshotSource: editorCapture.source,
            editorScreenshotUsable: editorCapture.isUsable,
            builtinSource: DurnSnippetBuiltins.sourceFile,
            builtinCount: first.builtinCount,
            builtinCodes: zip(first.rowCodes, first.rowBuiltin).filter(\.1).map(\.0),
            statsText: first.statsText,
            actionButtons: allActionButtons,
            editorPage: editorState.page,
            editorCode: editorState.editorCode,
            editorTitleText: editorState.editorTitle,
            editorContent: editorState.editorContent,
            addedCode: "review_fix",
            afterAddCount: afterAdd.renderedRowCount,
            editedContent: editedContent,
            editKeepsSameID: editKeepsSameID,
            duplicateCode: duplicateCode,
            afterDeleteCount: afterDelete,
            restoredCount: restoredCount,
            recallByCode: recallByCode,
            recallByTitle: recallByTitle,
            recallPhraseByCode: recallPhraseByCode,
            recalledPrimary: recalled?.content.primary ?? "",
            recalledCommitText: recalled?.commitText ?? "",
            detailFullText: detailFullText,
            nativeDetailFullText: nativeDetailFullText,
            detailMatchesCommitText: detailMatches(detailFullText, dispatcherText),
            dispatcherCommitText: dispatcherText,
            sessionCommitText: sessionText,
            commitNotificationText: observer.text,
            menuHasSingleEntry: menuCount == 1,
            menuActionIsReal: menuActionIsReal,
            searchHits: searchHits,
            healthy: healthy)
    }

    private static func recalledCommitTextIs(_ candidate: Candidate?, expectedPrefix: String) -> Bool {
        candidate?.commitText.hasPrefix(expectedPrefix) ?? false
    }

    private static func detailMatches(_ detail: String, _ dispatcher: String) -> Bool {
        detail == dispatcher
    }
}
