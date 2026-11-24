import Foundation
import DurnProtocol

public enum EngineError: Error, CustomStringConvertible {
    case notActivated
    case unavailable(String)
    case internalFailure(String)

    public var description: String {
        switch self {
        case .notActivated: return "engine not activated"
        case .unavailable(let reason): return "engine unavailable: \(reason)"
        case .internalFailure(let reason): return "engine failure: \(reason)"
        }
    }
}

public struct EngineHealth: Codable, Equatable {
    public var identifier: String
    public var available: Bool
    public var message: String

    public init(identifier: String, available: Bool, message: String) {
        self.identifier = identifier
        self.available = available
        self.message = message
    }
}

/// 统一输入引擎边界。会话层只依赖本协议，不依赖 Rime / 英文词典的内部结构。
public protocol InputEngine: AnyObject {
    var identifier: String { get }
    var isAvailable: Bool { get }
    var statusMessage: String { get }

    func activate() throws
    func deactivate()
    func candidates(for request: MatchRequest, limit: Int) -> [Candidate]
    func reset()
}

public extension InputEngine {
    func activate() throws {}
    func deactivate() {}
    func reset() {}

    var health: EngineHealth {
        EngineHealth(identifier: identifier, available: isAvailable, message: statusMessage)
    }
}
