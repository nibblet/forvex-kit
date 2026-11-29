// swift-tools-version: 6.0
// ForvexCore: the forVEX Core design system for the iPhone and iPad apps (Build, Train, Scan).
// See docs/DESIGN_SYSTEM.md. Apps pin it to a version tag (0.1.0, 0.2.0, ...), so a change
// here reaches an app only when that app moves its pin.
import PackageDescription

let package = Package(
    name: "ForvexCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ForvexCore", targets: ["ForvexCore"]),
    ],
    targets: [
        .target(
            name: "ForvexCore",
            path: "ios/ForvexCore/Sources/ForvexCore"
        ),
        .testTarget(
            name: "ForvexCoreTests",
            dependencies: ["ForvexCore"],
            path: "ios/ForvexCore/Tests/ForvexCoreTests"
        ),
    ]
)
