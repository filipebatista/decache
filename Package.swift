// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Decache",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DecacheCore", targets: ["DecacheCore"]),
        .library(name: "DecacheAppModel", targets: ["DecacheAppModel"]),
        .executable(name: "decache", targets: ["decache"]),
    ],
    targets: [
        .target(name: "DecacheCore"),
        .target(name: "DecacheTestSupport", dependencies: ["DecacheCore"]),
        .executableTarget(name: "decache", dependencies: ["DecacheCore"]),
        .testTarget(name: "DecacheCoreTests", dependencies: ["DecacheCore", "DecacheTestSupport"]),
        // Non-UI logic of the macOS app (state machine, selection, persistence). Compiles on Linux too.
        .target(name: "DecacheAppModel", dependencies: ["DecacheCore"]),
        .testTarget(name: "DecacheAppModelTests", dependencies: ["DecacheAppModel", "DecacheCore", "DecacheTestSupport"]),
    ]
)
