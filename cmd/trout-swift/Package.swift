// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "Trout",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Trout", targets: ["Trout"])
    ],
    targets: [
        .executableTarget(
            name: "Trout",
            dependencies: [],
            path: "Sources"
        )
    ]
)
