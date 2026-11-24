import Foundation
import DurnStorage

private func deploymentBundle(id: String, word: String, reading: String) -> ImportedBundle {
    ImportedBundle(
        kind: .dictionary,
        dictionary: [DictionaryEntry(id: id, word: word, reading: reading)],
        phrases: [],
        prompts: [],
        totalRows: 1,
        duplicates: 0,
        rejected: []
    )
}

private func makeIntegrationRoot(_ label: String) -> String {
    let path = NSTemporaryDirectory() + "/durn-int-" + label + "-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

let deploymentIntegrationSuite = TestSuite(name: "Integration.Deployment", cases: [
    TestCase(name: "stage_activate_rollback_restores_previous_dataset") {
        let root = makeIntegrationRoot("deploy")
        let manager = try DeploymentManager(paths: DurnPaths(root: root))
        defer {
            manager.close()
            try? FileManager.default.removeItem(atPath: root)
        }

        let staged1 = try manager.stage(bundle: deploymentBundle(id: "dict_v1", word: "第一版", reading: "diyiban"))
        try expectEqual(try DictionaryRepository(database: manager.database).count(), 0, "stage must not mutate active database")
        _ = try manager.activate(versionID: staged1.versionID)
        try expectEqual(try DictionaryRepository(database: manager.database).lookup(input: "diyiban", limit: 5).first?.word, "第一版")

        Thread.sleep(forTimeInterval: 0.03)
        let staged2 = try manager.stage(bundle: deploymentBundle(id: "dict_v2", word: "第二版", reading: "dierban"))
        _ = try manager.activate(versionID: staged2.versionID)
        try expectEqual(try DictionaryRepository(database: manager.database).lookup(input: "dierban", limit: 5).first?.word, "第二版")

        let rolledBack = try manager.rollback()
        try expectEqual(rolledBack.kind, "rollback")
        try expectEqual(try DictionaryRepository(database: manager.database).lookup(input: "diyiban", limit: 5).first?.word, "第一版")
        try expect(try DictionaryRepository(database: manager.database).lookup(input: "dierban", limit: 5).isEmpty, "rollback must remove second deployment")
        try expect(try manager.status().deployments.isEmpty == false, "deployment history missing")
    },

    TestCase(name: "failed_import_and_corrupt_staging_leave_active_data_intact") {
        let root = makeIntegrationRoot("deploy-fail")
        let manager = try DeploymentManager(paths: DurnPaths(root: root))
        defer {
            manager.close()
            try? FileManager.default.removeItem(atPath: root)
        }

        let good = try manager.stage(bundle: deploymentBundle(id: "dict_keep", word: "保留词", reading: "baoliuci"))
        _ = try manager.activate(versionID: good.versionID)

        let badImport = root + "/bad.json"
        try Data(#"[{"word": "缺读音"}]"#.utf8).write(to: URL(fileURLWithPath: badImport))
        try expectThrows(ImportError.self, "invalid import must throw") {
            _ = try manager.stageImport(fileURL: URL(fileURLWithPath: badImport), kind: .dictionary, format: .json)
        }
        try expectEqual(try DictionaryRepository(database: manager.database).lookup(input: "baoliuci", limit: 5).first?.word, "保留词")

        try expectThrows(DeploymentError.self, "unknown staged version must be rejected") {
            _ = try manager.activate(versionID: "deploy_missing")
        }

        let corruptPath = manager.paths.stagingDirectory + "/deploy_corrupt.sqlite"
        try Data("not a database".utf8).write(to: URL(fileURLWithPath: corruptPath))
        try expectThrows(DeploymentError.self, "corrupt staged database must be rejected") {
            _ = try manager.activate(versionID: "deploy_corrupt")
        }
        try expectEqual(try DictionaryRepository(database: manager.database).lookup(input: "baoliuci", limit: 5).first?.word, "保留词")
    }
])
