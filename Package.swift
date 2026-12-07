// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "Durn",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "DurnEngineC", targets: ["DurnEngineC"]),
        .library(name: "DurnProtocol", targets: ["DurnProtocol"]),
        .library(name: "DurnStorage", targets: ["DurnStorage"]),
        .library(name: "DurnEngines", targets: ["DurnEngines"]),
        .library(name: "DurnCore", targets: ["DurnCore"]),
        .library(name: "DurnIPC", targets: ["DurnIPC"]),
        .library(name: "DurnSession", targets: ["DurnSession"]),
        .library(name: "DurnRuntime", targets: ["DurnRuntime"]),
        .library(name: "DurnPlugins", targets: ["DurnPlugins"]),
        .library(name: "DurnSync", targets: ["DurnSync"]),
        .library(name: "DurnInputService", targets: ["DurnInputService"]),
        .executable(name: "durn-imk", targets: ["DurnIMK"]),
        .executable(name: "durn-core-service", targets: ["DurnCoreService"]),
        .executable(name: "durn-plugin-worker", targets: ["DurnPluginWorker"]),
        .executable(name: "durn-replay", targets: ["DurnReplayCLI"]),
        .executable(name: "durn-data", targets: ["DurnDataCLI"]),
        .executable(name: "durn-protocol-vectors", targets: ["DurnProtocolVectors"])
    ],
    targets: [
        .target(
            name: "DurnEngineC",
            path: "Sources/DurnEngineC",
            publicHeadersPath: "include",
            cxxSettings: [.headerSearchPath("include")],
            linkerSettings: [.linkedLibrary("c++")]
        ),
        .target(name: "DurnProtocol"),
        .target(
            name: "DurnStorage",
            dependencies: ["DurnProtocol"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(name: "DurnEngines", dependencies: ["DurnProtocol", "DurnEngineC"]),
        .target(name: "DurnCore", dependencies: ["DurnProtocol", "DurnEngines"]),
        .target(name: "DurnIPC", dependencies: ["DurnProtocol"]),
        .target(name: "DurnSession", dependencies: ["DurnProtocol", "DurnEngines", "DurnCore"]),
        .target(name: "DurnRuntime", dependencies: ["DurnProtocol", "DurnEngines", "DurnCore", "DurnStorage", "DurnSession"]),
        .target(name: "DurnPlugins", dependencies: ["DurnProtocol"]),
        .target(
            name: "DurnSync",
            linkerSettings: [
                .linkedFramework("MultipeerConnectivity"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("CoreLocation")
            ]
        ),
        .target(
            name: "DurnInputService",
            dependencies: ["DurnProtocol", "DurnEngines", "DurnCore", "DurnSession", "DurnIPC", "DurnRuntime", "DurnStorage", "DurnPlugins", "DurnSync"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("InputMethodKit"),
                .linkedFramework("MultipeerConnectivity"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("CoreLocation")
            ]
        ),
        .executableTarget(
            name: "DurnIMK",
            dependencies: ["DurnInputService"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("InputMethodKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("MultipeerConnectivity"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("CoreLocation")
            ]
        ),
        .executableTarget(name: "DurnCoreService", dependencies: ["DurnIPC", "DurnRuntime", "DurnCore", "DurnStorage", "DurnEngines", "DurnSession", "DurnProtocol"]),
        .executableTarget(
            name: "DurnPluginWorker",
            dependencies: ["DurnProtocol"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO")
            ]
        ),
        .executableTarget(name: "DurnReplayCLI", dependencies: ["DurnSession", "DurnRuntime", "DurnStorage", "DurnCore", "DurnEngines", "DurnProtocol"]),
        .executableTarget(name: "DurnDataCLI", dependencies: ["DurnStorage", "DurnProtocol"]),
        .executableTarget(name: "DurnProtocolVectors", dependencies: ["DurnSync"])
    ]
)
