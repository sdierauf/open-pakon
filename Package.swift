// swift-tools-version: 6.4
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
            dependencies: ["PakonProto"],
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
            ]
        ),
        .target(
            name: "PakonImageAutoGrade",
            dependencies: ["PakonImageCore", "PakonImageContracts"],
            exclude: ["README.md"],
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
            dependencies: ["PakonImageCore", "PakonImageMetal"],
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
            name: "PakonImageFrontier",
            dependencies: ["PakonFoundation", "PakonImageCore", "PakonImageContracts", "PakonImageMetal", "PakonProto"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("Metal"),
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
                "PakonImageFrontier",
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
            dependencies: ["PakonFoundation"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonCoreScanner",
            dependencies: [
                "PakonProto",
                "PakonUSB",
                "PakonScan",
                "PakonImageCore",
                "PakonImageLive",
                "PakonCoreBase",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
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
            dependencies: ["PakonUI", "PakonUISpaces", "PakonCore", "PakonImage"],
            path: "Sources/PakonApp",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .target(
            name: "PakonTestFixtures",
            path: "Tests/PakonTestFixtures",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PakonTestSupport",
            dependencies: [
                "PakonTestFixtures",
                "PakonProto",
                "PakonUSB",
                "PakonScan",
                "PakonImage",
                "PakonImageCore",
                "PakonImageContracts",
                "PakonImageVision",
                "PakonImageLabDirector",
                "PakonCoreBase",
                "PakonCoreScanner",
                "PakonCore",
            ],
            path: "Tests/PakonTestSupport",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonSidecarTests",
            dependencies: ["PakonSidecar", "PakonFoundation", "PakonTestFixtures"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonProtoTests",
            dependencies: ["PakonProto", "PakonTestFixtures"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonUSBTests",
            dependencies: ["CPakonIOKit", "PakonUSB", "PakonProto", "PakonTestFixtures"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonScanTests",
            dependencies: ["PakonProto", "PakonUSB", "PakonScan", "PakonSidecar", "PakonTestFixtures"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonImageFrontierTests",
            dependencies: ["PakonImageFrontier", "PakonImageCore", "PakonImageContracts", "PakonProto", "PakonTestFixtures"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonImageTests",
            dependencies: [
                "PakonImage",
                "PakonImageCore",
                "PakonImageContracts",
                "PakonImageAutoGrade",
                "PakonImageVision",
                "PakonImageLabDirector",
                "PakonImageLive",
                "PakonImageMetal",
                "PakonImageOutput",
                "PakonImageColour",
                "PakonImageClean",
                "PakonImageDecode",
                "PakonProto",
                "PakonSidecar",
                "PakonScan",
                "PakonTestFixtures",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonCoreTests",
            dependencies: [
                "PakonCore",
                "PakonCoreBase",
                "PakonCoreScanner",
                "PakonImage",
                "PakonImageCore",
                "PakonImageContracts",
                "PakonImageVision",
                "PakonImageLabDirector",
                "PakonImageLive",
                "PakonSidecar",
                "PakonProto",
                "PakonScan",
                "PakonUSB",
                "PakonTestFixtures",
                "PakonTestSupport",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonUITests",
            dependencies: [
                "PakonUI",
                "PakonUITheme",
                "PakonUIAdjust",
                "PakonUISpaces",
                "PakonCore",
                "PakonCoreBase",
                "PakonImage",
                "PakonImageLive",
                "PakonSidecar",
                "PakonProto",
                "PakonScan",
                "PakonTestFixtures",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "PakonE2ETests",
            dependencies: [
                "PakonCore",
                "PakonCoreBase",
                "PakonCoreScanner",
                "PakonImage",
                "PakonImageLive",
                "PakonSidecar",
                "PakonProto",
                "PakonScan",
                "PakonUSB",
                "PakonTestFixtures",
                "PakonTestSupport",
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
