// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "iDigiPlayer",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "iDigiPlayer",
            targets: ["iDigiPlayer"]
        )
    ],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "iDigiPlayer",
            dependencies: [],
            path: "Sources/iDigiPlayer"
        ),
        .testTarget(
            name: "iDigiPlayerTests",
            dependencies: ["iDigiPlayer"],
            path: "Tests/iDigiPlayerTests"
        )
    ]
)
