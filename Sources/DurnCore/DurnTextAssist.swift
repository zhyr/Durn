import Foundation
import DurnProtocol

// MARK: - 宿主上下文快照（纯数据，Core 不依赖 AppKit / AX）

/// K-038：浏览器地址栏识别的结果。所有字段都如实反映探测能力，
/// 没有辅助功能授权时不把「前台是浏览器」谎称为「已确认在地址栏」。
public struct DurnHostContextSnapshot: Codable, Equatable {
    public var bundleIdentifier: String
    public var applicationName: String
    /// 前台应用是否在已知浏览器白名单内（NSWorkspace 可读，无需授权）。
    public var isBrowser: Bool
    /// 是否经辅助功能确认焦点控件就是地址栏（AXIsProcessTrusted 为真才可能为真）。
    public var isAddressBar: Bool
    public var axTrusted: Bool
    /// ax-address-bar / browser-bundle / shape-only / none
    public var detection: String
    public var focusedRole: String
    public var focusedDescription: String
    /// 焦点是否在终端类输入面（原生终端整窗、编辑器/浏览器里经 AX 确认的集成终端）。
    /// 命令根（du / la / make）在这里必须保持命令语义，不能因为拼写恰好是合法拼音而让位选词。
    public var isCLIHost: Bool

    public init(bundleIdentifier: String = "", applicationName: String = "",
                isBrowser: Bool = false, isAddressBar: Bool = false,
                axTrusted: Bool = false, detection: String = "none",
                focusedRole: String = "", focusedDescription: String = "",
                isCLIHost: Bool = false) {
        self.bundleIdentifier = bundleIdentifier
        self.applicationName = applicationName
        self.isBrowser = isBrowser
        self.isAddressBar = isAddressBar
        self.axTrusted = axTrusted
        self.detection = detection
        self.focusedRole = focusedRole
        self.focusedDescription = focusedDescription
        self.isCLIHost = isCLIHost
    }

    public static let unknown = DurnHostContextSnapshot()
}

/// 宿主注入点：DurnInputService 用 NSWorkspace + AX 真实实现，
/// DurnRuntime / Core 只读快照，不产生反向模块依赖。诊断可注入固定快照。
public enum DurnTextAssistEnvironment {
    public static var hostContextProvider: () -> DurnHostContextSnapshot = { .unknown }
    /// 诊断隔离目录；nil 表示使用真实 ~/Library/Application Support/Durn。
    public static var isolatedRoot: String?
    /// 诊断覆盖资源目录；nil 表示按 Bundle / DURN_PROJECT_ROOT 自动查找。
    public static var isolatedResources: String?

    public static var hostContext: DurnHostContextSnapshot { hostContextProvider() }
}

// MARK: - 输入上下文与字面字符规则

public enum DurnTextAssistContext: String, Codable, Equatable, CaseIterable {
    case none
    case command
    case email
    case url
}

/// 行业命令根：来自 base/completions.rs COMMON_COMMANDS、Agus CLI 与常用运维实践。
/// 只有命中这些根的 ASCII 组合串才允许把空格当字面字符，避免破坏中文输入的选词键。
public enum DurnTextAssistPolicy {
    public static let commandRoots: Set<String> = [
        "git", "cargo", "npm", "pnpm", "yarn", "node", "python", "python3", "pip", "pip3",
        "go", "rustc", "docker", "kubectl", "helm", "make", "cmake", "swift", "pod",
        "ssh", "scp", "rsync", "curl", "wget", "ping", "dig", "netstat", "lsof", "ss",
        "cd", "ls", "ll", "la", "pwd", "cat", "less", "more", "grep", "find", "rm", "cp",
        "mv", "mkdir", "touch", "chmod", "chown", "tar", "zip", "unzip", "vim", "nvim",
        "code", "open", "clear", "exit", "df", "du", "ps", "top", "htop", "tree",
        "brew", "launchctl", "sysctl", "sw_vers", "uname", "awk", "sed", "jq", "xargs",
        "systemctl", "journalctl", "tcpdump", "nc", "traceroute", "ollama", "claude",
        "codebuddy", "codex", "npx", "asda", "agus", "git-lfs", "swiftc", "xcodebuild"
    ]

    /// 只有终端 / 代码编辑器才把「命令根 + 空格」当字面输入。
    /// 微信、备忘录等普通文本框里 he / zi / du 是合法拼音，若按命令前缀处理，
    /// 空格会被写成字面空格而不是上屏，表现为「单字无法空格上屏」。
    public static let commandCapableBundleIdentifiers: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
        "dev.warp.Warp", "com.mitchellh.ghostty", "net.kovidgoyal.kit",
        "co.zeit.hyper", "io.alacritty", "org.alacritty", "com.github.wez.wezterm",
        "com.termius.mac", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders",
        "com.apple.dt.Xcode", "com.sublimetext.4", "com.sublimetext.3",
        "dev.zed.Zed", "com.todesktop.230313mzl4w4u92",
        "com.google.android.studio", "com.android.studio"
    ]

    /// JetBrains 系 IDE 的 bundle id 不固定，按前缀匹配。
    public static let commandCapableBundlePrefixes = ["com.jetbrains."]

    /// 原生终端：整窗都是 TTY，bundle id 就足以判定，不需要再看焦点控件。
    /// 编辑器 / 浏览器里的集成终端由 InputService 经辅助功能写入 `isCLIHost`。
    public static let terminalBundleIdentifiers: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
        "dev.warp.Warp", "net.kovidgoyal.kitty", "net.kovidgoyal.kit",
        "com.mitchellh.ghostty", "com.github.wez.wezterm", "co.zeit.hyper",
        "io.alacritty", "org.alacritty", "org.tabby", "com.termius.mac"
    ]

    /// 是否处于终端类输入面。
    /// 原生终端直接按 bundle id 判定；VS Code / Cursor / WebTerminal 这类
    /// 同 app 内混合编辑器与终端的宿主，由 `isCLIHost`（AX 确认）决定。
    public static func isTerminalHost(_ host: DurnHostContextSnapshot = DurnTextAssistEnvironment.hostContext) -> Bool {
        host.isCLIHost || terminalBundleIdentifiers.contains(host.bundleIdentifier)
    }

    /// 未注入宿主（诊断 / 单测）时保持既有判定；真实应用只在终端 / 编辑器里启用命令语义。
    public static func allowsCommandContext(_ host: DurnHostContextSnapshot) -> Bool {
        let id = host.bundleIdentifier
        if id.isEmpty { return true }
        if commandCapableBundleIdentifiers.contains(id) { return true }
        return commandCapableBundlePrefixes.contains { id.hasPrefix($0) }
    }

    /// 是否属于「ASCII 优先」宿主：终端、代码编辑器、浏览器地址栏。
    /// 这些宿主里非拼音 ASCII 串（www / npm / usr / data-id / fn( ）必须按字面累积，
    /// 不能让简称 / 找词候选把空格、标点、数字吃掉。
    /// 普通文本框（备忘录 / 聊天 / 网页正文）仍保留简称与近键纠错：
    /// 用户在那里需要 aif → 人工智能转型、zhonggup → 中国 这类候选。
    /// 未注入宿主（诊断 / 单测）按普通文本框处理，保持既有中文回放语义。
    public static func prefersLiteralSymbols(_ host: DurnHostContextSnapshot = DurnTextAssistEnvironment.hostContext) -> Bool {
        guard !host.bundleIdentifier.isEmpty else { return false }
        return isTerminalHost(host) || allowsCommandContext(host) || host.isAddressBar
    }

    /// 已知浏览器 bundle id（含国内常用浏览器）。扩列不影响其它应用。
    public static let browserBundleIdentifiers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Dev",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
        "com.brave.Browser", "company.thebrowser.Browser", "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi", "com.tencent.QQBrowser", "com.qihoo.360browser",
        "com.baidu.BaiduBrowser", "com.ucweb.UCBrowser", "com.sogou.SogouBrowser",
        "com.maxthon.Maxthon", "jp.co.monyo.Mercury", "com.electron.chromium"
    ]

    public static func isBrowser(bundleIdentifier: String) -> Bool {
        browserBundleIdentifiers.contains(bundleIdentifier)
    }

    /// 主机名 / 协议种子：这些前缀后面跟 `:` `.` `/` 时，符号必须字面进入组合串。
    /// 否则 `localhost` + `:` 会被 handlePunctuation 提前提交，随后输入的端口数字
    /// `3` 就被当成选词键，`localhost:3000` 永远打不完整（K-038 遗留回归）。
    /// 只收录协议名与本机 / 内网地址前缀，不放宽到任意拼音串。
    public static let urlHostSeeds: Set<String> = [
        "www", "http", "https", "ftp", "localhost", "127", "192", "10"
    ]

    /// 编程 / 路径 / 邮箱语义里必须留在字面串里的符号。
    /// 不含 `/`：拼音组合后的 `/` 仍按中文全角标点上屏（既有语义），
    /// 网址里的 `/` 由 url 上下文与字面串续接规则接管。
    public static let programmingLiteralSymbols: Set<Character> = [
        "@", "#", "$", "%", "^", "&", "*", "+", "|", "~", "_"
    ]

    /// 分类只用于「哪些字符必须保留在组合串里」，候选召回由三个 Provider 独立判定。
    /// 优先级：email > url > command > none。
    ///
    /// `mode` 只影响 command 判定：中文态下「整串是合法拼音」的组合串默认是选词输入，
    /// 但终端类宿主（Terminal / iTerm / VS Code 集成终端 / WebTerminal）例外：
    /// 命令根（du / la / make）在终端里就是命令，不得让位选词，
    /// 否则空格会把命令补全片段或中文候选上屏。非终端宿主维持选词语义。
    public static func classify(composition: String,
                                host: DurnHostContextSnapshot = DurnTextAssistEnvironment.hostContext,
                                mode: InputMode = .chinese) -> DurnTextAssistContext {
        let text = composition.lowercased()
        guard !text.isEmpty, ScriptNormalizer.isASCII(text) else { return .none }

        // email：@ 前必须是合法本地部分，@ 后仍可继续输入域名。
        if let at = text.firstIndex(of: "@") {
            let local = String(text[..<at])
            if !local.isEmpty, local.unicodeScalars.allSatisfy({ $0.isASCII && (
                ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57)
                || "._+-".unicodeScalars.contains($0)) }) {
                return .email
            }
        }
        // url：明确协议、www. 前缀、或浏览器地址栏里已输入域名形态。
        if text.hasPrefix("http:") || text.hasPrefix("https:") || text.hasPrefix("www.")
            || text.hasPrefix("//") || text.contains("://") || text.hasPrefix("localhost:") {
            return .url
        }
        if host.isAddressBar || host.isBrowser {
            if text.contains(".") || text.contains(":") { return .url }
        }
        // command：只有终端 / 编辑器里、且第一个 token 完整等于已知命令根才算。
        // 不再按「命令根前缀」判定：he（helm）、zi（zip）这类正常拼音不能被当成命令，
        // 否则空格会被写成字面空格，单字永远无法上屏。
        if allowsCommandContext(host) {
            let firstToken = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                .first.map(String.init) ?? ""
            if commandRoots.contains(firstToken) {
                // 命令根也可能是合法拼音（du / la / make）。非终端宿主里按拼音让位选词；
                // 终端类宿主里保持命令语义，空格 / 数字都是命令的一部分，不能选词上屏。
                if mode == .chinese, !isTerminalHost(host),
                   PinyinSyllables.isValidSequence(text) { return .none }
                return .command
            }
        }
        return .none
    }

    /// 这些符号在对应上下文里必须进入组合串，而不是走「标点分段提交」。
    /// 明确排除 `-` / `=`：它们在选词态是 ↑ / ↓（K-031），不能被吞掉。
    public static func shouldKeepLiteral(symbol: String, composition: String,
                                         host: DurnHostContextSnapshot = DurnTextAssistEnvironment.hostContext,
                                         mode: InputMode = .chinese) -> Bool {
        guard symbol.count == 1 else { return false }
        let context = classify(composition: composition, host: host, mode: mode)
        switch context {
        case .email:
            return "@._+".contains(symbol)
        case .url:
            return ".:/_?&#%~+@".contains(symbol)
        case .command:
            return "/:._?&#%+".contains(symbol)
        case .none:
            // @ 是 email 的第一个字符：组合串还没有 @ 时也要保留，
            // 否则用户永远打不出 rye@ 这一段。
            let asciiComposition = !composition.isEmpty && ScriptNormalizer.isASCII(composition)
            if symbol == "@" { return asciiComposition }
            // 编程语义：ASCII 串后的 @ # $ % ^ & * + | ~ _ 直接进入字面串，
            // 这样 C++ / C# 不会被 handlePunctuation 拆成「候选 + 全角符号」。
            if let character = symbol.first, programmingLiteralSymbols.contains(character),
               asciiComposition {
                return true
            }
            // www / http / https 这类 URL 种子还没带点号时，点号必须字面进入，
            // 否则 `www` 会被 handlePunctuation 提前提交成 `www.` 一段。
            let seed = urlHostSeeds.contains { composition.lowercased().hasPrefix($0) }
            if (seed || host.isAddressBar), ".:/".contains(symbol) { return asciiComposition }
            return false
        }
    }

    /// 命令上下文里空格作为字面字符继续输入（git → git status）。
    /// 终端类宿主里 du / la / make 这类命令根也按命令处理；
    /// 非终端宿主仍让位选词，普通拼音空格保持选词键。
    public static func shouldKeepSpaceAsLiteral(composition: String,
                                                host: DurnHostContextSnapshot = DurnTextAssistEnvironment.hostContext,
                                                mode: InputMode = .chinese) -> Bool {
        classify(composition: composition, host: host, mode: mode) == .command
    }

    public static func emailParts(_ input: String) -> (local: String, domainPrefix: String)? {
        let text = input.lowercased()
        guard let at = text.firstIndex(of: "@"),
              "@" == String(text[at]) else { return nil }
        let local = String(text[..<at])
        let domain = String(text[text.index(after: at)...])
        guard !local.isEmpty, !local.contains(" "), !domain.contains(" ") else { return nil }
        return (local, domain)
    }
}

// MARK: - 本机个性化特征（Local-first，0600，不上网、不进事件日志）

public struct DurnInputPersonalization: Codable, Equatable {
    public var emailDomains: [String: Int] = [:]
    public var emails: [String: Int] = [:]
    public var localParts: [String: Int] = [:]
    public var commands: [String: Int] = [:]
    public var urls: [String: Int] = [:]
    public var updatedAt: String = ""

    public static let empty = DurnInputPersonalization()

    private static func isEmail(_ text: String) -> (local: String, domain: String)? {
        let parts = text.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let local = String(parts[0]).lowercased(), domain = String(parts[1]).lowercased()
        guard !local.isEmpty, domain.contains("."), domain.count >= 4,
              local.unicodeScalars.allSatisfy({ $0.value < 128 && !" \t\n".unicodeScalars.contains($0) }),
              domain.unicodeScalars.allSatisfy({ $0.value < 128 }) else { return nil }
        return (local, domain)
    }

    /// 只有用户真正上屏过的文本才计入特征；返回是否产生了新特征。
    public mutating func record(_ rawText: String) -> Bool {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 256, ScriptNormalizer.isASCII(text) else { return false }
        var changed = false
        if let email = Self.isEmail(text), !text.contains(" ") {
            changed = true
            emails[text.lowercased(), default: 0] += 1
            emailDomains[email.domain, default: 0] += 1
            localParts[email.local, default: 0] += 1
        } else if text.hasPrefix("http://") || text.hasPrefix("https://") || text.hasPrefix("www.") {
            let host = text.replacingOccurrences(of: "https://", with: "")
                .replacingOccurrences(of: "http://", with: "")
                .split(separator: "/").first.map(String.init) ?? text
            if !host.isEmpty { urls[host.lowercased(), default: 0] += 1; changed = true }
        } else if text.contains(" ") {
            let root = text.split(separator: " ").first.map(String.init)?.lowercased() ?? ""
            if DurnTextAssistPolicy.commandRoots.contains(root) {
                commands[text, default: 0] += 1; changed = true
            }
        }
        if changed { updatedAt = ISO8601DateFormatter().string(from: Date()) }
        return changed
    }
}

public enum DurnInputPersonalizationStore {
    /// 进程内快照：上屏路径每次都要读这份特征，但文件内容只在命中
    /// 邮箱 / 网址 / 命令时才会变化。缓存后普通中文上屏不再产生任何磁盘读。
    private static let cacheLock = NSLock()
    private static var cache: [String: DurnInputPersonalization] = [:]

    public static func path(root: String? = nil) -> String {
        let base = root ?? DurnTextAssistEnvironment.isolatedRoot
            ?? ("~/Library/Application Support/Durn" as NSString).expandingTildeInPath
        return base + "/text-assist-personalization.json"
    }

    public static func load(root: String? = nil) -> DurnInputPersonalization {
        let key = path(root: root)
        cacheLock.lock()
        if let cached = cache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        let url = URL(fileURLWithPath: key)
        let value: DurnInputPersonalization
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(DurnInputPersonalization.self, from: data) {
            value = decoded
        } else {
            value = .empty
        }
        cacheLock.lock()
        cache[key] = value
        cacheLock.unlock()
        return value
    }

    @discardableResult
    public static func save(_ value: DurnInputPersonalization, root: String? = nil) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let key = path(root: root)
        let url = URL(fileURLWithPath: key)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            cacheLock.lock()
            cache[key] = value
            cacheLock.unlock()
            return true
        } catch { return false }
    }

    /// 返回更新后的特征；只有真实变化才写盘。
    @discardableResult
    public static func record(_ text: String, root: String? = nil) -> DurnInputPersonalization {
        var value = load(root: root)
        guard value.record(text) else { return value }
        _ = save(value, root: root)
        return value
    }

    public static func clear(root: String? = nil) {
        let key = path(root: root)
        try? FileManager.default.removeItem(atPath: key)
        cacheLock.lock()
        cache[key] = .empty
        cacheLock.unlock()
    }
}

// MARK: - 三源数据目录

public struct DurnCommandEntry: Equatable, Codable {
    public var command: String
    public var scene: String
    public var title: String
    public var source: String
    public var aliases: [String]
}

public struct DurnSiteEntry: Equatable, Codable {
    public var prefix: String
    public var url: String
    public var title: String
    public var scene: String
}

public struct DurnEmailDomainEntry: Equatable, Codable {
    public var domain: String
    public var title: String
    public var scene: String
    public var weight: Int
}

public enum DurnTextAssistResources {
    public static let commandFile = "command-completions"
    public static let siteFile = "url-sites"
    public static let domainFile = "email-domains"

    /// 打包 app 走 Bundle Resources；dev 二进制走 DURN_PROJECT_ROOT/assets/text-assist。
    /// 诊断可显式覆盖资源目录，用于验证「数据文件缺失时如实降级」。
    public static func url(for name: String) -> URL? {
        if let isolated = DurnTextAssistEnvironment.isolatedResources {
            let candidate = isolated + "/\(name).tsv"
            return FileManager.default.fileExists(atPath: candidate) ? URL(fileURLWithPath: candidate) : nil
        }
        if let bundled = Bundle.main.url(forResource: name, withExtension: "tsv") { return bundled }
        let env = ProcessInfo.processInfo.environment
        if let root = env["DURN_PROJECT_ROOT"] {
            let candidate = root + "/assets/text-assist/\(name).tsv"
            if FileManager.default.fileExists(atPath: candidate) { return URL(fileURLWithPath: candidate) }
        }
        // 开发二进制 / 单测进程不在 app bundle 内，且未必带 DURN_PROJECT_ROOT；
        // 脚本一律从项目根运行，用 cwd 兜底，避免「数据加载不到却假装功能可用」。
        let cwd = FileManager.default.currentDirectoryPath + "/assets/text-assist/\(name).tsv"
        if FileManager.default.fileExists(atPath: cwd) { return URL(fileURLWithPath: cwd) }
        return nil
    }

    /// 用户扩展：同名 TSV 放在 ~/Library/Application Support/Durn/text-assist/，
    /// 同名条目以用户文件为准，实现「不用重编译即可扩充自己的 base / Agus 清单」。
    public static func userURL(for name: String) -> URL? {
        let base = DurnTextAssistEnvironment.isolatedRoot
            ?? ("~/Library/Application Support/Durn" as NSString).expandingTildeInPath
        let candidate = base + "/text-assist/\(name).tsv"
        return FileManager.default.fileExists(atPath: candidate) ? URL(fileURLWithPath: candidate) : nil
    }

    public static func lines(for name: String) -> [String] {
        var result: [String] = []
        for url in [url(for: name), userURL(for: name)].compactMap({ $0 }) {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for raw in text.split(separator: "\n") {
                let line = String(raw).trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#") else { continue }
                result.append(line)
            }
        }
        return result
    }
}

public struct DurnTextAssistCatalog: Equatable {
    public var commands: [DurnCommandEntry] = []
    public var sites: [DurnSiteEntry] = []
    public var domains: [DurnEmailDomainEntry] = []

    public static func load() -> DurnTextAssistCatalog {
        var catalog = DurnTextAssistCatalog()
        var seenCommands = Set<String>()
        for line in DurnTextAssistResources.lines(for: DurnTextAssistResources.commandFile) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 4, !f[0].isEmpty else { continue }
            let aliases = f.count > 4 ? f[4].split(separator: ",").map { String($0).lowercased() } : []
            let entry = DurnCommandEntry(command: f[0], scene: f[1], title: f[2], source: f[3], aliases: aliases)
            // 用户扩展文件后写入，同名命令覆盖内置（去重保留最后一次）。
            catalog.commands.removeAll { $0.command == entry.command }
            seenCommands.insert(entry.command)
            catalog.commands.append(entry)
        }
        for line in DurnTextAssistResources.lines(for: DurnTextAssistResources.siteFile) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, !f[0].isEmpty else { continue }
            let entry = DurnSiteEntry(prefix: f[0].lowercased(), url: f[1], title: f[2],
                                      scene: f.count > 3 ? f[3] : "dev")
            catalog.sites.removeAll { $0.prefix == entry.prefix }
            catalog.sites.append(entry)
        }
        for line in DurnTextAssistResources.lines(for: DurnTextAssistResources.domainFile) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, !f[0].isEmpty else { continue }
            let entry = DurnEmailDomainEntry(domain: f[0].lowercased(), title: f[1], scene: f[2],
                                             weight: Int(f.count > 3 ? f[3] : "50") ?? 50)
            catalog.domains.removeAll { $0.domain == entry.domain }
            catalog.domains.append(entry)
        }
        _ = seenCommands
        return catalog
    }

    public var scenes: [String] {
        Array(Set(commands.map(\.scene))).sorted()
    }

    public func sourceCounts() -> [String: Int] {
        var result: [String: Int] = [:]
        for entry in commands { result[entry.source, default: 0] += 1 }
        return result
    }
}
