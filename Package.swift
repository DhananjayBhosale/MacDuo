// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "MacDuo", defaultLocalization: "en", platforms: [.macOS(.v13)], products: [
    .executable(name: "MacDuo", targets: ["MacDuo"])
], targets: [
    .target(name: "FoldCore"),
    .executableTarget(name: "MacDuo", dependencies: ["FoldCore"], resources: [.process("Resources")]),
    .testTarget(name: "FoldCoreTests", dependencies: ["FoldCore"]),
    .testTarget(name: "LocalizationTests", dependencies: ["MacDuo"])
])
