// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "devlogin",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(name: "devlogin", path: "Sources/devlogin"),
        .testTarget(name: "devloginTests", dependencies: ["devlogin"], path: "Tests/devloginTests"),
    ]
)
