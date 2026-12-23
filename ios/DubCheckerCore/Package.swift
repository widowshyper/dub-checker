// swift-tools-version: 5.9
import PackageDescription

// Everything the app does apart from its screens: talking to Sonarr and AniList, and deciding which group
// each season belongs in. It only needs Foundation, so it's also tested on Linux (`swift test`).
let package = Package(
    name: "DubCheckerCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "DubCheckerCore", targets: ["DubCheckerCore"])],
    targets: [
        .target(name: "DubCheckerCore"),
        .testTarget(name: "DubCheckerCoreTests", dependencies: ["DubCheckerCore"], resources: [.copy("Fixtures")]),
    ]
)
