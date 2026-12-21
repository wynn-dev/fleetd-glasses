// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "GlassesKit",
    platforms: [.iOS(.v26)],
    products: [.library(name: "GlassesKit", targets: ["GlassesKit"])],
    dependencies: [
        .package(url: "https://github.com/meta/meta-wearables-dat-ios.git", exact: "1.2.0")
    ],
    targets: [
        .target(name: "GlassesKit", dependencies: [
            .product(name: "MWDATCore", package: "meta-wearables-dat-ios"),
            .product(name: "MWDATCamera", package: "meta-wearables-dat-ios"),
            .product(name: "MWDATDisplay", package: "meta-wearables-dat-ios"),
            .product(name: "MWDATInputs", package: "meta-wearables-dat-ios"),
            .product(name: "MWDATMockDevice", package: "meta-wearables-dat-ios")
        ])
    ]
)
