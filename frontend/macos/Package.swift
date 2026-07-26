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
    targets: [
        .executableTarget(
            name: "Kylian"
        ),
        .testTarget(
            name: "KylianTests",
            dependencies: ["Kylian"]
        )
    ]
)
