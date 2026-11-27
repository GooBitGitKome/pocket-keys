// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VirtualKeyboardCore",
    platforms: [.macOS(.v12), .iOS(.v15)],
    products: [.library(name: "VirtualKeyboardCore", targets: ["VirtualKeyboardCore"])],
    targets: [
        .target(name: "VirtualKeyboardCore", path: "apps/ios/pocket-keys/Core",
                resources: [.process("experiment_tasks.json"), .process("independent_experiment_tasks.json")]),
        .testTarget(name: "VirtualKeyboardCoreTests", dependencies: ["VirtualKeyboardCore"], path: "tests/swift")
    ]
)
