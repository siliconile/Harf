// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Harf",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Harf", targets: ["Harf"])],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6", traits: [])
    ],
    targets: [
        .executableTarget(name: "Harf", dependencies: ["SwiftTerm"]),
        .testTarget(name: "HarfTests", dependencies: ["Harf", "SwiftTerm"])
    ]
)
