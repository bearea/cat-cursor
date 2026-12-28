// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CatCursor",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "CatCursorCore",
            targets: ["CatCursorCore"]
        ),
        .executable(
            name: "CatCursor",
            targets: ["CatCursor"]
        )
    ],
    targets: [
        .target(
            name: "CatCursorCore",
            path: "Sources/CatCursorCore"
        ),
        .executableTarget(
            name: "CatCursor",
            dependencies: ["CatCursorCore"],
            path: "Sources/CatCursor",
            resources: [
                .copy("Resources/Sounds")
            ]
        ),
        .testTarget(
            name: "CatCursorTests",
            dependencies: ["CatCursorCore", "CatCursor"],
            path: "Tests/CatCursorTests"
        )
    ]
)
