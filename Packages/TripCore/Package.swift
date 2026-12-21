// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TripCore",
    platforms: [
        .iOS(.v26),
        .macOS(.v14),
    ],
    products: [
        .library(name: "TripCore", targets: ["TripCore"]),
    ],
    targets: [
        .target(name: "TripCore"),
        .testTarget(name: "TripCoreTests", dependencies: ["TripCore"]),
    ],
    swiftLanguageModes: [.v6]
)
