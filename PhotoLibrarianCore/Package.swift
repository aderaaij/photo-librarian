// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PhotoLibrarianCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "PhotoLibrarianCore", targets: ["PhotoLibrarianCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(
            name: "PhotoLibrarianCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "PhotoLibrarianCoreTests",
            dependencies: ["PhotoLibrarianCore"]
        ),
    ]
)
