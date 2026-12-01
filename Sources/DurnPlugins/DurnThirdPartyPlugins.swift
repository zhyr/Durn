import Foundation

/// 第三方插件包（pluginEcosystem）的声明式清单。
///
/// **只加载数据，不执行任意代码。** 每个插件包是一个目录：
/// `~/Library/Application Support/Durn/plugins/<id>/plugin.json`。
/// 支持两类：
/// · `promptPack`：一组提示词，可一键导入本机提示词库；
/// · `connector`：一个 HTTP 连接器，可在窗口里发真实请求验证连通性。
/// 未知类型 / 权限一律拒绝，避免「安装一个 JSON 就等于执行任意程序」。
public enum DurnThirdPartyPluginKind: String, Codable, CaseIterable {
    case promptPack
    case connector

    public var displayName: String {
        switch self {
        case .promptPack: return "提示词包"
        case .connector: return "Agent Connector"
        }
    }
}

public struct DurnThirdPartyPrompt: Codable, Equatable {
    public var name: String
    public var template: String
    public var triggerTerms: [String]

    public init(name: String, template: String, triggerTerms: [String] = []) {
        self.name = name
        self.template = template
        self.triggerTerms = triggerTerms
    }
}

public struct DurnThirdPartyManifest: Codable, Equatable {
    public var id: String
    public var name: String
    public var version: String
    public var summary: String
    public var kind: DurnThirdPartyPluginKind
    public var prompts: [DurnThirdPartyPrompt]
    /// connector 专用：真实端点与方法（GET / POST）。
    public var endpoint: String?
    public var method: String?
    /// 声明式权限名（localNetwork / remoteModel / none），仅展示与校验，不自动授予。
    public var permission: String

    public init(id: String, name: String, version: String, summary: String,
                kind: DurnThirdPartyPluginKind, prompts: [DurnThirdPartyPrompt] = [],
                endpoint: String? = nil, method: String? = nil,
                permission: String = "none") {
        self.id = id
        self.name = name
        self.version = version
        self.summary = summary
        self.kind = kind
        self.prompts = prompts
        self.endpoint = endpoint
        self.method = method
        self.permission = permission
    }
}

public enum DurnThirdPartyPluginError: Error, LocalizedError {
    case missingManifest
    case invalidManifest(String)
    case unsafeIdentifier(String)

    public var errorDescription: String? {
        switch self {
        case .missingManifest: return "所选目录里没有 plugin.json"
        case .invalidManifest(let reason): return "插件清单不合法：\(reason)"
        case .unsafeIdentifier(let id): return "插件 ID 只能包含字母、数字、点、下划线和连字符：\(id)"
        }
    }
}

public enum DurnThirdPartyPluginStore {
    public static let allowedPermissions: Set<String> = [
        "none", "localNetwork", "remoteModel", "clipboardRead"
    ]

    public static func directory(root: URL? = nil) -> URL {
        if let root { return root }
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
            .appendingPathComponent("Durn", isDirectory: true)
            .appendingPathComponent("plugins", isDirectory: true)
        return base
    }

    /// 扫描已安装插件包；读取失败的单个包只跳过，不影响其他包。
    public static func installed(root: URL? = nil) -> [DurnThirdPartyManifest] {
        let directory = self.directory(root: root)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]) else { return [] }
        var manifests: [DurnThirdPartyManifest] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let manifestURL = entry.appendingPathComponent("plugin.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(DurnThirdPartyManifest.self, from: data),
                  validate(manifest) else { continue }
            manifests.append(manifest)
        }
        return manifests
    }

    public static func loadManifest(at directory: URL) throws -> DurnThirdPartyManifest {
        let manifestURL = directory.appendingPathComponent("plugin.json")
        guard let data = try? Data(contentsOf: manifestURL) else {
            throw DurnThirdPartyPluginError.missingManifest
        }
        guard let manifest = try? JSONDecoder().decode(DurnThirdPartyManifest.self, from: data) else {
            throw DurnThirdPartyPluginError.invalidManifest("无法解析 JSON 或字段缺失")
        }
        try validateStrict(manifest)
        return manifest
    }

    /// 把一个插件包目录复制进插件目录；同名目录不允许覆盖，避免静默替换。
    @discardableResult
    public static func install(from directory: URL,
                               root: URL? = nil) throws -> DurnThirdPartyManifest {
        let manifest = try loadManifest(at: directory)
        let target = self.directory(root: root).appendingPathComponent(manifest.id,
                                                                       isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: self.directory(root: root),
                                    withIntermediateDirectories: true)
        if manager.fileExists(atPath: target.path) {
            throw DurnThirdPartyPluginError.invalidManifest("已存在同 ID 插件：\(manifest.id)")
        }
        try manager.copyItem(at: directory, to: target)
        return manifest
    }

    /// 宽松校验：用于扫描时过滤掉不合法的旧包。
    public static func validate(_ manifest: DurnThirdPartyManifest) -> Bool {
        !manifest.id.isEmpty
            && manifest.id.allSatisfy { $0.isLetter || $0.isNumber
                || "._-".contains($0) }
            && allowedPermissions.contains(manifest.permission)
            && (manifest.kind != .connector || URL(string: manifest.endpoint ?? "")?.scheme != nil)
    }

    private static func validateStrict(_ manifest: DurnThirdPartyManifest) throws {
        guard !manifest.id.isEmpty,
              manifest.id.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) })
        else { throw DurnThirdPartyPluginError.unsafeIdentifier(manifest.id) }
        guard allowedPermissions.contains(manifest.permission) else {
            throw DurnThirdPartyPluginError.invalidManifest("不支持的权限：\(manifest.permission)")
        }
        if manifest.kind == .connector {
            guard let endpoint = manifest.endpoint,
                  let url = URL(string: endpoint), url.scheme == "https" || url.scheme == "http"
            else { throw DurnThirdPartyPluginError.invalidManifest("connector 需要 http(s) endpoint") }
            let method = (manifest.method ?? "GET").uppercased()
            guard method == "GET" || method == "POST" else {
                throw DurnThirdPartyPluginError.invalidManifest("connector 只支持 GET / POST")
            }
        }
        if manifest.kind == .promptPack, manifest.prompts.isEmpty {
            throw DurnThirdPartyPluginError.invalidManifest("提示词包没有任何提示词")
        }
    }

    /// 真实 HTTP 探测 connector；返回可读结果，不伪造成功。
    public static func probeConnector(_ manifest: DurnThirdPartyManifest,
                                      session: URLSession = .shared) async -> (Bool, String) {
        guard let endpoint = manifest.endpoint, let url = URL(string: endpoint) else {
            return (false, "endpoint 无效")
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = (manifest.method ?? "GET").uppercased()
        if request.httpMethod == "POST" {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
        }
        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let snippet = String(data: data.prefix(200), encoding: .utf8) ?? ""
            return (code >= 200 && code < 400,
                    "HTTP \(code) · \(snippet.isEmpty ? "无响应体" : snippet)")
        } catch {
            return (false, "请求失败：\(error.localizedDescription)")
        }
    }
}
