import Darwin
import Foundation

let suites: [TestSuite] = [
    protocolSuite,
    engineSuite,
    coreSuite,
    sessionSuite,
    keyEventSuite,
    storageSuite
]

exit(TestRunner.run(suites))
