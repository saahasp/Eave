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
        .target(name: "EaveDomain"),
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
