// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SearchCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "BookmarkFormat", targets: ["BookmarkFormat"]),
        .library(name: "URLRules", targets: ["URLRules"]),
        .library(name: "HistorySearch", targets: ["HistorySearch"]),
        .library(name: "SyncModels", targets: ["SyncModels"])
    ],
    targets: [
        .target(name: "BookmarkFormat"),
        .target(name: "URLRules"),
        .target(name: "HistorySearch", dependencies: ["URLRules"]),
        .target(name: "SyncModels"),
        .testTarget(name: "BookmarkFormatTests", dependencies: ["BookmarkFormat"]),
        .testTarget(name: "URLRulesTests", dependencies: ["URLRules"]),
        .testTarget(name: "HistorySearchTests", dependencies: ["HistorySearch"]),
        .testTarget(name: "SyncModelsTests", dependencies: ["SyncModels"])
    ]
)
