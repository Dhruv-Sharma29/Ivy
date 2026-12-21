// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Ivy",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "IvyCore", targets: ["IvyCore"]),
        .executable(name: "Ivy", targets: ["Ivy"])
    ],
    dependencies: [],
    targets: [
        .target(
            name: "IvyCore",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "Ivy",
            dependencies: ["IvyCore"],
            exclude: [
                "Resources/Info.plist",
                "Resources/Ivy.entitlements",
                "Resources/AppIcon.icns"
            ],
            resources: [.copy("Resources/IvyAppIcon.png"), .copy("Resources/IvyCompanionSprites.png"),
                        .copy("Resources/IvyCompanionIdleSprites.png"), .copy("Resources/IvyCompanionBlushSprites.png"),
                        // Voice ID model (CC-BY-4.0, see NOTICE): Core ML conversions of WeSpeaker ResNet34.
                        .copy("Resources/VoiceID")],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/Ivy/Resources/Info.plist",
                    // Apple's on-device model exists from macOS 26; Ivy still launches on 14 and 15 without it.
                    "-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"
                ])
            ]
        ),
        .testTarget(
            name: "IvyTests",
            dependencies: ["IvyCore"],
            resources: [.copy("Fixtures/TaskEvaluations-v1.json"), .copy("Fixtures/Settings-v1.1.json")],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "IvyUITests",
            dependencies: ["Ivy", "IvyCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
