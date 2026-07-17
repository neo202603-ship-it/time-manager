// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TimeManager",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TimeManagerCore", targets: ["TimeManagerCore"]),
        .executable(name: "TimeManagerApp", targets: ["TimeManagerApp"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "TimeManagerCore", dependencies: ["CSQLite"]),
        .executableTarget(
            name: "TimeManagerApp",
            dependencies: ["TimeManagerCore"],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "TimeManagerCoreTests", dependencies: ["TimeManagerCore"]),
        .testTarget(
            name: "TimeManagerAppTests",
            dependencies: ["TimeManagerApp", "TimeManagerCore"]
        )
    ]
)
