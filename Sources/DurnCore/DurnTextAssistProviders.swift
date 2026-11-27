import Foundation
import DurnProtocol

// MARK: - 三个真 Provider（各自独立匹配，由插件 providerIDs 统一闸门）

private struct Scored<T> {
    var entry: T
    var score: Double
    var strategy: MatchStrategy
    var personalWeight: Double
    var reason: String
}

private func clampScore(_ value: Double) -> Double { min(1.0, max(0.0, value)) }

private func personalBoost(_ count: Int) -> Double {
    min(1.0, 0.35 + 0.2 * Double(min(count, 4)))
}

/// 编程 / CLI / git / 运维指令补全。
/// 数据来源：base 内置工具箱 + base completions.rs 命令族 + Agus 内置 SRE 快捷指令
/// + agus-cli 命令族 + 行业最佳实践，见 assets/text-assist/command-completions.tsv。
public final class DurnCommandCompletionProvider: CandidateProvider {
    public let identifier = DurnTextAssistProviderIDs.command
    private let catalog: DurnTextAssistCatalog

    public init(catalog: DurnTextAssistCatalog = .load()) { self.catalog = catalog }

    public func match(_ request: MatchRequest) -> [Candidate] {
        let input = request.input.lowercased()
        guard input.count >= 2, ScriptNormalizer.isASCII(input) else { return [] }
        let personal = DurnInputPersonalizationStore.load()
        var scored: [Scored<DurnCommandEntry>] = []

        for entry in catalog.commands {
            let command = entry.command.lowercased()
            let compact = command.replacingOccurrences(of: " ", with: "")
            let aliasHit = entry.aliases.contains(input)
            let sceneHit = entry.scene.lowercased() == input || entry.source.lowercased() == input
            var strategy: MatchStrategy?
            var base: Double = 0
            var reason = ""

            if aliasHit {
                strategy = .abbreviation; base = 1.0; reason = "缩写码命中"
            } else if command == input {
                // 自补全没有产品价值：用户输入 `git` 再选一条 `git` 只是原地打转，
                // 还会把 base / Agus 的精选子命令挤出一页。前缀命中仍保留。
                continue
            } else if command.hasPrefix(input) {
                strategy = .prefix
                base = 0.86 + 0.12 * Double(input.count) / Double(max(command.count, 1))
                reason = "命令前缀"
            } else if compact.hasPrefix(input) {
                strategy = .prefix
                base = 0.80 + 0.10 * Double(input.count) / Double(max(compact.count, 1))
                reason = "去空格前缀"
            } else if sceneHit {
                strategy = .keyword; base = 0.70; reason = "场景 \(entry.scene)"
            } else if input.count >= 3, entry.title.lowercased().contains(input) {
                strategy = .keyword; base = 0.66; reason = "标题包含"
            }
            guard let strategy else { continue }
            let used = personal.commands[entry.command] ?? 0
            let boost = used > 0 ? personalBoost(used) : 0.5
            // 用户点名参考的 base / Agus 内置清单优先于行业泛化条目：
            // 输入 `git` 时要先看到 `git status -sb`，而不是一堆无关的短命令。
            let curatedBoost = (entry.source == "base" || entry.source == "agus") ? 0.08 : 0
            let score = clampScore(base + curatedBoost + (used > 0 ? 0.06 * Double(min(used, 3)) : 0))
            scored.append(Scored(entry: entry, score: score, strategy: strategy,
                                 personalWeight: boost, reason: reason))
        }

        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.personalWeight != $1.personalWeight { return $0.personalWeight > $1.personalWeight }
            return $0.entry.command.count < $1.entry.command.count
        }
        return Array(scored.prefix(12)).map { item in
            makeCandidate(request: request, text: item.entry.command,
                          title: item.entry.title,
                          description: "\(item.reason) · 场景 \(item.entry.scene) · 来源 \(item.entry.source)",
                          source: "durn.textassist.command",
                          tags: ["text-assist", item.entry.scene, item.entry.source],
                          strategy: item.strategy, score: item.score,
                          personalWeight: item.personalWeight, priority: 99)
        }
    }
}

/// 网址补全：浏览器地址栏上下文加权；未授权 AX 时按输入形态自识别，如实降级。
public final class DurnURLCompletionProvider: CandidateProvider {
    public let identifier = DurnTextAssistProviderIDs.url
    private let catalog: DurnTextAssistCatalog

    public init(catalog: DurnTextAssistCatalog = .load()) { self.catalog = catalog }

    public func match(_ request: MatchRequest) -> [Candidate] {
        let input = request.input.lowercased()
        guard input.count >= 2, ScriptNormalizer.isASCII(input) else { return [] }
        let host = DurnTextAssistEnvironment.hostContext
        let context = DurnTextAssistPolicy.classify(composition: input, host: host)
        // 明确的 URL 形态 / 地址栏上下文 / 已知站点前缀三者之一才召回，
        // 避免普通英文单词被网址候选淹没。
        let looksLikeURL = context == .url || input.hasPrefix("www.") || input.contains("://")
        let personal = DurnInputPersonalizationStore.load()
        var scored: [Scored<DurnSiteEntry>] = []
        for entry in catalog.sites {
            let key = entry.prefix.lowercased()
            let hostPart = entry.url.lowercased()
                .replacingOccurrences(of: "https://", with: "")
                .replacingOccurrences(of: "http://", with: "")
            var strategy: MatchStrategy?
            var base: Double = 0
            if key == input || hostPart == input { strategy = .exact; base = 1.0 }
            else if key.hasPrefix(input) || hostPart.hasPrefix(input) {
                strategy = .prefix
                base = 0.84 + 0.12 * Double(input.count) / Double(max(key.count, 1))
            } else if looksLikeURL, key.contains(input), input.count >= 3 {
                strategy = .keyword; base = 0.68
            }
            guard let strategy else { continue }
            let used = personal.urls[hostPart.split(separator: "/").first.map(String.init) ?? ""] ?? 0
            var score = base + (host.isAddressBar ? 0.05 : 0) + (host.isBrowser ? 0.02 : 0)
            if used > 0 { score += 0.06 * Double(min(used, 3)) }
            scored.append(Scored(entry: entry, score: clampScore(score), strategy: strategy,
                                 personalWeight: used > 0 ? personalBoost(used) : 0.5,
                                 reason: host.isAddressBar ? "地址栏加权" : (host.isBrowser ? "浏览器加权" : "网址前缀")))
        }
        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.entry.prefix.count < $1.entry.prefix.count
        }
        return Array(scored.prefix(9)).map { item in
            makeCandidate(request: request, text: item.entry.url, title: item.entry.title,
                          description: "\(item.reason) · 场景 \(item.entry.scene)",
                          source: "durn.textassist.url",
                          tags: ["text-assist", "url", item.entry.scene],
                          strategy: item.strategy, score: item.score,
                          personalWeight: item.personalWeight,
                          priority: host.isAddressBar ? 99 : 93)
        }
    }
}

/// 邮箱补全：local@ 之后按域名前缀给常见后缀；用户上屏过的域名/完整邮箱优先。
public final class DurnEmailCompletionProvider: CandidateProvider {
    public let identifier = DurnTextAssistProviderIDs.email
    private let catalog: DurnTextAssistCatalog

    public init(catalog: DurnTextAssistCatalog = .load()) { self.catalog = catalog }

    public func match(_ request: MatchRequest) -> [Candidate] {
        guard let parts = DurnTextAssistPolicy.emailParts(request.input) else { return [] }
        let personal = DurnInputPersonalizationStore.load()
        let local = parts.local
        let prefix = parts.domainPrefix
        var domains = catalog.domains
        // 用户上屏过的域名即使不在内置表也要能补全（真实个性化扩展）。
        for (domain, _) in personal.emailDomains where !domains.contains(where: { $0.domain == domain }) {
            domains.append(DurnEmailDomainEntry(domain: domain, title: "我常用的域名",
                                                scene: "personal", weight: 60))
        }
        var scored: [Scored<DurnEmailDomainEntry>] = []
        for entry in domains {
            let domain = entry.domain
            guard prefix.isEmpty || domain.hasPrefix(prefix) else { continue }
            let full = "\(local)@\(domain)"
            let exactEmail = personal.emails[full] ?? 0
            let domainUsed = personal.emailDomains[domain] ?? 0
            let localUsed = personal.localParts[local] ?? 0
            var base = 0.62 + 0.18 * Double(min(entry.weight, 100)) / 100.0
            if !prefix.isEmpty {
                base += 0.14 * Double(prefix.count) / Double(max(domain.count, 1))
            }
            if exactEmail > 0 { base += 0.25 }
            if domainUsed > 0 { base += 0.10 * Double(min(domainUsed, 3)) }
            if localUsed > 0, domainUsed > 0 { base += 0.05 }
            let strategy: MatchStrategy = exactEmail > 0 ? .exact : (prefix.isEmpty ? .keyword : .prefix)
            scored.append(Scored(entry: entry, score: clampScore(base), strategy: strategy,
                                 personalWeight: (exactEmail > 0 || domainUsed > 0)
                                    ? personalBoost(max(exactEmail, domainUsed)) : 0.5,
                                 reason: exactEmail > 0 ? "我输入过的完整邮箱"
                                    : (domainUsed > 0 ? "我输入过的域名" : "常见邮箱后缀")))
        }
        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.personalWeight != $1.personalWeight { return $0.personalWeight > $1.personalWeight }
            return $0.entry.domain < $1.entry.domain
        }
        return Array(scored.prefix(9)).map { item in
            let text = "\(local)@\(item.entry.domain)"
            return makeCandidate(request: request, text: text, title: text,
                          description: "\(item.reason) · \(item.entry.title)",
                          source: "durn.textassist.email",
                          tags: ["text-assist", "email", item.entry.scene],
                          strategy: item.strategy, score: item.score,
                          personalWeight: item.personalWeight, priority: 99)
        }
    }
}

// MARK: - Candidate 构造（单一真源：primary 就是完整上屏文本）

private func makeCandidate(request: MatchRequest, text: String, title: String,
                           description: String, source: String, tags: [String],
                           strategy: MatchStrategy, score: Double,
                           personalWeight: Double, priority: Int) -> Candidate {
    Candidate(
        candidateID: "cand_textassist_\(source)_\(text.hashValue & 0x7fffffff)",
        sessionID: request.sessionID,
        type: source == "durn.textassist.command" ? .command : .text,
        subtype: tags.dropFirst().first,
        content: CandidateContent(primary: text, secondary: title, raw: request.input),
        metadata: CandidateMetadata(title: title, description: description,
                                    source: source, tags: tags, languages: ["en-US"]),
        match: CandidateMatch(strategy: strategy, trigger: request.input,
                              score: score, confidence: strategy == .exact ? "high" : "medium",
                              matchedTerms: [request.input]),
        actions: [.insertTextDefault,
                  CandidateAction(actionID: "copy", label: "复制", kind: .copyText)],
        permissions: CandidatePermissions(networkRequired: false, requiresUserConfirmation: false),
        ranking: CandidateRanking(priority: priority, personalWeight: personalWeight, usageWeight: 0)
    )
}
