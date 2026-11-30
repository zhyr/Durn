import CryptoKit
import Foundation

/// 设备间身份鉴权：设备 ID 只说明「是哪台」，真正证明「是同一对已配对设备」
/// 的是配对时用 X25519 派生出的**每对设备独立共享密钥**。
///
/// 旧实现把「用户可见串码的 FNV 摘要」当作信任凭证：串码本身是给人念的，
/// 摘要也不是密钥，任何知道串码的设备都能冒充。这里改为：
///   ① 每台设备持久化一对 Curve25519 密钥；
///   ② 配对时交换公钥，双方各自用 `私钥 × 对端公钥` 派生同一把 32 字节密钥，
///      并按双方 deviceID 绑定、经 HKDF-SHA256 派生出最终对称密钥；
///   ③ 之后每个信封都带 HMAC-SHA256 签名，密钥不匹配或内容被改动一律拒绝。
public enum PairSecurity {
    public static let protocolLabel = "durn-pair-v1"

    public struct KeyPair: Equatable {
        public let privateKeyBase64: String
        public let publicKeyBase64: String

        public init(privateKeyBase64: String, publicKeyBase64: String) {
            self.privateKeyBase64 = privateKeyBase64
            self.publicKeyBase64 = publicKeyBase64
        }
    }

    public static func generateKeyPair() -> KeyPair {
        let key = Curve25519.KeyAgreement.PrivateKey()
        return KeyPair(privateKeyBase64: key.rawRepresentation.base64EncodedString(),
                       publicKeyBase64: key.publicKey.rawRepresentation.base64EncodedString())
    }

    /// 由持久化私钥反推公钥；私钥损坏时返回 nil，调用方应重新生成。
    public static func publicKeyBase64(privateKeyBase64: String) -> String? {
        guard let data = Data(base64Encoded: privateKeyBase64),
              let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data) else {
            return nil
        }
        return key.publicKey.rawRepresentation.base64EncodedString()
    }

    /// 派生每对设备的共享密钥。两侧调用时本地 / 对端参数互换，结果必须一致，
    /// 因此 deviceID 按字典序拼接后再参与 KDF。
    public static func sharedKey(privateKeyBase64: String,
                                 peerPublicKeyBase64: String,
                                 localDeviceID: String,
                                 peerDeviceID: String) -> String? {
        guard let privateData = Data(base64Encoded: privateKeyBase64),
              let publicData = Data(base64Encoded: peerPublicKeyBase64),
              let privateKey = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateData),
              let publicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicData),
              let secret = try? privateKey.sharedSecretFromKeyAgreement(with: publicKey) else {
            return nil
        }
        let ids = [localDeviceID, peerDeviceID].sorted().joined(separator: "|")
        let material = SymmetricKey(data: secret.withUnsafeBytes { Data($0) })
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: material,
            salt: Data(protocolLabel.utf8),
            info: Data("\(protocolLabel)|\(ids)".utf8),
            outputByteCount: 32)
        return derived.withUnsafeBytes { Data($0).base64EncodedString() }
    }

    /// 给信封签名。`auth` 不参与自身计算，覆盖除它以外的全部字段与记录内容。
    public static func authenticate(_ envelope: SyncEnvelope, securityKey: String) -> SyncEnvelope {
        var signed = envelope
        signed.auth = hmac(securityKey: securityKey, payload: canonicalPayload(envelope))
        return signed
    }

    public static func verify(_ envelope: SyncEnvelope, securityKey: String) -> Bool {
        guard let auth = envelope.auth, !auth.isEmpty,
              let expected = hmac(securityKey: securityKey, payload: canonicalPayload(envelope)) else {
            return false
        }
        return constantTimeEquals(auth, expected)
    }

    private static func hmac(securityKey: String, payload: Data) -> String? {
        guard let keyData = Data(base64Encoded: securityKey), !keyData.isEmpty else { return nil }
        let mac = HMAC<SHA256>.authenticationCode(for: payload, using: SymmetricKey(data: keyData))
        return Data(mac).base64EncodedString()
    }

    /// 规范化签名载荷：字段顺序固定、作用域排序、Double 用位模式、记录内容取摘要，
    /// 保证两侧对同一信封得到完全相同的字节序列。
    public static func canonicalPayload(_ envelope: SyncEnvelope) -> Data {
        var parts: [String] = [
            String(envelope.protocolVersion),
            envelope.messageID,
            envelope.kind.rawValue,
            envelope.deviceID,
            envelope.deviceName,
            envelope.deviceModel ?? "",
            envelope.pairDigest,
            envelope.channel.rawValue,
            envelope.scopes.map(\.rawValue).sorted().joined(separator: ","),
            envelope.note ?? "",
            String(envelope.timestamp.bitPattern, radix: 16),
            envelope.senderPublicKey ?? ""
        ]
        for record in envelope.records {
            parts.append([
                record.id,
                record.scope.rawValue,
                String(record.updatedAt.bitPattern, radix: 16),
                record.deviceID,
                record.deleted ? "1" : "0",
                String(SyncChecksum.fnv(Data(record.content.utf8)), radix: 16)
            ].joined(separator: ":"))
        }
        return Data(parts.joined(separator: "\u{1F}").utf8)
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in 0..<a.count { difference |= a[index] ^ b[index] }
        return difference == 0
    }
}
