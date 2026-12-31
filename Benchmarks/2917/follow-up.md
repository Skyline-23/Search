# Responsiveness and memory after the Swift 6 changes

[Architecture](../../ARCHITECTURE.md) · [Regression tests](test-results.md) · [Sample tables](follow-up/) · [Earlier measurements](validation.md)

## What changed

- **Closing tabs and windows.** After closing twelve pages in the vertical sidebar, [twelve closed tab models remained upstream and none remained in the fork](#what-closing-a-tab-releases). All twelve could reopen in order. After ten window closes the fork kept one browser for its one open window. Upstream kept two. The [physical footprint](#repeating-a-window-close) of the fork was still 1.80 MiB higher at that point.
- **Responsiveness.** [Preparing a large bookmark change](#does-the-worker-help-if-the-same-dependency-stays-on-the-main-actor) on a worker gave the UI time to run. The [capture](captures.md) and [import](imports.md) tests distinguish the longest main-thread pause from the time the user waits for a file or preview.
- **Scrolling and switching.** The [100 launches](#scrolling-and-switching-before-preference-recovery) gave mixed results. At 118 tabs the staged scroll had no clear change in its longest pass. The hidden control used more CPU and memory. At 418 tabs the fork used less memory and had shorter space switches when both destinations were observable, but more gaps over 13 ms during a scroll. These measurements preceded the restart of the preferences service. The precise onset of the failure is unknown. I have no equivalent repeat with an active display after recovery.
- **One failing test.** Both [complete test runs](test-results.md#full-runs) failed the same download window animation. The display was asleep. Two further popover tests require an onscreen run. [Wheel delivery](test-results.md#checks-against-the-running-application) also needs another check on both builds.

## How I compared the applications

I used separate archives of [upstream at `92ae8dfb`](https://github.com/driceroland/Search/commit/92ae8dfb771c00b4b7eb3764d0001888b1a53f38) and [the fork at `063f2813`](https://github.com/Skyline-23/Search/commit/063f2813a3a9bbdced03e38523df97ec011e621d). Both builds used the revision's Release packaging script with five jobs, local ad hoc signing, arm64 and `-Osize`. The hardware was a 12-core Apple M3 Pro with 36 GiB, running macOS 27.3.1. The compiler was Swift 6.4.4 with SDK 27.3. The stripped executables both report version 1.0.31. I verified the signatures and the executable digests before the runs.

| Executable | Bytes | SHA-256 |
| --- | ---: | --- |
| Upstream | 21,464,864 | `afd156f215d282a66e0c7c4645fd20c84aed69d5d3a20027e0475288c625f392` |
| Earlier fork `e1aa9c98` | 23,642,496 | `0ef4b7d354e4374a05f5aecec064fea60c982cce2ba2107c94edc05aadb3dbb2` |
| Fork | 23,827,424 | `4e1cab48465da5cbc10a883bd626867e05004a7682814d88d524d0265db11ac8` |

The fork added 2,362,560 bytes to the executable relative to upstream. See the [section sizes](follow-up/sections.csv). Before restricting exports at `063f2813`, the build exposed 2,251 external symbols and occupied 24,050,496 bytes. The packaged app now exports the same 13 symbols as upstream. I compared its linked libraries, 3,523 Objective-C names and five plug-in protocol method lists with the build just before the link change. All matched. The check covers the link change. See the [application checks](test-results.md#checks-against-the-running-application) for coverage beyond linking.

### Inputs and observations

Each sample starts a fresh Search process in a disposable test profile. The [responsiveness script](../../Tests/perf_responsiveness.py) uses 100 or 400 loose tabs, another 18 pins across three spaces, 2,000 history entries and a 1,280 × 820 window. An early launch returned before all 418 rows had restored. I waited for the requested tab and row counts on both builds before resizing, then kept the three-second settling period. This check is separate from probe readiness. The warmups are excluded.

| Series | Pairs per size | What each process did |
| --- | ---: | --- |
| Offscreen drawing | 8 | Eight first visits, eight revisits, four scrolls and four animated space switches. The staged window drew outside the display. |
| Hidden window | 11 | The same actions with the repository's hidden control path and immediate space changes. |
| History | 6 | Five opens and closes of the history view with the same two tab counts. |

Pairs alternate which build goes first at each size. Application probes run one at a time. Three consecutive two-second host CPU readings under 50% were required before starting a pair. Other activity could continue during a pair. Once a measurement began, a busy host did not disqualify it.

I checked movement using the measured offsets. Both paths move the [scroll view](../../Sources/Search/App/Diagnostics/PaceFrames.swift) directly where available. Test-only hover listeners can be installed in both modes. Neither series sends a hover sweep. They differ in drawing and animation. The offscreen run sets `stage` and `clip` on `paceframes` and `glide` on `spacetime`. The destination sequence is S1, S0, S1, S0. The app reports the selected space separately from [each completed run-loop pass](../../Sources/Search/App/Automation/Bench.swift). A pass provides evidence for the destination list when the space matches and the column is showing its own rows. The observer can stop before a final pass returns to sleep. A missing record tells us neither when the rows appeared nor whether they were late. The probe does not measure GPU presentation, dropped frames or the user's full input latency.

For each metric, I took the median within one process, then the median across processes for each build. The paired change is the median of the within-pair differences, so it can differ from subtracting the two columns. Negative changes in time or memory favour the fork. The intervals resample whole pairs with replacement 20,000 times using seed 2917 and take the 2.5th and 97.5th percentiles. With eight pairs these intervals are approximate. I kept the tails and the first action separate, and checked both run orders. An interval containing zero leaves the direction uncertain. The raw comparisons are exploratory, with no adjustment for multiple metrics.

### Scrolling and switching before preference recovery

The [100 launches](follow-up/before-service.csv) in the table above preceded recovery of the preferences service. The staged run had eight pairs per size, the hidden run eleven and History six. I retained all complete pairs at those counts. The next hidden pair had four scrolls with no display-link callbacks or usable offsets in one build. The other build's display reported a different maximum refresh rate. I kept that failed attempt and its unpaired partner out of the estimates. Both processes had already exited before the [service restarted](test-results.md#independent-state). A future comparison needs to record both display state and preference availability.

| Before recovery | Upstream | Fork | Median paired change and interval |
| --- | ---: | ---: | ---: |
| 118 tabs, staged scroll, longest pass | 18.33 ms | 17.80 ms | −1.33 ms [−2.55, +0.55] |
| 118 tabs, hidden scroll, CPU | 438.45 ms | 449.00 ms | +10.90 ms [+3.65, +15.80] |
| 118 tabs, hidden, settled footprint | 120.7 MiB | 122.2 MiB | +1.70 MiB [+1.30, +2.00] |
| 418 tabs, staged scroll, CPU | 495.03 ms | 433.73 ms | −58.15 ms [−78.70, −35.85] |
| 418 tabs, staged scroll, display-link gaps over 13 ms | 0.96% | 1.71% | +0.85 percentage points [+0.58, +1.12] |
| 418 tabs, staged, settled footprint | 152.25 MiB | 131.35 MiB | −21.00 MiB [−22.30, −19.10] |
| 418 tabs, animated switch, matched longest pass | 172.6 ms | 138.5 ms | −38.95 ms [−43.75, −21.70] |

The last row requires the same destination to be observable on both sides. Both returned the requested space 32 times. I saw a completed pass carrying the destination rows 26 times upstream and 30 times in the fork, with 26 in common. The paired change using all recorded longest passes was −33.43 ms. One first tab visit per build at 418 tabs had no completed pass and was unavailable for that metric. The late-interval increase is a reason to compare input schedules and actual wheel delivery separately.

### Why a late switch can look unusually fast

A control run returned the requested space but recorded no rows for that destination. The [time observer](../../Sources/Search/App/Automation/Bench.swift) records a pass when the run loop is about to wait. It can miss an expensive pass in progress when the sample ends. I nested the ordinary 1.8-second observation in a 3.1-second one in the [same processes](follow-up/landing.csv). In one upstream process the longest pass was 55.3 ms in the short window and 1,150 ms in the longer one. I counted a missing pass as unavailable and kept it in the coverage figures.

One fork process missed the requested destination during both observations. The call returned the old space. The first separate readback found the new one and three more agreed. That attempt took 13.15 seconds from outside the process on a host averaging 87.4% CPU. Its result remains a failed observation. Across this diagnostic there were four runs with stack sampling, eight with nested timing and four with an additional delay. I excluded these sixteen launches from the primary comparison. Sampling can change the result.

The fourth move often began about 30 seconds after launch. I timed an 80 ms main-queue callback without moving anything. For Search I used one empty tab, no web content and two launches per condition, reversing the order on the second pass. For the smaller references I used a single launch per condition with no windows. These are [pooled callback medians](follow-up/timer-controls.csv), in milliseconds, from second 4 up to 30 and second 31 up to 49. The display was asleep.

| Process | Early | Later | Later with a process activity |
| --- | ---: | ---: | ---: |
| Command line | 83.3 | 84.1 | 83.9 |
| AppKit, prohibited activation policy | 83.4 | 83.4 | 83.4 |
| AppKit, regular activation policy | 83.3 | 268.7 | 216.6 |
| Upstream measurement build | 83.8 | 275.6 | 225.6 |
| Fork measurement build | 83.5 | 273.8 | 224.7 |

Both reference apps ran with `open -g -j -n`. The regular app had no Search code or WebKit dependency. Its first callback taking more than 200 ms began at about 30.5 seconds. The [Search probe](follow-up/clock.csv) still replied to a direct request in under one millisecond at the median. A delayed callback does not imply that the main thread was busy for the entire interval.

The last column uses [userInitiatedAllowingIdleSystemSleep](https://developer.apple.com/documentation/foundation/processinfo/activityoptions/userinitiatedallowingidlesystemsleep) only in a separate diagnostic. The ordinary measurement builds keep the existing [power policy](https://github.com/driceroland/Search/commit/226f6f42). The observations show a sensitivity to application state and elapsed time. They cannot identify a specific macOS scheduling policy or predict foreground frame delivery. I left system settings and production timers alone.

## Memory and object lifetime

### What closing a tab releases

I opened twelve local WebKit pages, closed them as a selection and kept the original tab open. In the vertical and icon layouts the upstream browser still had thirteen live `Tab` objects for one row after settling. The fork had one. In the horizontal layout both had one. In every layout each browser had zero of the closed pages or their web processes left. Using Reopen Closed Tab restored all twelve URLs in their original order and left the original tab alone, across all six sessions. [Counts and restoration](follow-up/reopen.csv)

The [row change](https://github.com/Skyline-23/Search/commit/1489b1dd) breaks an ownership path in hover callbacks. It lets a disappearing row finish its animation. It does not purge the history the user might want to reopen. The median memory costs below are separate observations. SwiftUI, the allocator and WebKit can retain resources even when the application object was released.

| Release workload | Upstream | Fork |
| --- | ---: | ---: |
| Web processes that exited after closing ten heavy pages six times | 60 of 60 | 60 of 60 |
| Extra tab objects at twelve seconds, in every round | 1 | 0 |
| Page views after closing, in every round | 0 | 0 |
| App footprint after closing, median of six rounds | 61.82 MiB | 63.07 MiB |
| App and measured helpers after closing | 79.44 MiB | 80.81 MiB |
| Browser objects eight seconds after closing 30 windows, two runs | 2, 2 | 1, 1 |
| App footprint after closing 30 windows, two runs | 50.5, 50.8 MiB | 52.4, 52.4 MiB |
| Awake, 31 tabs and 31 page views, app plus helpers | 736.1 MiB | 733.0 MiB |
| Asleep, 31 tabs and one page view, app plus helpers | 178.55 MiB | 178.95 MiB |
| Asleep, app only | 76.35 MiB | 77.75 MiB |

[Heavy pages](follow-up/heavy.csv) used two process launches per build, each with three successive rounds. I compared live objects with the rows still in the sidebar. The existing [close test](../../Tests/memory_close.py) allows one extra tab, so its success alone cannot establish that difference. After the third round the app was within 1.3 MiB of the first round on all four launches. The [window and sleep runs](follow-up/lifetime.csv) used another two pairs each. The sleep delay was 60 seconds to give all pages time to load. No page was already asleep at the first full measurement. The sleep and window results have too few independent launches for a general memory claim. The display woke during the second sleep pair. I kept both observations.

These figures use physical footprint in MiB. The combined figure sums the measured processes' footprints. It is not a measurement of the whole system. Resident set size, memory allocated in malloc zones and bytes charged to the process are different quantities. The object counts are from both the application's inventory and heap class counts when available.

### Repeating a window close

I repeated a shorter experiment with more independent launches, four pairs with ten windows per launch. Each time I kept the first window, opened one new window at a time, closed it and checked for one open window before proceeding. Eight seconds after the last close, the registry showed the original window. The heap still held two `Browser` objects in every upstream run, one in each fork run and one `Tab` in both.

| MiB, median within-pair change from upstream to fork | At rest | After closing | Additional growth during the exercise |
| --- | ---: | ---: | ---: |
| App footprint | +1.00 | +1.80 | +0.70 |
| Bytes allocated in malloc zones | +0.738 | +0.736 | −0.001 |
| Fragmentation in malloc zones | +0.123 | +0.913 | +0.755 |

The last column compares growth in each pair. The [individual runs](follow-up/windows.csv) and [zone measurements](follow-up/window-zones.csv) suggest an initial allocation difference and extra unused space in the zones during the exercise. The [heap classes](follow-up/window-classes.csv) included 409,600 more bytes of Swift metadata after the last close. The footprint gap widened while live allocations grew by about the same amount. Forcing the allocator to release pages or inserting a forced collection into the measurement would change the workload.

### Why a smaller heap can still have a larger footprint

In a separate series I measured a restored window before switching tabs or scrolling. I used `vmmap` for the [zones](follow-up/restore-zones.csv) and `heap` for the [classes with an absolute paired change of at least 16 KiB, plus Tab](follow-up/restore-classes.csv), with four fresh pairs per size. The columns show base and fork medians in MiB. The last column is a paired difference.

| Before interaction | Upstream | Fork | Paired change |
| --- | ---: | ---: | ---: |
| 118 tabs, process footprint | 94.0 | 94.3 | +0.45 |
| 118 tabs, allocated bytes in malloc zones | 60.93 | 60.63 | −0.30 |
| 118 tabs, zone fragmentation | 11.78 | 12.22 | +0.40 |
| 418 tabs, process footprint | 103.2 | 101.9 | −1.30 |
| 418 tabs, allocated bytes in malloc zones | 66.32 | 64.10 | −2.22 |
| 418 tabs, zone fragmentation | 15.70 | 16.41 | +0.67 |

At both sizes the heap attributed 458,496 additional bytes to Swift metadata. That change is already included in the allocation measurements. At 418 tabs the two closure-context categories used about 731 KB less in total. `Publishers.Drop`, `Subscribers.Sink` and `AnyCancellable` together used about 766 KB less. Live `Tab` objects used 214,016 fewer bytes with all 418 objects still present, 512 bytes per object. At 118 tabs fewer rows benefit, while the metadata cost remains. Some of the allocator's reserved space stays charged to the process. This explains why the footprint can rise while the number of live allocations falls. The class and zone snapshots overlap, and were taken at slightly different times. They cannot be added together to reconstruct [physical footprint](https://developer.apple.com/videos/play/wwdc2024/10173/).

### Ten heavy pages at a fixed age

The first close experiment suggested higher memory use by web content. To check the result I started four fresh pairs and opened ten copies of the same [loopback fixture](../../Tests/memory_close.py). Each page touches 100 MiB in typed arrays and draws to a 2,000 × 2,000 canvas. I checked the ready titles, the tab counts and the same ten web process IDs at six points from the end of setup through 55 seconds. The first pages therefore had longer to settle than the last.

| Physical footprint, MiB | Upstream | Fork | Paired change | Range of paired changes |
| --- | ---: | ---: | ---: | ---: |
| Web content at setup | 1,328.43 | 1,328.24 | −0.20 | −49.91 to +49.66 |
| Web content after 55 seconds | 1,328.31 | 1,328.10 | −0.21 | −49.91 to +49.66 |
| Search after 55 seconds | 65.58 | 67.43 | +1.68 | +1.47 to +2.11 |
| Search 12 seconds after closing | 61.23 | 62.63 | +1.27 | +1.08 to +1.72 |

The [per-process distribution](follow-up/dwell-bands.csv) explains the large swings between runs. On each build 33 of 40 processes used about 129 MiB each and seven used about 154 MiB. None moved between those two groups during the [observation period](follow-up/dwell-summary.csv). The largest within-process spread was under 0.15 MiB. All 80 web processes exited. The difference between the applications themselves was more consistent. These measurements do not support attributing a large, persistent web-content increase to the fork.

### Where the 25 MiB steps came from

I inspected a separate set of 100 local web processes using `footprint`. Each variant ran once per build with ten pages. The two sizes clustered in the dirty bytes attributed to `Owned physical footprint (unmapped) (graphics)`. The [category table](follow-up/graphics-buckets.csv) groups these by the nearest MiB, keeping the median of the original observations in each group.

| Local fixture | Lower graphics charge | Higher graphics charge | Difference |
| --- | ---: | ---: | ---: |
| Typed arrays and a 2,000 × 2,000 canvas | 15.39 MiB | 40.39–40.40 MiB | ≈25 MiB |
| Same canvas without the arrays | 15.39 MiB | 40.39 MiB | 25.00 MiB |
| Typed arrays and a 1,000 × 1,000 canvas | 3.91 MiB | 22.94 MiB | 19.03 MiB |
| Typed arrays without a canvas | 0 MiB | 13.36 MiB | 13.36 MiB |
| Neither | 0 MiB | 13.36 MiB | 13.36 MiB |

Both builds showed the same pattern. The 100 MiB payload is visible in a separate category, labelled `WebAssembly Memory` by the tool even though the page uses JavaScript typed arrays. Graphics bytes reported as reclaimable also varied, as did the number of regions. The numbers above are the dirty bytes alone.

I also [changed the selected tab](follow-up/graphics-selection.csv) in the same ten processes. I checked the page-to-process mapping and which WebKit view was attached at each step. In both builds the tenth page's graphics charge fell from 40.39 to 15.39 MiB after selecting the first. It remained there after selecting the fifth, returning to the tenth and returning to the original home tab. Without the canvas the first move likewise released 13.36 MiB from the tenth page, but subsequent charges varied. The window was hidden throughout. These results locate the fluctuating charge in this fixture. They cannot attribute it to a specific WebKit cache or predict the cost of a visible tab on another site.

## Scheduling and compatibility

The [ownership checks](ownership.md) cover app services, lifetime tests, remaining framework callbacks and the instrumented Debug builds.

### What runs off the main actor

A local experiment sampled the main actor with a task requesting a two-millisecond sleep between samples. Each group used 12 repeats per path in balanced order. Each figure is the median across repeats, in milliseconds. The gap is the longest time between samples per repeat. The two-millisecond request does not guarantee a two-millisecond sampling interval.

| Workload | Earlier path, gap / total | Same work synchronously, gap / total | Worker, gap / total |
| --- | ---: | ---: | ---: |
| Folder merge, one rename among 6,000 pages and 1,900 pins | 64.59 / 112.86 | 103.02 / 103.02 | 3.07 / 103.93 |
| Ledger save, 20,000 pages and 1,900 pins | 6.23 / 6.23 | 6.35 / 6.35 | 3.06 / 6.87 |

[Folder preparation](../../Sources/Search/Features/Sync/FolderPass.swift) moved record construction and merge away from the main actor. The earlier path already moved encoding. The ledger [writer](../../Sources/Search/Features/Sync/CloudLedgerFile.swift) takes an immutable value and serializes writes. The first change sets the existing half-second deadline. Shutdown submits any pending value before draining the writer. Submission of the larger sample took 0.025 ms. Completing the write took slightly longer. These are local storage measurements. They exclude CloudKit, network latency and server acknowledgements.

The [full table](follow-up/worker-medians.csv) includes smaller inputs and a second ledger run. The two experiments at `cd54e3c7` and `7a05f015` respectively checked equivalent decoded output for 144 and 216 samples. The source paths exercised by these experiments are unchanged at the measured revision.

### Does the worker help if the same dependency stays on the main actor?

I used the [publication probe](../../Tests/SearchTests/Features/Sync/SyncResponsivenessTests.swift) in an optimized build at `905e86ae`. It changes one title in a 6,000-page tree and publishes the change to a local stand-in for the cloud engine. The probe reconstructs the tree and checks whether it was offered for saving. An unchanged tree must produce no new offer. The three paths ran in all six possible orders, twice each, after one warm-up.

| Path | Longest main-actor gap | Total publication time |
| --- | ---: | ---: |
| Direct call | 117.31 ms | 117.31 ms |
| Injected preparation on the main actor | 121.10 ms | 121.68 ms |
| Injected preparation on a worker | 3.05 ms | 118.61 ms |

These are the medians of twelve runs per condition. Injecting a different implementation made the comparison possible. Work placement accounted for the improvement in main-actor availability. The worker took about 1.30 ms longer overall than the direct call.

A [second probe](../../Tests/SearchTests/App/Diagnostics/ResponsivenessTests.swift) queued one main-actor job and measured the wait until it began. For preparing bookmark data for the same number of pages, the wait fell from 46.46 to 0.013 ms. Preparation took 44.78 and 46.23 ms. This single wait can include time after the measured call returns. It answers a different question from the largest gap between repeated samples above. The [full table](follow-up/availability.csv) also covers a smaller tree and 2,000 history records. All paths checked their output.

### Repeated captures of a long page

[Six pairs of Release processes](captures.md) produced 72 identical full-page PNGs. The median worst run-loop pass fell from 217.90 to 14.70 ms. Median physical footprint after capture six fell from 748.15 to 354.10 MiB. The first sample after capture was almost unchanged. A separate experiment reproduced most of the growth by changing the size of the TIFF buffer at allocation.

### Browser profile discovery

I checked the [two listing paths](imports.md) separately. At 100 synthetic profiles the median longest main-loop pass for the Welcome workload changed from 46.08 to 0.10 ms. The panel already looked for browsers on a background queue. Its median time to list and select a profile changed from 99.28 to 28.68 ms. The preview command also reads the selected and combined bookmark counts.

### What could move to iPhone

I built [all thirteen SearchCore libraries](follow-up/mobile.csv) with SwiftPM in Release mode for `arm64-apple-ios17.0` and `arm64-apple-ios17.0-simulator` using SDK 27.3. In fresh output directories I compiled each library again with `-swift-version 6 -strict-concurrency=complete`. All 26 combinations produced modules and static archives. No changes to the iPhone project were required.

I checked compatibility against the models taken from [Search-iOS at `d5d62714`](https://github.com/driceroland/Search-iOS/blob/d5d62714c507be03523ccd5c2e9b19fad8a3de72/Sources/Sync.swift). These were local executable checks on macOS. The phone could read a tab from a grouped Mac window, and the Mac could read the phone's tab. The checks covered missing settings, preserving existing Mac pairing and folder information when applying a phone pin edit, and a round trip through nested and empty bookmark folders, Unicode and UUIDs.

Sharing a wire format still leaves each application responsible for the active profile, the CloudKit account and policy for fields only one app understands. This test did not run Search-iOS, sign in to iCloud or change a remote record.

### Can an existing developer package still talk to the host?

I compared the [packaged executables](follow-up/release-inputs.csv) and their Objective-C protocol records. I used `nm -gjU` for exported names. With `otool -ov` and the selector-reference section in `otool -l` I matched each selector, method kind and Objective-C type encoding. The [method list](follow-up/plugin-methods.csv) marks the methods present upstream. It contains 35 on the three existing protocols, plus one each on two [optional host capabilities](../../Sources/SearchPluginAPI/PluginAPI.swift) for temporary files and pasteboards. Version 1 still exposes the same required methods.

Five signatures use the platform `BOOL` type. I compiled `@encode(BOOL)` with the same SDK and deployment target for both architectures. Its result was `B` on arm64 and `c` on x86_64. [Apple's Objective-C header](https://github.com/apple-oss-distributions/objc4/blob/main/runtime/objc.h) and [type encodings](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/ObjCRuntimeGuide/Articles/ocrtTypeEncodings.html) describe the two representations. I compared the builds for each architecture directly and kept those two encodings distinct in the table.

The additional library is `libswiftSynchronization.dylib`. Both fork builds mark the library and symbol reference as weak. [ExtensionRuleMatcher](../../Sources/Search/Features/Extensions/ExtensionRuleMatcher.swift) uses it on the existing macOS 15.4 extension path. The deployment target in both binaries is macOS 14. The Intel check covers compilation, signing and the executable interface. I did not run the app on an Intel Mac or macOS 14.

When the host changes, a matching pair of newly built packages can hide an incompatible change. I used [the same install, choose and remove test](follow-up/compat-plugins.csv) with the fork host twice. First I supplied the two signed packages compiled from the fork. I then supplied the pair compiled from upstream. Both installations selected the expected product and passed the removal test. I used a separate test process for each run to avoid reusing a loaded bundle.

## What the fixes cover

The follow-up includes twelve commits labelled `fix`. Two cover a single socket handshake. One changes test fixtures and another changes ledger scheduling and shutdown. That leaves nine distinct application and probe behaviours. Attribution below follows reproductions and the code path that existed on each revision. I also ran [three regression checks](follow-up/release-regression.csv) in both packaged applications. Closing a process, navigating a single-page app and swiping while zoomed passed 13, 48 and 19 assertions respectively on each build. These checks used scripted input and the display was asleep.

| First observed or reproduced | Defect and change | Where to check |
| --- | --- | --- |
| Earlier fork, synthetic hover | A subscription captured the view which held its window. The binding and weak targets now outlive only the work they need to do. This particular subscription is for measurement. | [Window scope](../../Tests/SearchTests/App/WindowScopeTests.swift) |
| Both releases | When closing selected tabs in vertical layouts, SwiftUI could retain the closed tabs after their rows disappeared. The hover callbacks no longer own the row, browser and tab together. | [Hover lifetime](../../Tests/SearchTests/App/TabHoverLifetimeTests.swift) |
| Both releases | When a popup asked for a script missing from the extension, the native worker path could leave its view empty. The recovery path respects resources that are actually present and the site's existing worker registration. | [Worker fetch](../../Tests/SearchTests/Features/Extensions/ExtensionWorkerFetchTests.swift) |
| Both releases | After a WebSocket opened, a later socket could stay connecting. A reflected open request could be mistaken for a reply. The worker stops retrying once the bridge has acknowledged the request or the socket has opened. | [Port handshake](../../Tests/SearchTests/Features/Extensions/ExtensionWorkerPortTests.swift) |
| Fork connection owner | A close delivered synchronously during an exchange could precede registration. Registration now comes first. Disposal cancels pending exchanges for that owner. | [Connection lifetime](../../Tests/ExtensionEventsTests/ExtensionConnectionsTests.swift) |
| Targeted reproduction | A menu action for an image could retain its source tab. Actions capture the details needed for the command and hold their page targets weakly. | [Image menu](../../Tests/SearchTests/Web/Interaction/PictureMenuTests.swift) |
| Targeted reproduction | The appearance file watch could outlive its owner. Cancelling the subscription ends the dispatch source and its cancellation handler closes the descriptor. | [File watches](../../Tests/SearchTests/Features/Settings/FollowFileTests.swift) |
| Targeted reproduction | A folder replaced at the same path needs a new observation. Each pass now checks directory identity and the owning sync session before installing watches. | [Folder changes](../../Tests/SearchTests/Features/Sync/FolderPassTests.swift) |
| Targeted reproduction | Unloading a WebKit extension must also end its permission observers and any delayed error check. They now share the loaded context's lifetime. | [Unload and reload](../../Tests/SearchTests/Features/Extensions/ExtensionLoadRaceTests.swift) |

A targeted reproduction establishes the failure and its fix on this branch. It does not establish the first commit that introduced it.

## What the measurements can establish

The strongest evidence is a change in which object owns work, an assertion about when it ends, and a measurement of the relevant cost. For instance, counting closed tab models can detect an extra owner even when Search's footprint hardly changes. A shorter main-actor gap tells us when the UI could run again. It still takes time to draw the result.

All Release comparisons here used local fixtures and a single Apple silicon Mac. Both processes can be affected by workload, display state and timers. Actual trackpad input, a screen recording of presented frames, hardware other than the test Mac, a signed distribution and real iCloud or password accounts were outside this comparison. The [test report](test-results.md) lists the exercised workflows and their prerequisites. The larger set of manual and Python workflows in the project was not run in full.

I would use the following checks when reviewing more changes to this branch.

- Start another application configuration and another window. Closing one must release its work and leave the other's stored data intact.
- Check both end-to-end time and how long new main-actor work has to wait. Discard a worker result when the target has changed or closed.
- Match the selected destination and the presence of its rows to every animation measurement. A missing final observation cannot count as a faster switch.
- Keep the full serial comparison available when a new test joins a parallel group. Check individual outcomes, test IDs and actual overlap before attributing a change to scheduling.
