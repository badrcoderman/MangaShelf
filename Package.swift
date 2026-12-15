// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MangaShelf",
    defaultLocalization: "en",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [.library(name: "ReaderCore", targets: ["ReaderCore"])],
    targets: [
        .systemLibrary(name: "CSafeArchive", path: "Sources/CSafeArchive"),
        .target(
            name: "ReaderCore",
            dependencies: ["CSafeArchive"],
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedLibrary("z"), .linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "ReaderCoreTests",
            dependencies: ["ReaderCore"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
