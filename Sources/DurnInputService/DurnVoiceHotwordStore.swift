import Foundation
import DurnProtocol

// MARK: - 本机语音热词

/// 用户自己的语音热词存放位置与加载口径。
///
/// 本地优先：纯文本文件，只在本机读取，不上传、不同步。
/// 每次开始听写重新读一次，改完文件立即生效，不需要重启输入法。
public enum DurnVoiceHotwordStore {
    /// `~/Library/Application Support/Durn/voice-hotwords.txt`
    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base
            .appendingPathComponent("Durn", isDirectory: true)
            .appendingPathComponent("voice-hotwords.txt", isDirectory: false)
    }

    /// 内置术语 + 用户热词；文件不存在 / 读不了时只用内置术语，绝不因此让听写失败。
    public static func load(url: URL? = nil) -> DurnVoiceTermLexicon {
        let target = url ?? defaultURL
        guard let data = try? Data(contentsOf: target),
              let raw = String(data: data, encoding: .utf8) else {
            return .default
        }
        let terms = DurnVoiceHotwordParser.parse(raw)
        guard !terms.isEmpty else { return .default }
        return DurnVoiceTermLexicon.default.merging(terms)
    }
}
