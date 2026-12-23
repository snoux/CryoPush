// swift-tools-version: 6.4
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "CryoPush",
    platforms: [.iOS(.v15), .macOS(.v13)],
    products: [
        .library(
            name: "CryoPush",
            targets: ["CryoPush"]
        ),
    ],
    targets: [
        .target(
            name: "CryoPush",
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
        .testTarget(
            name: "CryoPushTests",
            dependencies: ["CryoPush"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
        ),
    ]
)
