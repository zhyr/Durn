import AppKit
import CoreGraphics
import Foundation
import DurnCore
import DurnEngines
import DurnProtocol

/// 候选窗口自检报告。
///
/// 这个诊断存在的理由：2026-11-25 的 P0「候选列表不出来」中，NSPanel 的
/// `isVisible` 与 CGWindowList 注册信息都是「正常」的，只有「窗口 backing store
/// 能否被 WindowServer 捕获」才能真实反映用户是否看得见窗口。
/// 因此诊断不依赖 isVisible，而用 CGWindowListCreateImage 判定窗口是否真正映射。
public struct DurnPanelDiagnosticsReport: Codable, Equatable {
    public var candidatesGenerated: Int
    public var engineIdentifier: String
    public var dictionaryEntries: Int
    public var hidesOnDeactivate: Bool
    public var panelIsVisible: Bool
    public var windowMapped: Bool
    public var frame: String
    /// 第三列 AI 优化开启后的窗口宽度与映射状态；0 / false 表示三列未渲染。
    public var basePanelWidth: Int
    public var aiPanelWidth: Int
    public var aiWindowMapped: Bool
    public var conclusion: String
}

public enum DurnPanelDiagnostics {
    /// 只创建一次面板读取配置，用于无窗口服务器环境下的回归断言。
    public static var windowConfigurationIsSafe: Bool {
        let panel = CandidatePanel()
        return !panel.hidesOnDeactivate
    }

    /// 构造一份真实候选并显示面板，然后验证窗口是否被 WindowServer 真正合成。
    /// 候选必须来自生产默认引擎（Durn 自有 C++17 内核 + Bundle 内 DDB），
    /// 否则自检通过也不能证明用户实际输入时能看到候选；仅在词库缺失时退回兜底引擎。
    /// 不记录任何用户输入内容，只报告数量与窗口状态。
    @discardableResult
    public static func probe() -> DurnPanelDiagnosticsReport {
        let request = MatchRequest(sessionID: "diagnostics", input: "nihao", mode: .chinese)
        let native = DurnNativeEngine()
        let engine: InputEngine = native.isAvailable ? native : PinyinEngine()
        let candidates = engine.candidates(for: request, limit: 5)
        let panel = CandidatePanel()
        let detail = candidates.first.map { CandidateDetail(candidate: $0, availableActions: []) }
        let appearance = CandidatePanelAppearance()

        panel.show(
            candidates: candidates,
            selectedIndex: 0,
            detail: detail,
            glossary: EnglishGlossary(),
            appearance: appearance,
            caretRect: NSRect(x: 320, y: 620, width: 0, height: 20)
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        let image = CGWindowListCreateImage(
            .null,
            .optionIncludingWindow,
            CGWindowID(panel.windowNumber),
            []
        )
        let mapped = image != nil
        let visible = panel.isVisible
        let frame = "\(Int(panel.frame.origin.x)),\(Int(panel.frame.origin.y)),\(Int(panel.frame.width)),\(Int(panel.frame.height))"
        let hides = panel.hidesOnDeactivate
        let baseWidth = Int(panel.frame.width)

        // 再按「开启第三列」渲染一次，验证多列布局不会破坏窗口映射或把面板裁没。
        // DURN_DIAG_SCREENSHOT 可指定的路径用于人工视觉核对（只在诊断时写出，不随包启用）。
        var aiAppearance = appearance
        aiAppearance.showAIOptimizationColumn = true
        aiAppearance.showAIAssistant = true
        aiAppearance.aiAssistantPrompt = "改写：{text}"
        aiAppearance.translatePrompt = "翻译：{text}"
        panel.show(
            candidates: candidates,
            selectedIndex: 0,
            detail: detail,
            glossary: EnglishGlossary(),
            appearance: aiAppearance,
            caretRect: NSRect(x: 320, y: 620, width: 0, height: 20)
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let aiImage = CGWindowListCreateImage(
            .null, .optionIncludingWindow, CGWindowID(panel.windowNumber), []
        )
        let aiMapped = aiImage != nil
        let aiWidth = Int(panel.frame.width)
        if let path = ProcessInfo.processInfo.environment["DURN_DIAG_SCREENSHOT"],
           let captured = aiImage {
            let bitmap = NSBitmapImageRep(cgImage: captured)
            if let data = bitmap.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            }
        }
        panel.hidePanel()

        let conclusion: String
        if candidates.isEmpty {
            conclusion = "FAIL: 候选数据为空，检查引擎与 Provider 开关"
        } else if engine.identifier != "durn.native" {
            conclusion = "FAIL: 未走 Durn 自有 C++17 引擎，检查 Bundle 内 durn-base.ddb"
        } else if !mapped {
            conclusion = "FAIL: 窗口未映射到屏幕，检查 hidesOnDeactivate / 进程激活策略"
        } else {
            conclusion = "PASS: 候选已生成且窗口可见"
        }
        return DurnPanelDiagnosticsReport(
            candidatesGenerated: candidates.count,
            engineIdentifier: engine.identifier,
            dictionaryEntries: native.isAvailable ? native.entryCount : 0,
            hidesOnDeactivate: hides,
            panelIsVisible: visible,
            windowMapped: mapped,
            frame: frame,
            basePanelWidth: baseWidth,
            aiPanelWidth: aiWidth,
            aiWindowMapped: aiMapped,
            conclusion: conclusion
        )
    }
}
