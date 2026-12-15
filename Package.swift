// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIStats",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "aistats", targets: ["aistats"]),
        .executable(name: "AIStatsMenu", targets: ["AIStatsMenu"]),
    ],
    dependencies: [
        .package(url: "https://github.com/oozoofrog/Swiftal.git", from: "0.6.0"),
    ],
    targets: [
        .target(name: "StatsCore"),
        .executableTarget(name: "aistats", dependencies: ["StatsCore"]),
        .executableTarget(
            name: "AIStatsMenu",
            dependencies: ["StatsCore", .product(name: "Swiftal", package: "Swiftal")],
            resources: [.copy("Fonts"), .process("Resources")]
        ),
        .testTarget(name: "AIStatsMenuTests", dependencies: ["AIStatsMenu"]),
        .testTarget(name: "StatsCoreTests", dependencies: ["StatsCore"]),
    ],
    swiftLanguageModes: [.v5]
)
