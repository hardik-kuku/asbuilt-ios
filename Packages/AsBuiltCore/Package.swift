// swift-tools-version:5.9
// AsBuiltCore: pure-Swift maths, accuracy engine and file writers.
// No Apple-only frameworks, so the unit tests also run on Linux (GitHub Actions).
import PackageDescription

let package = Package(
    name: "AsBuiltCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "AsBuiltCore", targets: ["AsBuiltCore"])
    ],
    targets: [
        .target(name: "AsBuiltCore", resources: [.copy("Resources/DXF-R2000-template.dxf")]),
        .testTarget(name: "AsBuiltCoreTests", dependencies: ["AsBuiltCore"], resources: [.copy("Fixtures")])
    ],
    swiftLanguageVersions: [.v5]
)
