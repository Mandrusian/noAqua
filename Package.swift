// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "noAqua",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "NoAquaCore", targets: ["NoAquaCore"]),
        .executable(name: "NoAquaApp", targets: ["NoAquaApp"]),
        .executable(name: "noaqua", targets: ["NoAquaCLI"])
    ],
    targets: [
        .target(
            name: "NoAquaCore",
            path: "Sources/NoAquaCore",
            linkerSettings: [
                .linkedLibrary("z")
            ]
        ),
        .executableTarget(
            name: "NoAquaApp",
            dependencies: ["NoAquaCore"],
            path: "Sources/NoAquaApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Network"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices")
            ]
        ),
        .executableTarget(
            name: "NoAquaCLI",
            dependencies: ["NoAquaCore"],
            path: "Sources/NoAquaCLI"
        ),
        .testTarget(
            name: "NoAquaCoreTests",
            dependencies: ["NoAquaCore"],
            path: "Tests/NoAquaCoreTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
