import Foundation
import DurnProtocol

public enum ActionDispatchError: Error, Equatable, CustomStringConvertible {
    case candidateNotFound
    case actionNotFound
    case requiresConfirmation
    case notAuthorized
    case unsupported(String)

    public var description: String {
        switch self {
        case .candidateNotFound: return "candidate not found"
        case .actionNotFound: return "action not found"
        case .requiresConfirmation: return "action requires explicit user confirmation"
        case .notAuthorized: return "action not authorized"
        case .unsupported(let kind): return "action kind not implemented: \(kind)"
        }
    }
}

public struct UserConfirmation: Equatable {
    public var confirmed: Bool
    public var confirmedAt: Date?

    public init(confirmed: Bool, confirmedAt: Date? = nil) {
        self.confirmed = confirmed
        self.confirmedAt = confirmedAt
    }

    public static let none = UserConfirmation(confirmed: false)
    public static let explicit = UserConfirmation(confirmed: true, confirmedAt: Date())
}

public struct ActionResult: Equatable {
    public var actionKind: CandidateActionKind
    public var text: String?
    public var executed: Bool
    public var message: String
}

/// 把 Candidate 的 Action 与「上屏」严格区分。
/// Agent / 网络调用在 Phase 3 实现，本层只保证未经确认不可执行。
public final class ActionDispatcher {
    public init() {}

    public func validate(candidate: Candidate, action: CandidateAction) throws {
        guard candidate.actions.contains(where: { $0.actionID == action.actionID }) else {
            throw ActionDispatchError.actionNotFound
        }
        if candidate.permissions.requiresUserConfirmation && !action.requiresConfirmation {
            throw ActionDispatchError.notAuthorized
        }
    }

    public func execute(
        candidate: Candidate,
        action: CandidateAction,
        confirmation: UserConfirmation = .none
    ) throws -> ActionResult {
        try validate(candidate: candidate, action: action)

        switch action.kind {
        case .commitText:
            // K-033：提示词候选的 primary 只是名称，正文全文由 commitText 解析。
            // 普通候选 commitText == primary，既有回归不受影响。
            guard !candidate.commitText.isEmpty else {
                throw ActionDispatchError.unsupported("empty commit text")
            }
            return ActionResult(actionKind: action.kind, text: candidate.commitText, executed: true, message: "committed")
        case .preview:
            return ActionResult(actionKind: action.kind, text: candidate.commitText, executed: false, message: "preview only")
        case .copyText:
            return ActionResult(actionKind: action.kind, text: candidate.commitText, executed: false, message: "copy requires UI layer")
        case .callLLM, .invokeAgent, .translate:
            guard action.requiresConfirmation || confirmation.confirmed else {
                throw ActionDispatchError.requiresConfirmation
            }
            throw ActionDispatchError.unsupported("\(action.kind.rawValue) provider not implemented in Phase 0/1")
        case .edit, .insertTemplate, .transferContent:
            throw ActionDispatchError.unsupported("\(action.kind.rawValue) provider not implemented in Phase 0/1")
        }
    }
}
