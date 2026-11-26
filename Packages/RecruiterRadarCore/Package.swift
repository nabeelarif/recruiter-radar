// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RecruiterRadarCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RecruiterRadarCore", targets: ["RecruiterRadarCore"])
    ],
    targets: [
        .target(name: "RecruiterRadarCore"),
        .testTarget(
            name: "RecruiterRadarCoreTests",
            dependencies: ["RecruiterRadarCore"],
            resources: [.copy("Fixtures")]
        )
    ]
)
