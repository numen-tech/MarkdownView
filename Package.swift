// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "MarkdownView",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
        .tvOS(.v26),
        .watchOS(.v26),
        .visionOS(.v26),
    ],
    products: [
        .library(name: "MarkdownView", targets: ["MarkdownView"]),
        // The copy the formulas are drawn with, for an app that draws some itself.
        .library(name: "SwiftMath", targets: ["SwiftMath"]),
    ],
    traits: [
        "LaTeX",
        .default(enabledTraits: ["LaTeX"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.8.0"),
        .package(url: "https://github.com/raspu/Highlightr.git", from: "2.3.0"),
        .package(url: "https://github.com/LiYanan2004/RichText.git", from: "1.0.0"),
    ],
    targets: [
        .target(
            name: "MarkdownView",
            dependencies: [
                .product(
                    name: "Markdown",
                    package: "swift-markdown"
                ),
                .product(
                    name: "Highlightr",
                    package: "Highlightr",
                    condition: .when(platforms: [.iOS, .macOS])
                ),
                .target(
                    name: "SwiftMath",
                    condition: .when(platforms: [.iOS, .macOS], traits: ["LaTeX"])
                ),
                .product(
                    name: "RichText",
                    package: "RichText",
                    condition: .when(platforms: [.iOS, .macOS])
                ),
            ],
            swiftSettings: [
                .define(
                    "ENABLE_MATH_RENDERING",
                    .when(platforms: [.iOS, .macOS], traits: ["LaTeX"])
                ),
            ]
        ),
        // SwiftMath 1.7.3 with crash fixes (Vendor/SwiftMath/README.md).
        .target(
            name: "SwiftMath",
            path: "Vendor/SwiftMath/Sources/SwiftMath",
            resources: [.copy("mathFonts.bundle")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "SwiftMathTests",
            dependencies: ["SwiftMath"],
            path: "Vendor/SwiftMath/Tests/SwiftMathTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MarkdownViewTests",
            dependencies: [
                "MarkdownView",
                .product(
                    name: "Markdown",
                    package: "swift-markdown"
                ),
                .product(
                    name: "RichText",
                    package: "RichText",
                    condition: .when(platforms: [.iOS, .macOS])
                ),
            ],
            path: "Tests/MarkdownViewTests",
            swiftSettings: [
                .define(
                    "ENABLE_MATH_RENDERING",
                    .when(platforms: [.iOS, .macOS], traits: ["LaTeX"])
                ),
            ]
        ),
    ]
)
