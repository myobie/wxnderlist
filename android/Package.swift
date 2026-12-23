// swift-tools-version: 6.1
// The Android app (docs/android.md): SwiftUI that Skip (https://skip.dev) draws with Compose, on
// WxCore. bin/android builds and runs it.
import PackageDescription

let package = Package(
    name: "wx-android",
    defaultLocalization: "en",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [
        .library(name: "WxnderlistApp", type: .dynamic, targets: ["WxnderlistApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/skiptools/skip.git", from: "1.9.27"),
        .package(url: "https://github.com/skiptools/skip-fuse-ui.git", from: "1.0.0"),
        .package(url: "https://github.com/skiptools/skip-keychain.git", from: "0.3.4"),
        .package(url: "https://github.com/skiptools/skip-kit.git", from: "1.1.7"),
        .package(path: "../core"),
    ],
    targets: [
        .target(name: "WxnderlistApp", dependencies: [
            .product(name: "SkipFuseUI", package: "skip-fuse-ui"),
            .product(name: "SkipKeychain", package: "skip-keychain"),
            .product(name: "SkipKit", package: "skip-kit"),
            .product(name: "WxCore", package: "core"),
        ], resources: [.process("Resources")], plugins: [.plugin(name: "skipstone", package: "skip")]),
    ]
)
