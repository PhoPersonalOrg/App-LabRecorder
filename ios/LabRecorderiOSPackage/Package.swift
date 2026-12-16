// swift-tools-version: 6.1
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "LabRecorderiOSFeature",
    platforms: [.iOS(.v18)],
    products: [
        .library(
            name: "LabRecorderiOSFeature",
            targets: ["LabRecorderiOSFeature"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/dropbox/SwiftyDropbox.git", from: "10.2.4"),
    ],
    targets: [
        .binaryTarget(
            name: "lsl",
            path: "../Vendor/lsl.xcframework"
        ),
        .target(
            name: "LabRecorderiOSFeature",
            dependencies: [
                "lsl",
                .product(name: "SwiftyDropbox", package: "SwiftyDropbox"),
            ],
            resources: [
                // A subdirectory named Resources makes codesign reject the bundle.
                .process("Resources/HeaderMark.png"),
                .process("Resources/HeaderMarkDev.png"),
            ]
        ),
        .testTarget(
            name: "LabRecorderiOSFeatureTests",
            dependencies: [
                "LabRecorderiOSFeature"
            ]
        ),
    ]
)
