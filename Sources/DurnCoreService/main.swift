import Foundation
import DurnIPC
import DurnProtocol
import DurnRuntime
import DurnStorage

/// durn-core-service
/// 用法：
///   durn-core-service serve [--socket <path>] [--data-root <path>]
///   durn-core-service health [--socket <path>]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("[durn-core-service] " + message + "\n").data(using: .utf8) ?? Data())
    exit(1)
}

func argumentValue(_ args: [String], name: String) -> String? {
    guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
    return args[index + 1]
}

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? "serve"
let paths = DurnPaths(root: argumentValue(arguments, name: "--data-root") ?? DurnPaths.applicationSupport().root)
let socketPath = argumentValue(arguments, name: "--socket") ?? (paths.runDirectory + "/core.sock")

switch command {
case "health":
    let client = IPCClient(socketPath: socketPath, defaultTimeoutMs: 1000)
    do {
        let response = try client.call(IPCMessage(type: .serviceHealth))
        print(String(data: try IPCMessage.encoder.encode(response), encoding: .utf8) ?? "{}")
        exit(0)
    } catch {
        fail("health check failed: \(error)")
    }

case "serve":
    let runtime: DurnRuntime
    do {
        runtime = try DurnRuntime(paths: paths)
    } catch {
        fail("runtime initialisation failed: \(error)")
    }

    let server = IPCServer(socketPath: socketPath, requestTimeoutMs: 2000) { request in
        switch request.type {
        case .serviceHealth:
            let payload = HealthPayload(status: "ok", databaseReady: runtime.database.isOpen)
            return IPCMessage(
                requestID: request.requestID,
                sessionID: request.sessionID,
                type: .serviceHealth,
                payload: (try? IPCMessage.payload(from: payload)) ?? .object([:])
            )

        case .candidateQuery:
            guard let payload = try? request.payloadDecoded(CandidateQueryPayload.self) else {
                return IPCMessage(
                    requestID: request.requestID,
                    sessionID: request.sessionID,
                    type: .error,
                    payload: IPCErrorPayload.make(code: "invalid_payload", message: "candidate.query payload invalid")
                )
            }
            let matchRequest = MatchRequest(
                requestID: request.requestID,
                sessionID: request.sessionID,
                input: payload.input,
                language: payload.language,
                mode: payload.mode,
                outputScript: payload.outputScript
            )
            let result = runtime.query(matchRequest, limit: 20)
            let resultPayload = CandidateResultPayload(
                candidates: result.candidates,
                elapsedMs: result.elapsedMs,
                degraded: !runtime.storageErrors.isEmpty
            )
            return IPCMessage(
                requestID: request.requestID,
                sessionID: request.sessionID,
                type: .candidateResult,
                payload: (try? IPCMessage.payload(from: resultPayload)) ?? .object([:])
            )

        case .candidateCommit:
            guard let payload = try? request.payloadDecoded(CommitPayload.self) else {
                return IPCMessage(
                    requestID: request.requestID,
                    sessionID: request.sessionID,
                    type: .error,
                    payload: IPCErrorPayload.make(code: "invalid_payload", message: "candidate.commit payload invalid")
                )
            }
            try? runtime.feedback.record(sessionID: request.sessionID, candidateID: payload.candidateID, action: "commit")
            return IPCMessage(
                requestID: request.requestID,
                sessionID: request.sessionID,
                type: .candidateCommit,
                payload: .object(["status": .string("recorded"), "text": .string(payload.text)])
            )

        case .candidateExpand:
            let candidateID = request.payload["candidate_id"]?.stringValue ?? ""
            guard let detail = runtime.candidateManager.expand(candidateID: candidateID),
                  let payload = try? IPCMessage.payload(from: detail) else {
                return IPCMessage(
                    requestID: request.requestID,
                    sessionID: request.sessionID,
                    type: .error,
                    payload: IPCErrorPayload.make(code: "not_found", message: "candidate not found")
                )
            }
            return IPCMessage(
                requestID: request.requestID,
                sessionID: request.sessionID,
                type: .candidateExpand,
                payload: payload
            )

        case .sessionStart, .sessionEnd, .configChanged:
            return IPCMessage(
                requestID: request.requestID,
                sessionID: request.sessionID,
                type: request.type,
                payload: .object(["status": .string("acknowledged")])
            )

        default:
            return IPCMessage(
                requestID: request.requestID,
                sessionID: request.sessionID,
                type: .error,
                payload: IPCErrorPayload.make(code: "unsupported", message: "message type \(request.type.rawValue) not supported")
            )
        }
    }

    do {
        try server.start()
    } catch {
        fail("ipc server failed to start: \(error)")
    }

    print("[durn-core-service] listening on \(socketPath)")
    print("[durn-core-service] database \(paths.activeDatabasePath)")

    dispatchMain()

default:
    fail("unknown command: \(command). supported: serve, health")
}
