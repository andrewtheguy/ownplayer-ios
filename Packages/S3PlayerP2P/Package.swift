// swift-tools-version:5.9
import Foundation
import PackageDescription

// Delivers the P2P client core, libs3player-app.xcframework (the Rust crate
// crates/s3player-p2p of the sibling ../s3player, built by its build-apple.sh
// and released as libs3player-apple.xcframework.zip), as a Swift package
// binary target. The app references this package by local path.
//
// Default: download the pinned release zip by URL + checksum (reproducible).
// Bump the pin with scripts/bump-xcframework.sh <tag>; it also updates
// S3PLAYER_CORE_VERSION in project.yml. The app's own MARKETING_VERSION is
// independent and is not touched.
//
// Local core dev: set S3PLAYER_LOCAL_XCFRAMEWORK=1 to link a locally built
// xcframework instead. SwiftPM forbids binary-target paths outside the
// package root, so the local build is reached through the committed relative
// symlink local/libs3player-app.xcframework, which points at the sibling's
// dist/apple. Set it for both steps, since the choice is made when the
// project is generated:
//   S3PLAYER_LOCAL_XCFRAMEWORK=1 xcodegen generate
//   S3PLAYER_LOCAL_XCFRAMEWORK=1 xcodebuild ...

func localBinaryTarget() -> Target? {
    guard ProcessInfo.processInfo.environment["S3PLAYER_LOCAL_XCFRAMEWORK"] == "1"
    else { return nil }
    return .binaryTarget(name: "libs3player-app", path: "local/libs3player-app.xcframework")
}

let binaryTarget = localBinaryTarget() ?? .binaryTarget(
    name: "libs3player-app",
    url: "https://github.com/andrewtheguy/s3player/releases/download/v0.0.10/libs3player-apple.xcframework.zip",
    checksum: "a9bab503f7585b4435d600a938a74bbf4f68a4c557d878f61c69d8516773c25d"
)

let package = Package(
    name: "S3PlayerP2P",
    products: [
        .library(name: "libs3player-app", targets: ["libs3player-app"]),
    ],
    targets: [binaryTarget]
)
