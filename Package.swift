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
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0"),
        .package(url: "https://github.com/stasel/WebRTC", from: "159.0.0")
    ],
    targets: [
        .executableTarget(
            name: "PerilApp",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "WebRTC", package: "WebRTC")
            ],
            path: "Sources/PerilApp",
            resources: [
                .copy("Resources/bundled_trivia_bank.json"),
                .copy("Resources/AppIcon.icns"),
                .copy("Resources/app_icon_180.png"),
                .copy("Resources/Fraunces.ttf"),
                .copy("Resources/Fraunces-OFL.txt")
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
