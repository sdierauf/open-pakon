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
        ),
        .target(
            name: "PakonImageContracts",
            dependencies: ["PakonProto"],
        ),
        .target(
            name: "PakonSidecar",
            dependencies: ["PakonFoundation"],
        ),
        .target(
            name: "PakonProto",
            dependencies: ["PakonFoundation"],
        ),
        .target(
            name: "PakonUSB",
            dependencies: ["CPakonIOKit", "PakonProto"],
        ),
        .target(
            name: "PakonScan",
            dependencies: ["PakonProto", "PakonUSB", "PakonSidecar"],
        ),
        .target(
            name: "PakonImageCore",
            dependencies: ["PakonFoundation", "PakonProto", "PakonSidecar", "PakonImageContracts"],
            resources: [.copy("Resources")],
            linkerSettings: [
                .linkedFramework("Accelerate"),
            ]
        ),
        .target(
            name: "PakonImageMetal",
            dependencies: ["PakonImageCore"],
            linkerSettings: [
                .linkedFramework("Metal"),
            ]
        ),
        .target(
            name: "PakonImageAutoGrade",
            dependencies: ["PakonImageCore", "PakonImageContracts"],
            exclude: ["README.md"],
            linkerSettings: [
                .linkedFramework("Accelerate"),
            ]
        ),
        .target(
            name: "PakonImageVision",
            dependencies: ["PakonImageCore", "PakonImageContracts", "PakonImageAutoGrade"],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Vision"),
            ]
        ),
        .target(
            name: "PakonImageLabDirector",
            dependencies: ["PakonImageCore", "PakonImageContracts", "PakonImageAutoGrade"],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("FoundationModels"),
            ]
        ),
        .target(
            name: "PakonImageDecode",
            dependencies: ["PakonProto", "PakonSidecar", "PakonImageCore"],
            linkerSettings: [
                .linkedFramework("Accelerate"),
            ]
        ),
        .target(
            name: "PakonImageOutput",
            dependencies: ["PakonFoundation", "PakonSidecar", "PakonImageCore"],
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
            linkerSettings: [
                .linkedFramework("Accelerate"),
            ]
        ),
        .target(
            name: "PakonImageClean",
            dependencies: ["PakonImageCore", "PakonImageMetal"],
        ),
        .target(
            name: "PakonImageLive",
            dependencies: ["PakonProto", "PakonImageCore", "PakonImageDecode", "PakonImageColour"],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .target(
            name: "PakonImageFrontier",
            dependencies: ["PakonFoundation", "PakonImageCore", "PakonImageContracts", "PakonImageMetal", "PakonProto"],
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
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .target(
            name: "PakonCore",
            dependencies: ["PakonFoundation", "PakonProto", "PakonScan", "PakonSidecar", "PakonImage", "PakonImageContracts", "PakonImageVision", "PakonImageLabDirector", "PakonCoreBase", "PakonCoreScanner"],
        ),
        .target(
            name: "PakonUITheme",
            dependencies: ["PakonCoreBase"],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
            ]
        ),
        .target(
            name: "PakonUIAdjust",
            dependencies: ["PakonCore", "PakonImage", "PakonProto", "PakonUITheme"],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
            ]
        ),
        .target(
            name: "PakonUISpaces",
            dependencies: ["PakonCore", "PakonImage", "PakonProto", "PakonUITheme"],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .target(
            name: "PakonUI",
            dependencies: ["PakonCore", "PakonImage", "PakonUITheme", "PakonUIAdjust", "PakonUISpaces"],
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
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .target(
            name: "PakonTestFixtures",
            path: "Tests/PakonTestFixtures",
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
        ),
        .testTarget(
            name: "PakonSidecarTests",
            dependencies: ["PakonSidecar", "PakonFoundation", "PakonTestFixtures"],
        ),
        .testTarget(
            name: "PakonProtoTests",
            dependencies: ["PakonProto", "PakonTestFixtures"],
        ),
        .testTarget(
            name: "PakonUSBTests",
            dependencies: ["CPakonIOKit", "PakonUSB", "PakonProto", "PakonTestFixtures"],
        ),
        .testTarget(
            name: "PakonScanTests",
            dependencies: ["PakonProto", "PakonUSB", "PakonScan", "PakonSidecar", "PakonTestFixtures"],
        ),
        .testTarget(
            name: "PakonImageFrontierTests",
            dependencies: ["PakonImageFrontier", "PakonImageCore", "PakonImageContracts", "PakonProto", "PakonTestFixtures"],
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
        ),
    ]
)
