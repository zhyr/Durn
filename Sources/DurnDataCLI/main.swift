import Foundation
import DurnStorage

/// durn-data：词库/Prompt 导入、部署、回滚与状态查询 CLI。
/// 用法见 scripts/README 或 reports/IMPLEMENTATION_REPORT.md。

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("[durn-data] " + message + "\n").data(using: .utf8) ?? Data())
    exit(1)
}

func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    if let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) {
        print(text)
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else {
    fail("usage: durn-data <import|deploy|activate|rollback|status|list> [options]")
}

func argumentValue(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

let dataRoot = argumentValue("--data-root") ?? DurnPaths.applicationSupport().root
let paths = DurnPaths(root: dataRoot)

func makeManager() -> DeploymentManager {
    do {
        return try DeploymentManager(paths: paths)
    } catch {
        fail("open deployment manager failed: \(error)")
    }
}

switch command {
case "import", "deploy":
    guard let kindRaw = argumentValue("--kind"), let kind = ImportKind(rawValue: kindRaw) else {
        fail("--kind required: dictionary|phrase|prompt")
    }
    guard let formatRaw = argumentValue("--format"), let format = ImportFormat(rawValue: formatRaw) else {
        fail("--format required: json|csv")
    }
    guard let filePath = argumentValue("--file") else {
        fail("--file required")
    }
    let manager = makeManager()
    defer { manager.close() }
    do {
        if command == "deploy" {
            let record = try manager.importAndActivate(fileURL: URL(fileURLWithPath: filePath), kind: kind, format: format)
            printJSON(record)
        } else {
            let staged = try manager.stageImport(fileURL: URL(fileURLWithPath: filePath), kind: kind, format: format)
            printJSON(staged)
            print("[durn-data] staged \(staged.versionID); run `durn-data activate --version \(staged.versionID)` to activate")
        }
    } catch {
        fail(String(describing: error))
    }

case "activate":
    guard let version = argumentValue("--version") else {
        fail("--version required")
    }
    let manager = makeManager()
    defer { manager.close() }
    do {
        printJSON(try manager.activate(versionID: version))
    } catch {
        fail(String(describing: error))
    }

case "rollback":
    let manager = makeManager()
    defer { manager.close() }
    do {
        printJSON(try manager.rollback())
    } catch {
        fail(String(describing: error))
    }

case "status":
    let manager = makeManager()
    defer { manager.close() }
    do {
        printJSON(try manager.status())
    } catch {
        fail(String(describing: error))
    }

case "list":
    guard let kindRaw = argumentValue("--kind") else {
        fail("--kind required: dictionary|phrase|prompt")
    }
    let manager = makeManager()
    defer { manager.close() }
    do {
        switch kindRaw {
        case "dictionary":
            printJSON(try DictionaryRepository(database: manager.database).all(limit: 200))
        case "phrase":
            printJSON(try PhraseRepository(database: manager.database).all(limit: 200))
        case "prompt":
            printJSON(try PromptRepository(database: manager.database).all(limit: 200))
        default:
            fail("list --kind supports dictionary|phrase|prompt")
        }
    } catch {
        fail(String(describing: error))
    }

default:
    fail("unknown command: \(command)")
}
