import Darwin
import Foundation

let integrationSuites: [TestSuite] = [
    deploymentIntegrationSuite,
    ipcIntegrationSuite,
    voiceDictationIntegrationSuite,
    translationPipelineIntegrationSuite
]

exit(TestRunner.run(integrationSuites))
