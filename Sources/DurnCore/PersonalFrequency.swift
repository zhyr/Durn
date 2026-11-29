import Foundation

// MARK: - 用户个性化调频词表（类似鼠须管的用户词典）

/// 一条可调频词条。与 `assets/personal-frequency.tsv` 的列一一对应。
public struct PersonalFrequencyEntry: Codable, Equatable {
    public var word: String
    public var reading: String
    public var abbreviation: String?
    public var frequency: UInt32
    public var type: Int32

    public init(word: String, reading: String, abbreviation: String? = nil,
                frequency: UInt32 = 9000, type: Int32 = 1) {
        self.word = word
        self.reading = reading
        self.abbreviation = abbreviation
        self.frequency = frequency
        self.type = type
    }
}

/// 运行期动态注入通道：用户改表后从菜单「数据 → 重载数据」即可生效，
/// 不必重新编译 DDB。编译期同一份文件还会被 `durn-dictc` 合并成 tier0 词条，
/// 因此「重新打包」和「本机即时生效」两条路径结果一致。
/// 数据只在本机读取，不联网、不上传、不写事件日志。
public enum PersonalFrequency {
    public static let resourceName = "personal-frequency"
    public static let resourceExtension = "tsv"

    /// 本机用户表：不存在时由菜单动作创建模板，不主动写盘。
    public static var userFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn/personal-frequency.tsv", isDirectory: false)
    }

    public static func parse(_ text: String) -> [PersonalFrequencyEntry] {
        var result: [PersonalFrequencyEntry] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 3, !fields[0].isEmpty else { continue }
            let reading = fields[1].lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            guard !reading.isEmpty, reading.count <= 128 else { continue }
            let frequency = UInt32(min(max(UInt64(fields[2]) ?? 9000, 1), 100_000))
            let type = typeCode(fields.count > 3 ? fields[3] : "word")
            let abbrev = fields.count > 4 && !fields[4].isEmpty ? fields[4].lowercased() : nil
            result.append(PersonalFrequencyEntry(
                word: fields[0], reading: reading, abbreviation: abbrev,
                frequency: frequency, type: type
            ))
        }
        return result
    }

    private static func typeCode(_ raw: String) -> Int32 {
        switch raw.lowercased() {
        case "phrase": return 2
        case "sentence": return 3
        case "prompt": return 4
        case "text": return 0
        default: return 1
        }
    }

    /// 随包副本 + 本机用户表；同词以用户表为准（后写入的覆盖）。
    public static func loadEntries() -> [PersonalFrequencyEntry] {
        var urls: [URL] = []
        if let bundled = Bundle.main.url(forResource: resourceName, withExtension: resourceExtension) {
            urls.append(bundled)
        }
        urls.append(userFileURL)
        var byKey: [String: PersonalFrequencyEntry] = [:]
        for url in urls {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for entry in parse(text) { byKey["\(entry.reading)|\(entry.word)"] = entry }
        }
        return byKey.values.sorted { lhs, rhs in
            lhs.reading == rhs.reading ? lhs.word < rhs.word : lhs.reading < rhs.reading
        }
    }

    /// 只统计本机用户表，不含随包默认词表；设置页「个性化」用它。
    public static var userEntryCount: Int {
        guard let text = try? String(contentsOf: userFileURL, encoding: .utf8) else { return 0 }
        return parse(text).count
    }

    /// 菜单「打开个性化调频词表」：首次使用时放一份带说明的模板，不覆盖已有内容。
    @discardableResult
    public static func ensureUserTemplate() -> URL {
        let url = userFileURL
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                  withIntermediateDirectories: true)
        let template = """
        # Durn 个性化调频词表（本机）
        # 列：word \\t reading \\t freq \\t type \\t abbrev(可选)
        # 保存后从系统输入法菜单「数据 → 重载数据」立即生效，无需重新编译词库。
        # 示例：
        # 哈希泰格\thaxitaige\t9000\tword
        # 阅粒\tyueli\t9000\tword
        """
        try? template.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
