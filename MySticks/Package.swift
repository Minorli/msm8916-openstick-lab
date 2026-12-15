// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MySticks",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "MySticks", targets: ["MySticks"])
    ],
    targets: [
        .executableTarget(
            name: "MySticks",
            path: "Sources/MySticks",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts"),
                .linkedFramework("IOKit"),
                .linkedFramework("Network"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .testTarget(name: "MySticksTests", dependencies: ["MySticks"])
    ]
)
