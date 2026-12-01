// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Tandem",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Tandem", targets: ["Tandem"]),
        .executable(name: "tandem-cli", targets: ["tandem-cli"]),
    ],
    targets: [
        .target(name: "TandemKit"),
        .target(name: "TandemUI", dependencies: ["TandemKit"], resources: [.process("Resources")]),
        .executableTarget(name: "Tandem", dependencies: ["TandemUI", "TandemKit"]),
        .executableTarget(name: "tandem-cli", dependencies: ["TandemKit"]),
        .executableTarget(name: "tandem-selftest", dependencies: ["TandemKit"]),
        .executableTarget(name: "tandem-snap", dependencies: ["TandemUI", "TandemKit"]),
    ],
    swiftLanguageModes: [.v5]
)
