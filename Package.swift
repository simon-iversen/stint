// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Stint",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Stint", path: "Sources/Stint",
                          swiftSettings: [.unsafeFlags(["-parse-as-library"])]),
        .testTarget(name: "StintTests", dependencies: ["Stint"], path: "Tests/StintTests"),
    ],
    swiftLanguageVersions: [.v5]
)
