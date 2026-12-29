// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TransitKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "TransitKit", targets: ["TransitKit"])],
    targets: [
        .target(name: "TransitKit", resources: [.copy("Resources/stations.sqlite")]),
        .testTarget(name: "TransitKitTests", dependencies: ["TransitKit"]),
    ]
)
