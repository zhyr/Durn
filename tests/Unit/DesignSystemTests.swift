import AppKit
import Foundation
import DurnCore
import DurnEngines
import DurnInputService
import DurnProtocol
import DurnSession

let designSystemSuite = TestSuite(name: "DesignSystem", cases: [
    TestCase(name: "independent_windows_retheme_all_roles") {
        // 独立窗口（快速翻译 / AI 配置 / 插件…）不是 DSView，靠 DS.applyTheme 重刷。
        // 这里锁定「浅色 → 深色」后每个语义角色的实际颜色都换掉，
        // 防止再次把 DS.current 快照写死在 layer / textColor 上。
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        root.wantsLayer = true
        let title = NSTextField(labelWithString: "标题")
        title.identifier = DS.Role.text
        let note = NSTextField(labelWithString: "说明")
        note.identifier = DS.Role.secondary
        let warning = NSTextField(labelWithString: "警告")
        warning.identifier = DS.Role.warning
        let input = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 60))
        root.addSubview(title)
        root.addSubview(note)
        root.addSubview(warning)
        root.addSubview(input)

        DS.applyTheme(DS.lightTheme, to: root)
        try expect(title.textColor == DS.lightTheme.text, "浅色标题角色未设为正文色")
        try expect(note.textColor == DS.lightTheme.textSecondary, "浅色说明角色未设为次要色")
        try expect(warning.textColor == DS.lightTheme.warning, "浅色警告角色未设为警告色")
        try expect(input.backgroundColor == DS.lightTheme.surface, "浅色输入区未设为卡片色")

        DS.applyTheme(DS.darkTheme, to: root)
        try expect(title.textColor == DS.darkTheme.text, "深色标题角色仍停留在浅色快照")
        try expect(note.textColor == DS.darkTheme.textSecondary, "深色说明角色仍停留在浅色快照")
        try expect(warning.textColor == DS.darkTheme.warning, "深色警告角色仍停留在浅色快照")
        try expect(input.backgroundColor == DS.darkTheme.surface, "深色输入区仍停留在浅色快照")
        try expect(DS.contrastRatio(DS.darkTheme.recording, against: DS.darkTheme.surface) >= 4.5,
                   "深色录音状态点对比度不足")
        try expect(DS.contrastRatio(DS.lightTheme.success, against: DS.lightTheme.surface) >= 4.5,
                   "浅色成功状态对比度不足")
    },

    TestCase(name: "appearance_three_states_resolve_expected_theme") {
        let light = DS.theme(for: .light, systemIsDark: true)
        let dark = DS.theme(for: .dark, systemIsDark: false)
        let systemLight = DS.theme(for: .system, systemIsDark: false)
        let systemDark = DS.theme(for: .system, systemIsDark: true)
        try expect(!light.isDark, "forced light must stay light even when system is dark")
        try expect(dark.isDark, "forced dark must stay dark even when system is light")
        try expect(abs(DS.contrastRatio(systemLight.window, against: light.window) - 1) < 0.001,
                   "system light must resolve to the light palette")
        try expect(abs(DS.contrastRatio(systemDark.window, against: dark.window) - 1) < 0.001,
                   "system dark must resolve to the dark palette")
        try expect(abs(DS.contrastRatio(light.window, against: dark.window) - 1) > 0.5,
                   "light and dark surfaces must be visibly distinct")
        try expectEqual(DurnAppearanceMode.allCases.count, 3)
    },

    TestCase(name: "wcag_contrast_pairs_pass_in_both_themes") {
        for (label, theme) in [("light", DS.lightTheme), ("dark", DS.darkTheme)] {
            for pair in theme.contrastPairs {
                let ratio = DS.contrastRatio(pair.foreground, against: pair.background)
                try expect(ratio >= pair.minimum,
                           "\(label) / \(pair.name): \(String(format: "%.2f", ratio)):1 < \(pair.minimum):1")
            }
        }
        // 反之：低对比的分组线不应被误用作正文文字。
        let bad = DS.contrastRatio(DS.Palette.neutral, against: DS.Palette.white)
        try expect(bad < 4.5, "neutral gray on white must not be treated as body text")
    },

    TestCase(name: "legacy_settings_json_without_appearance_key_preserves_preferences") {
        // 模拟旧版本写下的 settings.v1：没有 appearanceMode 这一键。
        let legacy: [String: Any] = [
            "schemaVersion": 1,
            "pageSize": 7,
            "spacePolicy": "firstCandidate",
            "glossStyle": "plain",
            "showEnglishGloss": false,
            "enabledProviders": ["phrase.personal": false]
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let decoded = try JSONDecoder().decode(DurnSettings.self, from: data)
        try expectEqual(decoded.pageSize, 7)
        try expectEqual(decoded.spacePolicy, .firstCandidate)
        try expectEqual(decoded.glossStyle, .plain)
        try expect(!decoded.showEnglishGloss, "legacy false values must survive the migration")
        try expect(!decoded.isProviderEnabled("phrase.personal"), "legacy provider switches must survive")
        try expectEqual(decoded.appearanceMode, .system)
    },

    TestCase(name: "invalid_enum_raw_values_fall_back_without_discarding_settings") {
        let malformed: [String: Any] = [
            "pageSize": 9,
            "appearanceMode": "not-a-mode",
            "glossStyle": "bad-style",
            "modeSwitchShortcut": "bad-shortcut"
        ]
        let data = try JSONSerialization.data(withJSONObject: malformed)
        let decoded = try JSONDecoder().decode(DurnSettings.self, from: data)
        try expectEqual(decoded.pageSize, 9)
        try expectEqual(decoded.appearanceMode, .system)
        try expectEqual(decoded.glossStyle, .parentheses)
        try expectEqual(decoded.modeSwitchShortcut, .optionSpace)
    },

    TestCase(name: "appearance_setting_roundtrips_through_store_encoding") {
        var value = DurnSettings.default
        value.appearanceMode = .dark
        value.pageSize = 3
        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(DurnSettings.self, from: data)
        try expectEqual(decoded.appearanceMode, .dark)
        try expectEqual(decoded.pageSize, 3)
    },

    TestCase(name: "settings_store_reports_write_failure_without_broadcasting_success") {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durn-settings-write-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let blocker = root.appendingPathComponent("not-a-directory")
        try Data("blocked".utf8).write(to: blocker)
        let store = DurnSettingsStore(
            suiteName: "com.durn.tests.write.\(UUID().uuidString)",
            fileURL: blocker.appendingPathComponent("settings.json"))
        var notifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: DurnSettingsStore.didChangeNotification, object: nil, queue: nil) { _ in
                notifications += 1
            }
        defer { NotificationCenter.default.removeObserver(observer) }
        try expect(!store.save(.default), "写盘失败必须返回 false，不能假报保存成功")
        try expectEqual(notifications, 0, "写盘失败不得广播设置已变更")
    },

    TestCase(name: "pointer_selection_expands_detail_without_committing") {
        let session = InputSession(
            configuration: SessionConfiguration(maxCandidates: 10, pageSize: 5),
            chineseEngine: PinyinEngine(lexicon: [
                PinyinLexiconEntry(word: "甲", reading: "a", abbreviation: "a", type: .word),
                PinyinLexiconEntry(word: "乙", reading: "a", abbreviation: "a", type: .word),
                PinyinLexiconEntry(word: "丙", reading: "a", abbreviation: "a", type: .word)
            ])
        )
        let initial = session.handle(KeyInput(key: "a"))
        try expect(initial.candidates.count >= 2, "need multiple candidates to test selection")
        let selected = session.select(at: 1)
        try expect(selected.committedText == nil, "clicking a candidate must never commit text")
        try expectEqual(selected.selectedIndex, 1)
        try expect(selected.detail != nil, "selection should expand the right-hand detail area")
    },

    TestCase(name: "english_mode_preserves_case_while_chinese_normalizes") {
        var englishConfig = SessionConfiguration(maxCandidates: 10, pageSize: 5)
        englishConfig.mode = .english
        let english = InputSession(configuration: englishConfig, chineseEngine: PinyinEngine(), englishEngine: EnglishEngine())
        _ = english.handle(KeyInput(key: "H"))
        _ = english.handle(KeyInput(key: "i"))
        try expectEqual(english.composition, "Hi")

        let chinese = InputSession(configuration: SessionConfiguration(maxCandidates: 10, pageSize: 5),
                                   chineseEngine: PinyinEngine())
        _ = chinese.handle(KeyInput(key: "A"))
        try expectEqual(chinese.composition, "a")
    },

    TestCase(name: "key_mapper_keeps_shifted_characters_when_supplied") {
        let shifted = KeyEventMapper.keyInput(
            keyCode: 0,
            charactersIgnoringModifiers: "a",
            characters: "A",
            modifiers: [.shift]
        )
        try expectEqual(shifted?.key, "A")
        let plain = KeyEventMapper.keyInput(keyCode: 0, charactersIgnoringModifiers: "A")
        try expectEqual(plain?.key, "a")
    },

    TestCase(name: "appearance_settings_clamp_and_feed_panel") {
        var invalid = DurnSettings.default
        invalid.pageSize = 999
        invalid.panelWidth = 10
        invalid.candidateFontSize = 999
        invalid.pagingEnabled = false
        let appearance = CandidatePanelAppearance.applying(invalid, outputPageIndex: 1, outputPageCount: 3, total: 27)
        try expectEqual(invalid.normalized().pageSize, 10)
        try expectEqual(appearance.listWidth, 180)
        try expectEqual(appearance.fontSize, 24)
        try expect(!appearance.pagingEnabled, "panel must respect disabled paging")
        try expectEqual(appearance.pageIndex, 1)
        try expectEqual(appearance.pageCount, 3)
        try expectEqual(appearance.totalCandidateCount, 27)
    }
])
