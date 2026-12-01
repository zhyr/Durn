import Foundation

/// 飞书多维表格「版本表」配置。
/// 凭据由 scripts/build-app.sh 注入 app 的 Info.plist，不写进源码常量；
/// 未配置时客户端自动回退 appcast.json。
public struct DurnFeishuConfig: Equatable {
    public var appID: String
    public var appSecret: String
    public var bitableToken: String
    public var tableID: String

    public init(appID: String = "", appSecret: String = "", bitableToken: String = "", tableID: String = "") {
        self.appID = appID
        self.appSecret = appSecret
        self.bitableToken = bitableToken
        self.tableID = tableID
    }

    public static var current: DurnFeishuConfig {
        let plist = Bundle.main.infoDictionary ?? [:]
        func read(_ key: String) -> String {
            (plist[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return DurnFeishuConfig(
            appID: read("DurnFeishuAppID"),
            appSecret: read("DurnFeishuAppSecret"),
            bitableToken: read("DurnFeishuBitableToken"),
            tableID: read("DurnFeishuVersionTableID")
        )
    }

    public var isConfigured: Bool {
        !appID.isEmpty && !appSecret.isEmpty && !bitableToken.isEmpty && !tableID.isEmpty
    }
}

/// 版本表的一行。字段名与发布脚本、飞书表保持一致。
public struct DurnFeishuVersionRow: Equatable {
    public var version: String
    public var downloadURL: String
    public var releaseNotes: String
    public var status: String
    public var versionHash: String

    public init(version: String = "", downloadURL: String = "", releaseNotes: String = "", status: String = "", versionHash: String = "") {
        self.version = version
        self.downloadURL = downloadURL
        self.releaseNotes = releaseNotes
        self.status = status
        self.versionHash = versionHash
    }
}

public enum DurnFeishuError: LocalizedError, Equatable {
    case notConfigured
    case badResponse(String)
    case api(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "飞书版本表未配置"
        case .badResponse(let message): return "飞书响应异常：\(message)"
        case .api(let message): return "飞书接口失败：\(message)"
        case .network(let message): return "网络请求失败：\(message)"
        }
    }
}

/// 直连飞书多维表格的版本检查（Forge 同款），只读、不上传任何本机数据。
public enum DurnFeishuUpdate {
    /// status 含这些词的行视为已下线，不参与更新判断。
    public static let blockedStatusTokens = ["废弃", "停用", "draft", "disabled", "deprecated", "下线"]

    public static func normalizeHash(_ raw: String) -> String {
        String(raw.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(8))
    }

    /// 空值 / unknown 一律视为「没有哈希」，避免开发构建误报同版本热修。
    public static func effectiveHash(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "unknown" { return "" }
        return normalizeHash(trimmed)
    }

    /// 解析飞书记录响应；兼容 `{"data":{"items":[]}}` 与直接 `{"items":[]}`。
    public static func parseRows(from data: Data) -> [DurnFeishuVersionRow] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let dataObject = root["data"] as? [String: Any]
        let items = (dataObject?["items"] as? [[String: Any]]) ?? (root["items"] as? [[String: Any]]) ?? []
        return items.compactMap { row(fromFields: $0["fields"] as? [String: Any] ?? [:]) }
    }

    static func row(fromFields fields: [String: Any]) -> DurnFeishuVersionRow? {
        let version = text(fields["版本号"])
        guard !version.isEmpty else { return nil }
        return DurnFeishuVersionRow(
            version: version,
            downloadURL: text(fields["下载地址"]),
            releaseNotes: text(fields["更新说明"]),
            status: text(fields["status"]),
            versionHash: normalizeHash(text(fields["versionhashcode"]))
        )
    }

    /// 飞书单元格可能是字符串 / 数字 / 富文本数组 / 超链接对象。
    static func text(_ value: Any?) -> String {
        guard let value else { return "" }
        if let string = value as? String {
            return string.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        if let items = value as? [Any] {
            return items.map { text($0) }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let object = value as? [String: Any] {
            for key in ["link", "url", "href", "text", "name", "value"] {
                let candidate = text(object[key])
                if !candidate.isEmpty { return candidate }
            }
        }
        return ""
    }

    public static func isEligible(_ row: DurnFeishuVersionRow) -> Bool {
        guard !row.version.isEmpty, !row.downloadURL.isEmpty else { return false }
        let status = row.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if status.isEmpty { return true }
        return !blockedStatusTokens.contains { status.contains($0) }
    }

    /// 更新判定唯一口径：远端版本更高，或版本相同但 hashcode 与本地不同。
    /// 本机版本更高（开发构建）不提示降级；远端没有 hashcode 时只按版本号判断。
    public static func indicatesUpdate(remoteVersion: String, remoteHash: String,
                                       localVersion: String, localHash: String) -> Bool {
        guard let remote = DurnSemanticVersion(remoteVersion),
              let local = DurnSemanticVersion(localVersion) else { return false }
        if remote > local { return true }
        guard remote == local else { return false }
        let remoteHashValue = effectiveHash(remoteHash)
        return !remoteHashValue.isEmpty && remoteHashValue != effectiveHash(localHash)
    }

    /// 选出需要提示更新的一条：远端 semver 更大，或同 semver 且双方哈希不同。
    public static func selectUpdate(
        rows: [DurnFeishuVersionRow],
        currentVersion: String,
        currentHash: String
    ) -> DurnFeishuVersionRow? {
        guard let current = DurnSemanticVersion(currentVersion) else { return nil }
        var best: (row: DurnFeishuVersionRow, version: DurnSemanticVersion)?
        for row in rows where isEligible(row) {
            guard let candidate = DurnSemanticVersion(row.version), candidate >= current else { continue }
            guard let existing = best else {
                best = (row, candidate)
                continue
            }
            if candidate > existing.version {
                best = (row, candidate)
            } else if candidate == existing.version,
                      !effectiveHash(row.versionHash).isEmpty,
                      effectiveHash(existing.row.versionHash).isEmpty {
                // 同 semver 优先带热修哈希的行。
                best = (row, candidate)
            }
        }
        guard let latest = best else { return nil }
        return indicatesUpdate(remoteVersion: latest.row.version,
                               remoteHash: latest.row.versionHash,
                               localVersion: currentVersion,
                               localHash: currentHash) ? latest.row : nil
    }

    public static func release(from row: DurnFeishuVersionRow, channel: String) -> DurnUpdateRelease {
        let notesURL = row.releaseNotes.lowercased().hasPrefix("https://") ? row.releaseNotes : ""
        return DurnUpdateRelease(
            version: row.version,
            buildNumber: row.versionHash,
            channel: channel,
            minimumSystemVersion: "12.0",
            publishedAt: "",
            releaseNotesURL: notesURL,
            downloads: [DurnUpdateDownload(kind: "pkg", url: row.downloadURL, sha256: "", size: 0)]
        )
    }

    // MARK: - 网络

    public static func fetchRows(
        config: DurnFeishuConfig = .current,
        session: URLSession = .shared,
        completion: @escaping (Result<[DurnFeishuVersionRow], Error>) -> Void
    ) {
        guard config.isConfigured else {
            completion(.failure(DurnFeishuError.notConfigured))
            return
        }
        fetchToken(config: config, session: session) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let token):
                fetchRecords(config: config, token: token, session: session, pageToken: nil, page: 0, acc: [], completion: completion)
            }
        }
    }

    private static func fetchToken(
        config: DurnFeishuConfig,
        session: URLSession,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        guard let url = URL(string: "https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal") else {
            completion(.failure(DurnFeishuError.badResponse("认证地址无效")))
            return
        }
        postJSON(url, body: ["app_id": config.appID, "app_secret": config.appSecret], token: nil, session: session) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let root):
                if let token = root["tenant_access_token"] as? String, !token.isEmpty {
                    completion(.success(token))
                } else {
                    completion(.failure(DurnFeishuError.badResponse("缺少 tenant_access_token")))
                }
            }
        }
    }

    private static func fetchRecords(
        config: DurnFeishuConfig,
        token: String,
        session: URLSession,
        pageToken: String?,
        page: Int,
        acc: [DurnFeishuVersionRow],
        completion: @escaping (Result<[DurnFeishuVersionRow], Error>) -> Void
    ) {
        guard page < 10 else {
            completion(.success(acc))
            return
        }
        var components = URLComponents(string: "https://open.feishu.cn/open-apis/bitable/v1/apps/\(config.bitableToken)/tables/\(config.tableID)/records")
        var query = [URLQueryItem(name: "page_size", value: "100")]
        if let pageToken, !pageToken.isEmpty {
            query.append(URLQueryItem(name: "page_token", value: pageToken))
        }
        components?.queryItems = query
        guard let url = components?.url else {
            completion(.failure(DurnFeishuError.badResponse("记录地址无效")))
            return
        }
        getJSON(url, token: token, session: session) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let root):
                let dataObject = root["data"] as? [String: Any]
                let items = dataObject?["items"] as? [[String: Any]] ?? []
                let rows = acc + items.compactMap { row(fromFields: $0["fields"] as? [String: Any] ?? [:]) }
                let next = dataObject?["page_token"] as? String
                let hasMore = (dataObject?["has_more"] as? Bool) ?? false
                if hasMore, let next, !next.isEmpty {
                    fetchRecords(config: config, token: token, session: session, pageToken: next, page: page + 1, acc: rows, completion: completion)
                } else {
                    completion(.success(rows))
                }
            }
        }
    }

    private static func postJSON(
        _ url: URL,
        body: [String: Any],
        token: String?,
        session: URLSession,
        completion: @escaping (Result<[String: Any], Error>) -> Void
    ) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        session.dataTask(with: request) { data, response, error in
            finishJSON(data: data, response: response, error: error, completion: completion)
        }.resume()
    }

    private static func getJSON(
        _ url: URL,
        token: String,
        session: URLSession,
        completion: @escaping (Result<[String: Any], Error>) -> Void
    ) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        session.dataTask(with: request) { data, response, error in
            finishJSON(data: data, response: response, error: error, completion: completion)
        }.resume()
    }

    private static func finishJSON(
        data: Data?,
        response: URLResponse?,
        error: Error?,
        completion: @escaping (Result<[String: Any], Error>) -> Void
    ) {
        if let error {
            completion(.failure(DurnFeishuError.network(error.localizedDescription)))
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completion(.failure(DurnFeishuError.badResponse("没有 HTTP 响应")))
            return
        }
        guard (200...299).contains(http.statusCode) else {
            completion(.failure(DurnFeishuError.badResponse("HTTP \(http.statusCode)")))
            return
        }
        guard let data, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            completion(.failure(DurnFeishuError.badResponse("响应不是 JSON")))
            return
        }
        let code = (root["code"] as? NSNumber)?.intValue ?? 0
        if code != 0 {
            let message = root["msg"] as? String ?? "未知错误"
            completion(.failure(DurnFeishuError.api("code=\(code) \(message)")))
            return
        }
        completion(.success(root))
    }
}
