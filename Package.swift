// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Vitro",
    platforms: [.macOS(.v26)],
    targets: [
        // All private-API use lives here: scene in, CGImage out.
        .target(name: "GlassRenderer"),
        .executableTarget(
            name: "Vitro", dependencies: ["GlassRenderer"],
            // SwiftPM records the deployment target as the SDK version in LC_BUILD_VERSION. AppKit keys the
            // new (Liquid Glass) look off that field, so state the real SDK. Keep in step with `xcrun --show-sdk-version`.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "26.0", "-Xlinker", "27.2"])]),
    ],
    swiftLanguageModes: [.v5]
)
