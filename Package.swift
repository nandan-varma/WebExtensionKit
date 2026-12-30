// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WebExtensionKit",
    platforms: [.macOS("15.4")],
    products: [
        .library(name: "WebExtensionKit", targets: ["WebExtensionKit"]),
        .executable(name: "wek", targets: ["wek"]),
    ],
    targets: [
        .target(name: "WebExtensionKit", resources: [.process("Resources/ChromeAPIs.json"), .copy("Resources/Chrome")]),
        .target(name: "WebExtensionHarness", dependencies: ["WebExtensionKit"], resources: [.process("Resources")]),
        .executableTarget(name: "wek", dependencies: ["WebExtensionHarness"]),
        .testTarget(name: "WebExtensionKitTests", dependencies: ["WebExtensionKit", "WebExtensionHarness"]),
    ]
)
