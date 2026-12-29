// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SearchCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "BookmarkFormat", targets: ["BookmarkFormat"])
    ],
    targets: [
        .target(name: "BookmarkFormat"),
        .testTarget(name: "BookmarkFormatTests", dependencies: ["BookmarkFormat"])
    ]
)
