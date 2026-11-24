import AppKit
import InputMethodKit
import DurnEngines
import DurnProtocol
import DurnSession

/// InputMethodKit 控制器。
/// 所有输入语义来自 InputSession，候选面板只负责渲染，保证与 Replay 重放共用同一链路。
@objc(DurnInputController)
public final class DurnInputController: IMKInputController {
    private let session: InputSession
    private let panel = CandidatePanel()
    private var lastCaretRect: NSRect?

    public override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        // 真实输入优先走 librime；librime 不可用时由全拼引擎兜底。
        let chineseEngine = RimeInputEngine(fallback: PinyinEngine())
        self.session = InputSession(
            configuration: SessionConfiguration(mode: .chinese),
            chineseEngine: chineseEngine
        )
        super.init(server: server, delegate: delegate, client: inputClient)
        panel.onSelect = { [weak self] index in
            self?.commitCandidate(at: index)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    public override func activateServer(_ sender: Any!) {
        session.reset()
        panel.hidePanel()
        super.activateServer(sender)
    }

    public override func deactivateServer(_ sender: Any!) {
        if let textClient = sender as? IMKTextInput, !session.composition.isEmpty {
            textClient.setMarkedText(
                "",
                selectionRange: NSRange(location: 0, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }
        session.reset()
        panel.hidePanel()
        super.deactivateServer(sender)
    }

    public override func inputControllerWillClose() {
        panel.hidePanel()
        super.inputControllerWillClose()
    }

    public override func commitComposition(_ sender: Any!) {
        guard !session.composition.isEmpty else { return }
        let output = session.handle(KeyInput(key: "space"))
        if let textClient = sender as? IMKTextInput {
            apply(output, to: textClient)
        }
    }

    // MARK: - Key handling

    public override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event = event, event.type == .keyDown else { return false }
        guard let textClient = sender as? IMKTextInput else { return false }
        guard let input = keyInput(for: event) else { return false }

        // Option+Space 由会话层处理为中英切换，因此这里只拦截 Command/Control。
        if input.modifiers.contains(.command) || input.modifiers.contains(.control) {
            return false
        }

        let output = session.handle(input)
        guard output.handled else { return false }

        if let caret = caretRect(for: textClient) {
            lastCaretRect = caret
        }
        apply(output, to: textClient)
        return true
    }

    private func keyInput(for event: NSEvent) -> KeyInput? {
        var modifiers: KeyEventModifiers = []
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.capsLock) { modifiers.insert(.capsLock) }

        return KeyEventMapper.keyInput(
            keyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifiers: modifiers
        )
    }

    // MARK: - Rendering

    private func apply(_ output: SessionOutput, to textClient: IMKTextInput) {
        if let committed = output.committedText, !committed.isEmpty {
            textClient.setMarkedText(
                "",
                selectionRange: NSRange(location: 0, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
            textClient.insertText(committed, replacementRange: NSRange(location: NSNotFound, length: 0))
        } else {
            let composition = output.composition
            textClient.setMarkedText(
                composition,
                selectionRange: NSRange(location: (composition as NSString).length, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }

        if output.candidates.isEmpty {
            panel.hidePanel()
        } else {
            panel.show(
                candidates: output.candidates,
                selectedIndex: output.selectedIndex,
                detail: output.detail,
                caretRect: lastCaretRect
            )
        }
    }

    private func commitCandidate(at index: Int) {
        let candidates = session.candidates
        guard candidates.indices.contains(index) else { return }
        guard let textClient = self.client() else { return }
        let output = session.commit(candidates[index])
        apply(output, to: textClient)
    }

    private func caretRect(for textClient: IMKTextInput) -> NSRect? {
        var rect = NSRect.zero
        let attributes = textClient.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
        return attributes != nil ? rect : nil
    }
}
