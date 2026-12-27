// swift-tools-version: 6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]
let package = Package(
    name: "MenuApp",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "AppCore", swiftSettings: v5),
        .executableTarget(name: "MenuApp", dependencies: ["AppCore"], swiftSettings: v5),
        .testTarget(name: "AppCoreTests", dependencies: ["AppCore", "MenuApp"], swiftSettings: v5),
    ]
)
