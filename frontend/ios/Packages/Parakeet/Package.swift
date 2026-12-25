// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Parakeet",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "Parakeet", targets: ["Parakeet"])],
    dependencies: [
        // Without its traits it has no prebuilt binaries, only source. XcodeGen can't turn them
        // off, which is why this package exists.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: []),
    ],
    targets: [
        .target(name: "Parakeet", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
    ]
)
