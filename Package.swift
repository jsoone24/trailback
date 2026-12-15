// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Journey",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Journey", targets: ["Journey"]), .library(name: "JourneyCore", targets: ["JourneyCore"]), .executable(name: "JourneyTool", targets: ["JourneyTool"])],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "JourneyCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "Journey", dependencies: ["JourneyCore"], resources: [.copy("Resources/Fonts"), .copy("Resources/TimeZones"), .copy("Resources/Airports"), .copy("Resources/Localization")]),
        .executableTarget(name: "JourneyTool", dependencies: ["JourneyCore"]),
        .testTarget(name: "JourneyMapPreviewTests", dependencies: ["Journey", "JourneyCore"]),
        .testTarget(name: "JourneyCoreTests", dependencies: ["JourneyCore", "CSQLite"])
    ]
)
