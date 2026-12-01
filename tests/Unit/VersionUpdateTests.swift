import Foundation
import DurnProtocol

/// 版本 / 更新数据链的回归：不联网，只验证模型、比较规则与 URL 安全约束。
let versionUpdateSuite = TestSuite(name: "VersionUpdate", cases: [

    TestCase(name: "semantic_version_ordering") {
        func version(_ raw: String) throws -> DurnSemanticVersion {
            guard let value = DurnSemanticVersion(raw) else {
                throw AssertionFailure(message: "无法解析版本 \(raw)", file: #file, line: #line)
            }
            return value
        }
        try expect(try version("0.1.0") < version("0.2.0"), "minor 递增应更新")
        try expect(try version("0.1.9") < version("0.1.10"), "patch 必须按数值比较")
        try expect(try version("0.9.9") < version("1.0.0"), "major 递增应更新")
        try expect(try version("0.2.0-beta.1") < version("0.2.0"), "预发布版低于正式版")
        try expect(try version("0.2.0-beta.1") < version("0.2.0-beta.2"), "预发布序号递增")
        try expectEqual(try version("1.2").compare(version("1.2.0")), .orderedSame, "缺少 patch 视为 0")
        try expectEqual(try version("v0.3.0").raw, "v0.3.0", "允许 v 前缀")
        try expect(DurnSemanticVersion("not.a.version") == nil, "非法版本应拒绝")
        try expect(DurnSemanticVersion("") == nil, "空版本应拒绝")
    },

    TestCase(name: "feed_url_requires_https") {
        try expect(DurnUpdateChecker.validateFeedURL("https://example.com/appcast.json") != nil, "HTTPS 应放行")
        try expect(DurnUpdateChecker.validateFeedURL("  https://example.com/appcast.json  ") != nil, "空白应被裁剪")
        try expect(DurnUpdateChecker.validateFeedURL("http://example.com/appcast.json") == nil, "HTTP 必须拒绝")
        try expect(DurnUpdateChecker.validateFeedURL("file:///tmp/appcast.json") == nil, "file scheme 必须拒绝")
        try expect(DurnUpdateChecker.validateFeedURL("https://") == nil, "无 host 必须拒绝")
        try expect(DurnUpdateChecker.validateFeedURL("") == nil, "空 URL 必须拒绝")
    },

    TestCase(name: "appcast_json_round_trip_and_forward_compatibility") {
        let json = """
        {
          "schemaVersion": 1,
          "channel": "stable",
          "generatedAt": "2026-11-26T12:00:00+08:00",
          "releases": [
            {
              "version": "0.2.0",
              "buildNumber": "202611261200",
              "channel": "stable",
              "minimumSystemVersion": "12.0",
              "publishedAt": "2026-11-26T12:00:00+08:00",
              "releaseNotesURL": "https://example.com/notes",
              "downloads": [
                {"kind": "pkg", "url": "https://example.com/Durn-0.2.0.pkg",
                 "sha256": "abc123", "size": 23000000}
              ]
            }
          ]
        }
        """
        let feed = try JSONDecoder().decode(DurnUpdateFeed.self, from: Data(json.utf8))
        try expectEqual(feed.releases.count, 1)
        try expectEqual(feed.releases[0].version, "0.2.0")
        try expectEqual(feed.releases[0].pkgDownload?.sha256, "abc123")

        // 旧版 appcast 缺字段时不得整包解析失败。
        let minimal = """
        {"releases":[{"version":"0.3.0","downloads":[{"kind":"zip"}]}]}
        """
        let old = try JSONDecoder().decode(DurnUpdateFeed.self, from: Data(minimal.utf8))
        try expectEqual(old.schemaVersion, 1)
        try expectEqual(old.releases[0].channel, "stable")
        try expectEqual(old.releases[0].minimumSystemVersion, "12.0")
        try expectEqual(old.releases[0].downloads[0].url, "")
    },

    TestCase(name: "best_release_filters_channel_and_system_version") {
        let feed = DurnUpdateFeed(channel: "stable", releases: [
            DurnUpdateRelease(version: "0.2.0", channel: "stable", minimumSystemVersion: "12.0"),
            DurnUpdateRelease(version: "0.3.0-beta.1", channel: "beta", minimumSystemVersion: "12.0"),
            DurnUpdateRelease(version: "0.4.0", channel: "stable", minimumSystemVersion: "15.0"),
            DurnUpdateRelease(version: "0.1.0", channel: "stable", minimumSystemVersion: "12.0"),
        ])
        let best = DurnUpdateChecker.bestRelease(in: feed, currentVersion: "0.1.0", channel: "stable", systemVersion: "14.2.0")
        try expectEqual(best?.version, "0.2.0", "应排除 beta 渠道与要求 macOS 15 的版本")
        let none = DurnUpdateChecker.bestRelease(in: feed, currentVersion: "0.9.0", channel: "stable", systemVersion: "14.2.0")
        try expect(none == nil, "已是更高版本时不应提示更新")
    },

    TestCase(name: "release_config_defaults_are_usable") {
        try expect(DurnSemanticVersion(DurnReleaseConfig.version) != nil, "编译期版本必须可解析")
        try expectEqual(DurnReleaseConfig.communityURL, "https://haxitag.com/community/durn", "社区地址按产品要求固定")
        try expect(!DurnReleaseConfig.supportURL.isEmpty, "支持入口必须有兜底")
        try expect(!DurnReleaseConfig.feedbackURL.isEmpty, "反馈入口必须有兜底")
        let info = DurnBuildInfo.current
        try expect(!info.version.isEmpty, "运行期版本不得为空")
        try expect(!info.versionHash.isEmpty, "运行期版本哈希必须有兜底")
        try expect(info.fullLabel.contains(info.version), "关于页版本标签应包含版本号")
        let text = info.diagnosticsText
        try expect(text.contains(info.version), "诊断信息应包含版本")
        try expect(text.contains("durn.native"), "诊断信息应标注自有中文引擎")
        try expect(text.contains("macOS"), "诊断信息应包含系统版本")
    },

    TestCase(name: "old_settings_json_keeps_update_check_off") {
        let old = """
        {"schemaVersion":1,"pageSize":7,"appearanceMode":"dark","customGlossaryPath":"/tmp/g.json"}
        """
        let settings = try JSONDecoder().decode(DurnSettings.self, from: Data(old.utf8))
        try expectEqual(settings.pageSize, 7, "旧偏好值必须保留")
        try expectEqual(settings.appearanceMode, .dark)
        try expectEqual(settings.checkUpdatesOnLaunch, false, "历史快照默认不发起任何网络请求")
    },

    TestCase(name: "feishu_version_rows_parse_and_filter") {
        let json = """
        {"data":{"items":[
          {"fields":{"版本号":"0.2.0","下载地址":"https://example.com/Durn-0.2.0.pkg",
                     "更新说明":"修复输入","status":"stable","versionhashcode":"AbC123xY9"}},
          {"fields":{"版本号":"0.1.9","下载地址":{"link":"https://example.com/old.pkg","text":"old"}}},
          {"fields":{"版本号":"0.3.0","下载地址":"https://example.com/gone.pkg","status":"已废弃"}},
          {"fields":{"版本号":"","下载地址":"https://example.com/empty.pkg"}}
        ]}}
        """
        let rows = DurnFeishuUpdate.parseRows(from: Data(json.utf8))
        try expectEqual(rows.count, 3, "空版本号的行必须丢弃")
        try expectEqual(rows[0].versionHash, "abc123xy", "哈希统一小写并截断 8 位")
        try expectEqual(rows[1].downloadURL, "https://example.com/old.pkg", "超链接对象应取 link")
        try expect(!DurnFeishuUpdate.isEligible(rows[2]), "废弃行不得参与更新判断")
        try expect(rows[2].status == "已废弃", "status 文本应原样保留")
    },

    TestCase(name: "feishu_select_update_by_semver_and_hash") {
        let rows = [
            DurnFeishuVersionRow(version: "0.2.0", downloadURL: "https://example.com/0.2.0.pkg",
                                 status: "stable", versionHash: "aaaa1111"),
            DurnFeishuVersionRow(version: "0.1.9", downloadURL: "https://example.com/0.1.9.pkg",
                                 versionHash: "bbbb2222"),
            DurnFeishuVersionRow(version: "0.3.0", downloadURL: "https://example.com/0.3.0.pkg",
                                 status: "disabled", versionHash: "cccc3333"),
        ]
        let newer = DurnFeishuUpdate.selectUpdate(rows: rows, currentVersion: "0.1.0", currentHash: "deadbeef")
        try expectEqual(newer?.version, "0.2.0", "应选未下线的最高版本")
        let sameHash = DurnFeishuUpdate.selectUpdate(rows: rows, currentVersion: "0.2.0", currentHash: "aaaa1111")
        try expect(sameHash == nil, "同版本同哈希不得重复提示")
        let hotfix = DurnFeishuUpdate.selectUpdate(rows: rows, currentVersion: "0.2.0", currentHash: "ffff9999")
        try expectEqual(hotfix?.version, "0.2.0", "同 semver 不同哈希应提示热修")
        let noLocalHash = DurnFeishuUpdate.selectUpdate(rows: rows, currentVersion: "0.2.0", currentHash: "unknown")
        try expectEqual(noLocalHash?.version, "0.2.0", "本机无哈希时，远端哈希仍算一次更新")
        let ahead = DurnFeishuUpdate.selectUpdate(rows: rows, currentVersion: "0.4.0", currentHash: "aaaa1111")
        try expect(ahead == nil, "本机版本更高时不应降级提示")
        try expectEqual(DurnFeishuUpdate.effectiveHash("unknown"), "")
    },

    TestCase(name: "feishu_row_maps_to_update_release") {
        let row = DurnFeishuVersionRow(
            version: "0.2.0", downloadURL: "https://example.com/Durn-0.2.0.pkg",
            releaseNotes: "https://example.com/notes", status: "stable", versionHash: "abcd1234"
        )
        let release = DurnFeishuUpdate.release(from: row, channel: "stable")
        try expectEqual(release.version, "0.2.0")
        try expectEqual(release.pkgDownload?.url, "https://example.com/Durn-0.2.0.pkg")
        try expectEqual(release.releaseNotesURL, "https://example.com/notes")
        try expectEqual(release.channel, "stable")
        let plainNotes = DurnFeishuUpdate.release(
            from: DurnFeishuVersionRow(version: "0.2.1", downloadURL: "https://example.com/x.pkg",
                                      releaseNotes: "修复若干问题", versionHash: "abcd1234"),
            channel: "stable"
        )
        try expectEqual(plainNotes.releaseNotesURL, "", "纯文本更新说明不应冒充 URL")
        try expect(!DurnFeishuConfig().isConfigured, "空配置必须视为未配置")
    },

    TestCase(name: "update_check_fails_closed_without_network") {
        var emptyResult: DurnUpdateOutcome?
        DurnUpdateChecker().check(feedURLString: "", current: .current) { emptyResult = $0 }
        try expectEqual(emptyResult, .unconfigured, "未配置更新源应直接返回，不发起请求")

        var httpResult: DurnUpdateOutcome?
        DurnUpdateChecker().check(feedURLString: "http://example.com/appcast.json", current: .current) { httpResult = $0 }
        guard case .failed? = httpResult else {
            throw AssertionFailure(message: "非 HTTPS 更新源必须失败而不是降级请求", file: #file, line: #line)
        }
    },

    // 菜单与启动检查共用的唯一判定口径：版本号或 hashcode 任一不同才提示。
    TestCase(name: "update_decision_uses_version_or_hashcode") {
        func decide(_ remoteVersion: String, _ remoteHash: String,
                    _ localVersion: String, _ localHash: String) -> Bool {
            DurnFeishuUpdate.indicatesUpdate(remoteVersion: remoteVersion, remoteHash: remoteHash,
                                             localVersion: localVersion, localHash: localHash)
        }
        try expect(!decide("0.1.8", "abcd1234", "0.1.8", "abcd1234"),
                   "版本号与 hashcode 都相同不得提示")
        try expect(decide("0.1.9", "abcd1234", "0.1.8", "abcd1234"),
                   "远端版本更高必须提示")
        try expect(decide("0.1.8", "ffff9999", "0.1.8", "abcd1234"),
                   "同版本 hashcode 不同（热修）必须提示")
        try expect(decide("0.1.8", "abcd1234", "0.1.8", "unknown"),
                   "本机没有 hashcode 时，远端有值即视为更新")
        try expect(!decide("0.1.8", "", "0.1.8", "abcd1234"),
                   "表里没有 hashcode 时只按版本号判断，不误报热修")
        try expect(!decide("0.1.7", "abcd1234", "0.1.8", "ffff9999"),
                   "本机版本更高时不提示降级")
        try expect(!decide("not-a-version", "abcd1234", "0.1.8", "ffff9999"),
                   "非法版本号必须保守返回不提示")
    }
])
