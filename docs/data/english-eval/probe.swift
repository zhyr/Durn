import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnSession

// 只用于本次英文输入能力实测：直接复用生产 EnglishEngine 与 InputSession，
// 不引入任何估算或桩数据。所有输出为 JSON Lines，便于脚本统计。

final class StubChineseEngine: InputEngine {
    let identifier = "probe.stub.chinese"
    var isAvailable: Bool { true }
    var statusMessage: String { "probe stub" }
    func candidates(for request: MatchRequest, limit: Int) -> [Candidate] { [] }
}

struct ProbeResult: Codable {
    var word: String
    var candidates: [String]
    var top1: String?
    var committed: String?
    var keyMs: [Double]?
    var commitMs: Double?
    var steps: [ProbeStep]?
}

struct ProbeStep: Codable {
    var key: String
    var composition: String
    var candidates: [String]
    var committed: String?
}

let lexicon = EnglishGlossary.sharedEnglishLexicon
let frequency = EnglishGlossary.sharedEnglishFrequency
let canonical = EnglishGlossary.sharedEnglishCanonical
let engine = EnglishEngine(lexicon: lexicon, frequency: frequency, canonical: canonical)

// 仅用于验证“把词频表里已有的完整输入也视为词典词”这一修复假设：
// 复制一份 lexicon，把 10 万 Google 词补进去，其余逻辑完全复用生产实现。
var exactLexicon = lexicon
for key in frequency.keys where exactLexicon[key] == nil {
    exactLexicon[key] = key
}
let exactEngine = EnglishEngine(lexicon: exactLexicon, frequency: frequency, canonical: canonical)
let encoder = JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes]

func emit(_ value: ProbeResult) {
    if let data = try? encoder.encode(value), let line = String(data: data, encoding: .utf8) {
        print(line)
    }
}

func readLines(_ path: String) -> [String] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func ms(_ from: UInt64) -> Double { Double(now() - from) / 1_000_000 }

let args = CommandLine.arguments
let mode = args.count > 1 ? args[1] : "counts"

func baseConfiguration() -> SessionConfiguration {
    var config = SessionConfiguration(sessionID: "probe", mode: .english)
    config.spacePolicy = .selectedCandidate
    config.englishAutoSpace = true
    config.textAssistEnabled = false
    config.predictiveEnglishInputEnabled = false
    config.predictiveInputEnabled = false
    config.relatedCandidatesEnabled = false
    return config
}

let banURL = URL(fileURLWithPath: NSTemporaryDirectory() + "/durn-en-probe-bans-\(UUID().uuidString).json")

func runSession(word: String, collectSteps: Bool = false, useEngine: EnglishEngine? = nil) -> ProbeResult {
    let session = InputSession(
        configuration: baseConfiguration(),
        chineseEngine: StubChineseEngine(),
        englishEngine: useEngine ?? engine,
        candidateBans: CandidateBanStore(url: banURL))
    var keyMs: [Double] = []
    var steps: [ProbeStep] = []
    var lastCandidates: [String] = []
    for character in word {
        let key = character == " " ? "space" : String(character)
        let start = now()
        let output = session.handle(KeyInput(key: key))
        keyMs.append(ms(start))
        lastCandidates = output.candidates.map { $0.content.primary }
        if collectSteps {
            steps.append(ProbeStep(key: key, composition: output.composition,
                                   candidates: lastCandidates, committed: output.committedText))
        }
    }
    let start = now()
    let committedOutput = session.handle(KeyInput(key: "space"))
    let commitMs = ms(start)
    if collectSteps {
        steps.append(ProbeStep(key: "space", composition: committedOutput.composition,
                               candidates: committedOutput.candidates.map { $0.content.primary },
                               committed: committedOutput.committedText))
    }
    return ProbeResult(word: word, candidates: lastCandidates, top1: lastCandidates.first,
                       committed: committedOutput.committedText, keyMs: keyMs,
                       commitMs: commitMs, steps: collectSteps ? steps : nil)
}

switch mode {
case "counts":
    print("lexicon=\(lexicon.count)")
    print("frequency=\(frequency.count)")
    print("canonical=\(canonical.count)")
    print("extra=\(EnglishGlossary.englishExtraEntries.count)")
    print("defaultWords=\(EnglishEngine.defaultWords.count)")
    print("vocabularyKeys=\(Set(lexicon.keys).union(frequency.keys).count)")

case "eng":
    guard args.count > 2 else { exit(2) }
    for word in readLines(args[2]) {
        let candidates = engine.candidates(
            for: MatchRequest(sessionID: "probe", input: word, mode: .english), limit: 9
        ).map { $0.content.primary }
        emit(ProbeResult(word: word, candidates: candidates, top1: candidates.first,
                         committed: nil, keyMs: nil, commitMs: nil, steps: nil))
    }

case "session":
    guard args.count > 2 else { exit(2) }
    var limit = Int.max
    if let index = args.firstIndex(of: "--limit"), index + 1 < args.count {
        limit = Int(args[index + 1]) ?? Int.max
    }
    var count = 0
    for word in readLines(args[2]) {
        if count >= limit { break }
        emit(runSession(word: word))
        count += 1
    }

case "session-exact":
    guard args.count > 2 else { exit(2) }
    for word in readLines(args[2]) {
        emit(runSession(word: word, useEngine: exactEngine))
    }

case "phrase":
    let text = args.count > 2 ? args[2] : ""
    let result = runSession(word: text, collectSteps: true)
    emit(result)

case "query":
    guard args.count > 2 else { exit(2) }
    let candidates = engine.candidates(
        for: MatchRequest(sessionID: "probe", input: args[2], mode: .english), limit: 12
    )
    for candidate in candidates {
        print("\(candidate.content.primary)\t\(candidate.match.strategy.rawValue)\t\(candidate.metadata.source)")
    }

case "lexcheck":
    guard args.count > 2 else { exit(2) }
    for word in readLines(args[2]) {
        print("\(word)\t\(lexicon[word] != nil ? 1 : 0)")
    }

case "latency":
    guard args.count > 3 else { exit(2) }
    let word = args[2]
    let iterations = Int(args[3]) ?? 200
    var perKey: [Double] = []
    var commits: [Double] = []
    // 预热
    for _ in 0..<min(50, iterations) { _ = runSession(word: word) }
    for _ in 0..<iterations {
        let result = runSession(word: word)
        perKey.append(contentsOf: result.keyMs ?? [])
        if let commit = result.commitMs { commits.append(commit) }
    }
    func stats(_ values: [Double]) -> String {
        let sorted = values.sorted()
        func p(_ f: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            let i = Int((Double(sorted.count - 1) * f).rounded(.up))
            return sorted[min(max(i, 0), sorted.count - 1)]
        }
        let avg = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
        return String(format: "n=%d p50=%.3f p90=%.3f p95=%.3f p99=%.3f max=%.3f avg=%.3f",
                      sorted.count, p(0.5), p(0.9), p(0.95), p(0.99), sorted.last ?? 0, avg)
    }
    print("per_key \(stats(perKey))")
    print("commit \(stats(commits))")

default:
    print("usage: probe counts|eng <file>|session <file> [--limit n]|phrase <text>|query <text>|latency <word> <n>")
}
