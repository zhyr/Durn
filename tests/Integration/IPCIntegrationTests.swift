import Foundation
import DurnIPC
import DurnProtocol
import DurnRuntime
import DurnStorage

private func makeSocketPath() -> String {
    "/tmp/durn-" + String(UUID().uuidString.prefix(8)) + ".sock"
}

let ipcIntegrationSuite = TestSuite(name: "Integration.IPC", cases: [
    TestCase(name: "uds_roundtrip_protocol_mismatch_timeout_and_connect_failure") {
        let socketPath = makeSocketPath()
        let server = IPCServer(socketPath: socketPath, requestTimeoutMs: 2000) { request in
            switch request.type {
            case .serviceHealth:
                let payload = (try? IPCMessage.payload(from: HealthPayload(databaseReady: true))) ?? .object([:])
                return IPCMessage(requestID: request.requestID, sessionID: request.sessionID, type: .serviceHealth, payload: payload)
            case .configChanged:
                Thread.sleep(forTimeInterval: 0.4)
                return IPCMessage(
                    requestID: request.requestID,
                    sessionID: request.sessionID,
                    type: .error,
                    payload: IPCErrorPayload.make(code: "slow", message: "slow handler")
                )
            default:
                return IPCMessage(
                    requestID: request.requestID,
                    sessionID: request.sessionID,
                    type: .error,
                    payload: IPCErrorPayload.make(code: "unsupported", message: "unsupported")
                )
            }
        }
        try server.start()
        defer {
            server.stop()
            try? FileManager.default.removeItem(atPath: socketPath)
        }

        let client = IPCClient(socketPath: socketPath, defaultTimeoutMs: 1000)
        let health = try client.call(IPCMessage(sessionID: "ipc_int", type: .serviceHealth))
        try expectEqual(health.type, .serviceHealth)
        let payload = try health.payloadDecoded(HealthPayload.self)
        try expect(payload.databaseReady, "database_ready should be true")
        try expectEqual(payload.status, "ok")

        let mismatch = try client.call(IPCMessage(protocolVersion: "0.9", sessionID: "ipc_int", type: .serviceHealth))
        try expectEqual(mismatch.type, .error)
        try expectEqual(mismatch.payload["code"]?.stringValue, "protocol_mismatch")

        let slowClient = IPCClient(socketPath: socketPath, defaultTimeoutMs: 100)
        try expectThrows(IPCError.self, "slow handler must trip client timeout") {
            _ = try slowClient.call(IPCMessage(sessionID: "ipc_int", type: .configChanged), timeoutMs: 100)
        }

        let missingClient = IPCClient(socketPath: "/tmp/durn-missing-" + String(UUID().uuidString.prefix(8)) + ".sock", defaultTimeoutMs: 200)
        try expectThrows(IPCError.self, "missing socket must fail to connect") {
            _ = try missingClient.call(IPCMessage(sessionID: "ipc_int", type: .serviceHealth), timeoutMs: 200)
        }
        client.disconnect()
    },

    TestCase(name: "core_service_process_serves_health_query_and_commit") {
        guard let binary = ProcessInfo.processInfo.environment["DURN_CORE_SERVICE_BIN"],
              FileManager.default.fileExists(atPath: binary) else {
            throw AssertionFailure(
                message: "DURN_CORE_SERVICE_BIN not set or missing; run scripts/test-integration.sh",
                file: #file,
                line: #line
            )
        }

        let root = "/tmp/durn-core-" + String(UUID().uuidString.prefix(8))
        let socketPath = root + "/core.sock"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["serve", "--socket", socketPath, "--data-root", root]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        var socketReady = false
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: socketPath) {
                socketReady = true
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        try expect(socketReady, "core service did not create socket at \(socketPath)")

        let client = IPCClient(socketPath: socketPath, defaultTimeoutMs: 2000)
        let health = try client.call(IPCMessage(sessionID: "core_int", type: .serviceHealth))
        let healthPayload = try health.payloadDecoded(HealthPayload.self)
        try expectEqual(healthPayload.status, "ok")
        try expect(healthPayload.databaseReady, "core service database not ready")

        let queryPayload = try IPCMessage.payload(from: CandidateQueryPayload(input: "nihao"))
        let query = try client.call(IPCMessage(sessionID: "core_int", type: .candidateQuery, payload: queryPayload))
        try expectEqual(query.type, .candidateResult)
        let resultPayload = try query.payloadDecoded(CandidateResultPayload.self)
        try expect(resultPayload.elapsedMs >= 0, "negative elapsed_ms")

        let commitPayload = try IPCMessage.payload(from: CommitPayload(candidateID: "cand_int", text: "测试"))
        let commit = try client.call(IPCMessage(sessionID: "core_int", type: .candidateCommit, payload: commitPayload))
        try expectEqual(commit.type, .candidateCommit)
        try expectEqual(commit.payload["status"]?.stringValue, "recorded")
        client.disconnect()

        process.terminate()
        process.waitUntilExit()

        let runtime = try DurnRuntime(paths: DurnPaths(root: root))
        defer { runtime.close() }
        try expectEqual(try runtime.feedback.count(), 1)
    }
])
