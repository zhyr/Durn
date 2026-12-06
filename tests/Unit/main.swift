import Darwin
import Foundation

let suites: [TestSuite] = [
    protocolSuite,
    engineSuite,
    coreSuite,
    sessionSuite,
    keyEventSuite,
    storageSuite,
    aiCorpusSuite,
    aiCorpusProviderSuite,
    settingsSuite,
    designSystemSuite,
    syncSuite,
    nativeEngineSuite,
    versionUpdateSuite,
    inputBehaviorSuite,
    menuLayoutSuite,
    behaviorLearningSuite,
    featureParitySuite,
    recorderSuite,
    voiceInputSuite,
    directionalKeySuite,
    inputChordSuite,
    airTransferSuite,
    clipboardHistorySuite,
    snippetLibrarySuite,
    captureSuite,
    quickTranslateSuite,
    aiConfigSuite,
    aiCorpusOptimizerSuite,
    capsLockSuite,
    hotKeyCatalogSuite,
    captureSaveSuite,
    textAssistSuite,
    wubiSingleKeySuite,
    deliveredPluginsSuite,
    k040Suite,
    k041Suite,
    k042Suite,
    shortcutSettingsSuite,
    pluginWorkerSuite,
    menuClickRegressionSuite,
    // 放在最后：契约测试会给 DurnMenuActions.shared 注入隔离的存储域。
    menuContractSuite
]

exit(TestRunner.run(suites))
