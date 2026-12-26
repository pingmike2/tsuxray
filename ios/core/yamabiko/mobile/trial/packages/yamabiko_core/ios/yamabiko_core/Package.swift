// swift-tools-version: 5.9
// The plugin as a Swift package. The Go framework is not in the repository:
// it is built from package mobile with gomobile and put in Frameworks before
// the application is built (see mobile/README.md).

import PackageDescription

let package = Package(
    name: "yamabiko_core",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "yamabiko-core", targets: ["yamabiko_core"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        .binaryTarget(name: "Yamabiko", path: "Frameworks/Yamabiko.xcframework"),
        .target(
            name: "yamabiko_core",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                "Yamabiko"
            ],
            exclude: ["PrivacyInfo.xcprivacy"],
            linkerSettings: [
                .linkedLibrary("resolv")
            ]
        )
    ]
)
