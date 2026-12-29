// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "RTSPLite",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CFFmpeg", pkgConfig: "libavformat", providers: [.brew(["ffmpeg"])]),
        .executableTarget(name: "RTSPLite", dependencies: ["CFFmpeg"]),
    ]
)
