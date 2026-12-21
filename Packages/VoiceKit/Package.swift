// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VoiceKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "VoiceKit", targets: ["VoiceKit"]),
    ],
    targets: [
        .target(name: "VoiceKit"),
        .testTarget(name: "VoiceKitTests", dependencies: ["VoiceKit"]),
    ],
    swiftLanguageModes: [.v6]
)
