import Foundation

/// 运行期版本信息。
/// 稳定字段（version / channel / 各 URL）来自编译期常量 `DurnReleaseConfig`；
/// 每次构建的瞬时值（build number / git commit / 覆盖后的发布 URL）由
/// `scripts/build-app.sh` 注入 app 的 Info.plist，这里优先读 plist。
/// 命令行工具没有 Info.plist，因此所有字段都有编译期兜底，不会返回空串。
public struct DurnBuildInfo: Codable, Equatable {
    public var version: String
    public var buildNumber: String
    public var gitCommit: String
    /// 同版本重打的热修哈希（8 位）。版本号不变时客户端靠它判断是否需要更新。
    public var versionHash: String
    public var channel: String
    public var communityURL: String
    public var supportURL: String
    public var feedbackURL: String
    public var updateFeedURL: String
    public var releaseNotesURL: String

    public init(
        version: String = DurnReleaseConfig.version,
        buildNumber: String = "dev",
        gitCommit: String = "unknown",
        versionHash: String = "unknown",
        channel: String = DurnReleaseConfig.channel,
        communityURL: String = DurnReleaseConfig.communityURL,
        supportURL: String = DurnReleaseConfig.supportURL,
        feedbackURL: String = DurnReleaseConfig.feedbackURL,
        updateFeedURL: String = DurnReleaseConfig.updateFeedURL,
        releaseNotesURL: String = DurnReleaseConfig.releaseNotesURL
    ) {
        self.version = version
        self.buildNumber = buildNumber
        self.gitCommit = gitCommit
        self.versionHash = versionHash
        self.channel = channel
        self.communityURL = communityURL
        self.supportURL = supportURL
        self.feedbackURL = feedbackURL
        self.updateFeedURL = updateFeedURL
        self.releaseNotesURL = releaseNotesURL
    }

    public static var current: DurnBuildInfo {
        let plist = Bundle.main.infoDictionary ?? [:]
        func read(_ key: String, _ fallback: String) -> String {
            let value = plist[key] as? String ?? ""
            return value.isEmpty ? fallback : value
        }
        return DurnBuildInfo(
            version: read("CFBundleShortVersionString", DurnReleaseConfig.version),
            buildNumber: read("CFBundleVersion", "dev"),
            gitCommit: read("DurnGitCommit", "unknown"),
            versionHash: read("DurnVersionHashCode", "unknown"),
            channel: read("DurnReleaseChannel", DurnReleaseConfig.channel),
            communityURL: read("DurnCommunityURL", DurnReleaseConfig.communityURL),
            supportURL: read("DurnSupportURL", DurnReleaseConfig.supportURL),
            feedbackURL: read("DurnFeedbackURL", DurnReleaseConfig.feedbackURL),
            updateFeedURL: read("DurnUpdateFeedURL", DurnReleaseConfig.updateFeedURL),
            releaseNotesURL: read("DurnReleaseNotesURL", DurnReleaseConfig.releaseNotesURL)
        )
    }

    public var shortLabel: String {
        "启椟 Durn \(version)"
    }

    public var fullLabel: String {
        "启椟 Durn \(version) · build \(buildNumber) · \(gitCommit) · \(channel)"
    }

    /// 反馈时可直接复制的诊断文本：不含任何输入内容、词库内容或设备串码。
    public var diagnosticsText: String {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let arch: String = {
            #if arch(arm64)
            return "arm64"
            #elseif arch(x86_64)
            return "x86_64"
            #else
            return "unknown"
            #endif
        }()
        let feed: String
        if DurnFeishuConfig.current.isConfigured {
            feed = "飞书多维表格版本表"
        } else if updateFeedURL.isEmpty {
            feed = "未配置"
        } else {
            feed = updateFeedURL
        }
        return [
            "启椟 Durn \(version) (build \(buildNumber), \(gitCommit), \(channel))",
            "版本哈希: \(versionHash.isEmpty ? "unknown" : versionHash)",
            "Bundle ID: com.durn.inputmethod.durn",
            "安装路径: /Library/Input Methods/Durn.app",
            "macOS: \(os)",
            "架构: \(arch)",
            "更新源: \(feed)",
            "中文引擎: Durn 自有 C++17 内核 durn.native",
        ].joined(separator: "\n")
    }
}

// MARK: - 语义化版本

/// 只做版本比较，不引入第三方依赖。支持 `X.Y.Z`、`X.Y.Z-beta.1`。
public struct DurnSemanticVersion: Comparable, Equatable, CustomStringConvertible {
    public let raw: String
    public let core: [Int]
    public let prerelease: String?

    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: true)
        let coreText = String(parts[0]).trimmingPrefixV()
        let numbers = coreText.split(separator: ".", omittingEmptySubsequences: false)
        guard !numbers.isEmpty, numbers.count <= 4 else { return nil }
        var parsed: [Int] = []
        for part in numbers {
            guard let value = Int(part), value >= 0 else { return nil }
            parsed.append(value)
        }
        while parsed.count < 3 { parsed.append(0) }
        self.raw = trimmed
        self.core = parsed
        self.prerelease = parts.count > 1 ? String(parts[1]) : nil
    }

    public var description: String { raw }

    public static func == (lhs: DurnSemanticVersion, rhs: DurnSemanticVersion) -> Bool {
        lhs.compare(rhs) == .orderedSame
    }

    public static func < (lhs: DurnSemanticVersion, rhs: DurnSemanticVersion) -> Bool {
        lhs.compare(rhs) == .orderedAscending
    }

    public func compare(_ other: DurnSemanticVersion) -> ComparisonResult {
        for index in 0..<max(core.count, other.core.count) {
            let left = index < core.count ? core[index] : 0
            let right = index < other.core.count ? other.core[index] : 0
            if left != right { return left < right ? .orderedAscending : .orderedDescending }
        }
        switch (prerelease, other.prerelease) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending   // 正式版 > 预发布版
        case (_, nil): return .orderedAscending
        case let (left?, right?):
            let l = left.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            let r = right.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            for index in 0..<min(l.count, r.count) {
                let a = l[index], b = r[index]
                if a == b { continue }
                if let ai = Int(a), let bi = Int(b) { return ai < bi ? .orderedAscending : .orderedDescending }
                return a < b ? .orderedAscending : .orderedDescending
            }
            if l.count != r.count { return l.count < r.count ? .orderedAscending : .orderedDescending }
            return .orderedSame
        }
    }
}

private extension String {
    /// 去掉版本号里 allow 的 `v` 前缀；内部小工具，避免公共 API 噪音。
    func trimmingPrefixV() -> String {
        hasPrefix("v") || hasPrefix("V") ? String(dropFirst()) : self
    }
}

// MARK: - appcast 模型

public struct DurnUpdateDownload: Codable, Equatable {
    public var kind: String
    public var url: String
    public var sha256: String
    public var size: Int64

    public init(kind: String = "", url: String = "", sha256: String = "", size: Int64 = 0) {
        self.kind = kind
        self.url = url
        self.sha256 = sha256
        self.size = size
    }

    private enum CodingKeys: String, CodingKey { case kind, url, sha256, size }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
    }
}

public struct DurnUpdateRelease: Codable, Equatable {
    public var version: String
    public var buildNumber: String
    public var channel: String
    public var minimumSystemVersion: String
    public var publishedAt: String
    public var releaseNotesURL: String
    public var downloads: [DurnUpdateDownload]

    public init(
        version: String = "",
        buildNumber: String = "",
        channel: String = "stable",
        minimumSystemVersion: String = "12.0",
        publishedAt: String = "",
        releaseNotesURL: String = "",
        downloads: [DurnUpdateDownload] = []
    ) {
        self.version = version
        self.buildNumber = buildNumber
        self.channel = channel
        self.minimumSystemVersion = minimumSystemVersion
        self.publishedAt = publishedAt
        self.releaseNotesURL = releaseNotesURL
        self.downloads = downloads
    }

    private enum CodingKeys: String, CodingKey {
        case version, buildNumber, channel, minimumSystemVersion, publishedAt, releaseNotesURL, downloads
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        buildNumber = try c.decodeIfPresent(String.self, forKey: .buildNumber) ?? ""
        channel = try c.decodeIfPresent(String.self, forKey: .channel) ?? "stable"
        minimumSystemVersion = try c.decodeIfPresent(String.self, forKey: .minimumSystemVersion) ?? "12.0"
        publishedAt = try c.decodeIfPresent(String.self, forKey: .publishedAt) ?? ""
        releaseNotesURL = try c.decodeIfPresent(String.self, forKey: .releaseNotesURL) ?? ""
        downloads = try c.decodeIfPresent([DurnUpdateDownload].self, forKey: .downloads) ?? []
    }

    public var pkgDownload: DurnUpdateDownload? {
        downloads.first { $0.kind == "pkg" }
    }
}

public struct DurnUpdateFeed: Codable, Equatable {
    public var schemaVersion: Int
    public var channel: String
    public var generatedAt: String
    public var releases: [DurnUpdateRelease]

    public init(schemaVersion: Int = 1, channel: String = "stable", generatedAt: String = "", releases: [DurnUpdateRelease] = []) {
        self.schemaVersion = schemaVersion
        self.channel = channel
        self.generatedAt = generatedAt
        self.releases = releases
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, channel, generatedAt, releases }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        channel = try c.decodeIfPresent(String.self, forKey: .channel) ?? "stable"
        generatedAt = try c.decodeIfPresent(String.self, forKey: .generatedAt) ?? ""
        releases = try c.decodeIfPresent([DurnUpdateRelease].self, forKey: .releases) ?? []
    }
}

public enum DurnUpdateOutcome: Equatable {
    case upToDate(String)
    case available(DurnUpdateRelease)
    case unconfigured
    case failed(String)
}

/// 更新检查：Local-first 约束下只发一个 HTTPS GET，不上传任何本机数据，
/// 不自动下载、不自动安装（输入法安装到 /Library/Input Methods 需要管理员权限）。
public struct DurnUpdateChecker {
    public init() {}

    /// 更新源必须是 https；拒绝 http / file / 任意自定义 scheme。
    public static func validateFeedURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.host != nil else { return nil }
        return url
    }

    /// 从 feed 里选出「同渠道、系统版本满足、且比当前版本新」的最高版本。
    public static func bestRelease(
        in feed: DurnUpdateFeed,
        currentVersion: String,
        channel: String,
        systemVersion: String
    ) -> DurnUpdateRelease? {
        guard let current = DurnSemanticVersion(currentVersion),
              let system = DurnSemanticVersion(systemVersion) else { return nil }
        var best: (release: DurnUpdateRelease, version: DurnSemanticVersion)?
        for release in feed.releases {
            guard let candidate = DurnSemanticVersion(release.version),
                  candidate > current else { continue }
            let releaseChannel = release.channel.isEmpty ? feed.channel : release.channel
            guard releaseChannel.isEmpty || releaseChannel == channel else { continue }
            if !release.minimumSystemVersion.isEmpty,
               let minimum = DurnSemanticVersion(release.minimumSystemVersion),
               system < minimum { continue }
            if best == nil || candidate > best!.version {
                best = (release, candidate)
            }
        }
        return best?.release
    }

    /// 手动检查入口。completion 不保证在主线程，UI 侧需自行切回主线程。
    /// 优先读飞书多维表格版本表（Forge 同款）；未配置、空表或读取失败时回退 appcast。
    public func check(
        feedURLString: String,
        current: DurnBuildInfo = .current,
        systemVersion: String? = nil,
        session: URLSession = .shared,
        feishuConfig: DurnFeishuConfig = .current,
        completion: @escaping (DurnUpdateOutcome) -> Void
    ) {
        let trimmed = feedURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let system = systemVersion ?? {
            let v = ProcessInfo.processInfo.operatingSystemVersion
            return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        }()
        let fallback: (String?) -> Void = { feishuError in
            guard !trimmed.isEmpty else {
                if let feishuError {
                    completion(.failed(feishuError))
                } else {
                    completion(.unconfigured)
                }
                return
            }
            self.checkAppcast(
                feedURLString: trimmed, current: current,
                systemVersion: system, session: session, completion: completion
            )
        }

        guard feishuConfig.isConfigured else {
            fallback(nil)
            return
        }
        DurnFeishuUpdate.fetchRows(config: feishuConfig, session: session) { result in
            switch result {
            case .success(let rows):
                guard rows.contains(where: DurnFeishuUpdate.isEligible) else {
                    fallback("飞书版本表没有可用版本记录")
                    return
                }
                if let row = DurnFeishuUpdate.selectUpdate(
                    rows: rows, currentVersion: current.version, currentHash: current.versionHash
                ) {
                    completion(.available(DurnFeishuUpdate.release(from: row, channel: current.channel)))
                } else {
                    completion(.upToDate(current.version))
                }
            case .failure(let error):
                fallback("飞书版本表读取失败：\(error.localizedDescription)")
            }
        }
    }

    /// appcast 兜底：只接受 https，GET 后按渠道 / 系统版本筛选最高版本。
    private func checkAppcast(
        feedURLString: String,
        current: DurnBuildInfo,
        systemVersion: String,
        session: URLSession,
        completion: @escaping (DurnUpdateOutcome) -> Void
    ) {
        guard let url = DurnUpdateChecker.validateFeedURL(feedURLString) else {
            completion(.failed("更新源必须是合法的 HTTPS 地址")); return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let task = session.dataTask(with: request) { data, response, error in
            if let error = error { completion(.failed("网络请求失败：\(error.localizedDescription)")); return }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                completion(.failed("更新源返回异常状态码")); return
            }
            guard let data = data else { completion(.failed("更新源没有返回数据")); return }
            do {
                let feed = try JSONDecoder().decode(DurnUpdateFeed.self, from: data)
                if let release = DurnUpdateChecker.bestRelease(
                    in: feed, currentVersion: current.version,
                    channel: current.channel, systemVersion: systemVersion
                ) {
                    completion(.available(release))
                } else {
                    completion(.upToDate(current.version))
                }
            } catch {
                completion(.failed("更新源 JSON 解析失败：\(error.localizedDescription)"))
            }
        }
        task.resume()
    }
}

// MARK: - 更新提示（菜单可读取的最近一次检查结果）

/// 手动检查结果落在本机偏好里，供系统输入法菜单显示「更新至最新版本 x.y.z」提示。
/// 只保存版本号与发布页 URL，不下载、不安装、不上传任何本机数据。
public struct DurnUpdateHint: Codable, Equatable {
    public var version: String
    public var buildNumber: String
    public var pageURL: String

    public init(version: String, buildNumber: String = "", pageURL: String = "") {
        self.version = version
        self.buildNumber = buildNumber
        self.pageURL = pageURL
    }
}

public enum DurnUpdateHintStore {
    public static let storageKey = "update.hint.v1"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: DurnSettingsStore.suiteName) ?? .standard
    }

    public static func load() -> DurnUpdateHint? {
        guard let data = defaults.data(forKey: storageKey),
              let hint = try? JSONDecoder().decode(DurnUpdateHint.self, from: data),
              !hint.version.isEmpty else { return nil }
        return hint
    }

    public static func save(_ hint: DurnUpdateHint) {
        guard let data = try? JSONEncoder().encode(hint), !hint.version.isEmpty else { return }
        defaults.set(data, forKey: storageKey)
    }

    public static func clear() {
        defaults.removeObject(forKey: storageKey)
    }
}
