import AppKit
import InputMethodKit

/// IMK 菜单动作的控制器原生实现。
///
/// InputMethodKit 头文件要求输入法控制器自身实现每个菜单项的 `-(void)action:(id)sender`
/// 动作（选择器带冒号 `:` 且真实存在于控制器的方法表里）。仅靠 `responds(to:)` 与
/// `forwardingTarget(for:)` 转发时，`class_getInstanceMethod` 与 `methodSignatureForSelector:`
/// 均返回空，导致 macOS `TextInputMenuAgent` 跨进程托管的菜单点击无法送达 `DurnInputController`。
///
/// 这里为全部菜单动作提供原生 `@objc func xxx(_ sender: Any?)` 实现，统一转发到
/// `DurnIMKMenuCommandRouter.handle`，与 `doCommand(by:command:)` 共用同一条路由与幂等链。
extension DurnInputController {
    /// 链接锚点：确保本文件的 Objective-C 方法元数据在静态库 / 测试目标形态下也不被丢弃。
    /// 链接器按符号引用抽取目标文件；若外部只通过 selector 字符串使用这里的动作，
    /// 没有 Swift 符号引用时整个文件会被 dead-strip，`class_getInstanceMethod` 返回空，
    /// IMK 宿主就找不到原生 action 方法（真实菜单点击静默失效）。
    static let menuActionsLinked = true

    private func dispatchMenuAction(_ selector: Selector, sender: Any?) {
        if let info = sender as? [AnyHashable: Any] {
            DurnIMKMenuCommandRouter.handle(selector, info: info)
            return
        }
        if let item = sender as? NSMenuItem {
            DurnIMKMenuCommandRouter.handle(selector, info: [kIMKCommandMenuItemName: item])
            return
        }
        DurnIMKMenuCommandRouter.handle(selector, info: nil)
    }

    @objc func openSettings(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openSettings(_:)), sender: sender)
    }

    /// 系统输入菜单「功能菜单…」的原生 action。
    /// 系统宿主只回投一级项，所以这里只负责把命令送进既有 router，
    /// 由 DurnMenuActions 在进程内弹出完整分组菜单。
    @objc func openFunctionMenu(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openFunctionMenu(_:)), sender: sender)
    }

    /// 系统输入菜单一级分组「智能优化 / 插件 / 数据与个性化 / 关于」的原生 action。
    /// 均由 DurnMenuActions 在鼠标位置弹出该分组的自有 NSMenu（含二级/三级）。
    @objc func openAIMenu(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openAIMenu(_:)), sender: sender)
    }

    @objc func openPluginsMenu(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openPluginsMenu(_:)), sender: sender)
    }

    @objc func openDataPersonalizationMenu(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openDataPersonalizationMenu(_:)), sender: sender)
    }

    @objc func openAboutMenu(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openAboutMenu(_:)), sender: sender)
    }

    @objc func openPlugins(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openPlugins(_:)), sender: sender)
    }

    @objc func openInputHabitSettings(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openInputHabitSettings(_:)), sender: sender)
    }

    @objc func openAIOptimizationSettings(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openAIOptimizationSettings(_:)), sender: sender)
    }

    @objc func openDataPersonalizationSettings(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openDataPersonalizationSettings(_:)), sender: sender)
    }

    @objc func openSync(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openSync(_:)), sender: sender)
    }

    @objc func openRecorder(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openRecorder(_:)), sender: sender)
    }

    @objc func openAirTransfer(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openAirTransfer(_:)), sender: sender)
    }

    @objc func openClipboardHistory(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openClipboardHistory(_:)), sender: sender)
    }

    @objc func toggleVoiceInput(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.toggleVoiceInput(_:)), sender: sender)
    }

    @objc func resetPanelPosition(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.resetPanelPosition(_:)), sender: sender)
    }

    @objc func showAbout(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.showAbout(_:)), sender: sender)
    }

    @objc func openDictionary(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openDictionary(_:)), sender: sender)
    }

    @objc func openPhrases(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openPhrases(_:)), sender: sender)
    }

    @objc func performScreenshotHotKey(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.performScreenshotHotKey(_:)), sender: sender)
    }

    @objc func performScreenTranslateHotKey(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.performScreenTranslateHotKey(_:)), sender: sender)
    }

    @objc func performScreenRecordingHotKey(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.performScreenRecordingHotKey(_:)), sender: sender)
    }

    @objc func openAIAssistant(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openAIAssistant(_:)), sender: sender)
    }

    @objc func openPromptExecution(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openPromptExecution(_:)), sender: sender)
    }

    @objc func openSemanticRecall(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openSemanticRecall(_:)), sender: sender)
    }

    @objc func openPluginEcosystem(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openPluginEcosystem(_:)), sender: sender)
    }

    @objc func openQuickTranslate(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openQuickTranslate(_:)), sender: sender)
    }

    @objc func openTextAssist(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openTextAssist(_:)), sender: sender)
    }

    @objc func openAIConfig(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openAIConfig(_:)), sender: sender)
    }

    @objc func openSnippetLibrary(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openSnippetLibrary(_:)), sender: sender)
    }

    @objc func openLogs(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openLogs(_:)), sender: sender)
    }

    @objc func toggleMode(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.toggleMode(_:)), sender: sender)
    }

    @objc func reloadData(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.reloadData(_:)), sender: sender)
    }

    @objc func openDataFolder(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openDataFolder(_:)), sender: sender)
    }

    @objc func openPersonalFrequency(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openPersonalFrequency(_:)), sender: sender)
    }

    @objc func openBehaviorModel(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openBehaviorModel(_:)), sender: sender)
    }

    @objc func resetSettings(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.resetSettings(_:)), sender: sender)
    }

    @objc func checkUpdates(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.checkUpdates(_:)), sender: sender)
    }

    @objc func openUpdatePage(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openUpdatePage(_:)), sender: sender)
    }

    @objc func openCommunity(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openCommunity(_:)), sender: sender)
    }

    @objc func openFeedback(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.openFeedback(_:)), sender: sender)
    }

    @objc func setCandidateCount(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.setCandidateCount(_:)), sender: sender)
    }

    @objc func setAppearance(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.setAppearance(_:)), sender: sender)
    }

    @objc func setOutputScript(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.setOutputScript(_:)), sender: sender)
    }

    @objc func setPunctuationStyle(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.setPunctuationStyle(_:)), sender: sender)
    }

    @objc func toggleAIColumn(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.toggleAIColumn(_:)), sender: sender)
    }

    @objc func toggleAIAssistant(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.toggleAIAssistant(_:)), sender: sender)
    }

    @objc func togglePinyinCorrection(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.togglePinyinCorrection(_:)), sender: sender)
    }

    @objc func toggleContinuousBonding(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.toggleContinuousBonding(_:)), sender: sender)
    }

    @objc func toggleFuzzyRule(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.toggleFuzzyRule(_:)), sender: sender)
    }

    @objc func toggleShiftUppercase(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.toggleShiftUppercase(_:)), sender: sender)
    }

    @objc func toggleMixedInput(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.toggleMixedInput(_:)), sender: sender)
    }

    @objc func configureAIPrompt(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.configureAIPrompt(_:)), sender: sender)
    }

    @objc func togglePlugin(_ sender: Any?) {
        dispatchMenuAction(#selector(DurnMenuActions.togglePlugin(_:)), sender: sender)
    }
}
