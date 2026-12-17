// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "keyling",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "keyling", targets: ["Keyling"])],
    targets: [
        .executableTarget(name: "Keyling", path: "Sources/Keyling", resources: [.process("Resources/LivingField.metal")]),
        .testTarget(name: "KeylingTests", dependencies: ["Keyling"], path: "Tests/KeylingTests"),
    ]
)
