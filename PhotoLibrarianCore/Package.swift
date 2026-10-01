// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PhotoLibrarianCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "PhotoLibrarianCore", targets: ["PhotoLibrarianCore"]),
        // `photolib`, the command line. The app bundle's copy is built by the Xcode project
        // from this library (see project.yml); `swift build --product photolib` builds one
        // here, for trying it against a test instance.
        .library(name: "PhotolibCLI", targets: ["PhotolibCLI"]),
        .executable(name: "photolib", targets: ["photolib"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        .target(
            name: "PhotoLibrarianCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .target(
            name: "PhotolibCLI",
            dependencies: [
                "PhotoLibrarianCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "photolib",
            dependencies: ["PhotolibCLI"]
        ),
        .testTarget(
            name: "PhotoLibrarianCoreTests",
            dependencies: ["PhotoLibrarianCore", "PhotolibCLI"]
        ),
    ]
)
