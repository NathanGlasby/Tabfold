// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tabfold",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Tabfold", targets: ["Tabfold"]),
        .library(name: "TabfoldCore", targets: ["TabfoldCore"])
    ],
    targets: [
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.2/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "0510ce38ba0f7404ea1898c90eb6126990f995fca74e6d0e6145651e5896fa68"
        ),
        .target(name: "TabfoldCore"),
        .executableTarget(name: "Tabfold", dependencies: ["TabfoldCore", "Sparkle"]),
        .testTarget(name: "TabfoldCoreTests", dependencies: ["TabfoldCore"]),
        .testTarget(name: "TabfoldAppTests", dependencies: ["Tabfold", "TabfoldCore"])
    ]
)
