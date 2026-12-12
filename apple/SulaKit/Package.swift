// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SulaKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "SulaKit", targets: ["SulaKit"])
    ],
    targets: [
        .target(name: "SulaKit"),
        .testTarget(name: "SulaKitTests", dependencies: ["SulaKit"]),
    ]
)
