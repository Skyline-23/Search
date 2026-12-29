# Keeping Search responsive with PureDI

> [!IMPORTANT]
> **In progress · downstream prototype for [#2917](https://github.com/driceroland/Search/issues/2917)**
> [Target architecture](#target-architecture) · [Current implementation](#current-implementation) · [Remaining work](#remaining-work) · [Pilot measurements](#pilot-measurements)
>
> The target describes the proposed end state for this fork. Implementation and validation are ongoing. The performance tables cover the initial pilot.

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

`App/Composition` assembles production services and creates windows. Split `AppDependencies` and `WebServices` into feature-specific inputs at that boundary. A feature cannot look up arbitrary services through a global registry or a general-purpose container.

For example, the autofill session receives account and authorization providers for Vault, Apple Passwords and passkeys. It owns the current selection. Before applying a delayed reply it checks the request and document identity. Its tests construct separate providers and stores directly, without copying `AppDependencies.live`.

### Where work runs

- **MainActor** owns AppKit, WebKit, visible state and applying validated results. Browser actions coordinate these steps.
- **Feature workers** handle expensive operations such as ranking history or preparing bookmark records. They receive snapshots. The owner checks cancellation, identity and revision before applying a result.
- **SearchCore** contains portable rules, formats and models in SwiftPM targets. Platform adapters and account policy stay in each app. Search-iOS adoption remains a separate decision.

### Completion criteria

The migration is complete when feature callers receive narrow inputs, remaining shared access has a documented owner, and isolated tests pass in different orders without production state. Verification also covers late replies after navigation or profile changes, full app and package test results, and a Release comparison of main-loop delays, operation time and memory at 118 and 418 tabs. Report regressions and skipped checks alongside improvements.

## Background

This branch is a working example for [Search #2917](https://github.com/driceroland/Search/issues/2917). It starts at [92ae8dfb](https://github.com/driceroland/Search/commit/92ae8dfb). The changes are separate commits so we can discuss service ownership, file layout, shared code and execution independently.

**The question is how soon the window can handle another input while work is in progress.** Moving work can cost extra time overall. PureDI makes the dependencies explicit. The scheduling change comes from passing immutable inputs to a separate actor and awaiting its result.

### Why start here?

A window used to reach into several sign-in sources directly. Some tests replaced the Apple connection after creating the window. That made it hard to tell which connection would answer a delayed prompt. Meanwhile the History panel built every row before returning to the event loop, and scheduled sync could encode and split a large bookmark tree in the same turn.

These are different problems. A shared service can be safe when one owner serializes its state. Creating a second service per window could even break a pending WebAuthn request. The useful distinction is between state that must be coordinated and work that can run on a snapshot.

### How maintenance changes

A new provider can be wired at the window initializer. A test can then supply a different provider without replacing a reference in a live window. Required initializer arguments make missing dependencies visible during compilation. The app keeps a shared instance where the connection must survive a window closing. Prompts and temporary selections belong to the window.

The same separation helps diagnose slow work. A test can feed the same bookmark tree to two execution policies, pause either one and switch accounts before the reply arrives. The tests exercise cancellation and revalidation without a production account. For a feature that only needs an immutable value, passing that value directly is enough.

## Current implementation

[The first pilot at 55546947](https://github.com/Skyline-23/Search/tree/55546947) covered sign-in providers, History presentation and scheduled bookmark publication. The [subsequent changes](https://github.com/Skyline-23/Search/compare/55546947...feat/2917-search-architecture) extend that approach to profiles, tabs and WebKit navigation. For example, the requesting window owns autofill authorization, and a queued navigation owns its loading turn. Unloaded tabs share window observation.

### Window ownership and responsiveness

[Agent controls](https://github.com/Skyline-23/Search/commit/243ec53b) now use the window registry that started the listener. That keeps the agent name, consent prompt and Stop button tied to the same set of windows, even when another window becomes active.

Two changes address different reasons the main thread might stall. [Certificate discovery](https://github.com/Skyline-23/Search/commit/17f9a912) runs keychain enumeration and chain building on a serial executor, then rechecks the tab and document before delivering a result. [Automation replies](https://github.com/Skyline-23/Search/commit/dee717cd) use bounded writes and resume when the client can read more. A slow reader can therefore wait without a retry loop on the main queue.

| Swift source under `Sources/Search` | [d12e4f63](https://github.com/Skyline-23/Search/commit/d12e4f63) | [8209120c](https://github.com/Skyline-23/Search/commit/8209120c) |
| --- | ---: | ---: |
| Lines referencing `Shared.windows` | 180 | 124 |
| Files containing those lines | 44 | 42 |
| Lines referencing any `Shared` member, including `windows` | 274 | 218 |
| Lines declaring `static let shared` or `static var shared` | 56 | 52 |

These counts exclude lines starting with `//` after indentation. They show where to review dependencies. A single line can hide several accesses, and the counts say nothing about elapsed time or frame delivery.

### Remaining work

- **Feature dependencies.** Split [WebServices](Sources/Search/App/Composition/WindowDependencies.swift) and [AppDependencies](Sources/Search/App/Composition/AppDependencies.swift) by feature. Keep assembly at app startup and window creation. A sign-in session should receive its account and authorization providers without gaining access to unrelated services such as media controls or local servers.
- **Test isolation.** [SignInServicesTests at bf6c0b24](https://github.com/Skyline-23/Search/blob/bf6c0b24/Tests/SearchTests/Features/Autofill/SignInServicesTests.swift#L8-L13) starts from `AppDependencies.live`. Copying that value can retain references to production services. Build fixtures from independent stores and test providers. Verify that two windows in separate test environments can receive replies in reverse order without sharing selections or writing to production stores. Repeat the tests in different orders.
- **Dependency ownership.** Review each caller, pass the relevant window or service into features, and document any remaining app-wide access at startup. Tests should be able to supply isolated windows.
- **Main actor.** Check the remaining work in browser actions and callbacks. Keep WebKit and UI changes on the main actor. Profile expensive computation and verify that late worker results cannot update a different tab or profile.
- **Validation.** Run the full app and package suites, report failures and skips, then compare Release builds at 118 and 418 tabs. Record main-loop stalls and memory alongside operation duration, including the scroll and space-switch cases that regressed in the pilot.

The app builds its dependencies in [App/Composition](Sources/Search/App/Composition). A window's [Browser](Sources/Search/Browser/Browser.swift) still publishes the state that the UI observes. Its feature extensions are part of the same Swift type. They provide places to follow a call, while the separate stores, rules and workers below define the actual boundaries.

| Where to start | Responsibility | Check |
| --- | --- | --- |
| [Window creation](Sources/Search/App/Composition/WindowDependencies.swift) | Resolve profile services, reuse shared connections and give the new window its own session state. | [Separate windows](Tests/SearchTests/App/WindowScopeTests.swift) |
| [Page services](Sources/Search/App/Composition/PageServices.swift) | Keep one loading budget across windows and return a turn when a page is discarded. | [Real WebKit views](Tests/SearchTests/Web/PageServicesTests.swift) |
| [Form submissions](Sources/Search/Features/Autofill/PageFormSession.swift) | Keep the pending login in the originating tab. A delayed callback carries the request identifier. Provider-specific name rules receive no password. | [Out-of-order replies](Tests/SearchTests/Features/Autofill/PageFormSessionTests.swift) |
| [Address matching](Sources/Search/Features/Address/AddressWorker.swift) | Rank a snapshot away from the main actor and bind it to the current input. | [Stale searches](Tests/SearchTests/Features/Address/AddressWorkerTests.swift) |
| [History](Sources/Search/Features/History/HistoryImport.swift) and [bookmark imports](Sources/Search/Features/Bookmarks/BookmarkMergeWorker.swift) | Merge on a worker and recheck the destination before installing a result. | [Concurrent edits](Tests/SearchTests/Features/Bookmarks/BookmarkMergeWorkerTests.swift) |
| [Space layout](Sources/Search/Browser/Spaces/SpaceLayout.swift) | Interpret ordering and repaired home positions once for all profiles. Invalidate the row on a profile change. | [Order and invalidation](Tests/SearchTests/Browser/Spaces/SpaceLayoutTests.swift) |

## What to review in the pilot

```mermaid
flowchart LR
    Window[Browser initializer] --> Services[SignInServices]
    Services --> Vault
    Services --> Apple[Apple Passwords]
    Services --> Passkeys
    Panel[History panel] -->|snapshot and query| List[HistoryListWorker]
    List -->|rows for current revision| Panel
    Sync[ICloudSync] -->|tree and previous parts| Worker[BookmarkWorker]
    Worker --> Format[BookmarkFormat]
    Worker -->|prepared parts| Sync
    Sync -->|after validation| Ledger[Sync ledger]
```

| Change | Ownership and behavior |
| --- | --- |
| [Window dependencies](Sources/Search/Features/Autofill/SignInServices.swift) | The application supplies the existing providers at window creation. Tests pass their own values before the window can use them. Vault, Apple Passwords and passkeys are peers. The production Apple connection and WebAuthn coordinator stay shared. |
| [Autofill tests](Tests/SearchTests/Features/Autofill/SignInServicesTests.swift) | Two windows can receive answers in reverse order. Navigation before an authentication reply prevents a secret read. A passkey choice returns to the coordinator that offered it. |
| [Scheduled sync](Sources/Search/Features/Sync/BookmarkPublication.swift) | Each sync owner gets a worker. It receives only the local tree and existing bookmark parts. The main actor owns the engine, account and ledger. It checks cancellation, engine identity, join state and both inputs before writing. A changed tree schedules another attempt. Explicit publication, joins and conflict repair keep their synchronous ordering. |
| [History](Sources/Search/Features/History/HistoryListWorker.swift) | Each open panel owns a worker. It groups a copy-on-write snapshot into days once per store, revision and calendar. Later queries reuse the index. The window checks store, revision and query again before replacing the rows. Closing the panel releases its index. |

The workers use Swift concurrency. They can run independently of the main actor. They do not reserve dedicated threads. Cancelling a job prevents applying obsolete output, although an encoding operation that has already started may still finish. Copy-on-write can also allocate when the source changes during a read. View updates, WebKit access and applying prepared records still take time on the main actor.

## Current directory layout

```text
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
Tests/SearchTests/       app and feature behavior
Packages/SearchCore/     independent Foundation targets and tests
```

The executable still contains views, WebKit adapters, feature orchestration and platform integrations. SwiftPM enforces the boundaries between the app and the portable products. File layout within the executable follows a convention.

## A small package that both apps could use

The Mac imports six products from the [local package](Packages/SearchCore/Package.swift). URLRules owns origin, address and domain rules. AutofillRules consumes account metadata. HistorySearch owns visit indexing, fuzzy matching and the visit ledger. SyncModels describes the portable portions of device tabs, settings and pins. BookmarkFormat contains the stored tree and the merge and record rules. MarkdownRendering converts article Markdown to HTML while preview policy stays with the caller. Each has an independent test target. The iPhone app can adopt one at a time, keeping WebKit, authentication and cloud account lifetimes in its own app.

[BookmarkFormat](Packages/SearchCore/Sources/BookmarkFormat/BookmarkFormat.swift) implements record names, part ordering, splitting and reassembly using Foundation. The Mac app imports this local SwiftPM product. Its [fixtures](Packages/SearchCore/Tests/BookmarkFormatTests/BookmarkFormatTests.swift) exercise exact bytes for small records, continued folders, unknown fields and invalid parts.

I compared the package with the [iPhone split and join functions at d5d62714](https://github.com/driceroland/Search-iOS/blob/d5d62714c507be03523ccd5c2e9b19fad8a3de72/Sources/Sync.swift#L548-L662) in a temporary Mac test target. With 400 and 6,000 pages, each implementation produced identical parts and reconstructed the other’s output. The three cross-checks also cover nested folders, an unknown field across splits, malformed input and numeric part order. The three package tests passed alongside them. Search-iOS has no dependency on this fork.

| Candidate | What to share first | What stays with each app |
| --- | --- | --- |
| Bookmark format | One implementation and round-trip fixtures | Account state, deletion policy, backup and conflict resolution |
| Open tabs and pins | Fixtures in both directions, including unknown fields | Mac [tab groups](Sources/Search/Features/Sync/ICloudSync.swift) and richer pin layout, which the [phone models](https://github.com/driceroland/Search-iOS/blob/d5d62714c507be03523ccd5c2e9b19fad8a3de72/Sources/Sync.swift#L19-L68) do not describe |
| Shared settings | Decode tests for missing and optional values | Defaults, validation of platform-specific options and the screens that edit them |

A local package lets the Mac app and its tests use the same rules today. If both projects adopt it, a versioned first-party package would let each app pin a supported release and update on its own schedule. Cross-version fixtures should run in both projects before replacing either implementation. This leaves the decisions in [#2756](https://github.com/driceroland/Search/pull/2756) and the work in [Search-iOS #48](https://github.com/driceroland/Search-iOS/pull/48) intact.

## Pilot measurements

Apple M3 Pro, macOS 27.3.1, Swift 6.4.4. All inputs were synthetic. I measured two different things because a background job can give the window time to respond while taking longer to finish.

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

The smaller session’s scroll pass and the larger session’s space pass increased. Scroll CPU rose in both. These controls have too few independent launches to attribute the differences to this change. This branch makes no change to tab animation or scroll scheduling.

## Pilot validation and limitations

- Both revisions built as Release apps, packaged locally with ad hoc signatures. The compiler reported the same 105 source warnings in each build after normalizing the moved paths. This prototype leaves existing concurrency warnings outside its scope.
- The original branch ran 542 selected XCTest cases in a single process. 541 passed and the real Claude installation check skipped because its executable was unavailable. The full repository suite was not run.
- Earlier runs exposed fixture setup problems. The original window restoration test also failed on the base revision when other windows had loaded pins first. The new test supplies the space's pin definitions and checks the original pin, its identity and the ordinary tab. History click tests use a fresh profile, wait for the actual list and exercise the original clicks. File loading tests use the temporary test store. Two local download timeouts in a busy early run passed on repeat without a change to the downloader.
- After adding the publication probe, 139 selected XCTest cases passed with both opt-in probes enabled. Both probes and 124 sync tests also passed in the optimized bundle.
- Three standalone package tests passed. The package compiled for an arm64 iOS 17 simulator target. The Mac history URL regression script passed. No Search-iOS app build, live iCloud account, real credential prompt or device sync was exercised.

## How to repeat this

Use a clean checkout of each revision on the same Mac. The branch supplies the two probes. Save output outside the checkout. Keep other builds idle and alternate the order of the two apps.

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

Keep the service boundary independently reviewable. Run the compatibility fixtures inside Search-iOS before making a shared package a release dependency. The unchanged case still spends about 64 ms on a worker. A future test could examine whether an unchanged local revision and identical remote parts allow skipping preparation safely. For UI work, profile the expensive main-loop passes in a visible window with Instruments, including rapid queries, profile switches and a real account syncing. The worker experiment alone cannot establish a frame rate or explain every hitch in Search.
