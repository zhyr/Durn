import Foundation

/// 本机 Command Line Tools 缺少 XCTest，这里提供一个最小但严格的测试运行器。
/// 测试仍然直接驱动真实模块（SQLite、UDS、会话状态机），不使用替身实现。

struct TestCase {
    let name: String
    let body: () throws -> Void
}

struct TestSuite {
    let name: String
    let cases: [TestCase]
}

struct AssertionFailure: Error, CustomStringConvertible {
    let message: String
    let file: String
    let line: Int

    var description: String {
        "\((file as NSString).lastPathComponent):\(line) \(message)"
    }
}

func expect(_ condition: Bool, _ message: String, file: String = #file, line: Int = #line) throws {
    if !condition {
        throw AssertionFailure(message: message, file: file, line: line)
    }
}

func expectEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ context: String = "",
    file: String = #file,
    line: Int = #line
) throws {
    if actual != expected {
        let prefix = context.isEmpty ? "" : context + ": "
        throw AssertionFailure(message: "\(prefix)expected \(expected), got \(actual)", file: file, line: line)
    }
}

func expectThrows<E: Error>(
    _ type: E.Type,
    _ context: String = "",
    file: String = #file,
    line: Int = #line,
    _ body: () throws -> Void
) throws {
    do {
        try body()
    } catch let error as E {
        _ = error
        return
    } catch {
        throw AssertionFailure(message: "\(context): expected \(E.self), got \(error)", file: file, line: line)
    }
    throw AssertionFailure(message: "\(context): expected \(E.self) to be thrown", file: file, line: line)
}

enum TestRunner {
    static func filterValue() -> String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--filter"), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }

    static func run(_ suites: [TestSuite]) -> Int32 {
        let filter = filterValue()
        var passed = 0
        var failed = 0
        var failures: [String] = []
        let started = Date()

        for suite in suites {
            print("== \(suite.name) ==")
            for test in suite.cases {
                let identifier = "\(suite.name).\(test.name)"
                if let filter = filter, !identifier.contains(filter) {
                    continue
                }
                do {
                    try test.body()
                    passed += 1
                    print("PASS  \(identifier)")
                } catch {
                    failed += 1
                    let description = String(describing: error)
                    failures.append("\(identifier): \(description)")
                    print("FAIL  \(identifier)")
                    print("      \(description)")
                }
            }
        }

        let elapsed = Date().timeIntervalSince(started)
        print(String(format: "summary: %d passed, %d failed, %.3fs", passed, failed, elapsed))
        if !failures.isEmpty {
            print("failures:")
            for failure in failures {
                print("  - \(failure)")
            }
        }
        if passed + failed == 0 {
            print("no tests matched filter")
            return 1
        }
        return failed == 0 ? 0 : 1
    }
}
