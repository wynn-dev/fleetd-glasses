// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FleetdKit",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "FleetdKit", targets: ["FleetdKit"]),
    ],
    targets: [
        .target(name: "FleetdKit"),
        .testTarget(name: "FleetdKitTests", dependencies: ["FleetdKit"], resources: [.copy("Fixtures")]),
    ]
)
