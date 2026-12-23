// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Linux (docs/linux.md): Automerge from the vendored copy, linked with its Rust core that
// bin/linux builds (cargo, into .build-linux), and SwiftNIO's WebSocket client, which keeps
// up where Linux's URLSession WebSocket loses replies. The Mac and iPhone resolve only the three.
#if os(Linux)
let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let automerge: Package.Dependency = .package(path: "Vendor/automerge-swift")
let linuxDependencies: [Package.Dependency] = [.package(url: "https://github.com/vapor/websocket-kit", from: "2.15.0")]
let linuxProducts: [Target.Dependency] = [.product(name: "WebSocketKit", package: "websocket-kit")]
let linuxLinker: [LinkerSetting] = [
    .unsafeFlags(["-L", here + "/.build-linux/automerge-rust/release"]),
    .linkedLibrary("uniffi_automerge"),
]
#else
// Android (docs/android.md): bin/android sets WX_ANDROID, and Skip sets SKIP_BRIDGE in its own pass.
// The vendored Automerge too, with the Rust core and SQLite that bin/android builds for Android
// (clang finds them through LIBRARY_PATH and CPATH), and SwiftNIO's WebSocket, as on Linux: Android's
// URLSession is Linux's.
let android = Context.environment["WX_ANDROID"] != nil || (Context.environment["SKIP_BRIDGE"] ?? "0") != "0"
let automerge: Package.Dependency = android
    ? .package(path: "Vendor/automerge-swift")
    : .package(url: "https://github.com/automerge/automerge-swift", from: "0.7.2")
let linuxDependencies: [Package.Dependency] = android ? [.package(url: "https://github.com/vapor/websocket-kit", from: "2.15.0")] : []
let linuxProducts: [Target.Dependency] = android ? [.product(name: "WebSocketKit", package: "websocket-kit", condition: .when(platforms: [.android]))] : []
let linuxLinker: [LinkerSetting] = android ? [.linkedLibrary("uniffi_automerge", .when(platforms: [.android]))] : []
#endif

let package = Package(
    name: "WxCore",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "WxCore", targets: ["WxCore"]),
        .executable(name: "wx", targets: ["wx"]),
        .executable(name: "converge", targets: ["converge"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.11.1"),
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.1"),
        automerge,
    ] + linuxDependencies,
    targets: [
        .target(
            name: "WxCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Automerge", package: "automerge-swift"),
            ] + linuxProducts,
            linkerSettings: linuxLinker
        ),
        .executableTarget(
            name: "wx",
            dependencies: ["WxCore", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .executableTarget(
            name: "converge",
            dependencies: ["WxCore", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .testTarget(
            name: "WxCoreTests",
            dependencies: ["WxCore"]
        ),
        // The wx command line's own parsing: every command the apps' prompts give Claude must parse.
        .testTarget(
            name: "wxTests",
            dependencies: ["wx", "WxCore", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
    ]
)
