// swift-tools-version:5.9
// SwiftPM is used for unit tests of the pure logic only (`swift test`).
// The app itself is built by ./build.sh (swiftc + hand-written bundle) so it needs no Xcode project.
import PackageDescription

let package = Package(
    name: "Kofein",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "KofeinCore", path: "Sources/KofeinCore"),
        .testTarget(name: "KofeinCoreTests", dependencies: ["KofeinCore"], path: "Tests/KofeinCoreTests"),
    ]
)
