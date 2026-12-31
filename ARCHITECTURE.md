# Keeping Search responsive with PureDI

> [!IMPORTANT]
> **Downstream implementation for [#2917](https://github.com/driceroland/Search/issues/2917)**
> [Why PureDI](#why-puredi) · [Ownership](#target-architecture) · [Code and tests](#current-implementation) · [Release comparison](Benchmarks/2917/follow-up.md) · [Test results](Benchmarks/2917/test-results.md) · [Isolation tests](Benchmarks/2917/ownership.md) · [Local test times](Benchmarks/2917/targeted-tests.md)
>
> The application comparison uses upstream `92ae8dfb` and the fork at `063f2813`. Between that build and `905e86ae`, fourteen files under the test directory changed. They cover transparent windows, temporary WebKit stores, the standalone dark-page probe and the order of independent test products. [Earlier measurements](Benchmarks/2917/validation.md) and the [pilot](#pilot-measurements) use different revisions.
>
> Both [full runs](Benchmarks/2917/test-results.md#full-runs) failed one download panel animation while the display was asleep. The [scroll and switch measurements](Benchmarks/2917/follow-up.md#scrolling-and-switching-before-preference-recovery) need an active-display repeat after preference recovery.

## What changed in practice?

When a tab closes, its WebKit page, its visible row and the information needed to reopen it have different lifetimes. The fork ties the row's hover subscription to the view and uses a weak reference to the tab. In a [twelve-page check](Benchmarks/2917/follow-up/reopen.csv), the vertical sidebar went from retaining twelve closed tab models to retaining none. Both builds could reopen all twelve in the same order. Closing a second window also released its browser and tab models in the fork.

The goal for long operations is to let the UI run while another task is working. In a [folder sync experiment](https://github.com/Skyline-23/Search/commit/cd54e3c7) I renamed a bookmark among 6,000 pages and 1,900 pins. Preparing the change on a worker took 103.93 ms end to end. The [median longest gap between main-actor samples](Benchmarks/2917/follow-up/worker-medians.csv) was 3.07 ms, down from 64.59 ms on the previous path. Preparing the same input synchronously through the new interface occupied the main actor for 103.02 ms. Constructor injection makes those alternatives testable. Where the work runs determines how long the UI waits.

## Why PureDI

I wanted to answer a small question about autofill. What if a user leaves the page while authentication is still pending? [The test](https://github.com/Skyline-23/Search/blob/dad35bb8/Tests/SearchTests/Features/Autofill/SignInServicesTests.swift#L85-L121) gives each window its own provider, decides when to answer and checks that a late reply cannot trigger a password read. The same approach helped in four other parts of Search.

| Scenario | What changed in the fork | What the test checks |
| --- | --- | --- |
| [Extension updates](https://github.com/Skyline-23/Search/commit/dad35bb8) | The old test registered a URL protocol and changed the shared proxy session. The update checker and downloader now take an `ExtensionRequests` provider. The app uses its proxy and the test supplies a local response. | [Hold the first request open](https://github.com/Skyline-23/Search/blob/dad35bb8/Tests/SearchTests/Features/Extensions/ExtensionUpdateTests.swift#L101-L125), ask again and observe one request. Fail it, then check that a retry reaches the provider. |
| [Client certificates](https://github.com/Skyline-23/Search/commit/17f9a912) | An injected identity source lets a test pause discovery or credential creation without relying on the Mac’s keychain contents. | [Navigate before resuming](https://github.com/Skyline-23/Search/blob/dad35bb8/Tests/SearchTests/Features/Permissions/ClientCertificateFlowTests.swift#L149-L181). No choice is remembered. Closing the tab releases both waiting requests, and a late answer cannot complete them again. |
| [Tab memory limits](https://github.com/Skyline-23/Search/commit/7e8b7adf) | The old check accepted a memory reading but still consulted global preferences. A test can now supply the timer and meter for one application and change its settings during a sample. | [Turn the limit off mid-sample](https://github.com/Skyline-23/Search/blob/dad35bb8/Tests/SearchTests/Web/Pages/PageLimitTests.swift#L292-L324). The old tab stays awake. A second registry’s timer cannot trigger the first registry’s meter. |
| [Bookmark menus](https://github.com/Skyline-23/Search/commit/e54e0346) | Each window registry owns its menu and focus state. Callers previously used `BookmarkMenu.shared`. | [Create two registries in one process](https://github.com/Skyline-23/Search/blob/dad35bb8/Tests/SearchTests/App/WindowScopeTests.swift#L15-L29). Switch focus in the first and check that the second menu still follows its own window. |

The common design decision is who supplies a dependency and how long it lives. A concrete menu owned by a registry is enough for the last case. A replaceable provider is useful when a test needs to control an external response. SwiftPM can enforce code boundaries independently of either choice.

## Target architecture

Search uses **PureDI by feature** in this proposal. The app creates long-lived services once and passes each feature only the capabilities it needs through Swift initializers. The same feature can run with a test provider. The app owns the wiring, and the feature owns its behavior.

### Who owns what

```mermaid
flowchart TD
    Root["App composition root"] --> App["Application services and window registry"]
    Root --> Profiles["Profile stores"]
    Root --> Window["Window UI and feature sessions"]
    Window --> Tab["Tab and document requests"]
    App -. "selected providers" .-> Feature["Feature action"]
    Profiles -. "active profile store" .-> Feature
    Window --> Feature
    Tab --> Feature
    Feature --> Rules["Portable rules in SearchCore"]
    Feature --> Worker["Worker for expensive operations"]
    Worker --> Rules
```

| Lifetime | Owns | When ownership changes |
| --- | --- | --- |
| Application | Window registry, shared connections and WebAuthn coordination | Closing a window leaves connections used by other windows available. |
| Profile | History, bookmarks, downloads and profile-specific storage | Windows on the same profile reuse its stores. Switching profiles rebinds the affected features and invalidates stale replies. |
| Window | Observable browser state, prompts, selections and feature sessions | Closing the window ends its subscriptions and pending presentations. |
| Tab or document | Navigation, page requests and form interactions | Navigation invalidates document callbacks. Moving a tab routes future UI through its new window. |

### How a feature receives dependencies

`App/Composition` assembles production services and creates windows. Keep the full application graph there and pass smaller inputs to each feature. A feature cannot look up arbitrary services through a global registry or a general-purpose container.

For example, the autofill session receives account and authorization providers for Vault, Apple Passwords and passkeys. It owns the current selection. Before applying a delayed reply it checks the request and document identity. Its tests construct separate providers and stores directly, without copying `AppDependencies.live`.

### Where work runs

- **MainActor** owns AppKit, WebKit, visible state and applying validated results. Browser actions coordinate these steps.
- **Feature workers** handle expensive operations such as ranking history or preparing bookmark records. They receive snapshots. The owner checks cancellation, identity and revision before applying a result.
- **SearchCore** contains portable rules, formats and models in SwiftPM targets. Platform adapters and account policy stay in each app. Search-iOS adoption remains a separate decision.

## Current implementation

The app builds its dependencies in [App/Composition](Sources/Search/App/Composition). A window's [Browser](Sources/Search/Browser/Browser.swift) still publishes the state that the UI observes. Its feature extensions are part of the same Swift type. They provide places to follow a call, while the separate stores, rules and workers below define the actual boundaries.

| Where to start | Responsibility | Check |
| --- | --- | --- |
| [Window creation](Sources/Search/App/Composition/WindowDependencies.swift) | Resolve profile services, reuse shared connections and give the new window its own session state. | [Separate windows](Tests/SearchTests/App/WindowScopeTests.swift) |
| [Page services](Sources/Search/App/Composition/PageServices.swift) | Keep one loading budget across windows and return a turn when a page is discarded. | [Real WebKit views](Tests/SearchTests/Web/PageServicesTests.swift) |
| [Form submissions](Sources/Search/Features/Autofill/PageFormSession.swift) | Keep the pending login in the originating tab. A delayed callback carries the request identifier. Provider-specific name rules receive no password. | [Out-of-order replies](Tests/SearchTests/Features/Autofill/PageFormSessionTests.swift) |
| [Address matching](Sources/Search/Features/Address/AddressWorker.swift) | Rank a snapshot away from the main actor and bind it to the current input. | [Stale searches](Tests/SearchTests/Features/Address/AddressWorkerTests.swift) |
| [History](Sources/Search/Features/History/HistoryImport.swift) and [bookmark imports](Sources/Search/Features/Bookmarks/BookmarkMergeWorker.swift) | Merge on a worker and recheck the destination before installing a result. | [Concurrent edits](Tests/SearchTests/Features/Bookmarks/BookmarkMergeWorkerTests.swift) |
| [Space layout](Sources/Search/Browser/Spaces/SpaceLayout.swift) | Interpret ordering and repaired home positions once for all profiles. Invalidate the row on a profile change. | [Order and invalidation](Tests/SearchTests/Browser/Spaces/SpaceLayoutTests.swift) |
| [Sign-in providers](Sources/Search/Features/Autofill/SignInServices.swift) | Keep authorization with the requesting window while sharing the Apple connection and WebAuthn coordinator. | [Window replies](Tests/SearchTests/Features/Autofill/SignInServicesTests.swift) |

### Window ownership and responsiveness

[Agent controls](https://github.com/Skyline-23/Search/commit/243ec53b) use the window registry that started the listener. [Certificate discovery](https://github.com/Skyline-23/Search/commit/17f9a912) runs on a serial executor and rechecks the tab and document before delivery. [Automation replies](https://github.com/Skyline-23/Search/commit/dee717cd) resume when the client can read more.

[History panels](Sources/Search/Features/History/HistoryListWorker.swift) reuse an index until the store, revision or calendar changes. [Bookmark publication](Packages/SearchCore/Sources/CloudRecords/BookmarkPublication.swift) produces values for a worker. [The Mac coordinator](Sources/Search/Features/Sync/ICloudSync.swift) checks the engine, account state and inputs again before publishing. Cancellation can prevent a stale update even when computation finishes.

### Where the new boundaries matter

| Feature | What can run independently | What stays with its owner |
| --- | --- | --- |
| [Folder sync](Sources/FolderSync) | Merge peer records and prepare outgoing changes from a snapshot. | [The Mac worker](Sources/Search/Features/Sync/FolderPass.swift) receives values. The coordinator validates the profile and local inputs before applying the plan. [Tests](Tests/SearchTests/Features/Sync/FolderPassTests.swift) cover stale work. |
| [Cloud records](Packages/SearchCore/Sources/CloudRecords) | Reconcile bookmarks, prepare record publication and represent the local ledger. | The engine and account stay on the Mac. [CloudLedgerFile](Sources/Search/Features/Sync/CloudLedgerFile.swift) submits immutable values to the file writer. At quit, the registry submits pending saves before draining that writer. |
| [Extension events](Sources/ExtensionEvents) | Test message delivery, disconnects, group and idle changes and error bursts with controllable publishers. | WebKit owns its port API. Each context load holds its subscriptions. Disabling an extension ends its grant notifications and delayed error read, even when the next load reuses that context. |
| [Media keys](Sources/MediaKeyRouting) | [Routing tests](Tests/MediaKeyRoutingTests) can expire a pause or a window switch in either order. | The application supplies activity, preferences and a clock. The tab keeps the WebKit page and its own cancellable. |
| [Inspector commands](Sources/InspectorCommands) | Represent a user action and check which document it targets. | The loaded developer package keeps its host interface. UI code owns controls, panel visibility and native window lifetimes. |

### Service lifetimes and tests

[How the fork compares with upstream](Benchmarks/2917/follow-up.md) covers the Swift 6 build, test coverage, scheduling, Release timings and object lifetimes. The [pilot](#pilot-measurements) below is an earlier experiment.

- [Application startup](Sources/Search/App/Links.swift) creates [LiveApplication](Sources/Search/App/Composition/LiveApplication.swift). The [window registry](Sources/Search/App/Windows.swift) retains that source and builds its services on demand. Opening a menu that needs sync does not require a web view. Windows share the services of their registry. Two applications can use the same profile ID with different stores.
- [Window creation](Sources/Search/App/Composition/WindowDependencies.swift) selects a profile and constructs the window inputs. [Page configuration](Sources/Search/Web/PageConfiguration.swift) takes store, preference, connection, process and extension inputs. It reads the selected space and settings when WebKit needs a configuration.
- [Tests](Tests/SearchTestSupport/TestApplication.swift) assemble their own services, data roots and notification channels. [Application isolation](Tests/SearchTests/App/IndependentApplicationTests.swift), [window ownership](Tests/SearchTests/App/WindowScopeTests.swift) and [sign-in](Tests/SearchTests/Features/Autofill/SignInServicesTests.swift) cover independent owners in a single process. Separate test processes also prevent an installed event monitor or loaded developer package from changing another product's environment.
- [SearchCore](Packages/SearchCore/Package.swift) has 13 libraries. Its tests run without an application. The [app test products](Tests/README.md) still need the app code they exercise. A selected product avoids building the other test bundles. Views, platform integrations and browser coordination still share one Search module.

### Limits of the separation

`Browser` remains the observable window coordinator. A Swift extension can still reach the rest of its type. Look for a separate input, store or worker and its tests when reviewing a particular boundary. The main file went from 14,786 to 709 lines. [Measurements](Benchmarks/2917/follow-up.md) cover main-actor availability and object lifetimes separately.

The [application graph](Sources/Search/App/Composition/AppDependencies.swift) groups services for construction. For example, [page loading](Sources/Search/App/Composition/PageLoading.swift) receives the rule lists and sign-in prerequisite. [Window tools](Sources/Search/App/Composition/WindowTools.swift) and [file transfers](Sources/Search/App/Composition/TransferServices.swift) have their own inputs. [Test providers](Tests/SearchTestSupport/TestApplication.swift) supply the same contracts.

Combine carries recurring updates. [OneShotSubscriptions](Sources/EventDelivery/OneShotSubscriptions.swift) manages subscriptions for individual requests. [PageReply](Sources/EventDelivery/PageReply.swift) answers an abandoned WebKit question once when its presenter disappears. A typed event cannot replace a delegate method that WebKit calls with a block, or change the selector expected by an installed plug-in. Some delegates also need to reply before a tab or panel closes. The [ownership audit](Benchmarks/2917/ownership.md) lists the remaining boundaries. Framework view actions remain ordinary closures.

## Current directory layout

```text
Sources/SearchLauncher/  executable entry point
Sources/EventDelivery/   subscription ownership and single replies
Sources/ExtensionEvents/ listeners, worker errors and connection lifetime
Sources/ExtensionRelay/  local proxy transport
Sources/FolderSync/      record merge and deletion policy
Sources/InspectorCommands/ ordered developer tools actions
Sources/LocalDocuments/  text editing and Markdown preview
Sources/MediaKeyRouting/ paused tabs and handoff rules
Sources/NativeMessaging/ process transport and message framing
Sources/PageRendering/   Mac bitmap operations
Sources/PopoverPresentation/ placement and presentation
Sources/RequestPolicies/ download, redirect and provider requests
Sources/SitePermissions/ site grants, certificates and location
Sources/TransientPreferences/ in-memory settings
Sources/SearchPluginAPI/ developer tools interface
Sources/DevToolsLite/    lightweight developer tools package
Sources/DevToolsFull/    full developer tools package
Sources/DevToolsShared/  sources compiled into both packages
Sources/Search/
  App/Composition/       startup, window creation, service lifetimes
  Browser/               observable window state and browser actions
    Session/             window records and restoration
    Spaces/              ordering and space changes
    Splits/              pairs of tabs and pane selection
    Tabs/                tab state, actions, strip and sidebar
  Profiles/              profile catalog and storage
  Platform/              macOS networking, storage, system and UI adapters
  Web/                   page construction and navigation delegates
    Interaction/         page menus, scrolling and smart zoom
  Features/              address, autofill, bookmarks, history, import, sync, …
Tests/SearchTestSupport/ isolated fixtures shared by app test targets
Tests/FolderSyncTestSupport/ peer fixtures for the two sync suites
Tests/NoWindows/         Objective-C test window helper
Tests/SearchTests/       app and feature behavior
Packages/SearchCore/     independent Foundation targets and tests
```

SwiftPM enforces the boundaries between the [launcher](Sources/SearchLauncher/main.swift), the Search library, the developer tools and the portable libraries. Within Search, the directory layout follows a convention. [Composition checks](Tests/test_composition.py) cover access to the production graph, static service ownership and explicit concurrency opt-outs.

## A small package that both apps could use

The Mac imports 13 products from the [local package](Packages/SearchCore/Package.swift). URLRules owns origin, address and domain rules. AutofillRules consumes account metadata. HistorySearch owns visit indexing, fuzzy matching and the visit ledger. SyncModels describes the portable portions of device tabs, settings and pins. BookmarkFormat contains the stored tree and its record format. CloudRecords contains the synchronization ledger and bookmark publication rules. PlaybackRules handles media timelines. MarkdownRendering converts article Markdown to HTML while preview policy stays with the caller. TabPolicy covers tab placement and suspension. WebFeeds parses feeds. WebGeometry handles snapping and scroll motion. ContentRules contains filtering and display rules. TranslationRules handles languages, queues and segments. Each has an independent test target. The iPhone app can adopt one at a time, keeping WebKit, authentication and cloud account lifetimes in its own app.

[BookmarkFormat](Packages/SearchCore/Sources/BookmarkFormat/BookmarkFormat.swift) implements record names, part ordering, splitting and reassembly using Foundation. The Mac app imports this local SwiftPM product. Its [fixtures](Packages/SearchCore/Tests/BookmarkFormatTests/BookmarkFormatTests.swift) exercise exact bytes for small records, continued folders, unknown fields and invalid parts.

I compared the package with the [iPhone split and join functions at d5d62714](https://github.com/driceroland/Search-iOS/blob/d5d62714c507be03523ccd5c2e9b19fad8a3de72/Sources/Sync.swift#L548-L662) in a temporary Mac test target. With 400 and 6,000 pages, each implementation produced identical parts and reconstructed the other’s output. The three cross-checks also cover nested folders, an unknown field across splits, malformed input and numeric part order. The three package tests passed alongside them. Search-iOS has no dependency on this fork.

| Candidate | What to share first | What stays with each app |
| --- | --- | --- |
| Bookmark format | One implementation and round-trip fixtures | Account state, deletion policy, backup and conflict resolution |
| Open tabs and pins | Fixtures in both directions, including unknown fields | Mac [tab groups](Sources/Search/Features/Sync/ICloudSync.swift) and richer pin layout, which the [phone models](https://github.com/driceroland/Search-iOS/blob/d5d62714c507be03523ccd5c2e9b19fad8a3de72/Sources/Sync.swift#L19-L68) do not describe |
| Shared settings | Decode tests for missing and optional values | Defaults, validation of platform-specific options and the screens that edit them |

A local package lets the Mac app and its tests use the same rules today. If both projects adopt it, a versioned first-party package would let each app pin a supported release and update on its own schedule. Cross-version fixtures should run in both projects before replacing either implementation. This leaves the decisions in [#2756](https://github.com/driceroland/Search/pull/2756) and the work in [Search-iOS #48](https://github.com/driceroland/Search-iOS/pull/48) intact.

## Pilot measurements

> These tables use `55546947`. See the [repeat measurements](Benchmarks/2917/validation.md) for results after the Swift 6 migration, including the two cases that looked slower here.

The [initial pilot](https://github.com/Skyline-23/Search/tree/55546947) started from [92ae8dfb](https://github.com/driceroland/Search/commit/92ae8dfb). PureDI lets the tests vary the scheduling policy. Moving computation to a worker can free the main actor even when the operation takes longer overall.

Apple M3 Pro, macOS 27.3.1, Swift 6.4.4. All inputs were synthetic.

### Does injection itself keep the UI available?

[The publication probe](Tests/SearchTests/Features/Sync/SyncResponsivenessTests.swift) exercises the app’s local sync path with a fresh test owner and stand-in engine. The same 6,000 bookmarks in 40 folders are imported, published again without changes, then published after renaming one page. The comparison includes preparing the records, updating the in-memory ledger and queueing local offers. It excludes network calls, disk persistence and rendering.

The direct control calls the branch’s synchronous `publish()`. The other two call `requestPublication()` with either a main-actor implementation or the normal `BookmarkWorker` passed to the initializer. Comparing the two scheduled modes keeps the surrounding code the same. The direct control also changes the scheduling path, so the difference between the first two columns cannot be attributed to injection overhead.

The probe requests a main-actor tick every 2 ms and records the longest interval, including the start and end of the operation. Each cell gives **median longest gap / median elapsed time**, in milliseconds. Each of the six execution orders ran twice after warm-up. [All 108 observations](Benchmarks/2917/publication.csv) are included.

| Local publication | Direct | Injected, main actor | Injected, worker actor |
| --- | ---: | ---: | ---: |
| Initial import | 58.49 / 58.49 | 60.81 / 60.85 | 3.09 / 59.01 |
| Unchanged | 62.00 / 62.00 | 65.42 / 66.12 | 3.08 / 63.58 |
| One page renamed | 130.74 / 130.74 | 136.45 / 137.15 | 3.10 / 134.07 |

Both main-actor paths had a gap above 16 ms in all 36 operations each. The worker had none in 36 operations. The largest observed worker interval was 3.39 ms. Timer scheduling itself contributes to the gap. This is a measure of main-actor availability, not a claim that each update blocked for 3 ms. The test checked that the local records decoded to the expected tree and that an unchanged publication offered no new bookmark records.

The next experiment below measures **the first queued job** during preparation alone. It cannot see later stalls when the result returns. The repeated ticks above address that limitation.

### How soon can the main actor run another job?

[ResponsivenessTests](Tests/SearchTests/App/Diagnostics/ResponsivenessTests.swift) queues a main-actor job immediately before starting the operation. Wait is the time until that job begins. Elapsed is the time until the operation returns. The job can run after the call returns, so wait may exceed elapsed. Wait and elapsed columns show medians in milliseconds, with 36 observations per path from three runs of 12 alternating pairs. P95 uses the nearest rank. [Raw worker samples](Benchmarks/2917/workers.csv) include the order within each run.

| Workload | Main wait, direct → worker | P95 wait, direct → worker | Elapsed, direct → worker |
| --- | ---: | ---: | ---: |
| 400 bookmarks | 1.49 → 0.012 | 1.57 → 0.025 | 1.42 → 1.44 |
| 6,000 bookmarks | 50.43 → 0.032 | 56.94 → 0.055 | 48.11 → 49.82 |
| Open 2,000 visits | 4.54 → 0.023 | 5.17 → 0.043 | 4.52 → 4.89 |
| Match all 2,000 URLs | 5.61 → 0.023 | 6.17 → 0.049 | 5.58 → 1.41 |
| Match 200 Korean titles | 3.76 → 0.021 | 3.96 → 0.048 | 3.73 → 3.14 |

For 6,000 bookmarks the main job waited over 16 ms in 36 of 36 direct calls and 0 of 36 worker calls. The median completion time increased about 1.7 ms. Both paths prepared identical bytes. The measurement covers encoding, comparison and partitioning with an initially empty record set. It excludes CloudKit, network time, ledger writes and the final input check. A queued job is a scheduling probe. It cannot count dropped frames.

For History, the direct comparator performs the original filtering, day grouping and sorting, returning ordered traces. The worker also builds row descriptors. Both return the same traces. Each round starts with a new worker and the next two queries reuse its index. This comparison includes the indexing change and does not time SwiftUI drawing.

Both probes ran in optimized XCTest bundles linked against the app’s SwiftPM Release objects with whole-module optimization disabled. The app runs below use normal Release builds. The earlier standalone split-only experiment in the issue has a smaller workload and separate numbers.

### What happened in a Search window?

[The app probe](Tests/perf_responsiveness.py) launches a hidden 1280 × 820 window, seeds 2,000 visits and verifies that the History tab actually opens and closes. For each size, each build ran twice with five opens per launch. The second round reversed the build order. Each opening was observed for 750 ms. The app’s existing run-loop observer records the time from a wake to the next sleep, which can include layout, drawing and unrelated work. A long pass is a risk for input latency. These timings do not measure when a frame reached the display.

[Raw app samples](Benchmarks/2917/history.csv) include every opening, counts over 16 and 50 ms, process CPU time and resident memory. The table shows base → branch. Peak pass is the median of the ten longest-pass observations. Worst is the maximum across those opens. CPU is process time during the observation window. RSS covers the Search process only, sampled while History was open.

| Session | Peak pass (ms) | Worst (ms) | Passes >16 ms | Passes >50 ms | Median CPU (ms) | Median RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 118 tabs | 84.9 → 79.3 | 185.2 → 181.1 | 57 → 42 | 12 → 11 | 424.4 → 417.4 | 178.5 → 171.1 |
| 418 tabs | 83.4 → 71.0 | 156.1 → 117.5 | 56 → 59 | 14 → 11 | 426.4 → 421.4 | 187.1 → 180.4 |

**The app result is mixed.** Peak pass medians fell about 7% and 15% when pooling both runs. In the first round alone both medians were higher on the branch. On the larger session there were three more passes over 16 ms across ten opens. Both builds still had passes over 100 ms. Two launches per size give a useful signal for further profiling, with too much variation to claim a consistent improvement. The RSS difference while History was open is an observation for this workload. Before opening, the two builds were within 0.5 MiB of each other.

In a separate six-second sample of the 418-tab branch process during History opens and closes, `HistoryListWorker.page` and `History.ListSnapshot.entries` appeared on cooperative worker threads. One main-thread stack through [BrowserView.layout](Sources/Search/App/Windows.swift) → `NSHostingView.layout` → SwiftUI rendering accounted for 255 of 2,281 main-thread samples. That is a lead for profiling layout. Sampling did not tie a particular frame or stall to this call stack.

### Separate controls

[Control samples](Benchmarks/2917/controls.csv) came from one more launch per build and session size, without opening History. Each entry is a median in milliseconds, base → branch. The tab columns cover eight selections followed by the same eight selections. Each scroll used 40 steps plus a 50-step glide, alternating direction four times. Space changes ran four times. The pass columns use the longest main-loop pass in each action. The gap column uses the 95th percentile of display-link intervals within each scroll.

| Session | First tab pass | Repeat tab pass | Space pass | Scroll pass | Scroll gap P95 | Scroll CPU |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 118 tabs | 69.00 → 60.50 | 60.75 → 52.75 | 112.90 → 109.75 | 12.50 → 18.20 | 8.30 → 8.30 | 450.60 → 465.50 |
| 418 tabs | 71.65 → 64.20 | 66.45 → 66.20 | 161.25 → 167.55 | 26.40 → 25.35 | 11.85 → 8.30 | 599.90 → 603.95 |

The smaller session’s scroll pass and the larger session’s space pass increased. Scroll CPU rose in both. These controls have too few independent launches to attribute the differences to this change. The pilot kept the original tab animation and scroll scheduling.

## Pilot validation and limitations

- Both revisions built as Release apps, packaged locally with ad hoc signatures. The compiler reported the same 105 source warnings in each build after normalizing the moved paths. The subsequent Swift 6 conversion addressed the concurrency diagnostics.
- The original branch ran 542 selected XCTest cases in a single process. 541 passed and the real Claude installation check skipped because its executable was unavailable. That run covered a subset. The [full regression runs](Benchmarks/2917/validation.md#regression-coverage) include the split suites.
- Earlier runs exposed fixture setup problems. The original window restoration test also failed on the base revision when other windows had loaded pins first. The new test supplies the space's pin definitions and checks the original pin, its identity and the ordinary tab. History click tests use a fresh profile, wait for the actual list and exercise the original clicks. File loading tests use the temporary test store. Two local download timeouts in a busy early run passed on repeat without a change to the downloader.
- After adding the publication probe, 139 selected XCTest cases passed with both opt-in probes enabled. Both probes and 124 sync tests also passed in the optimized bundle.
- Three standalone package tests passed. The package compiled for an arm64 iOS 17 simulator target. The Mac history URL regression script passed. No Search-iOS app build, live iCloud account, real credential prompt or device sync was exercised.

## How to repeat the pilot

Use a clean checkout of each pilot revision on the same Mac. Use `55546947` for the pilot probes. For the current test products, follow the [test guide](Tests/README.md). Save output outside the checkout. Keep other builds idle and alternate the order of the two apps.

```sh
swift test --package-path Packages/SearchCore -c release
swift build --package-path Packages/SearchCore -c release \
  --triple arm64-apple-ios17.0-simulator \
  --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" --target BookmarkFormat
swift test --filter 'SignInServicesTests|ICloudSyncTests|HistoryListWorkerTests|HistoryClickTests|HistoryLoadingTests|ClosedWindowsHistoryTests'
SEARCH_RESPONSIVENESS_OUT="$TMPDIR/worker.json" SEARCH_SYNC_PULSE_OUT="$TMPDIR/publication.json" \
  swift test -c release --filter ResponsivenessTests
```

Build a local Release app in each checkout. Run the following from the fork with `PERF_APP` pointing to each app in turn. The scripts use Search’s test socket, disposable profiles and loopback pages. The two sizes include 18 pinned tabs across three spaces. They count session entries, not live WebKit processes.

```sh
export PERF_APP="/absolute/path/to/Search.app"
python3 Tests/perf_responsiveness.py 100
python3 Tests/perf_responsiveness.py 400
python3 Tests/perf_responsiveness.py 100 --controls
python3 Tests/perf_responsiveness.py 400 --controls
```

## Follow-up experiments

Keep the service boundary independently reviewable. Run the compatibility fixtures inside Search-iOS before making a shared package a release dependency. The unchanged case in the pilot still spent about 64 ms on a worker. A future test could examine whether an unchanged local revision and identical remote parts allow skipping preparation safely. For UI work, profile the expensive main-loop passes in a visible window with Instruments, including rapid queries, profile switches and a real account syncing. The worker experiment alone cannot establish a frame rate or explain every hitch in Search.
