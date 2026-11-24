import Foundation

public enum ImportFormat: String, CaseIterable, Codable {
    case json
    case csv
}

public enum ImportKind: String, CaseIterable, Codable {
    case dictionary
    case phrase
    case prompt
}

public struct ImportedBundle: Equatable {
    public var kind: ImportKind
    public var dictionary: [DictionaryEntry]
    public var phrases: [PhraseEntry]
    public var prompts: [PromptEntry]
    public var totalRows: Int
    public var duplicates: Int
    public var rejected: [String]

    public init(
        kind: ImportKind,
        dictionary: [DictionaryEntry],
        phrases: [PhraseEntry],
        prompts: [PromptEntry],
        totalRows: Int,
        duplicates: Int,
        rejected: [String]
    ) {
        self.kind = kind
        self.dictionary = dictionary
        self.phrases = phrases
        self.prompts = prompts
        self.totalRows = totalRows
        self.duplicates = duplicates
        self.rejected = rejected
    }

    public var recordCount: Int {
        switch kind {
        case .dictionary: return dictionary.count
        case .phrase: return phrases.count
        case .prompt: return prompts.count
        }
    }
}

public enum ImportError: Error, CustomStringConvertible {
    case unreadable(String)
    case malformed(String)
    case validation([String])

    public var description: String {
        switch self {
        case .unreadable(let message): return "import file unreadable: \(message)"
        case .malformed(let message): return "import file malformed: \(message)"
        case .validation(let issues): return "import validation failed: \(issues.joined(separator: "; "))"
        }
    }
}

/// 导入器负责 Parse → Validate → Normalize → Deduplicate。
/// YAML 与 Rime 词库格式尚未实现，见 reports/KNOWN_ISSUES.md。
public enum ImportParser {
    public static func parse(fileURL: URL, kind: ImportKind, format: ImportFormat) throws -> ImportedBundle {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw ImportError.unreadable(error.localizedDescription)
        }
        switch format {
        case .json:
            return try parseJSON(data: data, kind: kind)
        case .csv:
            guard let text = String(data: data, encoding: .utf8) else {
                throw ImportError.malformed("CSV 不是 UTF-8 编码")
            }
            return try parseCSV(text: text, kind: kind)
        }
    }

    // MARK: - JSON

    public static func parseJSON(data: Data, kind: ImportKind) throws -> ImportedBundle {
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw ImportError.malformed("JSON 解析失败: \(error.localizedDescription)")
        }
        guard let array = json as? [[String: Any]] else {
            throw ImportError.malformed("JSON 顶层必须是对象数组")
        }

        var issues: [String] = []
        var duplicates = 0
        switch kind {
        case .dictionary:
            var entries: [DictionaryEntry] = []
            var seen = Set<String>()
            for (index, row) in array.enumerated() {
                guard let word = normalizedString(row["word"]), let rawReading = normalizedString(row["reading"]) else {
                    issues.append("row \(index + 1): word/reading 必填")
                    continue
                }
                let reading = normalizeReading(rawReading)
                guard !reading.isEmpty else {
                    issues.append("row \(index + 1): reading 只能包含字母")
                    continue
                }
                let key = word + "|" + reading
                if seen.contains(key) {
                    duplicates += 1
                    continue
                }
                seen.insert(key)
                entries.append(DictionaryEntry(
                    id: string(row["id"]) ?? "dict_" + stableID(key),
                    word: word,
                    reading: reading,
                    abbreviation: normalizedString(row["abbreviation"]),
                    category: normalizedString(row["category"]),
                    frequency: int(row["frequency"]) ?? 0,
                    weight: double(row["weight"]) ?? 1.0
                ))
            }
            if !issues.isEmpty { throw ImportError.validation(issues) }
            return ImportedBundle(kind: kind, dictionary: entries, phrases: [], prompts: [], totalRows: array.count, duplicates: duplicates, rejected: [])

        case .phrase:
            var entries: [PhraseEntry] = []
            var seen = Set<String>()
            for (index, row) in array.enumerated() {
                guard let title = normalizedString(row["title"]), let content = normalizedString(row["content"]) else {
                    issues.append("row \(index + 1): title/content 必填")
                    continue
                }
                let trigger = normalizedString(row["trigger_code"])
                let key = trigger ?? content
                if seen.contains(key) {
                    duplicates += 1
                    continue
                }
                seen.insert(key)
                entries.append(PhraseEntry(
                    id: string(row["id"]) ?? "phrase_" + stableID(key),
                    title: title,
                    content: content,
                    triggerCode: trigger,
                    category: normalizedString(row["category"]),
                    tags: stringArray(row["tags"]),
                    usageCount: int(row["usage_count"]) ?? 0,
                    enabled: bool(row["enabled"]) ?? true
                ))
            }
            if !issues.isEmpty { throw ImportError.validation(issues) }
            return ImportedBundle(kind: kind, dictionary: [], phrases: entries, prompts: [], totalRows: array.count, duplicates: duplicates, rejected: [])

        case .prompt:
            var entries: [PromptEntry] = []
            var seen = Set<String>()
            for (index, row) in array.enumerated() {
                guard let name = normalizedString(row["name"]), let template = normalizedString(row["template"]) else {
                    issues.append("row \(index + 1): name/template 必填")
                    continue
                }
                if seen.contains(name) {
                    duplicates += 1
                    continue
                }
                seen.insert(name)
                entries.append(PromptEntry(
                    id: string(row["id"]) ?? "prompt_" + stableID(name),
                    name: name,
                    promptDescription: normalizedString(row["description"]) ?? "",
                    triggerTerms: stringArray(row["trigger_terms"]),
                    template: template,
                    variables: (row["variables"] as? [String: String]) ?? [:],
                    outputFormat: normalizedString(row["output_format"]),
                    modelProvider: normalizedString(row["model_provider"]),
                    enabled: bool(row["enabled"]) ?? true
                ))
            }
            if !issues.isEmpty { throw ImportError.validation(issues) }
            return ImportedBundle(kind: kind, dictionary: [], phrases: [], prompts: entries, totalRows: array.count, duplicates: duplicates, rejected: [])
        }
    }

    // MARK: - CSV

    public static func parseCSV(text: String, kind: ImportKind) throws -> ImportedBundle {
        let rows = parseCSVRows(text)
        guard let header = rows.first else {
            throw ImportError.malformed("CSV 为空")
        }
        let columns = header.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let dataRows = Array(rows.dropFirst())

        var issues: [String] = []
        var duplicates = 0
        var dictionary: [DictionaryEntry] = []
        var phrases: [PhraseEntry] = []
        var prompts: [PromptEntry] = []
        var seen = Set<String>()

        for (offset, row) in dataRows.enumerated() {
            let line = offset + 2
            func value(_ name: String) -> String? {
                guard let index = columns.firstIndex(of: name), index < row.count else { return nil }
                return normalizedString(row[index])
            }
            switch kind {
            case .dictionary:
                guard let word = value("word"), let rawReading = value("reading") else {
                    issues.append("line \(line): word/reading 必填")
                    continue
                }
                let reading = normalizeReading(rawReading)
                guard !reading.isEmpty else {
                    issues.append("line \(line): reading 只能包含字母")
                    continue
                }
                let key = word + "|" + reading
                if seen.contains(key) { duplicates += 1; continue }
                seen.insert(key)
                dictionary.append(DictionaryEntry(
                    id: value("id") ?? "dict_" + stableID(key),
                    word: word,
                    reading: reading,
                    abbreviation: value("abbreviation"),
                    category: value("category"),
                    frequency: value("frequency").flatMap(Int.init) ?? 0,
                    weight: value("weight").flatMap(Double.init) ?? 1.0
                ))
            case .phrase:
                guard let title = value("title"), let content = value("content") else {
                    issues.append("line \(line): title/content 必填")
                    continue
                }
                let trigger = value("trigger_code")
                let key = trigger ?? content
                if seen.contains(key) { duplicates += 1; continue }
                seen.insert(key)
                phrases.append(PhraseEntry(
                    id: value("id") ?? "phrase_" + stableID(key),
                    title: title,
                    content: content,
                    triggerCode: trigger,
                    category: value("category"),
                    tags: (value("tags") ?? "").split(separator: "|").map(String.init),
                    usageCount: value("usage_count").flatMap(Int.init) ?? 0,
                    enabled: true
                ))
            case .prompt:
                guard let name = value("name"), let template = value("template") else {
                    issues.append("line \(line): name/template 必填")
                    continue
                }
                if seen.contains(name) { duplicates += 1; continue }
                seen.insert(name)
                prompts.append(PromptEntry(
                    id: value("id") ?? "prompt_" + stableID(name),
                    name: name,
                    promptDescription: value("description") ?? "",
                    triggerTerms: (value("trigger_terms") ?? "").split(separator: "|").map(String.init),
                    template: template,
                    enabled: true
                ))
            }
        }

        if !issues.isEmpty { throw ImportError.validation(issues) }
        return ImportedBundle(
            kind: kind,
            dictionary: dictionary,
            phrases: phrases,
            prompts: prompts,
            totalRows: dataRows.count,
            duplicates: duplicates,
            rejected: []
        )
    }

    private static func parseCSVRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        var iterator = text.makeIterator()

        func endField() {
            currentRow.append(currentField)
            currentField = ""
        }
        func endRow() {
            endField()
            if !currentRow.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                rows.append(currentRow)
            }
            currentRow = []
        }

        while let character = iterator.next() {
            switch character {
            case "\"":
                if inQuotes {
                    if let next = iterator.next() {
                        if next == "\"" {
                            currentField.append("\"")
                        } else {
                            inQuotes = false
                            if next == "," { endField() }
                            else if next == "\n" { endRow() }
                            else if next == "\r" {
                                if let following = iterator.next(), following != "\n" {
                                    endRow()
                                    currentField.append(following)
                                } else {
                                    endRow()
                                }
                            } else {
                                currentField.append(next)
                            }
                        }
                    } else {
                        inQuotes = false
                    }
                } else {
                    inQuotes = true
                }
            case ",":
                if inQuotes { currentField.append(character) } else { endField() }
            case "\n":
                if inQuotes { currentField.append(character) } else { endRow() }
            case "\r":
                if inQuotes { currentField.append(character) }
            default:
                currentField.append(character)
            }
        }
        if !currentField.isEmpty || !currentRow.isEmpty {
            endRow()
        }
        return rows
    }

    // MARK: - Helpers

    private static func normalizedString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func string(_ value: Any?) -> String? { normalizedString(value) }

    private static func normalizeReading(_ reading: String) -> String {
        reading.lowercased().filter { $0.isASCII && $0.isLetter }
    }

    private static func int(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let number = value as? Double { return number }
        if let number = value as? Int { return Double(number) }
        if let string = value as? String { return Double(string) }
        return nil
    }

    private static func bool(_ value: Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        if let int = value as? Int { return int != 0 }
        return nil
    }

    private static func stringArray(_ value: Any?) -> [String] {
        if let array = value as? [String] { return array }
        if let string = value as? String {
            return string.split(whereSeparator: { $0 == "," || $0 == "|" }).map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return []
    }

    private static func stableID(_ key: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(hash, radix: 16)
    }
}
