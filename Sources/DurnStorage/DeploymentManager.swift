import Foundation
import Darwin

public struct DurnPaths {
    public let root: String

    public init(root: String) {
        self.root = root
    }

    public static func applicationSupport() -> DurnPaths {
        let base = ("~/Library/Application Support/Durn" as NSString).expandingTildeInPath
        return DurnPaths(root: base)
    }

    public var databaseDirectory: String { root + "/database" }
    public var activeDatabasePath: String { databaseDirectory + "/durn.sqlite" }
    public var indexesDirectory: String { databaseDirectory + "/indexes" }
    public var stagingDirectory: String { root + "/deployments/staging" }
    public var backupsDirectory: String { root + "/deployments/backups" }
    public var dictionariesDirectory: String { root + "/dictionaries" }
    public var promptsDirectory: String { root + "/prompts" }
    public var exportsDirectory: String { root + "/exports" }
    public var logsDirectory: String { root + "/logs" }
    public var runDirectory: String { root + "/run" }

    public func createDirectories() throws {
        let directories = [
            databaseDirectory, indexesDirectory, stagingDirectory, backupsDirectory,
            dictionariesDirectory, promptsDirectory, exportsDirectory, logsDirectory, runDirectory
        ]
        for directory in directories {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        }
    }
}

public struct StagedDeployment: Codable, Equatable {
    public var versionID: String
    public var kind: ImportKind
    public var stagedPath: String
    public var importedCount: Int
    public var duplicates: Int
    public var totalRows: Int
}

public struct DeploymentStatus: Codable, Equatable {
    public var activeDatabasePath: String
    public var dictionaryCount: Int
    public var phraseCount: Int
    public var promptCount: Int
    public var indexCount: Int
    public var deployments: [DeploymentVersion]
    public var backups: [String]
}

public enum DeploymentError: Error, CustomStringConvertible {
    case stagingFailed(String)
    case stagedNotFound(String)
    case activationFailed(String)
    case noBackupAvailable
    case verificationFailed(String)

    public var description: String {
        switch self {
        case .stagingFailed(let message): return "staging failed: \(message)"
        case .stagedNotFound(let version): return "staged version not found: \(version)"
        case .activationFailed(let message): return "activation failed: \(message)"
        case .noBackupAvailable: return "no backup available for rollback"
        case .verificationFailed(let message): return "deployment verification failed: \(message)"
        }
    }
}

/// 事务式数据部署：
/// Import → Validate → Normalize → Deduplicate → Build Index → Test → Stage → Activate → Backup。
/// 任何一步失败都不允许触碰当前 active 数据库。
public final class DeploymentManager {
    public let paths: DurnPaths
    public private(set) var database: DurnDatabase

    public init(paths: DurnPaths) throws {
        self.paths = paths
        try paths.createDirectories()
        self.database = try DurnDatabase(path: paths.activeDatabasePath)
        try SchemaMigrator.migrate(database)
    }

    public func close() {
        database.close()
    }

    // MARK: - Stage

    public func stageImport(fileURL: URL, kind: ImportKind, format: ImportFormat) throws -> StagedDeployment {
        let bundle = try ImportParser.parse(fileURL: fileURL, kind: kind, format: format)
        return try stage(bundle: bundle)
    }

    public func stage(bundle: ImportedBundle) throws -> StagedDeployment {
        let versionID = "deploy_" + DurnClock.fileStamp()
        let stagedPath = paths.stagingDirectory + "/\(versionID).sqlite"

        do {
            try database.snapshot(to: stagedPath)
            let stagedDB = try DurnDatabase(path: stagedPath)
            defer { stagedDB.close() }
            try SchemaMigrator.migrate(stagedDB)

            let dictionaryRepo = DictionaryRepository(database: stagedDB)
            let phraseRepo = PhraseRepository(database: stagedDB)
            let promptRepo = PromptRepository(database: stagedDB)
            let index = SearchIndex(database: stagedDB)

            try stagedDB.transaction {
                for entry in bundle.dictionary {
                    try dictionaryRepo.upsert(entry)
                    try index.upsert(kind: .dictionary, docID: entry.id, title: entry.word, body: entry.word + " " + entry.reading)
                }
                for entry in bundle.phrases {
                    try phraseRepo.upsert(entry)
                    try index.upsert(kind: .phrase, docID: entry.id, title: entry.title, body: entry.title + " " + entry.content)
                }
                for entry in bundle.prompts {
                    try promptRepo.upsert(entry)
                    try index.upsert(kind: .prompt, docID: entry.id, title: entry.name, body: entry.name + " " + entry.triggerTerms.joined(separator: " "))
                }
                let record = DeploymentVersion(kind: bundle.kind.rawValue, status: "staged", recordCount: bundle.recordCount)
                try Self.insertDeploymentRecord(record, into: stagedDB)
            }

            try stagedDB.integrityCheck()
            let counts = try Self.verifyCounts(database: stagedDB)
            let expectedMinimum = bundle.recordCount
            guard counts.dictionary + counts.phrases + counts.prompts >= expectedMinimum else {
                throw DeploymentError.verificationFailed("staged record count \(counts.dictionary + counts.phrases + counts.prompts) < imported \(expectedMinimum)")
            }

            return StagedDeployment(
                versionID: versionID,
                kind: bundle.kind,
                stagedPath: stagedPath,
                importedCount: bundle.recordCount,
                duplicates: bundle.duplicates,
                totalRows: bundle.totalRows
            )
        } catch {
            if FileManager.default.fileExists(atPath: stagedPath) {
                try? FileManager.default.removeItem(atPath: stagedPath)
            }
            if let known = error as? DeploymentError { throw known }
            throw DeploymentError.stagingFailed(error.localizedDescription)
        }
    }

    // MARK: - Activate

    public func activate(versionID: String) throws -> DeploymentVersion {
        let stagedPath = paths.stagingDirectory + "/\(versionID).sqlite"
        guard FileManager.default.fileExists(atPath: stagedPath) else {
            throw DeploymentError.stagedNotFound(versionID)
        }

        do {
            let stagedDB = try DurnDatabase(path: stagedPath, mode: .readWrite)
            try stagedDB.integrityCheck()
            stagedDB.close()
        } catch {
            throw DeploymentError.verificationFailed(error.localizedDescription)
        }

        let backupPath = paths.backupsDirectory + "/" + DurnClock.fileStamp() + "-pre-" + versionID + ".sqlite"
        var swapped = false
        do {
            try database.execute("PRAGMA wal_checkpoint(TRUNCATE);")
            try database.snapshot(to: backupPath)
            database.close()

            // 同一文件系统内 rename 是原子替换。
            let result = rename(stagedPath, paths.activeDatabasePath)
            guard result == 0 else {
                let message = String(cString: strerror(errno))
                try restore(from: backupPath)
                throw DeploymentError.activationFailed("rename failed: \(message)")
            }
            swapped = true

            database = try DurnDatabase(path: paths.activeDatabasePath)
            try SchemaMigrator.migrate(database)
            try database.integrityCheck()
            try Self.markActivated(versionID, database: database)
            let record = try Self.deploymentRecord(versionID, database: database)
            return record ?? DeploymentVersion(id: versionID, kind: "unknown", status: "active", recordCount: 0)
        } catch {
            if swapped {
                database.close()
                try? restore(from: backupPath)
            }
            if let known = error as? DeploymentError { throw known }
            throw DeploymentError.activationFailed(error.localizedDescription)
        }
    }

    public func importAndActivate(fileURL: URL, kind: ImportKind, format: ImportFormat) throws -> DeploymentVersion {
        let staged = try stageImport(fileURL: fileURL, kind: kind, format: format)
        return try activate(versionID: staged.versionID)
    }

    // MARK: - Rollback

    public func latestBackupPath() -> String? {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: paths.backupsDirectory) else {
            return nil
        }
        // 排除回滚/恢复前生成的安全备份，否则会"回滚到刚回滚后的状态"。
        let backups = files
            .filter { $0.hasSuffix(".sqlite") }
            .filter { !$0.contains("-pre-rollback") && !$0.contains("-pre-restore") }
            .sorted()
        guard let latest = backups.last else { return nil }
        return paths.backupsDirectory + "/" + latest
    }

    public func rollback() throws -> DeploymentVersion {
        guard let backupPath = latestBackupPath() else {
            throw DeploymentError.noBackupAvailable
        }
        let rollbackID = "rollback_" + DurnClock.fileStamp()
        let tempPath = paths.stagingDirectory + "/\(rollbackID).sqlite"

        do {
            try FileManager.default.copyItem(atPath: backupPath, toPath: tempPath)
            let candidate = try DurnDatabase(path: tempPath)
            try candidate.integrityCheck()
            candidate.close()
        } catch {
            try? FileManager.default.removeItem(atPath: tempPath)
            throw DeploymentError.verificationFailed("backup unusable: \(error.localizedDescription)")
        }

        do {
            let safetyBackup = paths.backupsDirectory + "/" + DurnClock.fileStamp() + "-pre-rollback.sqlite"
            try database.execute("PRAGMA wal_checkpoint(TRUNCATE);")
            try database.snapshot(to: safetyBackup)
            database.close()

            let result = rename(tempPath, paths.activeDatabasePath)
            guard result == 0 else {
                try restore(from: safetyBackup)
                throw DeploymentError.activationFailed("rollback rename failed")
            }
            database = try DurnDatabase(path: paths.activeDatabasePath)
            try SchemaMigrator.migrate(database)
            try database.integrityCheck()

            let record = DeploymentVersion(
                id: rollbackID,
                kind: "rollback",
                status: "active",
                recordCount: try Self.totalRecords(database: database),
                note: "restored from \((backupPath as NSString).lastPathComponent)"
            )
            try Self.insertDeploymentRecord(record, into: database)
            return record
        } catch {
            if let known = error as? DeploymentError { throw known }
            throw DeploymentError.activationFailed("rollback failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Status

    public func status() throws -> DeploymentStatus {
        let counts = try Self.verifyCounts(database: database)
        let deployments = try Self.deploymentRecords(database: database)
        let backups = ((try? FileManager.default.contentsOfDirectory(atPath: paths.backupsDirectory)) ?? []).sorted()
        return DeploymentStatus(
            activeDatabasePath: paths.activeDatabasePath,
            dictionaryCount: counts.dictionary,
            phraseCount: counts.phrases,
            promptCount: counts.prompts,
            indexCount: counts.index,
            deployments: deployments,
            backups: backups
        )
    }

    // MARK: - Helpers

    private func restore(from backupPath: String) throws {
        let restoreTemp = paths.stagingDirectory + "/restore-" + DurnClock.fileStamp() + ".sqlite"
        try? FileManager.default.removeItem(atPath: restoreTemp)
        try FileManager.default.copyItem(atPath: backupPath, toPath: restoreTemp)
        let result = rename(restoreTemp, paths.activeDatabasePath)
        guard result == 0 else {
            throw DeploymentError.activationFailed("restore from backup failed")
        }
        if !database.isOpen {
            database = try DurnDatabase(path: paths.activeDatabasePath)
        }
    }

    private struct Counts {
        var dictionary: Int
        var phrases: Int
        var prompts: Int
        var index: Int
    }

    private static func verifyCounts(database: DurnDatabase) throws -> Counts {
        Counts(
            dictionary: try DictionaryRepository(database: database).count(),
            phrases: try PhraseRepository(database: database).count(),
            prompts: try PromptRepository(database: database).count(),
            index: try SearchIndex(database: database).count()
        )
    }

    private static func totalRecords(database: DurnDatabase) throws -> Int {
        let counts = try verifyCounts(database: database)
        return counts.dictionary + counts.phrases + counts.prompts
    }

    private static func insertDeploymentRecord(_ record: DeploymentVersion, into database: DurnDatabase) throws {
        let statement = try database.statement("""
        INSERT OR REPLACE INTO deployment_versions(id, kind, status, record_count, created_at, activated_at, note)
        VALUES (?, ?, ?, ?, ?, ?, ?);
        """)
        statement.bind(1, record.id)
        statement.bind(2, record.kind)
        statement.bind(3, record.status)
        statement.bind(4, record.recordCount)
        statement.bind(5, record.createdAt)
        statement.bind(6, record.activatedAt)
        statement.bind(7, record.note)
        _ = try statement.step()
    }

    private static func markActivated(_ versionID: String, database: DurnDatabase) throws {
        let statement = try database.statement("""
        UPDATE deployment_versions SET status = 'active', activated_at = ? WHERE id = ?;
        """)
        statement.bind(1, DurnClock.now())
        statement.bind(2, versionID)
        _ = try statement.step()
    }

    private static func deploymentRecord(_ versionID: String, database: DurnDatabase) throws -> DeploymentVersion? {
        try deploymentRecords(database: database).first { $0.id == versionID }
    }

    private static func deploymentRecords(database: DurnDatabase) throws -> [DeploymentVersion] {
        let statement = try database.statement("""
        SELECT id, kind, status, record_count, created_at, activated_at, note
        FROM deployment_versions ORDER BY created_at DESC LIMIT 50;
        """)
        var records: [DeploymentVersion] = []
        while try statement.step() {
            records.append(DeploymentVersion(
                id: statement.text(0) ?? "",
                kind: statement.text(1) ?? "",
                status: statement.text(2) ?? "",
                recordCount: statement.int(3),
                createdAt: statement.text(4) ?? "",
                activatedAt: statement.text(5),
                note: statement.text(6)
            ))
        }
        return records
    }
}
