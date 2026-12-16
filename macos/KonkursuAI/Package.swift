// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KonkursuAI",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "KonkursuAI", targets: ["KonkursuAI"]),
    ],
    targets: [
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
        .executableTarget(
            name: "KonkursuAI",
            dependencies: ["CSQLite"],
            path: "Sources/KonkursuAI",
            resources: [.copy("Resources/OCR"), .copy("Resources/AI")]
        ),
        .testTarget(
            name: "KonkursuAITests",
            dependencies: ["KonkursuAI"],
            path: "Tests/KonkursuAITests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
