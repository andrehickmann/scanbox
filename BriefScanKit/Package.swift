// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BriefScanKit",
    platforms: [.macOS(.v15)],
    products: [.library(name: "BriefScanKit", targets: ["BriefScanKit"])],
    targets: [
        .target(name: "BriefScanKit"),
        .executableTarget(name: "briefscan-cli", dependencies: ["BriefScanKit"]),
        .testTarget(name: "BriefScanKitTests", dependencies: ["BriefScanKit"], resources: [.copy("Fixtures")]),
    ]
)
