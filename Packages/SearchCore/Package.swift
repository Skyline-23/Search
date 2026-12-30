// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SearchCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "BookmarkFormat", targets: ["BookmarkFormat"]),
        .library(name: "CloudRecords", targets: ["CloudRecords"]),
        .library(name: "MarkdownRendering", targets: ["MarkdownRendering"]),
        .library(name: "URLRules", targets: ["URLRules"]),
        .library(name: "TranslationRules", targets: ["TranslationRules"]),
        .library(name: "ContentRules", targets: ["ContentRules"]),
        .library(name: "WebFeeds", targets: ["WebFeeds"]),
        .library(name: "WebGeometry", targets: ["WebGeometry"]),
        .library(name: "PlaybackRules", targets: ["PlaybackRules"]),
        .library(name: "TabPolicy", targets: ["TabPolicy"]),
        .library(name: "HistorySearch", targets: ["HistorySearch"]),
        .library(name: "SyncModels", targets: ["SyncModels"]),
        .library(name: "AutofillRules", targets: ["AutofillRules"])
    ],
    targets: [
        .target(name: "BookmarkFormat"),
        .target(name: "CloudRecords", dependencies: ["BookmarkFormat", "SyncModels"]),
        .target(name: "MarkdownRendering"),
        .target(name: "URLRules"),
        .target(name: "TranslationRules"),
        .target(name: "ContentRules"),
        .target(name: "WebFeeds"),
        .target(name: "WebGeometry"),
        .target(name: "PlaybackRules"),
        .target(name: "TabPolicy"),
        .target(name: "HistorySearch", dependencies: ["URLRules"]),
        .target(name: "SyncModels"),
        .target(name: "AutofillRules", dependencies: ["URLRules"]),
        .testTarget(name: "BookmarkFormatTests", dependencies: ["BookmarkFormat"]),
        .testTarget(name: "CloudRecordsTests", dependencies: ["CloudRecords", "BookmarkFormat", "SyncModels"]),
        .testTarget(name: "MarkdownRenderingTests", dependencies: ["MarkdownRendering"]),
        .testTarget(name: "TranslationRulesTests", dependencies: ["TranslationRules"]),
        .testTarget(name: "ContentRulesTests", dependencies: ["ContentRules"]),
        .testTarget(name: "WebFeedsTests", dependencies: ["WebFeeds"]),
        .testTarget(name: "WebGeometryTests", dependencies: ["WebGeometry"]),
        .testTarget(name: "PlaybackRulesTests", dependencies: ["PlaybackRules"]),
        .testTarget(name: "TabPolicyTests", dependencies: ["TabPolicy"]),
        .testTarget(name: "URLRulesTests", dependencies: ["URLRules"]),
        .testTarget(name: "HistorySearchTests", dependencies: ["HistorySearch"]),
        .testTarget(name: "SyncModelsTests", dependencies: ["SyncModels"]),
        .testTarget(name: "AutofillRulesTests", dependencies: ["AutofillRules"])
    ],
    swiftLanguageModes: [.v6]
)
