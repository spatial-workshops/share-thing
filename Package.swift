// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ShareThing",
    platforms: [.macOS(.v13)],
    targets: [
        // Identity, encryption, networking, storage, and file previews. No UI.
        .target(name: "ShareThingCore"),
        // The SwiftUI app.
        .executableTarget(name: "ShareThing", dependencies: ["ShareThingCore"]),
        .testTarget(name: "ShareThingCoreTests", dependencies: ["ShareThingCore"]),
        .testTarget(name: "ShareThingTests", dependencies: ["ShareThing", "ShareThingCore"]),
    ]
)
