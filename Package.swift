// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Strata",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Strata", targets: ["Strata"]),
    ],
    targets: [
        .target(
            name: "StrataCore",
            path: "Sources/StrataCore",
            resources: [.copy("Shaders/Strata.metal")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Strata",
            dependencies: ["StrataCore"],
            path: "Sources/Strata",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
