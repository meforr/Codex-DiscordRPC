// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CodexDiscordRPC",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "codex-rpc", targets: ["CLI"])],
    targets: [
        .target(name: "MacProbe"),
        .target(name: "RPC", dependencies: ["MacProbe"]),
        .executableTarget(name: "CLI", dependencies: ["RPC"]),
        .testTarget(name: "RPCTests", dependencies: ["RPC"])
    ]
)
