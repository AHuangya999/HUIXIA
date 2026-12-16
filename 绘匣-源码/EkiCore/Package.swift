// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EkiCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "EkiCore", targets: ["EkiCore"])
    ],
    targets: [
        .target(
            name: "CInflate",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("bz2")
            ]
        ),
        .target(
            name: "EkiCore",
            dependencies: ["CInflate"],
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("bz2")
            ]
        ),
        .testTarget(
            name: "EkiCoreTests",
            dependencies: ["EkiCore"]
        )
    ]
)
