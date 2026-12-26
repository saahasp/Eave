// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Eave",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Eave", targets: ["Eave"]),
        .library(name: "EaveDomain", targets: ["EaveDomain"]),
        .library(name: "EavePersistence", targets: ["EavePersistence"]),
        .library(name: "EavePlatform", targets: ["EavePlatform"]),
        .library(name: "EaveSync", targets: ["EaveSync"]),
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        // Zstandard's decoder, vendored from the 1.5.7 release (Sources/CZstd/README.md, ADR 0032).
        .target(name: "CZstd", exclude: ["LICENSE", "README.md"],
                cSettings: [.define("ZSTD_DISABLE_ASM", to: "1")]),
        .target(name: "EaveDomain", dependencies: ["CZstd"]),
        .target(name: "EavePersistence", dependencies: ["CSQLite", "EaveDomain"]),
        .target(name: "EavePlatform", dependencies: ["EaveDomain"]),
        .target(name: "EaveSync", dependencies: ["EaveDomain"]),
        .executableTarget(
            name: "Eave",
            dependencies: ["EaveDomain", "EavePersistence", "EavePlatform", "EaveSync"]
        ),
        .testTarget(
            name: "EavePhaseZeroTests",
            dependencies: ["EaveDomain", "EavePersistence", "EavePlatform", "EaveSync"]
        ),
    ]
)
