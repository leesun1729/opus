// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AuraMusic",
    platforms: [
        .macOS("26.0"),
        .iOS("26.0"),
    ],
    products: [
        .executable(name: "AuraMusic", targets: ["AuraMusic"]),
    ],
    targets: [
        .systemLibrary(
            name: "CAuraCore",
            path: "Sources/CAuraCore"
        ),
        .executableTarget(
            name: "AuraMusic",
            dependencies: ["CAuraCore"],
            path: "Sources/AuraMusic",
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ],
            linkerSettings: [
                .unsafeFlags(["-L", "Sources/CAuraCore"]),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreFoundation"),
                .linkedLibrary("iconv"),
                .linkedLibrary("z"),
                .linkedLibrary("resolv"),
            ]
        ),
    ]
)
