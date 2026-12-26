// swift-tools-version: 6.2
import PackageDescription

// Built by tools/linux/assemble.py from the app's own files. Shims stand in for the few Apple types they use.
let app: [SwiftSetting] = [.defaultIsolation(MainActor.self), .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                           .enableUpcomingFeature("InferIsolatedConformances")]
let package = Package(name: "DuoRemote", targets: [
    .target(name: "CoreGraphics"),
    .target(name: "Darwin"),
    .target(name: "UIKit", dependencies: ["CoreGraphics"]),
    .target(name: "RoyalVNCKit", dependencies: ["CoreGraphics"], swiftSettings: [.swiftLanguageMode(.v5)]),
    .target(name: "DuoRemote", dependencies: ["CoreGraphics", "UIKit", "RoyalVNCKit", "Darwin"], swiftSettings: app),
    .testTarget(name: "DuoRemoteTests", dependencies: ["DuoRemote", "CoreGraphics", "UIKit", "RoyalVNCKit"], swiftSettings: app),
])
