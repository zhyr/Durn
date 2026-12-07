import Foundation
import DurnSync

/// 生成 DurnSync 协议的跨语言参考向量（Kotlin/Android 客户端据此断言字节级兼容）。
/// 仅依赖真实的 PairSecurity / SyncChecksum / DeviceCode 实现，输出 JSON 到 stdout。
/// 用法: swift run DurnProtocolVectors > mobile/fixtures/protocol-vectors.json

func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

func hexU64(_ v: UInt64) -> String {
    String(v, radix: 16)
}

func hexBitPattern(_ d: Double) -> String {
    String(d.bitPattern, radix: 16)
}

// MARK: - 固定密钥对（确定性向量）
let privABytes = Data((1...32).map { UInt8($0) })
let privBBytes = Data((33...64).map { UInt8($0) })
let privA = privABytes.base64EncodedString()
let privB = privBBytes.base64EncodedString()
let pubA = PairSecurity.publicKeyBase64(privateKeyBase64: privA)!
let pubB = PairSecurity.publicKeyBase64(privateKeyBase64: privB)!

let idA = "device-AAAA"
let idB = "device-BBBB"

// 共享密钥两侧必须一致
let sharedA = PairSecurity.sharedKey(
    privateKeyBase64: privA, peerPublicKeyBase64: pubB,
    localDeviceID: idA, peerDeviceID: idB)!
let sharedB = PairSecurity.sharedKey(
    privateKeyBase64: privB, peerPublicKeyBase64: pubA,
    localDeviceID: idB, peerDeviceID: idA)!

// MARK: - 信封：固定 messageID / timestamp，覆盖 checksum + canonical + auth
let sampleRecord = SyncRecord(
    id: "rec-1", scope: .clipboard, content: "hello world",
    updatedAt: 1700000001.0, deviceID: idA)

var env = SyncEnvelope(
    kind: .pairRequest, deviceID: idA, deviceName: "Phone A",
    deviceModel: "Pixel", pairDigest: DeviceCode.digest("DURN-TEST-CODE"),
    channel: .lan, scopes: [.dictionary, .phrases],
    records: [sampleRecord], note: "fixture-note")
env.messageID = "fixed-message-id-0001"
env.timestamp = 1700000000.0
env.checksum = SyncChecksum.compute(
    kind: env.kind, deviceID: env.deviceID, records: env.records,
    scopes: env.scopes, note: env.note, timestamp: env.timestamp)

let payload = PairSecurity.canonicalPayload(env)
let signed = PairSecurity.authenticate(env, securityKey: sharedA)
let auth = signed.auth!
let verifyA = PairSecurity.verify(signed, securityKey: sharedA)
let verifyWrong = PairSecurity.verify(signed, securityKey: sharedB) // 应当 false
let isValid = env.isValid

// 故意篡改 checksum 应失效
var tampered = env
tampered.checksum = env.checksum &+ 1
let tamperedValid = tampered.isValid

// 桌面端真实发出的 envelope JSON：确认可选字段（nil 时省略还是 null）与字段命名
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
let envelopeJSON = String(data: try! encoder.encode(env), encoding: .utf8)!
// 往返解码后 isValid 仍为 true
let roundtrip = try! JSONDecoder().decode(SyncEnvelope.self, from: envelopeJSON.data(using: .utf8)!)
let roundtripValid = roundtrip.isValid

// 全可选字段为 nil 的信封：确认 nil 是被省略还是编码为 null（决定 Kotlin 默认值）
var nilEnv = SyncEnvelope(kind: .hello, deviceID: idA, deviceName: "Phone A")
nilEnv.messageID = "nil-fields-msg"
nilEnv.timestamp = 1700000003.0
nilEnv.checksum = SyncChecksum.compute(
    kind: nilEnv.kind, deviceID: nilEnv.deviceID, records: nilEnv.records,
    scopes: nilEnv.scopes, note: nilEnv.note, timestamp: nilEnv.timestamp)
let nilEnvJSON = String(data: try! encoder.encode(nilEnv), encoding: .utf8)!

// Swift 的 Double 字符串插值与 Kotlin/Java 默认不同（整数带 .0、不用科学计数法），
// checksum seed 依赖它，必须逐字符兼容。这里锁死 Swift 的格式化行为。
let doubleSamples: [Double] = [
    0, 1, -1, 5.0, 100.0, 0.5, 1700000000.0, 1700000001.0, 1700000000.5,
    1700000000.123456, 1700000000.123456789, 0.1, 0.01, 0.001, 0.0001,
    0.00001, 0.000001, 0.0000001, 1e-8, 1e-9,
    10000000.0, 10000000.5, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20,
    1234567890123456.0, 9007199254740992.0, -1700000000.5, 3.141592653589793
]
let doubleSampleList: [[String: Any]] = doubleSamples.map { ["str": String($0)] }

// MARK: - 组装输出
let output: [String: Any] = [
    "keys": [
        "privA_b64": privA,
        "privB_b64": privB,
        "pubA_b64": pubA,
        "pubB_b64": pubB,
        "idA": idA,
        "idB": idB,
        "sharedKey_A_b64": sharedA,
        "sharedKey_B_b64": sharedB,
        "sharedKeysEqual": sharedA == sharedB,
    ],
    "digest": [
        "input": "DURN-ABCD-EFGH",
        "fnv_hex": hexU64(SyncChecksum.fnv(Data("DURNABCDEFGH".utf8))),
        "digest_hex": DeviceCode.digest("DURN-ABCD-EFGH"),
        "input_normalized": DeviceCode.normalize("durn-abcd-efgh"),
    ],
    "fnv": [
        "hello_hex": hexU64(SyncChecksum.fnv(Data("hello".utf8))),
        "hello_decimal": String(SyncChecksum.fnv(Data("hello".utf8))),
        "empty_hex": hexU64(SyncChecksum.fnv(Data())),
    ],
    "double_formatting": [
        "timestamp_str": String(env.timestamp),
        "record_updatedAt_str": String(sampleRecord.updatedAt),
        "fnv_record_content_decimal": String(SyncChecksum.fnv(Data(sampleRecord.content.utf8))),
        "fnv_record_content_hex": hexU64(SyncChecksum.fnv(Data(sampleRecord.content.utf8))),
    ],
    "double_samples": doubleSampleList,
    "device_code": [
        "generate_seed": "durn-mobile-fixed-seed",
        "generate_fixed_seed": DeviceCode.generate(seed: "durn-mobile-fixed-seed"),
    ],
    "envelope": [
        "messageID": env.messageID,
        "timestamp": env.timestamp,
        "timestamp_bitPattern_hex": hexBitPattern(env.timestamp),
        "record_updatedAt_bitPattern_hex": hexBitPattern(sampleRecord.updatedAt),
        "checksum": env.checksum,
        "checksum_hex": hexU64(env.checksum),
        "isValid": isValid,
        "tampered_isValid": tamperedValid,
        "canonicalPayload_hex": hex(payload),
        "auth_b64": auth,
        "verify_correct_key": verifyA,
        "verify_wrong_key": verifyWrong,
        "json": envelopeJSON,
        "roundtrip_valid": roundtripValid,
    ],
    "envelope_with_nils_json": nilEnvJSON,
    "scopes_sorted_joined": [SyncScope.dictionary, .phrases]
        .map(\.rawValue).sorted().joined(separator: ","),
]

let data = try! JSONSerialization.data(
    withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
FileHandle.standardOutput.write(data)
FileHandle.standardOutput.write(Data("\n".utf8))
