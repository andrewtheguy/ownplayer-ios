// swift-tools-version:5.9
import Foundation
import PackageDescription

// Delivers the P2P client core, libownplayer-app.xcframework (the Rust crate
// crates/ownplayer-core of the sibling ../ownplayer, built by its build-apple.sh
// and released as libownplayer-apple.xcframework.zip), as a Swift package
// binary target. The app references this package by local path.
//
// Default: download the pinned release zip by URL + checksum (reproducible).
// Bump the pin with scripts/bump-xcframework.sh <tag>; it also updates
// OWNPLAYER_CORE_VERSION in project.yml. The app's own MARKETING_VERSION is
// independent and is not touched.
//
// Local core dev: set OWNPLAYER_LOCAL_XCFRAMEWORK=1 to link a locally built
// xcframework instead. SwiftPM forbids binary-target paths outside the
// package root, so the local build is reached through the committed relative
// symlink local/libownplayer-app.xcframework, which points at the sibling's
// dist/apple. Set it for both steps, since the choice is made when the
// project is generated:
//   OWNPLAYER_LOCAL_XCFRAMEWORK=1 xcodegen generate
//   OWNPLAYER_LOCAL_XCFRAMEWORK=1 xcodebuild ...

func localBinaryTarget() -> Target? {
    guard ProcessInfo.processInfo.environment["OWNPLAYER_LOCAL_XCFRAMEWORK"] == "1"
    else { return nil }
    return .binaryTarget(name: "libownplayer-app", path: "local/libownplayer-app.xcframework")
}

let binaryTarget = localBinaryTarget() ?? .binaryTarget(
    name: "libownplayer-app",
    url: "https://github.com/andrewtheguy/ownplayer/releases/download/v0.3.0/libownplayer-apple.xcframework.zip",
    checksum: "845ae82f7cd58cac1106670a358e1f88b73c5bdcae0fe13f1eb5cbda37c12198"
)

let package = Package(
    name: "OwnPlayerP2P",
    products: [
        .library(name: "libownplayer-app", targets: ["libownplayer-app"]),
    ],
    targets: [binaryTarget]
)
