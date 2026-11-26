import Darwin
import Foundation

let suites: [TestSuite] = [
    protocolSuite,
    engineSuite,
    coreSuite,
    sessionSuite,
    keyEventSuite,
    storageSuite,
    settingsSuite,
    designSystemSuite,
    syncSuite,
    nativeEngineSuite,
    versionUpdateSuite,
    inputBehaviorSuite,
    menuLayoutSuite,
    behaviorLearningSuite
]

exit(TestRunner.run(suites))
