// swift-tools-version: 5.9

import PackageDescription

// media_kit_video depends on this package by its name, and on its product Mpv.
let package = Package(
    name: "media_kit_libs_ios_video",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "media-kit-libs-ios-video", targets: ["media_kit_libs_ios_video", "Mpv"]),
        .library(name: "Mpv", targets: ["Mpv"]),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        // ../libmpv/build.sh's (moon run app:libmpv-ios).
        .binaryTarget(name: "Mpv", path: "Mpv.xcframework.zip"),
        .target(
            name: "media_kit_libs_ios_video",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                "Mpv",
            ],
            resources: [
                .process("PrivacyInfo.xcprivacy")
            ]
        ),
    ]
)
