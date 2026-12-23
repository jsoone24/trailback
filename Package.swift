// swift-tools-version: 6.0
import PackageDescription

// The Mac app, its developer tool and the tests that need the app build only on macOS. Elsewhere
// (Windows, Linux) the package is the core, trailbackd and their tests.
#if os(macOS)
let macProducts: [Product] = [.executable(name: "Journey", targets: ["Journey"]), .executable(name: "JourneyTool", targets: ["JourneyTool"])]
let macTargets: [Target] = [
    .executableTarget(name: "Journey", dependencies: ["JourneyCore"], resources: [.copy("Resources/Fonts"), .copy("Resources/TimeZones"), .copy("Resources/Airports"), .copy("Resources/Localization")]),
    .executableTarget(name: "JourneyTool", dependencies: ["JourneyCore"]),
    .testTarget(name: "JourneyMapPreviewTests", dependencies: ["Journey", "JourneyCore"])
]
#else
let macProducts: [Product] = []
let macTargets: [Target] = []
#endif

let package = Package(
    name: "Journey",
    platforms: [.macOS(.v14)],
    products: macProducts + [.library(name: "JourneyCore", targets: ["JourneyCore"]),
                .library(name: "TrailbackService", targets: ["TrailbackService"]), .executable(name: "trailbackd", targets: ["trailbackd"])],
    dependencies: [
        // SHA-256 and the like. On Apple platforms `Crypto` is CryptoKit itself; elsewhere (Windows,
        // Linux) it is the same API built from BoringSSL.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0")
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        // Apple's open-source LZFSE, for platforms without the Compression framework (see its README).
        .target(name: "CLZFSE", exclude: ["LICENSE", "README.md"]),
        // stb image decoding, resizing and JPEG writing, for platforms without ImageIO (see its README).
        .target(name: "CStbImage", exclude: ["README.md"]),
        .target(name: "CWIC", exclude: ["README.md"], linkerSettings: [.linkedLibrary("windowscodecs", .when(platforms: [.windows])), .linkedLibrary("ole32", .when(platforms: [.windows]))]),
        // Windows' built-in OCR (Windows.Media.Ocr) through C++/WinRT, for Windows (Vision does this on the Mac).
        .target(name: "CWinOCR", exclude: ["README.md"], linkerSettings: [.linkedLibrary("windowsapp", .when(platforms: [.windows]))]),
        // ONNX Runtime, loaded at run time, for the photo feature model on Windows and Linux (see its README).
        .target(name: "COnnx", exclude: ["README.md", "onnxruntime/LICENSE"], linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
        // libheif, loaded at run time, for HEIC on Windows PCs without Microsoft's HEIF/HEVC extensions (see its README).
        .target(name: "CVolumeID", linkerSettings: [.linkedLibrary("ws2_32", .when(platforms: [.windows]))]),
        .target(name: "CTurboJPEG", exclude: ["README.md"], linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
        .target(name: "CHeifRuntime", exclude: ["README.md"], linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
        .target(name: "JourneyCore", dependencies: [.target(name: "CHeifRuntime", condition: .when(platforms: [.linux, .windows])), .target(name: "COnnx", condition: .when(platforms: [.linux, .windows])), "CSQLite", .target(name: "CLZFSE", condition: .when(platforms: [.linux, .windows])), .target(name: "CStbImage", condition: .when(platforms: [.linux, .windows])), .target(name: "CTurboJPEG", condition: .when(platforms: [.linux])), .target(name: "CWIC", condition: .when(platforms: [.windows])), .target(name: "CWinOCR", condition: .when(platforms: [.windows])), .target(name: "CVolumeID", condition: .when(platforms: [.windows])), .product(name: "Crypto", package: "swift-crypto")]),
        // The core without a screen, for the Windows web screen (and any other): JSON-RPC over standard input/output.
        .target(name: "TrailbackService", dependencies: ["JourneyCore"]),
        // HEIC/HEIF pixels from the system libheif, linked, for Linux (ImageIO does this on the Mac).
        .systemLibrary(name: "CHeif", pkgConfig: "libheif", providers: [.apt(["libheif-dev"])]),
        // The system Tesseract, loaded at run time, for reading text in photos on Linux (Vision on the Mac).
        .target(name: "CTesseract", linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux])), .linkedLibrary("pthread", .when(platforms: [.linux]))]),
        .target(name: "LinuxImaging", dependencies: ["JourneyCore", .target(name: "CHeif", condition: .when(platforms: [.linux])), .target(name: "CTesseract", condition: .when(platforms: [.linux]))]),
        .executableTarget(name: "trailbackd", dependencies: ["TrailbackService", .target(name: "LinuxImaging", condition: .when(platforms: [.linux]))]),
        .testTarget(name: "JourneyCoreTests", dependencies: ["JourneyCore", "CSQLite", .product(name: "Crypto", package: "swift-crypto")]),
        .testTarget(name: "TrailbackServiceTests", dependencies: ["TrailbackService", "JourneyCore"]),
        .testTarget(name: "LinuxImagingTests", dependencies: ["LinuxImaging", "JourneyCore"])
    ] + macTargets,
    cxxLanguageStandard: .cxx20
)
