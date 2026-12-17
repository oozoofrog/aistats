// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Cydeck",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "cydeck", targets: ["cydeck"]),
        .executable(name: "CydeckMenu", targets: ["CydeckMenu"]),
    ],
    dependencies: [
        .package(url: "https://github.com/oozoofrog/Swiftal.git", exact: "0.16.0"),
    ],
    targets: [
        .target(name: "CydeckCore"),
        .executableTarget(name: "cydeck", dependencies: ["CydeckCore"]),
        .executableTarget(
            name: "CydeckMenu",
            dependencies: ["CydeckCore", .product(name: "Swiftal", package: "Swiftal")],
            resources: [.copy("Fonts"), .process("Resources")]
        ),
        .testTarget(name: "CydeckMenuTests", dependencies: ["CydeckMenu"]),
        .testTarget(name: "CydeckCoreTests", dependencies: ["CydeckCore"]),
    ],
    swiftLanguageModes: [.v5]
)
