// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Winductor",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "Localization", resources: [.process("Resources")]),
        .testTarget(name: "LocalizationTests", dependencies: ["Localization"]),
        .target(name: "Core", dependencies: ["Localization"]),
        .target(name: "AXFacade", dependencies: ["Localization", "Core"]),
        .target(name: "SpaceAdapter", dependencies: ["Localization", "Core"]),
        .target(name: "SnapshotEngine", dependencies: ["Localization", "Core", "AXFacade"]),
        .target(
            name: "RestoreEngine",
            dependencies: ["Localization", "Core", "AXFacade", "SpaceAdapter", "SnapshotEngine"]
        ),
        .target(name: "MenubarKit", dependencies: ["Localization", "Core", "SnapshotEngine", "RestoreEngine"]),
        .executableTarget(
            name: "Winductor",
            dependencies: ["Localization", "MenubarKit"]
        ),
        .executableTarget(
            name: "VerifyCLI",
            dependencies: ["Localization", "Core", "AXFacade", "SpaceAdapter"]
        ),
        .executableTarget(
            name: "DebugCLI",
            dependencies: ["Localization", "Core", "AXFacade", "SpaceAdapter", "SnapshotEngine", "RestoreEngine"]
        ),
        .testTarget(name: "DebugCLITests", dependencies: ["DebugCLI", "Localization", "Core", "RestoreEngine"]),
        .testTarget(name: "MenubarKitTests", dependencies: ["Localization", "MenubarKit"]),
        .testTarget(name: "VerifyCLITests", dependencies: ["VerifyCLI", "Localization", "Core"]),
        .testTarget(name: "CoreTests", dependencies: ["Localization", "Core"]),
        .testTarget(name: "SnapshotEngineTests", dependencies: ["Localization", "SnapshotEngine", "Core"]),
        .testTarget(name: "RestoreEngineTests", dependencies: ["Localization", "RestoreEngine", "Core"]),
    ],
    swiftLanguageModes: [.v5]
)
