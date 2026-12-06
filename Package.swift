// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PhotoCarry",
    platforms: [.macOS("27.2"), .iOS("27.2")],
    products: [
        .library(name: "PhotoCore", targets: ["PhotoCore"]),
        .executable(name: "PhotoCarryDesktop", targets: ["PhotoCarryApp"]),
        .executable(name: "photocarry", targets: ["PhotoCarryCLI"])
    ],
    targets: [
        .target(name: "PhotoCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(
            name: "PhotoCarryApp", dependencies: ["PhotoCore"],
            linkerSettings: [.linkedFramework("AVKit")]
        ),
        .executableTarget(name: "PhotoCarryCLI", dependencies: ["PhotoCore"]),
        .testTarget(name: "PhotoCoreTests", dependencies: ["PhotoCore"])
    ]
)
