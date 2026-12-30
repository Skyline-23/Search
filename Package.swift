// swift-tools-version: 6.2
import PackageDescription

// Keep each application test in one suite. A small launcher lets tests link
// the app module without compiling it a second time as an executable.
// Like the two DevTools products, the suites compile a shared source folder
// through relative links. TestWorld and the fixtures belong to the test
// process and never enter the Search executable.
let suites: [(name: String, folders: [String], imports: [Target.Dependency])] = [
    ("SearchWindowTests", ["App", "Profiles", "Browser/Spaces", "Platform"],
     [.product(name: "CloudRecords", package: "SearchCore"),
      "FolderSync", "PopoverPresentation", "RequestPolicies", "LocalDocuments", "ExtensionRelay", "EventDelivery",
      .product(name: "PlaybackRules", package: "SearchCore"), .product(name: "TranslationRules", package: "SearchCore"),
      .product(name: "TabPolicy", package: "SearchCore"), .product(name: "AutofillRules", package: "SearchCore"),
      .product(name: "URLRules", package: "SearchCore"), .product(name: "SyncModels", package: "SearchCore")]),
    ("SearchTabTests", ["Browser/Tabs"],
     ["PopoverPresentation", "LocalDocuments", "EventDelivery", .product(name: "TabPolicy", package: "SearchCore"), .product(name: "WebFeeds", package: "SearchCore"),
      .product(name: "ContentRules", package: "SearchCore")]),
    ("SearchLayoutTests", ["Browser/Chrome", "Browser/Splits", "Features/Appearance",
                           "Features/Icons", "Features/SidePanel", "Features/Home"],
     ["EventDelivery", .product(name: "BookmarkFormat", package: "SearchCore"),
      .product(name: "URLRules", package: "SearchCore"), .product(name: "ContentRules", package: "SearchCore")]),
    ("SearchSessionTests", ["Browser/Session"],
     ["LocalDocuments", "EventDelivery", .product(name: "TabPolicy", package: "SearchCore")]),
    ("SearchAddressTests", ["Features/Address", "Features/Find"],
     ["RequestPolicies", .product(name: "HistorySearch", package: "SearchCore"),
      .product(name: "WebGeometry", package: "SearchCore")]),
    ("SearchLibraryTests", ["Features/Bookmarks", "Features/History"],
     ["PopoverPresentation", "EventDelivery", .product(name: "BookmarkFormat", package: "SearchCore"), .product(name: "HistorySearch", package: "SearchCore")]),
    ("SearchTransferTests", ["Features/Import", "Features/Export"], ["EventDelivery"]),
    ("SearchDownloadTests", ["Features/Downloads"], ["EventDelivery"]),
    ("SearchSyncTests", ["Features/Sync"],
     [.product(name: "CloudRecords", package: "SearchCore"),
      "FolderSync", "FolderSyncTestSupport", .product(name: "SyncModels", package: "SearchCore"), .product(name: "BookmarkFormat", package: "SearchCore")]),
    ("SearchSignInTests", ["Features/Autofill"],
     ["EventDelivery", .product(name: "URLRules", package: "SearchCore"), .product(name: "AutofillRules", package: "SearchCore")]),
    ("SearchApplePasswordsTests", ["Features/ApplePasswords"],
     ["EventDelivery", .product(name: "AutofillRules", package: "SearchCore"), .product(name: "URLRules", package: "SearchCore")]),
    ("SearchAgentTests", ["Features/Agents"], []),
    ("SearchExtensionTests", ["Features/Extensions"], ["PopoverPresentation", "ExtensionRelay", "EventDelivery"]),
    ("SearchDocumentTests", ["Features/Reading", "Features/Documents", "Features/Screenshots"],
     ["PopoverPresentation", "LocalDocuments", "EventDelivery", "PageRendering", .product(name: "MarkdownRendering", package: "SearchCore"), .product(name: "TranslationRules", package: "SearchCore"),
      .product(name: "WebGeometry", package: "SearchCore")]),
    ("SearchMediaTests", ["Features/Media"],
     [.product(name: "PlaybackRules", package: "SearchCore"), .product(name: "TabPolicy", package: "SearchCore")]),
    ("SearchSettingsTests", ["Features/Settings", "Features/Shortcuts"],
     ["RequestPolicies", .product(name: "CloudRecords", package: "SearchCore"), .product(name: "TabPolicy", package: "SearchCore")]),
    ("SearchDeveloperTests", ["DevTools", "Features/DeveloperTools"], ["RequestPolicies", "SearchPluginAPI"]),
    ("SearchWebTests", ["Web", "Features/ContentBlocking", "Features/SiteSettings", "Features/Permissions"],
     ["PopoverPresentation", "LocalDocuments", "EventDelivery", "RequestPolicies", .product(name: "WebGeometry", package: "SearchCore"),
      .product(name: "TabPolicy", package: "SearchCore"), .product(name: "ContentRules", package: "SearchCore")]),
]

// Shared fixtures construct an isolated application for each integration suite.
let testSupport: [Target.Dependency] = ["MediaKeyRouting", "ExtensionEvents", "TransientPreferences", "SitePermissions", "NativeMessaging", "Search", "NoWindows"]
let appTests: [Target] = suites.map { suite in
    let others = suites.filter { $0.name != suite.name }
    let excluded = others.flatMap { $0.folders + ["Fixtures/" + $0.name] }
    return .testTarget(
        name: suite.name,
        dependencies: testSupport + suite.imports,
        path: "Tests/SearchTests",
        exclude: excluded,
        sources: suite.folders + ["Fixtures/" + suite.name]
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
        .target(name: "EventDelivery"),
        .testTarget(name: "EventDeliveryTests", dependencies: ["EventDelivery"]),
        .target(name: "ExtensionRelay", dependencies: ["EventDelivery"]),
        .testTarget(name: "ExtensionRelayTests", dependencies: ["ExtensionRelay", "EventDelivery"]),
        .target(name: "NativeMessaging", dependencies: ["EventDelivery"]),
        .testTarget(name: "NativeMessagingTests", dependencies: ["NativeMessaging", "EventDelivery"]),
        .target(name: "LocalDocuments", dependencies: [.product(name: "MarkdownRendering", package: "SearchCore")]),
        .testTarget(name: "LocalDocumentsTests", dependencies: ["LocalDocuments", .product(name: "MarkdownRendering", package: "SearchCore")]),
        .target(name: "SitePermissions", dependencies: ["EventDelivery"]),
        .testTarget(name: "SitePermissionsTests", dependencies: ["TransientPreferences", "SitePermissions"]),
        .target(name: "TransientPreferences"),
        .testTarget(name: "TransientPreferencesTests", dependencies: ["TransientPreferences"]),
        .target(name: "RequestPolicies", dependencies: [.product(name: "URLRules", package: "SearchCore")]),
        .testTarget(name: "RequestPoliciesTests", dependencies: ["RequestPolicies"]),
        .target(name: "PopoverPresentation"),
        .testTarget(name: "PopoverPresentationTests", dependencies: ["PopoverPresentation"]),
        .target(name: "InspectorCommands"),
        .testTarget(name: "InspectorCommandsTests", dependencies: ["InspectorCommands"]),
        .target(name: "FolderSync"),
        .target(name: "FolderSyncTestSupport", dependencies: ["FolderSync"], path: "Tests/FolderSyncTestSupport"),
        .testTarget(name: "FolderSyncTests", dependencies: ["FolderSync", "FolderSyncTestSupport"]),
        .target(name: "ExtensionEvents"),
        .testTarget(name: "ExtensionEventsTests", dependencies: ["ExtensionEvents"]),
        .target(name: "MediaKeyRouting"),
        .testTarget(name: "MediaKeyRoutingTests", dependencies: ["MediaKeyRouting"]),
        // Mac bitmap work shared by Search and the optional inspector.
        .target(
            name: "PageRendering",
            dependencies: [.product(name: "WebGeometry", package: "SearchCore")]
        ),
        .testTarget(name: "PageRenderingTests", dependencies: ["PageRendering"]),
        // What Search and a developer tools package say to each other.
        .target(
            name: "SearchPluginAPI",
            path: "Sources/SearchPluginAPI"
        ),
        .target(
            name: "DevToolsLite",
            dependencies: ["SearchPluginAPI"],
            path: "Sources/DevToolsLite",
            // What build.sh puts in the feed for it, not code.
            exclude: ["package.json"]
        ),
        // Developer Tools Full: the Chrome-style panels. Its Lighthouse,
        // Recorder and device toolbar are Lite's, the same sources compiled
        // into each (Sources/DevToolsShared, linked in as Shared/).
        .target(
            name: "DevToolsFull",
            dependencies: ["SearchPluginAPI", "PageRendering", "InspectorCommands"],
            path: "Sources/DevToolsFull",
            exclude: ["package.json"]
        ),
        .executableTarget(
            name: "SearchLauncher",
            dependencies: ["Search"],
            path: "Sources/SearchLauncher"
        ),
        .target(
            name: "Search",
            dependencies: [
                "EventDelivery",
                "ExtensionRelay",
                "NativeMessaging",
                "LocalDocuments",
                "SitePermissions",
                "TransientPreferences",
                "RequestPolicies",
                "PopoverPresentation",
                "FolderSync",
                "ExtensionEvents",
                "MediaKeyRouting",
                "SearchPluginAPI",
                "PageRendering",
                .product(name: "ContentRules", package: "SearchCore"),
                .product(name: "WebFeeds", package: "SearchCore"),
                .product(name: "WebGeometry", package: "SearchCore"),
                .product(name: "BookmarkFormat", package: "SearchCore"),
                .product(name: "CloudRecords", package: "SearchCore"),
                .product(name: "MarkdownRendering", package: "SearchCore"),
                .product(name: "TranslationRules", package: "SearchCore"),
                .product(name: "URLRules", package: "SearchCore"),
                .product(name: "HistorySearch", package: "SearchCore"),
                .product(name: "PlaybackRules", package: "SearchCore"),
                .product(name: "TabPolicy", package: "SearchCore"),
                .product(name: "SyncModels", package: "SearchCore"),
                .product(name: "AutofillRules", package: "SearchCore")
            ],
            path: "Sources/Search"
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
            dependencies: ["DevToolsFull", "SearchPluginAPI"],
            path: "Tests/DevToolsFullUnitTests"
        )
    ] + appTests,
    swiftLanguageModes: [.v6]
)
