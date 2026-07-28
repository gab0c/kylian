// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Kylian",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "Kylian",
            targets: ["Kylian"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-testing.git", from: "0.13.0")
    ],
    targets: [
        .executableTarget(
            name: "Kylian"
        ),
        .testTarget(
            name: "KylianTests",
            dependencies: [
                "Kylian",
                .product(name: "Testing", package: "swift-testing")
            ]
        )
    ]
)
