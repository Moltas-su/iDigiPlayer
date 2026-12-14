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
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0")
    ],
    targets: [
        .executableTarget(
            name: "iDigiPlayer",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/iDigiPlayer"
        ),
        .testTarget(
            name: "iDigiPlayerTests",
            dependencies: ["iDigiPlayer"],
            path: "Tests/iDigiPlayerTests"
        )
    ]
)
