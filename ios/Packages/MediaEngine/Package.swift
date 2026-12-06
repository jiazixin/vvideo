// swift-tools-version: 6.2
import PackageDescription

let concurrency: [SwiftSetting] = [
    .defaultIsolation(nil),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]
let package = Package(
    name: "MediaEngine",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "MediaEngine", targets: ["MediaEngine"])],
    dependencies: [.package(url: "https://github.com/mpvkit/MPVKit", exact: "1.1.0-n9.0.2")],
    targets: [
        .target(
            name: "MediaEngine",
            dependencies: [.product(name: "MPVKit", package: "MPVKit", condition: .when(platforms: [.iOS]))],
            swiftSettings: concurrency),
        .testTarget(name: "MediaEngineTests", dependencies: ["MediaEngine"], swiftSettings: concurrency),
    ],
    swiftLanguageModes: [.v6]
)
