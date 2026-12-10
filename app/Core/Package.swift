// swift-tools-version: 6.0
// All Minimal Sync contract logic: secret, keys, signing, encryption, payloads.
// Test on the Mac with `swift test`, or on a simulator or iPhone with xcodebuild (app/README.md).
import PackageDescription

let package = Package(
    name: "MinimalSyncCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "MinimalSyncCore", targets: ["MinimalSyncCore"])],
    targets: [
        .target(name: "MinimalSyncCore"),
        // Spec/ holds symlinks to spec/ files, so they are bundled and the tests also run on a phone.
        .testTarget(name: "MinimalSyncCoreTests", dependencies: ["MinimalSyncCore"], resources: [.process("Spec")]),
    ]
)
