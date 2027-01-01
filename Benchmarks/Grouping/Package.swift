// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GroupingBenchmark",
    platforms: [.macOS("26.0")],
    dependencies: [.package(name: "Tabfold", path: "../..")],
    targets: [
        .executableTarget(name: "GroupingBenchmark",
                          dependencies: [.product(name: "TabfoldCore", package: "Tabfold")],
                          resources: [.process("Cases")]),
        .testTarget(name: "GroupingBenchmarkTests", dependencies: ["GroupingBenchmark"])
    ]
)
