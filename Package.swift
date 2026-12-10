// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "mMTP",
    defaultLocalization: "fr",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "mMTP", targets: ["mMTP"])
    ],
    targets: [
        .executableTarget(
            name: "mMTP",
            path: "Sources/mMTP",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOKit"),
                .linkedFramework("Network"),
                .linkedFramework("NetFS"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "mMTPTests",
            dependencies: ["mMTP"],
            path: "Tests/mMTPTests"
        )
    ]
)
