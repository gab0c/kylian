// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "LocalDictationTester",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "LocalDictationTester",
            targets: ["LocalDictationTesterApp"]
        )
    ],
    targets: [
        .executableTarget(
            name: "LocalDictationTesterApp"
        )
    ]
)
