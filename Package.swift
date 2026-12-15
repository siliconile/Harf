// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Harf",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Harf", targets: ["Harf"])],
    dependencies: [
        .package(url: "https://github.com/dduan/TOMLDecoder.git", exact: "0.4.5"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6", traits: [])
    ],
    targets: [
        .executableTarget(
            name: "Harf", dependencies: ["SwiftTerm", "TOMLDecoder"], path: ".",
            exclude: ["Tests", "Assets", "Scripts/build-app.sh", "Scripts/demo.sh", "Info.plist",
                      "README.md", "CONTRIBUTING.md", "FEASIBILITY.md", "LICENSE"],
            sources: ["Sources/Harf"], resources: [.copy("Scripts/ShellIntegration")]
        ),
        .testTarget(name: "HarfTests", dependencies: ["Harf", "SwiftTerm"])
    ]
)
