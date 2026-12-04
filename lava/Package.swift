// swift-tools-version: 6.4
import PackageDescription

// ZMK for LavaEditor: the VS Code extension's build, configuration and
// IntelliSense support, as a LavaEditor extension (a `model.wasm`).
//
// - `ZMKCore`: what does not need the editor — configurations, the `gnb`
//   command line, compiler messages, compile databases. Stdlib only, so it
//   is tested natively (`swift test`) and compiled into the model as is.
// - `ZMKModel` (`model.wasm`): commands, the Explorer section, builds,
//   and clangd's configuration, over LavaModelGuest.
let package = Package(
    name: "ZMKLava",
    dependencies: [
        .package(name: "helloworld", path: "../../HelloWorld"),
    ],
    targets: [
        .target(name: "ZMKCore"),
        .executableTarget(
            name: "ZMKModel",
            dependencies: [
                "ZMKCore",
                .product(name: "LavaModelGuest", package: "helloworld"),
            ]
        ),
        .testTarget(name: "ZMKCoreTests", dependencies: ["ZMKCore"]),
    ]
)
