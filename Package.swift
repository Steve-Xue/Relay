// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RelayWorkbench",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "RelayWorkbench", targets: ["RelayWorkbench"]),
        .executable(name: "RelayDelegation", targets: ["RelayDelegation"])
    ],
    dependencies: [.package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.20.0")],
    targets: [
        .target(name: "RelayCore"),
        .executableTarget(name: "RelayDelegation", dependencies: ["RelayCore"]),
        .executableTarget(name: "RelayWorkbench", dependencies: ["RelayCore", .product(name: "SwiftTerm", package: "SwiftTerm")]),
        .testTarget(name: "RelayCoreTests", dependencies: ["RelayCore"]),
        .testTarget(name: "RelayUITests", dependencies: ["RelayWorkbench", "RelayCore"])
    ],
    swiftLanguageModes: [.v5]
)
