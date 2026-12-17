// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Win11Shell",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "Win11ShellCore", targets: ["Win11ShellCore"]),
        .library(name: "Win11ShellUI", targets: ["Win11ShellUI"]),
        .executable(name: "Win11ShellApp", targets: ["Win11ShellApp"])
    ],
    targets: [
        .target(
            name: "Win11ShellCore",
            dependencies: []
        ),
        .target(name: "Win11ShellUI", dependencies: ["Win11ShellCore"]),
        .executableTarget(
            name: "Win11ShellApp",
            dependencies: ["Win11ShellCore", "Win11ShellUI"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("IOKit"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision")
            ]
        ),
        .testTarget(
            name: "Win11ShellCoreTests",
            dependencies: ["Win11ShellCore"]
        ),
        .testTarget(
            name: "Win11ShellUITests",
            dependencies: ["Win11ShellUI"]
        ),
        .testTarget(
            name: "Win11ShellAppTests",
            dependencies: ["Win11ShellApp", "Win11ShellCore"]
        )
    ]
)
