// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Recho",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Recho", targets: ["GPTVoice"])],
    targets: [
        .target(name: "DictationCore"),
        .executableTarget(name: "GPTVoice", dependencies: ["DictationCore"]),
        .testTarget(name: "DictationCoreTests", dependencies: ["DictationCore"]),
        .testTarget(name: "DictationAppTests", dependencies: ["GPTVoice"])
    ]
)
