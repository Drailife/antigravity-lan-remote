// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AntigravityRemoteShared",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v14)],
    products: [.library(name: "AntigravityRemoteShared", targets: ["AntigravityRemoteShared"])],
    targets: [
        .target(name: "AntigravityRemoteShared"),
        .testTarget(name: "AntigravityRemoteSharedTests", dependencies: ["AntigravityRemoteShared"])
    ]
)
