// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TokenSpeed",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "TokenSpeed", targets: ["TokenSpeedApp"]),
        .library(name: "TokenSpeedCore", targets: ["TokenSpeedCore"]),
    ],
    targets: [
        .target(
            name: "TokenSpeedCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "TokenSpeedApp",
            dependencies: ["TokenSpeedCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "TokenSpeedTests", dependencies: ["TokenSpeedCore"]),
    ]
)
