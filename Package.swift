// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "Durn",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "DurnProtocol", targets: ["DurnProtocol"]),
        .library(name: "DurnStorage", targets: ["DurnStorage"]),
        .library(name: "DurnEngines", targets: ["DurnEngines"]),
        .library(name: "DurnCore", targets: ["DurnCore"]),
        .library(name: "DurnIPC", targets: ["DurnIPC"]),
        .library(name: "DurnSession", targets: ["DurnSession"]),
        .library(name: "DurnRuntime", targets: ["DurnRuntime"]),
        .library(name: "DurnInputService", targets: ["DurnInputService"]),
        .executable(name: "durn-imk", targets: ["DurnIMK"]),
        .executable(name: "durn-core-service", targets: ["DurnCoreService"]),
        .executable(name: "durn-replay", targets: ["DurnReplayCLI"]),
        .executable(name: "durn-data", targets: ["DurnDataCLI"])
    ],
    targets: [
        .target(
            name: "DurnRimeC",
            path: "Sources/DurnRimeC",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-I", "vendor/rime"])]
        ),
        .target(name: "DurnProtocol"),
        .target(
            name: "DurnStorage",
            dependencies: ["DurnProtocol"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(name: "DurnEngines", dependencies: ["DurnProtocol", "DurnRimeC"]),
        .target(name: "DurnCore", dependencies: ["DurnProtocol", "DurnEngines"]),
        .target(name: "DurnIPC", dependencies: ["DurnProtocol"]),
        .target(name: "DurnSession", dependencies: ["DurnProtocol", "DurnEngines", "DurnCore"]),
        .target(name: "DurnRuntime", dependencies: ["DurnProtocol", "DurnEngines", "DurnCore", "DurnStorage", "DurnSession"]),
        .target(
            name: "DurnInputService",
            dependencies: ["DurnProtocol", "DurnEngines", "DurnCore", "DurnSession", "DurnIPC"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("InputMethodKit")
            ]
        ),
        .executableTarget(
            name: "DurnIMK",
            dependencies: ["DurnInputService"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("InputMethodKit"),
                .linkedFramework("Carbon")
            ]
        ),
        .executableTarget(name: "DurnCoreService", dependencies: ["DurnIPC", "DurnRuntime", "DurnCore", "DurnStorage", "DurnEngines"]),
        .executableTarget(name: "DurnReplayCLI", dependencies: ["DurnSession", "DurnRuntime", "DurnStorage", "DurnEngines"]),
        .executableTarget(name: "DurnDataCLI", dependencies: ["DurnStorage"])
    ]
)
