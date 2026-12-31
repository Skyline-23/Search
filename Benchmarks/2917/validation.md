# PureDI and Swift 6 in Search

> [!NOTE]
> This compares the earlier fork revision with upstream. See the [follow-up](follow-up.md) for the later changes and measurements.

I compared [upstream at 92ae8dfb](https://github.com/driceroland/Search/tree/92ae8dfb771c00b4b7eb3764d0001888b1a53f38) with the [fork at e1aa9c98](https://github.com/Skyline-23/Search/tree/e1aa9c988c4e51b1560be5d32aae7351a1b01d66). The [architecture proposal](../../ARCHITECTURE.md) explains how the fork separates feature inputs and lifetime ownership. The [initial pilot](../../ARCHITECTURE.md#pilot-measurements) used an earlier commit.

- Preparing a single rename in a tree of 6,000 bookmarks occupied the main actor for long stretches when run synchronously. Moving preparation to a worker reduced the median longest gap between main-actor samples from 125.61 to 3.07 ms. End-to-end time rose from 125.61 to 127.55 ms. Synchronous injection alone left a 130.54 ms gap.
- The [regression runs](#regression-coverage) match by ID and outcome after one full repeat. The first parallel run lost two loopback responses in one test. Both versions showed occasional failures in that test when run alone.
- The 418-tab space switch had a shorter longest pass in all 12 hidden pairs and all eight offscreen pairs. A long pass remained at the end of the transition. The 118-tab scroll results were mixed.
- Search used about 2 MiB more at 118 tabs after scrolling and switching. The difference at 418 tabs was under 1 MiB. Both builds released all closed web processes. A [test-only hover subscription](#window-lifetimes) retained a model for each closed window at `e1aa9c98`.

## Release comparison

I built both apps on the same 12-core Apple M3 Pro with 36 GiB of memory, macOS 27.3.1, SDK 27.3 and Swift 6.4.4. Each build used its revision's Release script with five build jobs and local ad hoc signing. Both produced stripped arm64 apps at version 1.0.31 using `-Osize`. I verified the signatures and compared each executable with the recorded digest before launching it.

| One clean build per version | Upstream | Fork |
| --- | ---: | ---: |
| Build, package and sign | 330.81 s | 297.69 s |
| Main executable | 21,464,864 bytes | 23,642,496 bytes |
| Source warning lines | 105 | 29 |

The [executable](verification/builds.csv) grew 10.1%. File size and the physical memory occupied by a running app are different measurements. One build per side cannot establish a compile-time improvement.

### What the window tests measure

I used the [window probe](../../Tests/perf_responsiveness.py) from the fork with fresh profiles, synthetic sites on loopback, 2,000 history entries and a 1280 × 820 window. The three spaces split ordinary tabs 50/30/20 and each had six pins. The 118- and 418-tab sessions had 56 and 206 tabs in the starting space. Each tab counts once whether WebKit has built its page yet or not.

- **Hidden controls.** 12 pairs per size repeated the pilot. Each process selected eight unbuilt tabs, revisited the same eight, scrolled four times in alternating directions and switched between two spaces four times. Each switch ran with the hidden window's instant transition.
- **Offscreen drawing.** Eight more pairs per size used [staging](../../Sources/Search/App/Diagnostics/FoldFrames.swift) for the scrolls and the slide animation for space switches. This put the window outside every display while allowing it to draw. The space test recorded when the run loop first reported the destination column's own rows. The slide can show an intermediate view sooner.
- **History.** Six separate pairs per size opened and closed the history view five times each. Each opening had a 750 ms observation interval.
- **Pairing.** Each pair launched one copy of each build, sequentially. The starting build alternated within each size and workload. Pilots and warmups were separate. I checked the selection state, movement, final space and number of observations against the plan. All 104 launches completed. All 320 scrolls moved in the requested direction. Each of the 320 switches reached the requested space. Every offscreen switch also recorded the intermediate state. All 120 history openings and closings completed.

A *pass* is a main run-loop interval from wake to sleep. For each action I used the longest observed pass. I took the median across actions in each process, then the median across fresh processes. The paired difference is the median of fork minus upstream within each pair. It can differ from subtracting the two group medians. The intervals resample whole pairs 20,000 times with replacement, taking the 2.5th and 97.5th percentiles. These are descriptive intervals for a single machine. They do not correct for looking at many metrics.

Both builds’ [scroll probes](../../Sources/Search/App/Diagnostics/PaceFrames.swift) moved the sidebar's clip view by 40 steps and a 50-step glide at a requested 120 steps per second. A pilot that sent wheel events to a hidden window produced zero movement on both builds and was excluded. The fork schedules steps using `Task.sleep` where upstream used `DispatchQueue.asyncAfter`. Display-link intervals, CPU time and loop passes include the cost of running the probe. Neither run measures a physical trackpad, a presented frame or a user's perceived latency.

### Rechecking the two slower pilot workloads

| Workload | Upstream → fork (ms) | Paired difference [95% interval] (ms) | Lower in fork | Worst observed (ms) | Actions over 50 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| 118 tabs, scroll, hidden | 19.03 → 18.90 | +0.48 [-1.88, +3.70] | 6/12 | 35.5 → 35.5 | 0 → 0 |
| 118 tabs, scroll, offscreen | 15.90 → 15.48 | -0.95 [-3.15, +1.15] | 6/8 | 30.6 → 30.5 | 0 → 0 |
| 418 tabs, switch, hidden | 178.00 → 162.65 | -14.05 [-16.23, -10.83] | 12/12 | 749.4 → 203.2 | 48 → 48 |
| 418 tabs, switch, offscreen | 164.48 → 149.60 | -15.13 [-15.95, -13.35] | 8/8 | 215.7 → 163.8 | 32 → 32 |

**418 tabs.** The fork had a shorter longest pass in every pair. The worst upstream observation (749.4 ms) came from the final hidden pair. I retained it. Omitting any one hidden pair moves the estimated difference between −14.7 and −13.4 ms. The result also held in both launch orders. Every space switch in both versions still had a pass over 50 ms.

**118 tabs.** Both scroll intervals span zero. For the last three scrolls in a hidden window the medians were 16.50 → 18.50 ms, with a paired difference of +2.35 ms [−0.85, +7.55]. With drawing enabled they were 15.05 → 14.70 ms and −0.75 ms [−3.40, +0.60]. Looking at the fourth stroke alone after seeing the results, it took longer on the fork in 9/12 hidden pairs and 5/8 offscreen pairs. The median P95 display-link gap stayed at 8.3 ms in both conditions. This is a reason to keep watching repeated scrolling. The data do not establish a general improvement or regression.

The [individual pairs](verification/focus.csv) include every action in both versions. [All workload summaries](verification/ui.csv) include first and later actions, CPU time, paired intervals and tail measurements. The last two columns use individual actions. Each action contributes its longest pass once.

### Other window measurements

| Condition | First tab (ms) | Revisit (ms) | Scroll (ms) | Scroll CPU (ms) | Scroll gap P95 (ms) | Switch (ms) | Destination rows (ms) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 118, hidden | 72.8 → 63.8 | 60.5 → 53.5 | 19.0 → 18.9 | 446.8 → 446.9 | 8.3 → 8.3 | 122.3 → 115.1 | 122.3 → 115.1 |
| 118, offscreen | 71.6 → 63.2 | 59.7 → 53.7 | 15.9 → 15.5 | 339.3 → 340.2 | 8.3 → 8.3 | 120.0 → 114.0 | 1261.0 → 1255.3 |
| 418, hidden | 77.2 → 71.7 | 68.8 → 60.4 | 23.3 → 24.7 | 587.2 → 582.7 | 9.1 → 8.3 | 178.0 → 162.7 | 178.0 → 162.7 |
| 418, offscreen | 75.9 → 71.6 | 69.5 → 62.2 | 20.2 → 19.3 | 443.1 → 443.0 | 8.3 → 8.3 | 164.5 → 149.6 | 1306.1 → 1291.4 |

Each cell gives upstream → fork. Tab, revisit, scroll and switch times use the longest run-loop pass. First selections and revisits precede staging in both conditions. CPU is Search process time during each scroll. Gap P95 uses the 95th percentile of display-link intervals within each scroll. Destination rows use the end of the first matching pass within 1.8 s.

**Why did the destination take over a second?** The [original design](https://github.com/driceroland/Search/commit/cbc8316287227afb60a6f2bd5c1047d522b1471a) moves a lightweight preview and defers replacing the sidebar's actual rows so another gesture can begin. With no pointer movement, [landSoon](../../Sources/Search/Browser/Spaces/SpaceSwipe.swift#L459-L483) schedules the change 0.8 s after the slide. Both builds use this delay.

For 418 tabs the probe first [observed the preview](verification/transition.csv) at 123.53 → 125.30 ms. The pass that restored the destination's own rows started at 1,141.75 → 1,141.50 ms and took 164.48 → 149.43 ms. This was the longest pass in 32/32 upstream and 31/32 fork switches. It identifies where the stall occurs. It does not isolate a particular function inside that pass. The final time includes the intentional pause and does not imply a blank screen for that interval.

**History.** Both median passes were shorter, with wide paired intervals in six pairs per size. The speedup seen in the dedicated worker test cannot establish a reliable improvement in the complete window.

| History | Longest pass (ms) | Paired difference [95% interval] (ms) | Worst (ms) | CPU (ms) | Search RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| 118 tabs | 91.90 → 67.15 | -24.40 [-41.25, +6.60] | 219.3 → 189.5 | 415.2 → 403.0 | 229.7 → 232.4 |
| 418 tabs | 73.35 → 69.25 | -3.30 [-43.90, +24.85] | 226.4 → 180.4 | 424.1 → 404.9 | 238.0 → 239.5 |

### Physical memory

I sampled the physical footprint in MiB separately for Search and WebContent. These are snapshots after a 1.5 s observation window. History RSS above uses resident pages and cannot be directly compared to this measure.

| Tabs and condition | Search at start | Search after actions | WebContent at start | WebContent after actions | Built pages at end |
| --- | ---: | ---: | ---: | ---: | ---: |
| 118, hidden | 97.3 → 99.5 | 120.6 → 122.5 | 30.0 → 29.8 | 150.2 → 150.1 | 10 → 10 |
| 118, offscreen | 97.6 → 99.4 | 122.1 → 124.1 | 30.0 → 30.0 | 174.2 → 174.1 | 10 → 10 |
| 118, history | 97.4 → 99.4 | 107.4 → 108.8 | 29.9 → 30.2 | 30.3 → 30.5 | 1 → 1 |
| 418, hidden | 107.4 → 108.1 | 151.7 → 151.8 | 29.9 → 29.9 | 150.3 → 150.2 | 10 → 10 |
| 418, offscreen | 107.8 → 107.8 | 152.2 → 151.4 | 40.9 → 29.7 | 183.4 → 183.3 | 10 → 10 |
| 418, history | 107.5 → 107.9 | 116.4 → 116.4 | 35.5 → 29.7 | 36.0 → 30.2 | 1 → 1 |

The 118-tab app footprint after the control sequence rose by about 2 MiB in both conditions. The paired change was +2.10 MiB [+1.60, +2.35] hidden and +2.00 MiB [+1.40, +2.30] offscreen. At 418 tabs the paired changes were −0.55 MiB [−1.10, +0.95] and −0.65 MiB [−1.00, −0.10]. All these runs ended with ten built pages. WebContent varied more at startup. A single reading there cannot distinguish cached pages, allocator behavior and process startup.

### Closing and sleeping tabs

In two launch pairs I ran the [heavy-page workload](../../Tests/memory_close.py) three times per process. Each page allocates about 100 MiB of array storage and draws to a canvas. Search kept one empty tab open. Here each value is the median of the six readings per version. The [stage readings](verification/memory.csv) list every launch and round. The total includes Search, distinct WebContent processes and the identified GPU and network helpers. Different processes may share some memory.

| Stage | Search alone (MiB) | Sum of footprints (MiB) | Built pages | WebContent processes |
| --- | ---: | ---: | ---: | ---: |
| Ten heavy tabs open | 70.16 → 67.74 | 1,599.91 → 1,602.82 | 10 → 10 | 10 → 10 |
| Two seconds after closing | 65.63 → 63.45 | 83.70 → 81.26 | 0 → 0 | 0 → 0 |
| Twelve seconds after closing | 65.54 → 63.44 | 83.28 → 81.11 | 0 → 0 | 0 → 0 |

- All 60 closed page processes per version exited. The count of pages tracked by weak references matched the built pages. `heap -s` showed two Tab objects for one open row at each twelve-second check, in both versions. The extra model did not accumulate over the three rounds. The count was unchanged in the separate hover diagnostic below. I did not establish the owner of this single extra model.
- Comparing the first and third post-close readings, Search grew 0.77 and 0.94 MiB upstream, and 1.30 and 1.33 MiB on the fork. The fork finished slightly lower but grew slightly more over those rounds. It retained some of its initial allocation after closing. This short run cannot establish a long-term trend.
- When three of four heavy tabs slept, both versions kept the five tab models, including the empty one, with one page and one web process. Eight seconds after sleeping, the median sum of footprints was 239.50 → 236.42 MiB.

In the [picture workload](../../Tests/sleep_pictures.py), 19–20 of the 31 tabs were already asleep by the first check with the six-second timeout. I kept the final readings and left the missing all-awake baseline empty. With 30 sleeping, the heap held one PageView in each version, and the app footprint was 85.50 → 83.40 MiB. In [four additional runs](verification/awake.csv) I changed only the test's sleep delay to 60 seconds. This gave a complete awake sample before the first tab slept.

| State in the additional runs | App alone (MiB) | App and helpers (MiB) | Heap PageViews | Web processes |
| --- | ---: | ---: | ---: | ---: |
| All 31 awake | 86.05 → 83.55 | 741.60 → 733.35 | 31 → 31 | 31 → 31 |
| 30 asleep | 78.60 → 76.00 | 184.50 → 177.95 | 1 → 1 | 1 → 1 |

The two builds released similar amounts, with 557.10 MiB upstream and 555.40 MiB on the fork. All 31 tabs remained available. Each build had two runs per condition. These figures describe the local fixture and have limited precision.

### Window lifetimes

I kept one window open and opened and closed 30 more in succession. The test checked the application registry after every close. I counted objects with `heap -s` at the start, after each group of ten and again after eight seconds. I also checked weak references to a window's Browser, NSWindow and active Tab in a separate test. A flat list of windows by itself would miss the following problem.

| Synthetic hover | Stage | Upstream Browser / Tab | Fork Browser / Tab | Search footprint, upstream → fork |
| --- | --- | ---: | ---: | ---: |
| Original | Start | 1 / 1 | 1 / 1 | 45.90 → 46.80 MiB |
| Original | After 10 | 2 / 1 | 11 / 11 | 48.95 → 50.25 MiB |
| Original | After 20 | 2 / 1 | 21 / 21 | 49.00 → 50.85 MiB |
| Original | After 30 | 2 / 1 | 31 / 31 | 49.10 → 51.40 MiB |
| Original | After 8 s | 2 / 1 | 31 / 31 | 49.00 → 51.35 MiB |
| Disabled | Start | 1 / 1 | 1 / 1 | 46.20 → 47.25 MiB |
| Disabled | After 10 | 2 / 1 | 1 / 1 | 48.90 → 50.20 MiB |
| Disabled | After 20 | 2 / 1 | 1 / 1 | 49.10 → 50.05 MiB |
| Disabled | After 30 | 2 / 1 | 1 / 1 | 49.10 → 50.05 MiB |
| Disabled | After 8 s | 2 / 1 | 1 / 1 | 49.05 → 50.05 MiB |

**At `e1aa9c98`, the synthetic hover subscription could retain a closed window's model.** A reference graph from a disposable test process led through the [tab pill](../../Sources/Search/Browser/Tabs/TabBar.swift) and the Combine sink that updates its hover state. The view keeps the subscription in SwiftUI state. If the window goes away without the expected disappearance callback, the sink can continue to own the view's captured state. The subscription for [sidebar rows](../../Sources/Search/Browser/Tabs/SideIcons.swift) uses the same test channel.

- With the test hook enabled, the weak browser and tab survived the two-second deadline after closing the window. The NSWindow released. With the same Swift objects and the fixture's drawing probe disabled, all three weak references cleared.
- [Store.testing](../../Sources/Search/Platform/Storage/Store.swift) enables the [drawing probe](../../Sources/Search/App/Composition/LiveApplication.swift) under `SEARCH_PROBE` or when the executable's path includes `/.build/`. [Bench](../../Sources/Search/App/Automation/Bench.swift) consults that setting for synthetic hovers. A normal installation without that environment variable leaves them off.
- I used two additional, separate Release builds that disabled only synthetic hover registration in each version. All other probe instrumentation remained enabled. The fork returned to one Browser and one Tab after every group of ten in both launches. Upstream retained one additional Browser in this test with either setting. It did not continue growing.

**Follow-up after measurement.** Commit `6095044e` changed the hover callback to capture the binding and made sidebar preview access weak. The [two-window tests](../../Tests/SearchTests/App/WindowScopeTests.swift) check the tab strip, sidebar and icon column. Closing one window must release its browser, tab, window and hover registration while preserving the other registration. The tables above describe the original builds and diagnostic controls. They do not measure the fix or a user's installed profile.

In the [held-page check](../../Tests/closed_process.py), one view stayed in memory after close, another after sleep and one was blocked in a synchronous request. Both builds released the corresponding processes, kept the unrelated open tab responsive and woke a sleeping tab in a new process. They also passed the [single-page navigation](../../Tests/spa_swipe_back.py) and [zoomed back-navigation](../../Tests/zoom_swipe_back.py) scenarios. All [80 assertions per version](verification/app-checks.csv) ran separately from SwiftPM.

### Offscreen comparison without synthetic hover

I repeated the offscreen sequence in [eight more pairs per size](verification/diagnostic.csv) with the same hook disabled in both apps. These are additional diagnostics. The primary estimates above include the original probes.

| Test, offscreen | Original (ms or MiB) | Hook disabled (ms or MiB) | Disabled, paired difference [95% interval] |
| --- | ---: | ---: | ---: |
| 118 tabs, scroll (ms) | 15.90 → 15.48 | 16.53 → 16.30 | -0.65 [-1.70, +1.80] |
| 118 tabs, repeat scroll (ms) | 15.05 → 14.70 | 15.10 → 15.90 | -0.50 [-3.30, +3.10] |
| 418 tabs, switch (ms) | 164.48 → 149.60 | 162.90 → 143.90 | -19.65 [-21.95, -17.55] |
| 118 tabs, Search (MiB) | 122.10 → 124.05 | 121.40 → 124.25 | +2.75 [+2.20, +3.20] |
| 418 tabs, Search (MiB) | 152.20 → 151.40 | 151.75 → 151.85 | +0.20 [-0.80, +1.00] |

Both series found a shorter longest pass in all eight pairs of 418-tab switches. In both series the 118-tab scroll interval included zero and Search used more memory at 118 tabs. The extra footprint therefore persists even when the synthetic hover subscription is absent. These separate runs cannot attribute the difference to any one allocation. No user-visible failure specific to the fork was confirmed in the scenarios above. The test-only retention, repeated-scroll variation and remaining long passes are open observations.

## What kept the main actor available?

I ran the [bookmark publication test](../../Tests/SearchTests/Features/Sync/SyncResponsivenessTests.swift) in an optimized test bundle built from the fork, separately from the packaged app comparison. Each process used a fresh local ledger, a simulated sync engine and a 6,000-bookmark tree. The test checks the resulting data and whether publication was necessary. It makes one edit for the rename case. No account or network is involved.

The test requests a main-actor sample every two milliseconds throughout the operation. Each cell below gives the median **longest gap / total elapsed time**, in milliseconds, over 36 trials in three processes. Each process discarded a warmup and rotated the order of the three implementations.

| Operation | Direct on main | Injected on main | Injected worker |
| --- | ---: | ---: | ---: |
| First publication | 56.58 / 56.58 | 59.05 / 59.10 | 3.06 / 56.95 |
| Unchanged data | 60.15 / 60.15 | 62.90 / 63.57 | 3.07 / 61.11 |
| Rename one bookmark | 125.61 / 125.61 | 130.54 / 131.21 | 3.07 / 127.55 |

On both main-actor paths, all 108 operations recorded a gap over 16 ms. On the worker path none did. The largest worker gap was 5.97 ms. The rename took about 2 ms longer end to end on the worker. The decision to move preparation off the main actor explains the difference in availability. Injecting the same synchronous work left the actor occupied.

[Worker results](verification/workers.csv) also include a separate first-job probe. Its `medianMainMs` column gives the median wait for a queued job to start. It cannot detect a stall later in the operation. Neither probe measures display frame rates.

## Swift 6 and ownership

I checked the build commands, Swift file lists and linked test bundles in independent source exports. All 48 first-party Swift targets across the two packages compiled in Swift 6 language mode. The root has five libraries, a launcher and 20 test targets. SearchCore has 11 libraries and 11 test targets. Its libraries also appear in the app build. Each library counts once. The window-hiding helper is Objective-C. Swift 6 [enables complete concurrency checking](https://docs.swift.org/main/documentation/swift-6-concurrency-migration-guide/enabledataracesafety/).

- The compiler inputs cover 1,561 physical Swift files. This includes ten test support files used in 18 test products. Of the 1,578 files in the repository, the remaining 17 are the two manifests and 15 standalone tools or fixtures.
- After matching paths, all three full test builds emitted the same 35 distinct deprecation warnings. There were no concurrency warnings. The [target inventory](verification/targets.csv) includes direct framework links for each test bundle.
- I also reviewed the [composition checks](../../Tests/test_composition.py), application-owned storage and lifetime tests. Here are the source counts, including tests and standalone Swift files. Links to shared source files count once.

| Source check | Upstream | Fork |
| --- | ---: | ---: |
| Swift files | 1,083 | 1,578 |
| Static or class declarations named `shared`, `singleton` or `instance` | 81 | 0 |
| References through `Shared.` | 282 | 0 |
| `nonisolated(unsafe)` | 62 | 0 |
| `@unchecked Sendable` | 37 | 0 |
| `@preconcurrency` | 2 | 0 |
| `@escaping` | 496 | 180 |
| `MainActor.assumeIsolated` | 398 | 136 |

I found no app-owned service singleton or global container in this audit. The [composition root](../../Sources/Search/App/Composition/LiveApplication.swift) constructs Favicons and PageDrafts and owns [page blocking](../../Sources/Search/App/Composition/PageLoading.swift), which creates Shield. Application, profile, window and tab lifetimes have separate owners. [Isolation tests](../../Tests/SearchTests/App/IndependentApplicationTests.swift) create two applications with the same profile identifier and check provider identity, data, notifications and cancellation. Both names that still match a static `live` declaration are unrelated to production wiring. [SyncMerge](https://github.com/Skyline-23/Search/blob/e1aa9c988c4e51b1560be5d32aae7351a1b01d66/Sources/Search/Features/Sync/SyncMerge.swift) filters records and [SiteStyles](../../Sources/Search/Features/SiteSettings/SiteStyles.swift) builds a CSS script.

Apple framework state still exists. The [605 references](verification/references.csv) include 604 qualified `Type.shared` expressions and one inferred `URLSession.shared` in a test. All refer to AppKit, Foundation, SecurityInterface or XCTest. The [syntax review](ownership.md#where-services-are-created) excludes comments from the table above. There are 592 in tests, nine in Search startup, composition and platform adapters and four in developer tools. Some UI code still reads system events or settings directly. The count of `@escaping` includes 125 in Search, 42 in the developer tools and plugin API, and 13 in tests. These include WebKit delegates, [view actions](../../Sources/Search/Platform/UI/Plate.swift) and plug-in callbacks. Some of these closures are local design choices. A source scan cannot prove every lifetime or exclude every race.

## Regression coverage

Each run used a separate export of the same revision, six build jobs and the same fixtures. The runner discovered 212 SearchCore cases and 4,234 app cases. I checked the SwiftPM inventories against XCTest start and finish events, the runner reports and the process intervals. Each run launched 74 distinct test processes. No ID was missing, extra or repeated. All 4,015 cases in the pre-split inventory are accounted for after mapping moved cases and one renamed test. The fork adds 431.

| Run | Build | Discovery | Execution | Total | Passed | Skipped | Failed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Serial | 226.47 s | 34.20 s | 1,845.51 s | 2,106.18 s | 4,415 | 31 | 0 |
| Parallel, first | 164.11 s | 29.25 s | 1,247.10 s | 1,440.46 s | 4,414 | 31 | 1 |
| Parallel, repeat | 161.58 s | 28.82 s | 1,244.43 s | 1,434.83 s | 4,415 | 31 | 0 |

The [execution phase](verification/regression.csv) took 601.08 seconds less on the repeat (32.6%). The compiler used six jobs in every run. Cache warmth and unrelated activity can affect build times. The scheduler change applies to test execution. [Results by product](verification/products.csv) include time summed across each product’s processes. The largest two serial products were Apple Passwords (498.93 s) and tabs (484.46 s). Their main batches overlapped for 470.58 s on the repeat. The UI lane still used about 1,101 seconds, with 143 seconds of exclusive work. Periodic RSS samples of the test processes peaked at 1,246 MiB serial and 1,227 MiB on the repeat. These samples omit helper processes and can miss short peaks.

- Three pure test bundles ran concurrently. Two independent app bundles also ran at the same time, within a total limit of three processes. [The scheduler](../../Tests/swift_workers.py) reserves CPU and memory for WebKit and other apps. It falls back to one worker without a memory estimate.
- Test bundles used separate processes. The 11 pure bundles had no direct AppKit, WebKit or SwiftUI link. Tests that share focus, events or a pasteboard used a single UI lane. Independent processes could still run alongside that lane. The 41 exclusive batches included timing probes and tests with specific plug-in or process lifetime requirements. Each ran alone.
- The earlier split experiment ran the same 189 address tests with two opt-in skips. A cold product build took 216.49 s before the split and 163.88 s after it. In four alternating runs a one-file edit rebuilt in a median 7.45 s and 2.32 s respectively. Discovery took 1.94 s and 1.61 s, execution 16.94 s and 16.87 s. A warm build without edits went from 1.47 s to 1.58 s. Those earlier figures describe a local edit cycle. They use different revisions from the full regression runs.

### The intermittent failure in the first parallel run

The [loopback relay test](../../Tests/ExtensionRelayTests/ExtensionProxyTests.swift) opened 150 connections at once. It received 148 echoes in the first parallel run and 150 in both the serial run and the full repeat. Its batch ran alone in all three runs. I also saw two failures in ten isolated fork runs.

I then alternated the unmodified test in fresh processes with the order reversed in every other pair. **Both versions passed 19 of 20 runs.** Upstream received 2,998 of 3,000 echoes and the fork received 2,999. A separate diagnostic caught one upstream broken pipe while the client sent the first header. The original test discards the individual errors, so the cause of its two lost responses remains unknown.

To check the browser path I put a local HTTP fixture behind Search’s extension relay. A real nonpersistent WKWebView fetched 150 resources from one page, then ten views fetched 15 each. The fixture checked unique requests and the page verified each response. In four launches per version, all 44 documents and 1,200 payloads per version passed. WebKit controls the actual connection count. This exercise did not reproduce a browsing failure. I kept the relay, timeouts and test assertions unchanged during validation.

### Conditions and remaining gaps

Twenty-nine of the [31 skipped cases](verification/supplemental.csv) passed separately. I enabled 13 speed probes, ran 14 cases in an optimized test bundle, used a temporary exFAT image for the download test and enabled transparent AppKit windows for the placement test. Two contexts remained unavailable. The Claude executable was absent, and WebKit rejected the file permission before the extension policy test could reach its assertion. These extra runs leave the original full-run totals intact.

The 37 checks for composition, test selection and bundle isolation passed separately. All 11 SearchCore libraries compiled for an arm64 iOS 17 simulator. Offline cross-checks with [the iPhone code at d5d62714](https://github.com/driceroland/Search-iOS/tree/d5d62714c507be03523ccd5c2e9b19fad8a3de72) included bookmark trees, tabs, pins and settings. The Swift 6 checks also covered the standalone tools and helpers. The address, history and domain regression scripts passed. No iPhone app, signed-in sync, remote account, real credential or hardware input was part of this comparison.

The Swift suites and the repository's standalone app scripts cover different paths. I did not repeat every Python scenario. Earlier pin and site-style scenarios had preference persistence failures after relaunch on both builds when the test domain could not be written. The automatic translation choice also failed to survive a relaunch in both earlier builds. Launch arguments let the pinned fixture start correctly. They do not verify persistence across launches.

## Repeating the comparison

[The test guide](../../Tests/README.md) describes selecting a suite or all affected products. To compare full runs, use separate clean copies of `e1aa9c98` on the same Mac. Supply the same local Lite and Full bundles and a silent 30-second MP4 via `SEARCH_TEST_DEVTOOLS` and `SEARCH_SILENT_VIDEO`. I built the test plug-ins from `5f533e24`. The plug-in sources, API, package manifest and build script matched `e1aa9c98`. Keep the report directory outside the checkouts. Run these commands in sequence.

```sh
(cd "$SERIAL_COPY" && python3 -B Tests/run-ci-tests.py --jobs 6 --workers 1 --report "$OUT/serial.json")
(cd "$PARALLEL_COPY" && python3 -B Tests/run-ci-tests.py --jobs 6 --workers 3 --report "$OUT/parallel.json")
python3 -B Tests/compare_swift_runs.py "$OUT/serial.json" "$OUT/parallel.json"
```

The two matching full runs recorded the same source and test digest, `de8216548d8150ad9e36a4105138790eed3c4cb4f832d58bf21bd317689d8186`. The comparison checks per-test outcomes and scheduling. Run optional timing probes separately. Avoid other builds during app measurement.

To repeat a hidden run, work from the fork with the absolute path to one local Release app in `PERF_APP`. Repeat for the other app, reversing the order in the next pair. The argument counts ordinary tabs before the 18 pins. For the second condition I supplied `stage=True, clip=True` to `paceframes` and `glide=True` to `spacetime` in a separate driver. For shutdown I used the same [heavy-page workload](../../Tests/memory_close.py) with fresh test worlds, isolated launch arguments and aggregate heap counts. The [sleep probe](../../Tests/sleep_pictures.py) accepts `SLEEP_APP`.

```sh
python3 -B Tests/perf_responsiveness.py 100 --controls
python3 -B Tests/perf_responsiveness.py 400 --controls
python3 -B Tests/perf_responsiveness.py 100
python3 -B Tests/perf_responsiveness.py 400
SLEEP_APP="$PERF_APP" python3 -B Tests/sleep_pictures.py --tabs 31
```
