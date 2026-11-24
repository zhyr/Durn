import Foundation

public struct CandidateValidationIssue: Codable, Equatable, CustomStringConvertible {
    public var path: String
    public var message: String

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }

    public var description: String { "\(path): \(message)" }
}

public enum CandidateValidator {
    public static let supportedSchemaVersions: Set<String> = ["1.0"]

    /// 校验 Candidate 是否满足 V1.0 协议。作为所有 Provider 与 IPC 边界的统一防线。
    public static func validate(_ candidate: Candidate) -> [CandidateValidationIssue] {
        var issues: [CandidateValidationIssue] = []

        if !supportedSchemaVersions.contains(candidate.schemaVersion) {
            issues.append(.init(path: "schema_version", message: "unsupported version \(candidate.schemaVersion)"))
        }
        if candidate.candidateID.isEmpty {
            issues.append(.init(path: "candidate_id", message: "must not be empty"))
        }
        if candidate.sessionID.isEmpty {
            issues.append(.init(path: "session_id", message: "must not be empty"))
        }
        if candidate.content.primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(.init(path: "content.primary", message: "must not be empty"))
        }
        if candidate.match.trigger.isEmpty {
            issues.append(.init(path: "match.trigger", message: "must not be empty"))
        }
        if !(0.0...1.0).contains(candidate.match.score) {
            issues.append(.init(path: "match.score", message: "must be within 0...1"))
        }
        if candidate.actions.isEmpty {
            issues.append(.init(path: "actions", message: "at least one action is required"))
        }
        if candidate.actions.contains(where: { $0.actionID.isEmpty }) {
            issues.append(.init(path: "actions[].action_id", message: "must not be empty"))
        }
        if candidate.permissions.requiresUserConfirmation,
           candidate.actions.contains(where: { $0.kind == .invokeAgent && !$0.requiresConfirmation }) {
            issues.append(.init(path: "actions[].requires_confirmation", message: "agent actions must require confirmation"))
        }
        return issues
    }

    public static func isValid(_ candidate: Candidate) -> Bool {
        validate(candidate).isEmpty
    }
}
