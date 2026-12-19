// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SimpleToolkit",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "CWebP", path: "Vendor/WebP", sources: ["src", "sharpyuv"],
                cSettings: [.headerSearchPath(".")]),
        .executableTarget(name: "SimpleToolkit", dependencies: ["CWebP"], resources: [.process("Resources")]),
        .testTarget(name: "SimpleToolkitTests", dependencies: ["SimpleToolkit"])
    ]
)
