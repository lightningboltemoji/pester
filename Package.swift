// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "pester",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "pester", targets: ["pester"]),
    ],
    targets: [
        .target(
            name: "PesterCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
        .executableTarget(name: "pester", dependencies: ["PesterCore"]),
        .testTarget(name: "PesterCoreTests", dependencies: ["PesterCore"]),
    ]
)
