// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KeyNapCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "KeyNapCore", targets: ["KeyNapCore"])
    ],
    targets: [
        .target(name: "KeyNapCore"),
        .testTarget(name: "KeyNapCoreTests", dependencies: ["KeyNapCore"])
    ]
)
