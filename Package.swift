// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "NotchTune",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "NotchTuneCore",
            targets: ["NotchTuneCore"]
        ),
        .executable(
            name: "NotchTuneHooks",
            targets: ["NotchTuneHooks"]
        ),
        .executable(
            name: "NotchTuneSetup",
            targets: ["NotchTuneSetup"]
        ),
        .executable(
            name: "NotchTuneApp",
            targets: ["NotchTuneApp"]
        ),
        .executable(
            name: "NotchTuneFanHelper",
            targets: ["NotchTuneFanHelper"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/gonzalezreal/swift-markdown-ui", from: "2.4.1"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.4"),
    ],
    targets: [
        .target(
            name: "NotchTuneCore"
        ),
        // SMC fan control shared by the app and its privileged helper: the
        // SMC transport, the per-Mac write sequences, the helper's XPC
        // protocol and command handler. No UI, no app state.
        .target(
            name: "NotchTuneFanKit"
        ),
        // The root helper that writes fan settings to the SMC; installed once
        // to /Library/PrivilegedHelperTools by the app (see FanHelperInstaller).
        .executableTarget(
            name: "NotchTuneFanHelper",
            dependencies: ["NotchTuneFanKit"]
        ),
        // Keeps AirPods in 48 kHz High Stereo while the mic is in use, and
        // Instant Mic. Ported from Airband (MIT, see THIRD_PARTY_NOTICES.md)
        // and kept in its original Swift 5 language mode.
        .target(
            name: "NotchTuneHighStereo",
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        // The volume mixer's audio-thread code and process tap. C and
        // Objective-C, so the realtime callback never enters the Swift runtime.
        .target(
            name: "NotchTuneAudioTap",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("Foundation"),
            ]
        ),
        .executableTarget(
            name: "NotchTuneHooks",
            dependencies: ["NotchTuneCore"]
        ),
        .executableTarget(
            name: "NotchTuneSetup",
            dependencies: ["NotchTuneCore"]
        ),
        // IOKit's per-device keyboard and mouse properties, for Super Key and
        // Pointer Acceleration (headers only).
        .systemLibrary(
            name: "HIDEventSystem",
            path: "Sources/HIDEventSystem"
        ),
        .executableTarget(
            name: "NotchTuneApp",
            dependencies: [
                "NotchTuneCore",
                "NotchTuneFanKit",
                "NotchTuneHighStereo",
                "NotchTuneAudioTap",
                "HIDEventSystem",
                .product(name: "MarkdownUI", package: "swift-markdown-ui"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "NotchTuneCoreTests",
            dependencies: ["NotchTuneCore"]
        ),
        .testTarget(
            name: "NotchTuneHighStereoTests",
            dependencies: ["NotchTuneHighStereo"],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        .testTarget(
            name: "NotchTuneAppTests",
            dependencies: ["NotchTuneApp", "NotchTuneCore", "NotchTuneFanKit", "NotchTuneHighStereo", "NotchTuneAudioTap"]
        ),
    ]
)
