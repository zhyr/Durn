import Darwin
import Foundation

let integrationSuites: [TestSuite] = [
    deploymentIntegrationSuite,
    ipcIntegrationSuite
]

exit(TestRunner.run(integrationSuites))
