import Foundation
import DurnProtocol
import DurnEngines
import DurnCore

public enum SessionState: String, Codable, Equatable {
    case idle
    case composing
    case matching
    case presenting
    case expanded
    case confirming
    case committing
    case completed
    case cancelled
    case error
}

public struct SessionOutput: Equatable {
    public var handled: Bool
    public var state: SessionState
    public var mode: InputMode
    public var composition: String
    public var candidates: [Candidate]
    public var selectedIndex: Int
    public var detail: CandidateDetail?
    public var committedText: String?
    public var errorMessage: String?

    public init(
        handled: Bool,
        state: SessionState,
        mode: InputMode = .chinese,
        composition: String = "",
        candidates: [Candidate] = [],
        selectedIndex: Int = 0,
        detail: CandidateDetail? = nil,
        committedText: String? = nil,
        errorMessage: String? = nil
    ) {
        self.handled = handled
        self.state = state
        self.mode = mode
        self.composition = composition
        self.candidates = candidates
        self.selectedIndex = selectedIndex
        self.detail = detail
        self.committedText = committedText
        self.errorMessage = errorMessage
    }

    public static let ignored = SessionOutput(handled: false, state: .idle)
}

public struct SessionConfiguration {
    public var sessionID: String
    public var mode: InputMode
    public var maxCandidates: Int

    public init(sessionID: String = "session_" + UUID().uuidString, mode: InputMode = .chinese, maxCandidates: Int = 9) {
        self.sessionID = sessionID
        self.mode = mode
        self.maxCandidates = maxCandidates
    }
}

/// 输入会话：组合文本、候选、选择与上屏的唯一状态源。
/// IMK 控制器与 Replay 测试都只通过本类驱动，保证真实输入与仿真重放走同一条链路。
public final class InputSession {
    public private(set) var configuration: SessionConfiguration
    public private(set) var state: SessionState = .idle
    public private(set) var composition: String = ""
    public private(set) var candidates: [Candidate] = []
    public private(set) var selectedIndex: Int = 0
    public private(set) var currentRequestID: String?

    private let chineseEngine: InputEngine
    private let englishEngine: InputEngine
    private let candidateManager: CandidateManager
    private var committedCandidateIDs = Set<String>()
    private var latestQuery: (requestID: String, input: String)?

    public init(
        configuration: SessionConfiguration = SessionConfiguration(),
        chineseEngine: InputEngine = PinyinEngine(),
        englishEngine: InputEngine = EnglishEngine(),
        candidateManager: CandidateManager = CandidateManager()
    ) {
        self.configuration = configuration
        self.chineseEngine = chineseEngine
        self.englishEngine = englishEngine
        self.candidateManager = candidateManager
        self.configuration.mode = configuration.mode
    }

    public var currentEngine: InputEngine {
        configuration.mode == .chinese ? chineseEngine : englishEngine
    }

    public var selectedCandidate: Candidate? {
        guard candidates.indices.contains(selectedIndex) else { return nil }
        return candidates[selectedIndex]
    }

    public func setMode(_ mode: InputMode) {
        guard configuration.mode != mode else { return }
        currentEngine.reset()
        resetComposition()
        configuration.mode = mode
        state = .idle
    }

    public func reset() {
        resetComposition()
        committedCandidateIDs.removeAll()
        currentEngine.reset()
        candidateManager.reset()
        state = .idle
    }

    /// 主按键入口。仅处理输入法语义内的按键，其余返回 handled=false 交给目标应用。
    public func handle(_ key: KeyInput) -> SessionOutput {
        guard key.eventType == .keyDown else { return .ignored }

        // 中英切换：Option+Space。避开 Control+Space（系统输入源切换）与 Command+Space（Spotlight）。
        if key.key == "space",
           key.modifiers.contains(.option),
           !key.modifiers.contains(.command),
           !key.modifiers.contains(.control),
           !key.modifiers.contains(.shift) {
            setMode(configuration.mode == .chinese ? .english : .chinese)
            return output(handled: true)
        }

        if key.modifiers.contains(.command) || key.modifiers.contains(.control) || key.modifiers.contains(.option) {
            return .ignored
        }

        switch key.key {
        case "space":
            return handleSpace()
        case "return", "enter":
            return handleReturn()
        case "escape":
            return handleEscape()
        case "backspace", "delete":
            return handleBackspace()
        case "up":
            return moveSelection(by: -1)
        case "down":
            return moveSelection(by: 1)
        case "tab":
            return expandSelection()
        default:
            if key.isDigit, !candidates.isEmpty {
                return selectCandidate(number: Int(key.key) ?? 0)
            }
            if key.isCharacter {
                return appendCharacter(key.key)
            }
            return .ignored
        }
    }

    /// 异步候选结果回填。request_id 与当前输入不一致时丢弃，避免旧结果覆盖新输入。
    @discardableResult
    public func applyAsyncResult(_ result: CandidateResult) -> Bool {
        guard let latest = latestQuery,
              latest.requestID == result.requestID,
              latest.input == composition,
              state == .presenting || state == .matching,
              !composition.isEmpty else {
            return false
        }
        var merged = candidates
        let existing = Set(candidates.map { "\($0.type.rawValue)|\($0.content.primary)" })
        for candidate in result.candidates where CandidateValidator.isValid(candidate) {
            let key = "\(candidate.type.rawValue)|\(candidate.content.primary)"
            if !existing.contains(key) {
                merged.append(candidate)
            }
        }
        candidates = Array(merged.prefix(configuration.maxCandidates))
        if state == .matching {
            state = candidates.isEmpty ? .composing : .presenting
        }
        return true
    }

    // MARK: - Key handling

    private func appendCharacter(_ character: String) -> SessionOutput {
        if composition.count >= 64 {
            return .ignored
        }
        if composition.isEmpty {
            // 新的组合周期开始，清除上一轮的提交幂等标记。
            committedCandidateIDs.removeAll()
        }
        composition += character.lowercased()
        requestCandidates()
        return output(handled: true)
    }

    private func handleSpace() -> SessionOutput {
        if let candidate = selectedCandidate {
            return commit(candidate)
        }
        if !composition.isEmpty {
            return commitRaw(composition)
        }
        return .ignored
    }

    private func handleReturn() -> SessionOutput {
        guard !composition.isEmpty else { return .ignored }
        return commitRaw(composition)
    }

    private func handleEscape() -> SessionOutput {
        if state == .expanded {
            state = .presenting
            return output(handled: true)
        }
        guard !composition.isEmpty || !candidates.isEmpty else { return .ignored }
        resetComposition()
        state = .cancelled
        let result = output(handled: true)
        state = .idle
        return result
    }

    private func handleBackspace() -> SessionOutput {
        guard !composition.isEmpty else { return .ignored }
        composition.removeLast()
        if composition.isEmpty {
            resetComposition()
            state = .idle
            return output(handled: true)
        }
        requestCandidates()
        return output(handled: true)
    }

    private func moveSelection(by delta: Int) -> SessionOutput {
        guard !candidates.isEmpty else { return .ignored }
        selectedIndex = min(max(selectedIndex + delta, 0), candidates.count - 1)
        state = .presenting
        return output(handled: true)
    }

    private func expandSelection() -> SessionOutput {
        guard selectedCandidate != nil else { return .ignored }
        // Tab 在展开/收起之间切换；详情由 output() 依据当前状态附带。
        state = state == .expanded ? .presenting : .expanded
        return output(handled: true)
    }

    private func selectCandidate(number: Int) -> SessionOutput {
        guard number >= 1, number <= candidates.count else { return .ignored }
        let candidate = candidates[number - 1]
        return commit(candidate)
    }

    // MARK: - Commit

    public func commit(_ candidate: Candidate) -> SessionOutput {
        // 幂等保护：同一组合代次内同一个 candidate 不得重复上屏。
        if committedCandidateIDs.contains(candidate.candidateID) {
            return output(handled: true)
        }
        committedCandidateIDs.insert(candidate.candidateID)
        state = .committing
        let text = candidate.content.primary
        return finishCommit(text)
    }

    private func commitRaw(_ text: String) -> SessionOutput {
        state = .committing
        return finishCommit(text)
    }

    private func finishCommit(_ text: String) -> SessionOutput {
        // committedCandidateIDs 保留到下一轮输入开始，保证同一候选的连续提交请求不会重复上屏。
        resetComposition()
        state = .idle
        return output(handled: true, committedText: text)
    }

    // MARK: - Query

    private func requestCandidates() {
        let request = MatchRequest(
            sessionID: configuration.sessionID,
            input: composition,
            mode: configuration.mode
        )
        currentRequestID = request.requestID
        latestQuery = (request.requestID, composition)
        state = .matching

        var results = currentEngine.candidates(for: request, limit: configuration.maxCandidates)
        results.append(contentsOf: candidateManager.query(request, limit: configuration.maxCandidates).candidates)

        // 同一候选只保留最高排序位置。
        var seen = Set<String>()
        var merged: [Candidate] = []
        for candidate in results {
            let key = "\(candidate.type.rawValue)|\(candidate.content.primary)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            merged.append(candidate)
        }
        let ranked = RankingEngine().rank(merged)
        candidates = Array(ranked.prefix(configuration.maxCandidates))
        selectedIndex = 0
        state = candidates.isEmpty ? .composing : .presenting
    }

    private func resetComposition() {
        composition = ""
        candidates = []
        selectedIndex = 0
        currentRequestID = nil
        latestQuery = nil
    }

    private func output(handled: Bool, committedText: String? = nil) -> SessionOutput {
        SessionOutput(
            handled: handled,
            state: state,
            mode: configuration.mode,
            composition: composition,
            candidates: candidates,
            selectedIndex: selectedIndex,
            detail: state == .expanded ? selectedCandidate.map(detail(for:)) : nil,
            committedText: committedText
        )
    }

    /// 引擎候选没有登记在 CandidateManager 中，展开时回退为候选自身携带的详情。
    private func detail(for candidate: Candidate) -> CandidateDetail {
        candidateManager.expand(candidateID: candidate.candidateID)
            ?? CandidateDetail(candidate: candidate, availableActions: candidate.actions)
    }
}
