// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenPakon",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "PakonProto", targets: ["PakonProto"]),
        .library(name: "PakonUSB", targets: ["PakonUSB"]),
        .library(name: "PakonScan", targets: ["PakonScan"]),
        .library(name: "PakonSidecar", targets: ["PakonSidecar"]),
        .library(name: "PakonImage", targets: ["PakonImage"]),
        .library(name: "PakonCore", targets: ["PakonCore"]),
        .library(name: "PakonUI", targets: ["PakonUI"]),
        .executable(name: "Pakon", targets: ["Pakon"]),
    ],
    targets: [
        .target(
            name: "CPakonIOKit",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .target(
            name: "PakonSidecar",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonProto",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonUSB",
            dependencies: ["CPakonIOKit", "PakonProto"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonScan",
            dependencies: ["PakonProto", "PakonUSB", "PakonSidecar"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonImage",
            dependencies: ["PakonProto", "PakonSidecar", "PakonScan"],
            resources: [.copy("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("Metal"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("ImageIO"),
                .linkedFramework("ColorSync"),
            ]
        ),
        .target(
            name: "PakonCore",
            dependencies: ["PakonProto", "PakonUSB", "PakonScan", "PakonSidecar", "PakonImage"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonUI",
            dependencies: ["PakonCore", "PakonImage", "PakonScan", "PakonUSB", "PakonProto", "PakonSidecar"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .executableTarget(
            name: "Pakon",
            dependencies: ["PakonUI", "PakonCore", "PakonImage", "PakonScan", "PakonUSB", "PakonProto", "PakonSidecar"],
            path: "Sources/PakonApp",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .testTarget(
            name: "PakonSidecarTests",
            dependencies: ["PakonSidecar"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonProtoTests",
            dependencies: ["PakonProto"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonScanTests",
            dependencies: ["PakonProto", "PakonUSB", "PakonScan", "PakonSidecar"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonImageTests",
            dependencies: ["PakonImage", "PakonProto", "PakonSidecar", "PakonScan"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonAppTests",
            dependencies: ["PakonUI", "PakonCore", "PakonImage", "PakonSidecar", "PakonProto", "PakonScan", "PakonUSB"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
