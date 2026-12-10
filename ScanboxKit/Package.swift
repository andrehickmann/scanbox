// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ScanboxKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "ScanboxKit", targets: ["ScanboxKit"])],
    targets: [
        .target(name: "ScanboxKit"),
        .executableTarget(name: "scanbox-cli", dependencies: ["ScanboxKit"]),
        .testTarget(name: "ScanboxKitTests", dependencies: ["ScanboxKit"], resources: [.copy("Fixtures")]),
    ]
)
