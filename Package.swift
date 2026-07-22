// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "FloatReader",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .executable(name: "FloatReader", targets: ["FloatReader"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/weichsel/ZIPFoundation.git",
            exact: "0.9.20"
        ),
    ],
    targets: [
        .executableTarget(
            name: "FloatReader",
            dependencies: [
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
