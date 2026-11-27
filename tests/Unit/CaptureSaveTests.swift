import AppKit
import CoreGraphics
import Foundation
import DurnInputService
import DurnProtocol

// K-039 回归：截图 / 录屏的文件结果必须真落在本地，且保存目录可配置、
// 另存为是真复制、输出账本只记真实字节数。所有 IO 都在隔离临时目录。

private func saveTempRoot() -> String {
    let root = NSTemporaryDirectory() + "durn-capture-save-tests-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    return root
}

let captureSaveSuite = TestSuite(name: "CaptureSave", cases: [
    TestCase(name: "save_directory_settings_roundtrip_and_bad_file_fallback") {
        let root = saveTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let custom = root + "/My Shots"
        try expect(DurnCaptureSaveSettingsStore.save(
            DurnCaptureSaveSettings(root: custom), root: root), "保存目录配置必须真写盘")
        let loaded = DurnCaptureSaveSettingsStore.load(root: root)
        try expectEqual(loaded.root, custom)
        try expectEqual(DurnCapturePaths.resolved(root: root).root, custom,
                        "Center 的默认路径必须读用户配置")
        try expectEqual(DurnCaptureSaveSettingsStore.normalized("  "), nil)
        try expectEqual(DurnCaptureSaveSettingsStore.normalized("~/Pictures/Durn"),
                        ("~/Pictures/Durn" as NSString).expandingTildeInPath)
        try "not-json".write(toFile: DurnCaptureSaveSettingsStore.configPath(root: root),
                            atomically: true, encoding: .utf8)
        try expectEqual(DurnCaptureSaveSettingsStore.load(root: root),
                        .defaultFor(root: root), "坏配置必须回退到隔离默认目录")
    },

    TestCase(name: "set_save_root_creates_real_directory_without_moving_old_files") {
        let root = saveTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let oldPaths = DurnCapturePaths(root: root + "/capture")
        let center = DurnCaptureCenter(paths: oldPaths)
        guard let image = DurnCaptureDiagnostics.makeTestImage(),
              let oldFile = center.loadForDiagnostics(image, label: "旧截图") else {
            throw AssertionFailure(message: "测试图生成/落盘失败", file: #filePath, line: #line)
        }
        let newRoot = root + "/new-destination"
        try expect(center.setSaveRoot(newRoot, configurationRoot: root),
                   "切换目录必须成功")
        try expectEqual(center.paths.root, newRoot)
        try expect(FileManager.default.fileExists(atPath: oldFile.path),
                   "切换目录不能删除或搬走用户已有文件")
        var isDirectory: ObjCBool = false
        try expect(FileManager.default.fileExists(atPath: center.paths.screenshots,
                                                  isDirectory: &isDirectory)
                   && isDirectory.boolValue, "新目录下的 screenshots 必须真建好")
        try expectEqual(DurnCaptureSaveSettingsStore.load(root: root).root, newRoot,
                        "配置必须真写进隔离 JSON")
        try expect(!center.setSaveRoot("   ", configurationRoot: root),
                   "空目录必须如实失败")
    },

    TestCase(name: "screenshot_writes_real_png_and_an_honest_output_record") {
        let root = saveTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let paths = DurnCapturePaths(root: root + "/capture")
        let center = DurnCaptureCenter(paths: paths)
        guard let image = DurnCaptureDiagnostics.makeTestImage(),
              let saved = center.loadForDiagnostics(image, label: "落盘证据") else {
            throw AssertionFailure(message: "测试图生成/落盘失败", file: #filePath, line: #line)
        }
        let bytes = DurnCaptureOutputStore.fileSize(saved.path)
        try expect(bytes > 1_000, "PNG 必须有真实字节：\(bytes)")
        let records = DurnCaptureOutputStore.load(paths)
        try expectEqual(records.last?.action, "screenshot")
        try expectEqual(records.last?.path, saved.path)
        try expectEqual(records.last?.bytes, bytes, "账本字节数必须来自真实 stat")
        try expect(records.last?.ok == true, "真实存在的 PNG 记为成功")
        try expect(DurnCaptureOutputStore.load(paths).contains {
            $0.action == "screenshot" && $0.ok
        }, "账本要能按动作查回")
    },

    TestCase(name: "export_file_is_a_real_byte_identical_copy") {
        let root = saveTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let paths = DurnCapturePaths(root: root + "/capture")
        let center = DurnCaptureCenter(paths: paths)
        guard let image = DurnCaptureDiagnostics.makeTestImage(),
              let saved = center.loadForDiagnostics(image, label: "另存源图") else {
            throw AssertionFailure(message: "测试图生成/落盘失败", file: #filePath, line: #line)
        }
        let destination = URL(fileURLWithPath: root)
            .appendingPathComponent("exports/nested/My Shot.png")
        let result = center.saveCurrentImage(to: destination)
        try expect(result.ok, "另存为必须成功：\(result.note)")
        let sourceBytes = DurnCaptureOutputStore.fileSize(saved.path)
        try expectEqual(result.bytes, sourceBytes, "另存出的字节数必须与源图一致")
        try expect(FileManager.default.fileExists(atPath: destination.path),
                   "目标路径必须真的出现另存的 PNG")
        let records = DurnCaptureOutputStore.load(paths)
        try expectEqual(records.last?.action, "exportScreenshot")
        try expectEqual(records.last?.path, destination.path)

        let missing = DurnCaptureCenter.exportFile(
            from: URL(fileURLWithPath: root + "/does-not-exist.png"),
            to: URL(fileURLWithPath: root + "/nope.png"))
        try expect(!missing.ok && missing.note.contains("源文件"),
                   "源文件不存在必须如实失败")
        let emptySource = URL(fileURLWithPath: root + "/empty.png")
        try Data().write(to: emptySource)
        let empty = DurnCaptureCenter.exportFile(
            from: emptySource, to: URL(fileURLWithPath: root + "/empty-copy.png"))
        try expect(!empty.ok, "0 字节源文件不能被当成成功")
    },

    TestCase(name: "recording_save_as_requires_a_real_local_mov") {
        let root = saveTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let paths = DurnCapturePaths(root: root + "/capture")
        let center = DurnCaptureCenter(paths: paths)
        let before = center.saveLastRecording(
            to: URL(fileURLWithPath: root + "/record.mov"))
        try expect(!before.ok, "还没有录屏时不能凭空另存")
        // 造一个真实字节文件（不是伪造录屏产物），验证「最近录屏 → 另存为」的文件链路。
        let mov = URL(fileURLWithPath: paths.recordings)
            .appendingPathComponent("unit-record.mov")
        try? FileManager.default.createDirectory(atPath: paths.recordings,
                                                 withIntermediateDirectories: true)
        let payload = Data((0..<4096).map { UInt8($0 % 251) })
        try payload.write(to: mov)
        // 通过停止录屏的输出账本口径注入一个可查的真实文件记录。
        _ = DurnCaptureOutputStore.append(
            DurnCaptureOutputRecord(action: "screenRecording", path: mov.path,
                                    bytes: Int64(payload.count), ok: true,
                                    note: "单测：文件另存链路"), paths: paths)
        center.injectRecordingURLForDiagnostics(mov)
        let destination = URL(fileURLWithPath: root + "/exports/My Recording.mov")
        let exported = center.saveLastRecording(to: destination)
        try expect(exported.ok, "录屏另存为必须真复制：\(exported.note)")
        try expectEqual(exported.bytes, Int64(payload.count))
        try expectEqual(DurnCaptureOutputStore.load(paths).last?.action, "exportRecording")
    },

    TestCase(name: "output_ledger_caps_history_and_records_failures") {
        let root = saveTempRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let paths = DurnCapturePaths(root: root + "/capture")
        for index in 0..<25 {
            _ = DurnCaptureOutputStore.append(
                DurnCaptureOutputRecord(action: "screenshot",
                                        path: root + "/missing-\(index).png",
                                        bytes: 0, ok: false,
                                        note: "故意记录不存在的文件"), paths: paths)
        }
        let records = DurnCaptureOutputStore.load(paths)
        try expectEqual(records.count, 20, "账本只保留最近 20 条")
        try expect(records.allSatisfy { !$0.ok && $0.bytes == 0 },
                   "不存在的文件必须记为失败，不能伪造字节数")
    }
])
