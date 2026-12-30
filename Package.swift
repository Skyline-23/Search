// swift-tools-version: 6.0
import PackageDescription

// Keep each application test in one suite. A small launcher lets tests link
// the app module without compiling it a second time as an executable.
// Like the two DevTools products, the suites compile a shared source folder
// through relative links. TestWorld and the fixtures belong to the test
// process and never enter the Search executable.
let suites: [(name: String, folders: [String], imports: [Target.Dependency])] = [
    ("SearchWindowTests", ["App", "Profiles", "Browser/Spaces", "Platform"],
     [.product(name: "URLRules", package: "SearchCore"), .product(name: "SyncModels", package: "SearchCore")]),
    ("SearchTabTests", ["Browser/Tabs"],
     [.product(name: "TabPolicy", package: "SearchCore"), .product(name: "WebFeeds", package: "SearchCore")]),
    ("SearchLayoutTests", ["Browser/Chrome", "Browser/Splits", "Features/Appearance",
                           "Features/Icons", "Features/SidePanel", "Features/Home"],
     [.product(name: "URLRules", package: "SearchCore"), .product(name: "ContentRules", package: "SearchCore")]),
    ("SearchSessionTests", ["Browser/Session"],
     [.product(name: "TabPolicy", package: "SearchCore")]),
    ("SearchAddressTests", ["Features/Address", "Features/Find"],
     [.product(name: "HistorySearch", package: "SearchCore"),
      .product(name: "WebGeometry", package: "SearchCore")]),
    ("SearchLibraryTests", ["Features/Bookmarks", "Features/History"],
     [.product(name: "BookmarkFormat", package: "SearchCore"), .product(name: "HistorySearch", package: "SearchCore")]),
    ("SearchTransferTests", ["Features/Import", "Features/Export"], []),
    ("SearchDownloadTests", ["Features/Downloads"], []),
    ("SearchSyncTests", ["Features/Sync"],
     [.product(name: "SyncModels", package: "SearchCore"), .product(name: "BookmarkFormat", package: "SearchCore")]),
    ("SearchSignInTests", ["Features/Autofill"],
     [.product(name: "URLRules", package: "SearchCore"), .product(name: "AutofillRules", package: "SearchCore")]),
    ("SearchApplePasswordsTests", ["Features/ApplePasswords"],
     [.product(name: "AutofillRules", package: "SearchCore"), .product(name: "URLRules", package: "SearchCore")]),
    ("SearchAgentTests", ["Features/Agents"], []),
    ("SearchExtensionTests", ["Features/Extensions"], []),
    ("SearchDocumentTests", ["Features/Reading", "Features/Documents", "Features/Screenshots"],
     [.product(name: "MarkdownRendering", package: "SearchCore"), .product(name: "TranslationRules", package: "SearchCore"),
      .product(name: "WebGeometry", package: "SearchCore")]),
    ("SearchMediaTests", ["Features/Media"],
     [.product(name: "TabPolicy", package: "SearchCore")]),
    ("SearchSettingsTests", ["Features/Settings", "Features/Shortcuts"],
     [.product(name: "TabPolicy", package: "SearchCore")]),
    ("SearchDeveloperTests", ["DevTools", "Features/DeveloperTools"], ["SearchPluginAPI"]),
    ("SearchWebTests", ["Web", "Features/ContentBlocking", "Features/SiteSettings", "Features/Permissions"],
     [.product(name: "TabPolicy", package: "SearchCore"), .product(name: "ContentRules", package: "SearchCore")]),
]

let appTests: [Target] = suites.map { suite in
    let others = suites.filter { $0.name != suite.name }
    let excluded = others.flatMap { $0.folders + ["Fixtures/" + $0.name] }
    return .testTarget(
        name: suite.name,
        dependencies: ["Search", "NoWindows"] + suite.imports,
        path: "Tests/SearchTests",
        exclude: excluded,
        sources: suite.folders + ["Fixtures/" + suite.name],
        swiftSettings: [.swiftLanguageMode(.v5)]
    )
}

let package = Package(
    name: "Search",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Search", targets: ["SearchLauncher"]),
        // A developer tools package: downloaded on request, never in the
        // app (build.sh devtools, DevToolsPackages.swift).
        .library(name: "DevToolsLite", type: .dynamic, targets: ["DevToolsLite"]),
        .library(name: "DevToolsFull", type: .dynamic, targets: ["DevToolsFull"]),
    ],
    dependencies: [.package(path: "Packages/SearchCore")],
    targets: [
        // What Search and a developer tools package say to each other.
        .target(
            name: "SearchPluginAPI",
            path: "Sources/SearchPluginAPI",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "DevToolsLite",
            dependencies: ["SearchPluginAPI"],
            path: "Sources/DevToolsLite",
            // What build.sh puts in the feed for it, not code.
            exclude: ["package.json"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Developer Tools Full: the Chrome-style panels. Its Lighthouse,
        // Recorder and device toolbar are Lite's, the same sources compiled
        // into each (Sources/DevToolsShared, linked in as Shared/).
        .target(
            name: "DevToolsFull",
            dependencies: ["SearchPluginAPI"],
            path: "Sources/DevToolsFull",
            exclude: ["package.json"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "SearchLauncher",
            dependencies: ["Search"],
            path: "Sources/SearchLauncher",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "Search",
            dependencies: [
                "SearchPluginAPI",
                .product(name: "ContentRules", package: "SearchCore"),
                .product(name: "WebFeeds", package: "SearchCore"),
                .product(name: "WebGeometry", package: "SearchCore"),
                .product(name: "BookmarkFormat", package: "SearchCore"),
                .product(name: "MarkdownRendering", package: "SearchCore"),
                .product(name: "TranslationRules", package: "SearchCore"),
                .product(name: "URLRules", package: "SearchCore"),
                .product(name: "HistorySearch", package: "SearchCore"),
                .product(name: "TabPolicy", package: "SearchCore"),
                .product(name: "SyncModels", package: "SearchCore"),
                .product(name: "AutofillRules", package: "SearchCore")
            ],
            path: "Sources/Search",
            // AppKit and WebKit stay here. The Foundation-only rules in
            // SearchCore build under Swift 6 with strict concurrency checks.
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Test-only: keeps every window the unit tests make off the screen.
        .target(
            name: "NoWindows",
            path: "Tests/NoWindows",
            linkerSettings: [.linkedFramework("AppKit")]
        ),
        // The developer tools package's own logic, tested without loading
        // the package into the app.
        .testTarget(
            name: "DevToolsFullUnitTests",
            dependencies: ["DevToolsFull"],
            path: "Tests/DevToolsFullUnitTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ] + appTests
)
