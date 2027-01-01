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
        .target(name: "TabfoldCore"),
        .executableTarget(name: "Tabfold", dependencies: ["TabfoldCore"]),
        .testTarget(name: "TabfoldCoreTests", dependencies: ["TabfoldCore"]),
        .testTarget(name: "TabfoldAppTests", dependencies: ["Tabfold", "TabfoldCore"])
    ]
)
