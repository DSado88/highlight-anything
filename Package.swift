// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HighlightAnything",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HighlightCore", targets: ["HighlightCore"]),
        .executable(name: "hl", targets: ["hl"]),
        .executable(name: "HighlightAnything", targets: ["HighlightAnything"]),
    ],
    targets: [
        .target(name: "HighlightCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "hl", dependencies: ["HighlightCore"]),
        .executableTarget(name: "HighlightAnything", dependencies: ["HighlightCore"]),
        .testTarget(
            name: "HighlightCoreTests",
            dependencies: ["HighlightCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
