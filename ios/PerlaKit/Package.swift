// swift-tools-version:6.2
import PackageDescription

/// The screen modules keep their original project's concurrency settings
/// (MainActor by default, approachable concurrency).
let screenSettings: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("InferSendableFromCaptures"),
    .enableUpcomingFeature("GlobalActorIsolatedTypesUsability"),
    .enableUpcomingFeature("DisableOutwardActorInference"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

/// Code the iPhone app and the Mac's Perla Agent share.
let package = Package(
    name: "PerlaKit",
    platforms: [.macOS(.v14), .iOS(.v18)],
    products: [
        /// The wire protocol between the app and the agent, and the link to Herdr's engine.
        .library(name: "PerlaKit", targets: ["PerlaKit"]),
        /// Showing the Mac's screen (iOS).
        .library(name: "PerlaScreenClient", targets: ["PerlaScreenClient"]),
        /// Capturing the screen and running terminals (the Mac's agent).
        .library(name: "PerlaScreenHost", targets: ["PerlaScreenHost", "CPTY"]),
    ],
    targets: [
        .target(name: "PerlaKit"),
        // forkpty lives in C so the child between fork and exec only runs async-signal-safe code.
        .target(name: "CPTY"),
        // A software screen for a Mac with its lid closed or no monitor.
        .target(name: "CVirtualDisplay"),
        .target(
            name: "PerlaScreenHost",
            dependencies: [.target(name: "CVirtualDisplay", condition: .when(platforms: [.macOS]))],
            swiftSettings: screenSettings
        ),
        .target(name: "PerlaScreenClient", swiftSettings: screenSettings),
        .testTarget(name: "PerlaKitTests", dependencies: ["PerlaKit"]),
    ],
    swiftLanguageModes: [.v5]
)
