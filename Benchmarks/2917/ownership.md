# Service ownership and Swift 6 isolation

[Architecture](../../ARCHITECTURE.md) · [Test selection](targeted-tests.md) · [Running the tests](../../Tests/README.md)

Two windows can use the same sign-in service while each owns a different request. A second application in the same process must have its own service, even if it opens a profile with the same identifier. I checked those boundaries in three ways. I inspected the declarations, tested owners side by side and repeated the selected tests with Thread Sanitizer.

The [source counts](follow-up/counts.csv) compare [upstream](https://github.com/driceroland/Search/commit/92ae8dfb771c00b4b7eb3764d0001888b1a53f38), the [earlier fork](https://github.com/Skyline-23/Search/commit/e1aa9c988c4e51b1560be5d32aae7351a1b01d66) and [the measured test revision](https://github.com/Skyline-23/Search/commit/905e86aebde4a0619fe82e9bb1d01b012cc231e2). The tests here are a subset of the 4,571 IDs on that revision. The two full runs used for the initial comparison each had one failure outside this subset. The download window received no animation frames with the display asleep.

## Where services are created

The Mac app assembles services in [LiveApplication](../../Sources/Search/App/Composition/LiveApplication.swift). [AppDependencies](../../Sources/Search/App/Composition/AppDependencies.swift) is a construction type at the root. Feature code receives narrower inputs. A profile keeps its own sessions, a window owns its presentation, and a tab owns its pending work. A profile or window changing does not create another application-wide service. Services needed on demand can still be lazy.

The architecture checks [reject](../../Tests/test_composition.py) feature access to the application graph, direct service construction in static properties and certain global lookups. The tests use separate configurations. The review also checked [the remaining framework references](follow-up/system.csv) against the source.

| Source check | Upstream | Earlier fork | This revision |
| --- | ---: | ---: | ---: |
| Swift files, including tests and helpers | 1,083 | 1,578 | 1,656 |
| Lines in `Browser.swift` | 14,786 | 707 | 709 |
| Static or class members named `shared`, `instance` or `singleton` | 81 | 0 | 0 |
| Access through `Shared.` | 282 | 0 | 0 |
| `nonisolated(unsafe)` | 62 | 0 | 0 |
| `@unchecked Sendable` | 37 | 0 | 0 |
| `@preconcurrency` | 2 | 0 | 0 |
| `MainActor.assumeIsolated` | 398 | 136 | 82 |
| `@escaping` | 496 | 180 | 46 |

A shorter file alone says little about isolation. A Swift extension on `Browser` still has access to its state. The separate SwiftPM targets allow independent compilation and tests. For runtime boundaries, look at the immutable input, the worker which owns the operation and the point where the UI accepts its result.

I checked the SwiftSyntax nodes against the text matches. One comment in AppleKeeper mentions `MainActor.assumeIsolated` in each revision. An upstream test comment also mentions `Shared.prefs`. Neither counts as a call. In one upstream test SwiftParser recovered from a [tuple assignment](https://github.com/driceroland/Search/blob/92ae8dfb771c00b4b7eb3764d0001888b1a53f38/Tests/SearchTests/HomeBackgroundSidebarTests.swift#L108). The compiler accepted the file in Swift 5 mode. I inspected the affected expression separately. The two fork trees parsed without diagnostics.

All 615 explicit `Type.shared` references in the measured fork belong to system frameworks. I also reviewed [107 other uses](follow-up/other-shared.csv) of `.shared`. Of those, 99 are instance members, seven are cases of the pin change type and one uses [an inferred URLSession](../../Tests/SearchTests/DevTools/DevToolsTests.swift#L200). The [parameter type](../../Sources/Search/Features/DeveloperTools/DevToolsPackages.swift#L606) confirms that last reference. This gives 616 system references in total, 603 in tests and 13 in the application, its platform adapters and the developer tools. The inventory also lists four references to `UserDefaults.standard` separately from the `.shared` count. The two static members named `live` are a JavaScript string and a record filter. Neither provides a production configuration. Platform and file I/O code still uses system facilities including `NSApp`, `NotificationCenter.default` and `FileManager.default`. These are outside the count of app services.

[The 46 explicit escaping parameters](follow-up/escaping.csv) include 27 delegate, selector and message-reply entry points, 12 Objective-C block signatures, five developer-tools v1 API declarations or implementations, and two test witnesses. Combine carries service events and cancellation. View actions and synchronous value getters still use closures. Some WebKit delegate methods have async forms. Changing the timing of a navigation decision or the lifetime of its presenter warrants a separate behaviour check. The 82 [main actor checks](follow-up/assumption.csv) still rely on the delivery context of their callers.

### Checking ownership beyond names

I parsed all 1,656 Swift files with SwiftSyntax, including the manifests, test support and standalone programs. The [declaration inventory](follow-up/parsed-summary.csv) counts static and file-level properties separately. I reviewed stored values whose initializers named project classes or actors, values constructed by closures, and computed references to services. The application and library sources have no mutable static or file-level stored variables. Immutable bindings can still own reference types, so the variable count alone would be insufficient. The only file-level stored declaration in those sources is the [Carbon hot-key signature](../../Sources/Search/App/Commands/HotKey.swift).

There are [six mutable declarations](follow-up/parsed-variables.csv) elsewhere. Five hold the results or arguments of standalone command-line tests. The other is a [task-local flag](../../Tests/SearchTests/Features/Sync/ICloudSyncTests.swift) used to check the lifetime of a simulated CloudKit delegate call. The fixture binds it for the duration of a callback.

The functional code still uses SwiftUI actions, synchronous lookups and platform function pointers. For example, [the full-screen watcher](../../Sources/Search/App/App.swift) receives the tab's Combine publisher and asks its enclosing view to update the window. There are 283 application and library properties with an explicit type containing `->`, including 34 C function pointers. This spelling check includes actions on views and function types nested in other types. It excludes closures expressed using aliases or inferred types. It is separate from the `@escaping` parameter count.

## Which state should two windows share?

A separate test process can hide an ownership mistake. These checks put multiple owners or successive requests inside the same test. The [case list](follow-up/owner-checks.csv) maps each one to its serial and parallel result.

| Boundary | Checked in one process |
| --- | --- |
| [Application](https://github.com/Skyline-23/Search/blob/905e86ae/Tests/SearchTests/App/IndependentApplicationTests.swift#L67) | Create two applications with the same space ID. History and sign-in are shared within the first. The other has separate stores, sign-in, favicons, rule lists and drafts. |
| [Preferences](https://github.com/Skyline-23/Search/blob/905e86ae/Tests/SearchTests/App/IndependentApplicationTests.swift#L201) | Change an injected preference. Check delivery in the originating registry and cancellation. |
| [Profile](https://github.com/Skyline-23/Search/blob/905e86ae/Tests/SearchTests/Features/Sync/FolderPassTests.swift#L149) | Delete a profile while the folder worker has a plan. Check its absence and compare the personal spaces with their original values. |
| [Profile ports](https://github.com/Skyline-23/Search/blob/905e86ae/Tests/ExtensionEventsTests/ExtensionConnectionsTests.swift#L73) | Close one port before ending its owner. Only the remaining port for that profile should disconnect. |
| [Window](https://github.com/Skyline-23/Search/blob/905e86ae/Tests/SearchTests/App/WindowScopeTests.swift#L547) | Close the window responsible for writing files. Verify that its surviving sibling becomes the writer. |
| [Authentication](https://github.com/Skyline-23/Search/blob/905e86ae/Tests/SearchTests/Features/Autofill/SignInServicesTests.swift#L174) | Approve the second request before denying the first. Only the second provider reads an account. |
| [Navigation](https://github.com/Skyline-23/Search/blob/905e86ae/Tests/SearchTests/Features/Autofill/SignInServicesTests.swift#L197) | Navigate before approval. Verify that the old request cannot read a password. |
| [Tab](https://github.com/Skyline-23/Search/blob/905e86ae/Tests/SearchTests/App/WindowScopeTests.swift#L280) | Keep the secondary-click target alive after closing the window. Check release of both the tab and its window. |
| [Extension](https://github.com/Skyline-23/Search/blob/905e86ae/Tests/SearchTests/Features/Extensions/ExtensionLoadRaceTests.swift#L29) | Disable the extension during loading and then start another load. Only the latest result can reach the active controller. |
| [Website data](https://github.com/Skyline-23/Search/blob/905e86ae/Tests/SearchTests/Web/Privacy/SessionCookiesTests.swift#L221) | Write cookies in two data stores. Remove one owner and confirm the other identifier and cookie still exist. |

## Do the same isolation checks pass under Thread Sanitizer?

I ran all 13 SearchCore products and all 14 standalone Mac products in a separate Debug build of `905e86ae`. I also ran six whole classes in five app test products. Those classes exercise independent app instances, two windows, deferred authentication, profile removal, extension loading and WebKit cookie cleanup. Together with the extension port test, they cover all ten ownership checks below.

| Scope | Products | XCTest processes | Passed | Skipped | Failed | Race reports |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| SearchCore | 13 | 13 | 276 | 0 | 0 | 0 |
| Standalone Mac | 14 | 15 | 298 | 2 | 0 | 0 |
| Selected app classes | 5 | 5 | 78 | 0 | 0 | 0 |

The [process results](follow-up/sanitizer.csv) cover 654 distinct test IDs. Each matched the corresponding outcome in both ordinary runs, including the two opt-in popover tests. The relay product ran twice with disjoint lists to preserve the exclusive test group. I checked the Swift 6 compiler invocations, instrumented memory reads and writes, linked library and runtime start in each XCTest process. Each process had its own test world. I left the sanitizer's default checks in place and used `TSAN_OPTIONS=verbosity=1:halt_on_error=1:exitcode=66`. There were no custom suppression files.

One way to reproduce the two-window subset on the same [SwiftPM toolchain](https://docs.swift.org/latest/documentation/packagemanagerdocs/swifttest/) is to run this from the repository root in an isolated checkout.

```sh
TSAN_OPTIONS=verbosity=1:halt_on_error=1:exitcode=66 \
swift test --jobs 4 --test-product SearchWindowTests --sanitize=thread \
  --disable-swift-testing --no-parallel --filter 'SearchWindowTests\.(IndependentApplicationTests|WindowScopeTests)/.*'
```

[Thread Sanitizer](https://developer.apple.com/documentation/xcode/diagnosing-memory-thread-and-crash-issues-early) checks executions it observes. The tests ran in series, with concurrent operations inside individual cases. They do not cover every task interleaving or the internals of system frameworks. None of these timings enter the build or performance comparisons.
