// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "UTubeMac",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .executable(name: "utube-mac", targets: ["UTubeMac"])
    ],
    targets: [
        .executableTarget(
            name: "UTubeMac",
            path: "Sources/UTubeMac",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("MediaToolbox"),
                .linkedFramework("Carbon"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Network")
            ]
        )
    ]
)
