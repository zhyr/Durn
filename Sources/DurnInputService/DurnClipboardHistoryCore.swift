import Foundation

// K-032：剪贴板历史。算法与常量来自 Perch（github.com/zhyr/perch，提交 d3265bc）
// 的 Sources/RecordTree/{Utils,Models,DataStore,AppModel,ClipboardMonitor}.swift。
//
// 「完全复用」的边界（用户明确要求排除 Perch 其他功能）：
//   复用：maintree + chunk 两表 schema、60 秒聚合、5 字过短清理、自身复制只更新时间戳、
//         按 dedupeKey 取最近 99 条、COUNT 总数、LIKE ESCAPE 搜索、每屏 10 条按天分桶、
//         0.5s / .common 轮询、3s 自我复制窗口、敏感剪贴板类型过滤、图片 PNG 存档路径、
//         260ms 输入即搜、800 字行预览 / 20 字搜索预览、统计文案公式。
//   排除：记录树 UI / 笔记、AI 打标、Markdown 归档、iCloud SyncWatcher、
//         全局快捷键 HotkeyManager、Keychain、RecordEditor、SwiftUI 外壳。
//   差异（如实记录，不假装一致）：Durn 用自带的 DurnDatabase（WAL）而非 Perch 的
//         journal_mode=DELETE（后者只为 iCloud 整文件替换设计）；Durn 默认不自动采集，
//         必须由用户打开窗口 / 点「开始记录」显式授权后才启动轮询。

// MARK: - 路径

public enum DurnClipboardHistoryPaths {
    public static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return base.appendingPathComponent("Durn/clipboard-history", isDirectory: true)
    }

    public static func database(_ root: URL) -> URL {
        root.appendingPathComponent("clipboard-history.sqlite", isDirectory: false)
    }

    public static func images(_ root: URL) -> URL {
        root.appendingPathComponent("images", isDirectory: true)
    }

    public static func captureConfig(_ root: URL) -> URL {
        root.appendingPathComponent("capture-config.json", isDirectory: false)
    }
}

// MARK: - 配置常量（全部来自 Perch Utils.swift / DataStore.swift / ContentView.swift）

public enum DurnClipboardConfig {
    /// 60 秒内的连续复制并入同一棵 maintree（Perch Config.mergeWindowMs）。
    public static let mergeWindowMs: Int64 = 60_000
    /// 非空白字符少于 5 个的复制会被清理，不留在历史里。
    public static let minCaptureTextLen = 5
    /// 每屏条数（Perch Config.pageSize）。
    public static let pageSize = 10
    /// 去重后 UI 展示上限；数据库里全量保存，不删旧行。
    public static let clipboardRecentLimit = 99
    /// 搜索结果硬上限。
    public static let searchLimit = 200
    /// 历史行预览截断（Perch ClipboardHistoryItem.previewText）。
    public static let historyPreviewLimit = 800
    /// 搜索结果预览截断（Perch PreviewUtil.makePreview）。
    public static let compactPreviewLimit = 20
    /// 单张图片原始字节上限。
    public static let maxImageBytes = 100 * 1024 * 1024
    /// 剪贴板轮询间隔，必须加到 RunLoop .common 模式。
    public static let pollInterval: TimeInterval = 0.5
    /// 自我复制判定窗口。
    public static let selfCopyWindowMs: Int64 = 3_000
    /// 输入即搜防抖。
    public static let searchDebounce: TimeInterval = 0.26
    /// Durn 自身复制时写入的剪贴板标记类型（Perch 用 com.perch.selfcopy.image）。
    public static let selfCopyMarkerType = "com.durn.selfcopy.clipboard"
}

// MARK: - 时间（Perch TimeUtil）

public enum DurnClipboardTime {
    public static func msNow() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    /// 毫秒用 rounded 而非截断：Perch 特意如此，避免日界少 1ms 导致
    /// 「分桶算进去了、SQL 按天区间却查不到」。
    public static func dayRangeMs(_ ms: Int64) -> (start: Int64, end: Int64) {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start)
            ?? start.addingTimeInterval(86_400)
        return (Int64((start.timeIntervalSince1970 * 1000).rounded()),
                Int64((end.timeIntervalSince1970 * 1000).rounded()))
    }

    private static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar.current
        formatter.timeZone = TimeZone.current
        return formatter
    }

    private static func clockFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        return formatter
    }

    private static func titleFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd EEE"
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone.current
        return formatter
    }

    private static func labelFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日 EEE"
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone.current
        return formatter
    }

    public static func dayKey(_ ms: Int64) -> String {
        dayFormatter().string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }

    public static func isSameDay(_ a: Int64, _ b: Int64) -> Bool { dayKey(a) == dayKey(b) }

    /// 当天只显示 HH:mm:ss，非当天补 yyyy-MM-dd（Perch TimeUtil.displayTime）。
    public static func displayTime(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let clock = clockFormatter().string(from: date)
        if isSameDay(ms, msNow()) { return clock }
        return "\(dayKey(ms)) \(clock)"
    }

    public static func titleDate(_ ms: Int64) -> String {
        titleFormatter().string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }

    public static func dayLabel(_ ms: Int64) -> String {
        labelFormatter().string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }
}

// MARK: - 过滤与预览（Perch CaptureFilter / PreviewUtil / ClipboardHistoryItem）

public enum DurnClipboardCaptureFilter {
    public static func visibleTextLength(_ text: String) -> Int {
        text.filter { !$0.isWhitespace }.count
    }

    public static func isTooShort(_ text: String) -> Bool {
        visibleTextLength(text) < DurnClipboardConfig.minCaptureTextLen
    }
}

public enum DurnClipboardPreview {
    /// 把换行折叠成空格后截断，避免多行正文把列表行撑爆。
    public static func make(_ text: String, limit: Int = DurnClipboardConfig.compactPreviewLimit) -> String {
        let flat = text
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(flat.prefix(limit))
    }
}

public enum DurnClipboardSensitiveTypes {
    /// 密码管理器 / 一次性验证码 / 临时剪贴板标记，绝不入库。
    public static let identifiers: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "com.agilebits.onepassword4"
    ]

    public static func isSensitive(_ types: [String]) -> Bool {
        types.contains { identifiers.contains($0) }
    }
}

/// 外部复制的分类决策。抽成纯函数是为了让门禁不依赖真实 NSPasteboard 也能锁定行为。
public enum DurnClipboardCapturePolicy {
    public enum Decision: Equatable {
        case text(String)
        case image
        case ignore
    }

    /// Perch ClipboardImage.looksLikeURLOrPath：文本只是图片 URL / 路径且剪贴板确有图片时，
    /// 才按图片记录，避免把 /Users/a.png 这种路径当成正文。
    public static func looksLikeURLOrPath(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty, text.count <= 512, !text.contains(" ") else { return false }
        let prefixes = ["http://", "https://", "file://", "www.", "/~/", "/"]
        if prefixes.contains(where: { text.hasPrefix($0) }) { return true }
        let extensions = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"]
        return extensions.contains { text.hasSuffix(".\($0)") }
    }

    public static func decide(text: String?, hasImage: Bool) -> Decision {
        if let text, !text.isEmpty, !hasImage || !looksLikeURLOrPath(text) {
            return .text(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if hasImage { return .image }
        return .ignore
    }
}

/// LIKE 通配符转义（Perch DataStore.searchChunks）：\ → \\，% → \%，_ → \_。
/// 顺序不可换，否则转义符自身会被二次转义。
public enum DurnClipboardSearchQuery {
    public static func pattern(_ keyword: String) -> String? {
        let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !term.isEmpty else { return nil }
        let escaped = term
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "%\(escaped)%"
    }
}

// MARK: - 数据模型（Perch Models.swift）

public struct DurnClipboardHistoryItem: Codable, Equatable, Identifiable {
    public let id: String
    public let treeID: String
    public let content: String
    /// 图片相对路径 images/<yyyy-MM-dd>/<file>.png；无附件为空串。
    public let attachment: String
    public let sourceApp: String
    public let createdAtMs: Int64
    public let updatedAtMs: Int64
    /// 仅「从历史里再复制一次」时写入；外部复制为 nil。
    public let lastCopiedMs: Int64?

    public init(id: String, treeID: String, content: String, attachment: String,
                sourceApp: String, createdAtMs: Int64, updatedAtMs: Int64,
                lastCopiedMs: Int64?) {
        self.id = id
        self.treeID = treeID
        self.content = content
        self.attachment = attachment
        self.sourceApp = sourceApp
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
        self.lastCopiedMs = lastCopiedMs
    }

    public var isImage: Bool { !attachment.isEmpty }
    /// 文本按内容全文去重；图片按附件路径去重。
    public var dedupeKey: String { attachment.isEmpty ? content : attachment }
    public var previewText: String {
        String(content.prefix(DurnClipboardConfig.historyPreviewLimit))
    }
    public var caption: String {
        "来自 \(sourceApp) · \(DurnClipboardTime.displayTime(updatedAtMs))"
    }
}

public struct DurnClipboardSearchResult: Codable, Equatable {
    public let chunkID: String
    public let treeID: String
    public let treeTitle: String
    public let content: String
    public let sourceApp: String
    public let attachment: String
    public let treeKind: String
    public let chunkUpdatedAtMs: Int64
    public let treeUpdatedAtMs: Int64

    public init(chunkID: String, treeID: String, treeTitle: String, content: String,
                sourceApp: String, attachment: String, treeKind: String,
                chunkUpdatedAtMs: Int64, treeUpdatedAtMs: Int64) {
        self.chunkID = chunkID
        self.treeID = treeID
        self.treeTitle = treeTitle
        self.content = content
        self.sourceApp = sourceApp
        self.attachment = attachment
        self.treeKind = treeKind
        self.chunkUpdatedAtMs = chunkUpdatedAtMs
        self.treeUpdatedAtMs = treeUpdatedAtMs
    }

    public var isImage: Bool { !attachment.isEmpty }
    public var preview: String {
        DurnClipboardPreview.make(treeTitle.isEmpty ? content : treeTitle)
    }
    public var caption: String {
        "来自 \(sourceApp) · 分段更新 \(DurnClipboardTime.displayTime(chunkUpdatedAtMs))"
    }
}

// MARK: - 分页数学（Perch AppModel.rebuildClipboardUnits / resolveCursor / loadClipboardPage）

public struct DurnClipboardDayBucket: Equatable {
    public var key: String
    public var startMs: Int64
    public var endMs: Int64
    public var count: Int
}

public struct DurnClipboardPageUnit: Equatable {
    public var dayKey: String
    public var dayStartMs: Int64
    public var dayEndMs: Int64
    public var dayCount: Int
    public var offsetInDay: Int
    public var globalOffset: Int
    public var count: Int
    public var pageNo: Int
    public var pagesInDay: Int
}

public struct DurnClipboardDayJump: Equatable {
    public var dayKey: String
    public var label: String
    public var count: Int
    public var pageCount: Int
}

public struct DurnClipboardPageModel: Equatable {
    public var units: [DurnClipboardPageUnit] = []
    public var dayJumps: [DurnClipboardDayJump] = []

    public static let empty = DurnClipboardPageModel()
}

public enum DurnClipboardPager {
    /// items 已由 SQL 按 updated_at DESC 排好；这里只做连续同天分桶，不补空天。
    public static func buckets(_ items: [DurnClipboardHistoryItem],
                               pageSize: Int = DurnClipboardConfig.pageSize) -> [DurnClipboardDayBucket] {
        var result: [DurnClipboardDayBucket] = []
        for item in items {
            let range = DurnClipboardTime.dayRangeMs(item.updatedAtMs)
            if var last = result.last, last.startMs == range.start {
                last.count += 1
                result[result.count - 1] = last
            } else {
                result.append(DurnClipboardDayBucket(
                    key: DurnClipboardTime.dayKey(range.start),
                    startMs: range.start, endMs: range.end, count: 1))
            }
        }
        return result
    }

    public static func build(_ items: [DurnClipboardHistoryItem],
                             pageSize: Int = DurnClipboardConfig.pageSize) -> DurnClipboardPageModel {
        let size = max(1, pageSize)
        let buckets = buckets(items, pageSize: size)
        let jumps = buckets.map { bucket in
            DurnClipboardDayJump(
                dayKey: bucket.key,
                label: DurnClipboardTime.dayLabel(bucket.startMs),
                count: bucket.count,
                pageCount: max(1, (bucket.count + size - 1) / size))
        }
        var units: [DurnClipboardPageUnit] = []
        var globalOffset = 0
        for bucket in buckets {
            let pages = max(1, (bucket.count + size - 1) / size)
            for page in 0..<pages {
                let offset = page * size
                units.append(DurnClipboardPageUnit(
                    dayKey: bucket.key,
                    dayStartMs: bucket.startMs,
                    dayEndMs: bucket.endMs,
                    dayCount: bucket.count,
                    offsetInDay: offset,
                    globalOffset: globalOffset + offset,
                    count: min(size, bucket.count - offset),
                    pageNo: page,
                    pagesInDay: pages))
            }
            globalOffset += bucket.count
        }
        return DurnClipboardPageModel(units: units, dayJumps: jumps)
    }

    /// 四级回退：精确命中 → 当天最后一屏 → 紧邻更早一天首页 → 最老一屏。
    public static func resolveCursor(_ units: [DurnClipboardPageUnit],
                                     keepDayKey: String?, keepingPageNo: Int) -> Int {
        guard let keep = keepDayKey, !keep.isEmpty, !units.isEmpty else { return 0 }
        let targetPage = max(0, keepingPageNo)
        var cursor: Int
        if let exact = units.firstIndex(where: { $0.dayKey == keep && $0.pageNo == targetPage }) {
            cursor = exact
        } else if let firstOfDay = units.firstIndex(where: { $0.dayKey == keep }) {
            cursor = units.lastIndex(where: { $0.dayKey == keep }) ?? firstOfDay
        } else if let earlier = units.firstIndex(where: { $0.dayKey < keep }) {
            cursor = earlier
        } else {
            cursor = units.count - 1
        }
        return min(max(cursor, 0), units.count - 1)
    }

    public static func pageItems(_ items: [DurnClipboardHistoryItem],
                                 unit: DurnClipboardPageUnit) -> [DurnClipboardHistoryItem] {
        let start = unit.globalOffset
        let end = min(start + unit.count, items.count)
        return start < end ? Array(items[start..<end]) : []
    }
}
