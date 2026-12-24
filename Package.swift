// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Peril",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Peril", targets: ["PerilApp"])
    ],
    targets: [
        .executableTarget(
            name: "PerilApp",
            path: "Sources/PerilApp",
            resources: [
                .copy("Resources/bundled_trivia_bank.json")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "PerilAppTests",
            dependencies: ["PerilApp"],
            path: "Tests/PerilAppTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
