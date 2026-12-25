// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StationKit",
    // macOS is supported so the package's tests run without a simulator.
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "StationKit", targets: ["StationKit"])],
    targets: [
        .target(name: "StationKit"),
        .testTarget(name: "StationKitTests", dependencies: ["StationKit"], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v5]
)
