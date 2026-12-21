// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenPakon",
    platforms: [
        .macOS("27.0")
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
            name: "PakonFoundation",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonImageContracts",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonSidecar",
            dependencies: ["PakonFoundation"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonProto",
            dependencies: ["PakonFoundation"],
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
            name: "PakonImageCore",
            dependencies: ["PakonFoundation", "PakonProto", "PakonSidecar", "PakonImageContracts"],
            resources: [.copy("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("Accelerate"),
            ]
        ),
        .target(
            name: "PakonImageMetal",
            dependencies: ["PakonImageCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("CoreML"),
                .linkedFramework("Accelerate"),
            ]
        ),
        .target(
            name: "PakonImageAutoGrade",
            dependencies: ["PakonImageCore", "PakonImageContracts"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("Accelerate"),
            ]
        ),
        .target(
            name: "PakonImageVision",
            dependencies: ["PakonImageCore", "PakonImageContracts", "PakonImageAutoGrade"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Vision"),
            ]
        ),
        .target(
            name: "PakonImageLabDirector",
            dependencies: ["PakonImageCore", "PakonImageContracts", "PakonImageAutoGrade"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("FoundationModels"),
            ]
        ),
        .target(
            name: "PakonImageDecode",
            dependencies: ["PakonProto", "PakonSidecar", "PakonImageCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("Accelerate"),
            ]
        ),
        .target(
            name: "PakonImageOutput",
            dependencies: ["PakonFoundation", "PakonSidecar", "PakonImageCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .target(
            name: "PakonImageColour",
            dependencies: ["PakonImageCore", "PakonImageMetal"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("Accelerate"),
            ]
        ),
        .target(
            name: "PakonImageClean",
            dependencies: ["PakonProto", "PakonSidecar", "PakonImageCore", "PakonImageMetal", "PakonImageDecode"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonImageLive",
            dependencies: ["PakonProto", "PakonImageCore", "PakonImageDecode", "PakonImageColour"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .target(
            name: "PakonImage",
            dependencies: [
                "PakonProto",
                "PakonSidecar",
                "PakonImageCore",
                "PakonImageContracts",
                "PakonImageMetal",
                "PakonImageAutoGrade",
                "PakonImageDecode",
                "PakonImageOutput",
                "PakonImageColour",
                "PakonImageClean",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("Metal"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("ImageIO"),
            ]
        ),
        .target(
            name: "PakonCoreBase",
            dependencies: ["PakonProto", "PakonUSB", "PakonScan", "PakonImageCore", "PakonImageAutoGrade"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonCoreScanner",
            dependencies: [
                "PakonProto",
                "PakonUSB",
                "PakonScan",
                "PakonSidecar",
                "PakonImageCore",
                "PakonImageOutput",
                "PakonImageLive",
                "PakonCoreBase",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .target(
            name: "PakonCore",
            dependencies: ["PakonFoundation", "PakonProto", "PakonScan", "PakonSidecar", "PakonImage", "PakonImageContracts", "PakonImageVision", "PakonImageLabDirector", "PakonCoreBase", "PakonCoreScanner"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonUITheme",
            dependencies: ["PakonCoreBase"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
            ]
        ),
        .target(
            name: "PakonUIAdjust",
            dependencies: ["PakonCore", "PakonImage", "PakonProto", "PakonUITheme"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
            ]
        ),
        .target(
            name: "PakonUISpaces",
            dependencies: ["PakonCore", "PakonImage", "PakonProto", "PakonUITheme"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .target(
            name: "PakonUI",
            dependencies: ["PakonCore", "PakonImage", "PakonUITheme", "PakonUIAdjust", "PakonUISpaces"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .executableTarget(
            name: "Pakon",
            dependencies: ["PakonUI", "PakonCore", "PakonImage"],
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
            dependencies: ["PakonImage", "PakonImageAutoGrade", "PakonImageVision", "PakonImageLabDirector", "PakonImageLive", "PakonImageMetal", "PakonProto", "PakonSidecar", "PakonScan"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonAppTests",
            dependencies: ["PakonUI", "PakonCore", "PakonImage", "PakonImageLive", "PakonImageVision", "PakonImageLabDirector", "PakonSidecar", "PakonProto", "PakonScan", "PakonUSB"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
