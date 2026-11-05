// swift-tools-version:5.10
import PackageDescription

// The product is Keyling and the binary `keyling`. The module stays `devlogin` (kept on purpose
// after the rename): it is internal only, and the tests import it by that name.
let package = Package(
    name: "keyling",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "keyling", targets: ["devlogin"])],
    targets: [
        .executableTarget(name: "devlogin", path: "Sources/devlogin"),
        .testTarget(name: "devloginTests", dependencies: ["devlogin"], path: "Tests/devloginTests"),
    ]
)
