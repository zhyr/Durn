import Foundation
import DurnCore
import DurnEngines
import DurnProtocol
import DurnSession
import DurnStorage

public final class StorageErrorLog {
    private let lock = NSLock()
    private var values: [String] = []

    public init() {}

    public var messages: [String] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    public func record(_ message: String) {
        lock.lock()
        if values.count > 200 {
            values.removeFirst(50)
        }
        values.append(message)
        lock.unlock()
        FileHandle.standardError.write(("[durn] " + message + "\n").data(using: .utf8) ?? Data())
    }
}

/// 组合根：把 SQLite 数据层接入统一的 Candidate 链路。
/// Input Service、Core Service 与 Replay CLI 共享同一组合方式，避免多套接线逻辑。
public final class DurnRuntime {
    /// 进程内唯一默认 runtime：IMK 会为每个输入客户端创建 Controller，
    /// 但 SQLite 连接 / 迁移 / Provider 组装没有必要每个客户端重做一次。
    private static let sharedLock = NSLock()
    private static var sharedStorage: DurnRuntime?
    private static var sharedPathsOverride: DurnPaths?

    /// 单测/诊断用：切换共享实例的数据目录；传 nil 恢复默认目录。
    public static func configureSharedForDiagnostics(paths: DurnPaths?) {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        sharedPathsOverride = paths
        sharedStorage = nil
    }

    /// 默认数据目录的进程内共享实例；首次访问时创建，失败返回 nil。
    public static var shared: DurnRuntime? {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let sharedStorage { return sharedStorage }
        let created = try? DurnRuntime(paths: sharedPathsOverride ?? .applicationSupport())
        sharedStorage = created
        return created
    }

    /// 数据导入 / 迁移后重建共享实例；旧 Controller 可继续使用旧句柄直至重启。
    @discardableResult
    public static func reloadShared() -> DurnRuntime? {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        let created = try? DurnRuntime(paths: sharedPathsOverride ?? .applicationSupport())
        sharedStorage = created
        return created
    }

    public let paths: DurnPaths
    public let database: DurnDatabase
    public let dictionaryRepository: DictionaryRepository
    public let phraseRepository: PhraseRepository
    public let promptRepository: PromptRepository
    public let searchIndex: SearchIndex
    public let preferences: PreferenceRepository
    public let feedback: FeedbackRepository
    public let aiCorpus: AICorpusRepository
    public let candidateKnowledge: CandidateKnowledgeRepository
    public let knowledgeProvider: CandidateKnowledgeProvider
    public let candidateManager: CandidateManager
    public let errorLog: StorageErrorLog

    public var storageErrors: [String] { errorLog.messages }

    public init(paths: DurnPaths = .applicationSupport()) throws {
        self.paths = paths
        try paths.createDirectories()
        self.database = try DurnDatabase(path: paths.activeDatabasePath)
        try SchemaMigrator.migrate(database)
        self.dictionaryRepository = DictionaryRepository(database: database)
        self.phraseRepository = PhraseRepository(database: database)
        self.promptRepository = PromptRepository(database: database)
        self.searchIndex = SearchIndex(database: database)
        self.preferences = PreferenceRepository(database: database)
        self.feedback = FeedbackRepository(database: database)
        self.aiCorpus = AICorpusRepository(database: database)
        self.candidateKnowledge = CandidateKnowledgeRepository(database: database)

        let log = StorageErrorLog()
        self.errorLog = log
        let dictionaryProvider = DictionaryCandidateProvider(
            lookup: DictionaryStorageLookup(repository: dictionaryRepository, onError: { log.record($0) })
        )
        let phraseProvider = PhraseCandidateProvider(
            lookup: PhraseStorageLookup(repository: phraseRepository, onError: { log.record($0) })
        )
        let promptProvider = PromptCandidateProvider(
            matcher: IntentMatcher(lookup: PromptStorageLookup(repository: promptRepository, onError: { log.record($0) }))
        )
        // AI 候选语料：低优先级叠加层（extended），默认开启，可被 enabledProviderIDs 关闭。
        // 放在个人词库 / 短语 / Prompt 之后、文本辅助之前，保证同 primary 去重时
        // 原生与个人召回先到先得，AI 不会挤掉既有候选。
        let aiCorpusProvider = AICorpusCandidateProvider(
            lookup: AICorpusStorageLookup(repository: aiCorpus)
        )
        self.knowledgeProvider = CandidateKnowledgeProvider(
            lookup: CandidateKnowledgeStorageLookup(repository: candidateKnowledge)
        )
        // K-038：编程优化插件的三个真实 Provider。插件开关通过
        // SessionConfiguration.enabledProviderIDs 控制它们是否参与召回，
        // 注册表本身不持有插件状态，避免两套配置真源。
        let textAssistCatalog = DurnTextAssistCatalog.load()
        self.candidateManager = CandidateManager(providers: [
            dictionaryProvider, phraseProvider, promptProvider,
            aiCorpusProvider,
            knowledgeProvider,
            DurnCommandCompletionProvider(catalog: textAssistCatalog),
            DurnURLCompletionProvider(catalog: textAssistCatalog),
            DurnEmailCompletionProvider(catalog: textAssistCatalog),
            // 五笔一级简码：默认启用，仅在单键输入时补一条候选。
            DurnWubiSingleKeyProvider()
        ])
    }

    public func makeSession(mode: InputMode = .chinese, sessionID: String = "session_" + UUID().uuidString) -> InputSession {
        InputSession(
            configuration: SessionConfiguration(sessionID: sessionID, mode: mode),
            chineseEngine: PinyinEngine(),
            // 与生产控制器保持一致：回放必须使用同一份英文释义词表 + 词频，
            // 否则离线回放与真实输入的首选排序会出现偏差（例如 hel → hello / help）。
            englishEngine: EnglishEngine(
                lexicon: EnglishGlossary.sharedEnglishLexicon,
                frequency: EnglishGlossary.sharedEnglishFrequency
            ),
            candidateManager: candidateManager
        )
    }

    public func query(_ request: MatchRequest, limit: Int = 20) -> CandidateResult {
        candidateManager.query(request, limit: limit)
    }

    public func close() {
        database.close()
    }
}
