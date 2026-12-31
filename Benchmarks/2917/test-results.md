# Testing Search by feature

[Architecture](../../ARCHITECTURE.md) · [Application results](follow-up.md) · [Test runner](../../Tests/README.md) · [Sample tables](follow-up/)

## Full runs

**Both runs failed the same test.** `SearchDownloadTests.DownloadsOpeningTests/testTheWindowResizesInSmallSteps` saw no animated changes in height. In a separate offscreen `NSPanel` with no Search code, a 220 ms animation from 150 to 390 points stayed at 150 for the full 12 seconds of observation. An immediate resize to 225 worked. The display was asleep in both cases. I have yet to verify the same animation with an active display. I kept the original animation assertion.

The [full run history](follow-up/all-fixture-runs.csv) includes the failed runs. The two runs below used identical inputs from [`905e86ae`](https://github.com/Skyline-23/Search/commit/905e86aebde4a0619fe82e9bb1d01b012cc231e2). The main display was asleep on all 347 serial samples and all 232 parallel samples. Both found 276 core tests and 4,295 Mac tests.

| Test processes | Build | Discovery | Execution | Passed | Skipped | Failed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| One | 122.04 s | 33.91 s | 1,578.43 s | 4,540 | 30 | 1 |
| Up to three | 124.10 s | 34.38 s | 996.46 s | 4,540 | 30 | 1 |

Each ID had the same outcome in both runs. [Shared UI and timing batches](follow-up/asleep-overlap.csv) retained exclusive access. Both runs exited with an error. The same animation assertion failed after the system sent zero changes in height. I compared the raw XCTest records and process logs separately, including that error. I kept the normal comparison's requirement that every test process succeed.

The [time spent in each lane](follow-up/asleep-wall.csv) across [89 processes](follow-up/asleep-schedule.csv) shows the main limit on parallelism. The shared UI lane alone occupied 889.95 seconds. Exclusive batches occupied another 105.87 seconds. With the same batch times and isolation rules, no schedule can finish in less than their sum, or 995.82 seconds. The observed 996.46 seconds left 0.63 seconds above that bound. The bound applies to this execution only. The [timings](follow-up/asleep-timings.csv) also include the input digest, nonzero process count and sampled RSS.

### Test IDs, opt-in runs and memory

I checked all 4,571 IDs for duplicates and compared individual outcomes across the two runs. The 4,446 tests from the earlier fork are all accounted for. In the [217 changed IDs](follow-up/asleep-mappings.csv), 194 changed only their test product name and 23 moved between test classes. In addition to the 4,446 existing tests, this revision adds 125 cases. [Two tests that used to skip](#two-earlier-skips) now passed. The download window animation previously passed.

[Separate runs](follow-up/asleep-opt-in.csv) passed 28 of the 30 skipped tests. They covered 14 timing tests and 13 speed tests in Release, one at a time, and one download to a disposable exFAT volume. The two onscreen popover tests remain unverified. All 30 retain their original skipped outcome in both full runs.

Test execution took 581.98 seconds less with up to three workers, a 36.9% reduction. Build and discovery together took 155.95 seconds with one worker and 158.48 seconds with three. The [overlap measurements](follow-up/asleep-overlap.csv) show three concurrent SearchCore products and two independent Mac products at their respective peaks. Shared UI tests never ran alongside another shared UI test. Exclusive batches ran alone.

The largest sampled sum of XCTest resident memory was 1,181.5 MiB with one worker and 866.9 MiB with three. Compiler samples peaked at 4,182.4 and 4,494.8 MiB respectively. The roughly five-second interval can miss peaks. Totals can count shared pages more than once and omit WebKit helpers. These are separate from [application footprint](follow-up.md#memory-and-object-lifetime).

### When do the independent Mac tests actually run together?

Three workers were busy, but a [check of the process intervals](follow-up/product-overlap.csv) showed that none of the twelve standalone Mac products shared time with another one. Two long-running products, Tab and Apple Passwords, occupied the other slots. The [scheduler change](https://github.com/Skyline-23/Search/commit/905e86aebde4a0619fe82e9bb1d01b012cc231e2) starts Tab alongside the standalone products and admits Apple Passwords once those jobs have been dispatched. It preserves the UI lane, exclusive groups and process cap.

| Three workers | Earlier order | Revised order |
| --- | ---: | ---: |
| Standalone Mac products active at once | 1 | 2 |
| Time with at least two of those products active | 0.00 s | 9.71 s |
| First standalone start to last standalone finish | 139.39 s | 51.89 s |
| Overlap of Tab and Apple Passwords | 422.99 s | 411.62 s |
| Complete test execution | 998.06 s | 996.46 s |

These two runs used the same 89 groups and the same 4,571 test IDs. The timing and proxy batches still ran alone. The display was asleep throughout both runs. Each passed 4,540, skipped 30 and failed the same panel animation. All 216 tests in the twelve regular standalone batches passed in both runs. I checked the process intervals and the individual results. The [before](https://github.com/Skyline-23/Search/commit/2cd50d72) and after revisions also differ in an external test script, its Python test and documentation. The SwiftPM test sources and application code are identical.

Most of the 87.50-second difference came from dispatching the last two products earlier. The earlier interval included other suites in between. The cost of each test did not fall by that amount. The long UI and exclusive work still limits the total. A [runner test](../../Tests/test_swift_suites.py) now holds the first three jobs at a barrier to check which ones can start together.

### Swift 6 coverage

The two packages declare [77 Swift targets](follow-up/asleep-modules.csv). I checked the module names and flags in the compiler invocations and matched the linked test bundles to their source membership. All used `-swift-version 6`. [Swift 6 enables complete data race checking](https://docs.swift.org/latest/documentation/swift-6-concurrency-migration-guide/enabledataracesafety/) even without a separate command-line flag.

| Package | Libraries or support | Executables | Tests |
| --- | ---: | ---: | ---: |
| Search | 18 | 1 | 32 |
| SearchCore | 13 | 0 | 13 |

The builds accounted for 1,639 distinct Swift files. The 12 files in `SearchTestSupport` each compile into 18 integration test products. The window test helper `NoWindows` is Objective-C. I also checked [the other 17 Swift files](follow-up/separate-inputs.csv). SwiftPM compiled both manifests in Swift 6 mode. The standalone checks covered 15 more files, including the icon and installer tools, regression stubs and test harnesses. Their compiler commands included both `-swift-version 6` and `-strict-concurrency=complete`. I compiled the helper programs separately. Compiling a signing tool does not exercise release signing.

The [41 distinct warnings](follow-up/asleep-warnings.csv) are counted by file, line, column and message. There were 37 API deprecations and four suggestions to use `weak let` in tests. The root manifest declares Swift tools 6.2. [Immutable weak references](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0481-weak-let.md) require Swift 6.3. The checks found no concurrency warning. Swift 6 cannot verify all rules of imported Objective-C APIs, indirect runtime calls or a callback's delivery queue.

## How the comparison ran

The [scheduler](../../Tests/swift_workers.py) estimates available capacity at startup. It reserves two logical CPUs and a third of its free-memory budget, then allows at most three processes, two logical CPUs and three GiB of available budget per slot. A user-specified limit can reduce that number. It falls back to serial execution when it cannot determine capacity.

With three slots, the tab suite can start alongside two standalone Mac products. The scheduler starts the long Apple Passwords batch once it has dispatched those products and a worker is free. This lets more than one standalone Mac product run at a time.

Suites which take focus, deliver events or need shared UI get a single lane. A separate set of exclusive batches runs after other work drains. Timing tests need a quiet machine. The proxy burst has a short admission deadline. Download and developer tools tests depend on process ordering. The scheduler also isolates named test classes that must run in fresh processes. See the [schedule](follow-up/asleep-schedule.csv) for what actually ran together.

For the full comparison, I used separate source archives of the same commit with no SwiftPM products shared between them. The system may still cache tools and files across runs. I compiled the required local developer tools bundles once, verified the signatures, and pointed both test runs at that same pair. Build and discovery above are sums of the two packages' phase times. Execution is wall time across jobs. None includes packaging the developer tools, optional tests, exporting compiler traces or post-run checks.

```sh
(cd "$SERIAL" && python3 -B Tests/run-ci-tests.py --jobs 6 --workers 1 --report "$OUT/serial.json")
(cd "$PARALLEL" && python3 -B Tests/run-ci-tests.py --jobs 6 --workers 3 --report "$OUT/parallel.json")
python3 -B Tests/compare_swift_runs.py "$OUT/serial.json" "$OUT/parallel.json"
```

Set `SEARCH_TEST_DEVTOOLS` to the directory containing both bundles. For these runs `SEARCH_SILENT_VIDEO` pointed to a local silent video and `SEARCH_TEST_CLAUDE` to the signed fixture. The [comparison](../../Tests/compare_swift_runs.py) checks the input digest, test IDs and results. It also checks that processes stayed within the worker limit, UI intervals were exclusive of other UI work, and nothing overlapped a timing batch. The comparison command rejects the nonzero exits in this pair. I retained those failures when comparing the underlying logs.

### What can I run during development?

Start with `python3 -B Tests/run-ci-tests.py --changed --plan`. It lists affected products before compiling them. Use `--changed` without `--plan` to exercise that selection, or pass a merge base to include committed changes. The runner selects all callers it can see in the package graph. Within the Search module it also relies on folder assignments. Recheck the whole suite when changing a shared path.

I compared [plans for all 1,656 Swift inputs](targeted-tests.md) with actual compiler membership and then ran two representative changes twice. The media-key test file selected 11 cases in a single product. The bookmark publication rule selected 1,217 cases in six products. The selected IDs and outcomes agreed with the full run, including the 18 opt-in cases in the second selection. The [timings by phase](follow-up/change-times.csv) show which costs remain even when SwiftPM can reuse its build.

## Independent state

I also put owners inside the same process and checked whether they could affect each other. The [ten ownership checks](ownership.md) passed both normally and under Thread Sanitizer. The instrumented run covered 654 IDs, including two opt-in skips. It is separate from the timings above.

### Isolating the earlier failures

**Proxy traffic.** The old stress fixture opened 150 client connections at once and sent all traffic to a single local echo listener. In 36 instrumented runs, 5,395 of 5,400 attempts reached the relay. All 5,395 were authenticated. No accepted client was evicted or recorded a lost header. With client connections prepared in batches and one echo listener, another series authenticated 6,300 of 6,300 requests but the echo listener received 6,299. The historical failures alone could not locate the missing request.

The [revised test](../../Tests/ExtensionRelayTests/ExtensionProxyTests.swift) bounds TCP setup and distributes destinations across three listeners. It keeps one real Search relay, 150 concurrent CONNECT requests, the original deadline and an exact success count. Instrumented repeats delivered 4,800 of 4,800 across 32 runs. This isolates the authentication and forwarding workload. A single-listener connection storm remains a distinct stress case.

**Test state.** [MemoryDefaults](../../Sources/TransientPreferences/MemoryDefaults.swift) lets ordinary fixtures own their values without registering a new macOS preferences domain for every window. The configurations in [SignInServicesTests](../../Tests/SearchTests/Features/Autofill/SignInServicesTests.swift) and [WindowScopeTests](../../Tests/SearchTests/App/WindowScopeTests.swift) exercise independent owners and out-of-order replies. The integration cases which explicitly check platform preferences still use scoped suites.

**Preference restoration.** During the first pass, a new preferences domain could not be written even after both Search apps exited. The per-user macOS preferences service held 511 open descriptors, 506 for the preferences directory. The system log reported too many open files. The original failure replicated using `defaults` on a new, disposable domain. After a single graceful termination request, macOS started a replacement. It held three descriptors when first checked. Writing and overwriting the test value both succeeded. A second process read the new values and I checked them against the file. This establishes a host failure and recovery. It does not tell us which process or action originally exhausted the descriptors.

I then ran the ordinary application flows again with a new test profile and a separate application identifier for each scenario. The code used the normal macOS settings service. There was no waiting for a file to appear before quit. I checked pin-folder order and row display, site-style editor size, translation after quitting, private-session isolation, the collapsed sidebar and the extension's cookie policy both at launch and after a change from another process. The [scenario counts](follow-up/settings.csv) separate the checks by release.

The earlier diagnostic used `__CFPREFERENCES_AVOID_DAEMON=1` only in disposable test processes. In that environment a restored pin order could exist before its display flag reached disk, and an external change did not reach a running client. A Foundation-only program also continued to read the previous value. Waiting for the file let restoration tests pass, but could not establish external update behaviour. The normal-service rerun supersedes those results. Search has no such override, forced synchronization or new quit delay.

During the next four complete builds and test runs, I collected [1,160 samples](follow-up/service-samples.csv) of the same replacement service. Each run had a median of three open descriptors. The largest observed value was 13. The last two runs each ended at three. Sampling every five seconds can miss short peaks.

### Profiles in the running browser

I compared the same [script assertions](follow-up/profile-checks.csv) in each Release build. Separate copies used temporary application identifiers and local web pages. The profiles and settings were disposable. The launcher checked that cleanup was confined to those test locations. The tests below used the normal macOS preferences service.

- In [single-window mode](../../Tests/profiles_one_window.py), I switched between two profiles, closed and restored the window, then deleted a third profile while it was in front. Each of the original profiles sent its own cookie. Going back to the first page did not reload it. Each build passed 54 checks.
- I moved [a profile](../../Tests/profile_order.py), checked that the menu and keyboard order followed it, and restarted. All nine checks passed per build.
- I started [two separate processes](../../Tests/sync_two_macs.py) on one Mac with a temporary shared folder. Each pair passed 23 checks. Deleting a folder left its pin in place. An edit using the older pin format kept the current folder assignment. Collapsing a folder stayed local. A malformed file did not replace the good spaces. This test does not contact iCloud.

### Which pages sleep under memory pressure?

The [memory limit test](../../Tests/memory_limit.py) gives each of four local pages 200 MiB of data. The fixture also opens a page using its opener's process, with the child used recently and the opener last used 24 minutes ago. The selected page stays in front. One fresh instance per build starts with the limit off, and a second starts with a test budget of 500 MiB. The [totals](follow-up/memory-limit.csv) sum the per-process physical footprints rounded to MiB. The test follows process IDs through termination.

| Tracked web content | Upstream | Fork |
| --- | ---: | ---: |
| Limit off, start → after 80 s | 896 → 895 MiB | 896 → 896 MiB |
| Limit on, before → after the first check | 895 → 468 MiB | 896 → 468 MiB |
| From the start of polling to both older processes exiting | 35 s | 34 s |

Each passed all ten assertions. Only the older pinned and unpinned pages went to sleep. The page whose process was shared with the recently used child stayed awake. So did the active tab. The next check left the remaining pages alone, and selecting the pin woke it in place. This checks the ownership and threshold behaviour. A single sample per condition cannot establish a speed difference.

## What failed during validation

### A failure in the first complete run

The first full run at `063f2813` discovered all 4,569 tests. It passed 4,503, skipped 30 and failed 36 in 2,028.29 seconds of test execution. The failed tests alone accounted for 484.73 seconds. A preceding build had stopped during code signing for lack of working disk space and ran no tests. I kept the [first outcomes](follow-up/initial-failures.csv) separate from the later serial and parallel runs.

The display was asleep during the investigation. The [app's test windows](../../Tests/NoWindows/NoWindows.m) are transparent, even if the test orders them onto a screen. Each window can still ask AppKit to animate its appearance and disappearance. Several clues led to a test-host fix.

1. I ran the 36 failed IDs in a fresh process per class without changing the display state. All but the explicit panel resize passed. In one process, replaying the 290 tests before the first tab failure and then testing Peek, capture and navigation reproduced all three failures. The capture case stalled before it requested its mock camera.
2. During a navigation timeout in the original process, I sampled 64 threads waiting inside `NSAnimation` on the user-interactive queue. During the replay, WebKit logged the start of an asynchronous authorization check for the Peek navigation and no completion before the deadline. That observation does not identify the internal limit or the cause of every failed assertion.
3. In a [minimal AppKit process](follow-up/window-order.csv) linked only to the window fixture, I ordered in and closed 16 empty windows. I counted 16 individual animation worker stacks still waiting after the closes. Both titled and borderless windows showed the same pattern. Disabling automatic window ordering animations reduced both counts to zero.
4. The fixture now selects [`NSWindow.AnimationBehavior.none`](https://developer.apple.com/documentation/appkit/nswindow/animationbehavior-swift.property) at construction for test windows that would use the system default. The tests still control explicit animations. The production application does not depend on this test helper. The [regression](../../Tests/SearchTests/App/NoWindowsTests.swift) covers both styles and checks visibility. The existing check for transparency also passed.

The [original CI runner](https://github.com/driceroland/Search/pull/579) already put download lifecycles in separate processes. This fix preserves that separation. No timeout was extended and no retry was added to the runner.

I ran the same 293 cases three times, alternating between the original and revised test hosts. The original binary retained its signatures and exact bundle hashes. The [ordered runs](follow-up/cohorts.csv) read back the sequence of test starts and checked it against the requested list. The display stayed asleep. Peak thread count below covers the entire XCTest process sampled roughly every 330 ms.

| Run, in time order | Passed | Failed | Wall time | Peak threads |
| --- | ---: | ---: | ---: | ---: |
| Original | 290 | 3 | 194.46 s | Not sampled |
| Revised | 293 | 0 | 152.23 s | 19 |
| Original again | 290 | 3 | 192.33 s | 81 |

Both failures involved the same three methods, each of which had passed in a fresh class-level process. I sampled 64 blocked animation workers in that final original run. Omitting the 16 narrow-column cases left 61 such stacks, and all 277 remaining cases passed. The result is sensitive to what came before the navigation. I did not change the tab tests, isolate that sequence in CI, shorten the selection or extend any timeout. The [host samples by class](follow-up/host-threads.csv) help locate when thread counts rose.

The revised host passed all 782 regular tab cases in one process in the original order. Its peak was 24 sampled threads. Wall time fell from 864.03 to 430.01 seconds with 34 fewer failures. A failed case can spend seconds waiting for timeouts, so this difference does not measure application speed. I saw no failure when I replayed the address tests through the Find close-button case in the original host. All 109 passed in both hosts. The revised host also passed the full 188-case address group. I do not know the original cause of that one Find failure.

### A successful save followed by a failed cleanup

The first complete run with the revised window host (`1453396b`) had 4,570 distinct IDs. It passed 4,538, skipped 30 and failed two. The panel resize failed again. In [the cookie shutdown case](../../Tests/SearchTests/Web/Privacy/SessionCookiesTests.swift), all the checks for the saved value and the single completion signal passed. WebKit then reported a disk deletion error for the temporary website data store.

WebKit [requires releasing the web views](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebsiteDataStore.h#L98-L104) before removing a named store. Its [Cocoa implementation](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebsiteData/Cocoa/WebsiteDataStoreCocoa.mm#L278-L322) has separate errors for a live session and for directory removal. The message identifies a failing step. It does not establish which file operation failed on this Mac.

I repeated three cases in [a separate WebKit process](follow-up/store-lifecycle.csv) without Search, rotating their order. Each case used a different generated identifier. Keeping the store alive during the initial request gave twelve in-use errors out of twelve. With a cookie written, read back and the store released, eight of twelve initial requests failed with the disk message. The twelve unused stores showed the same disk message on the first request. Every failed removal left its identifier listed. After releasing the owner and allowing a further 50 ms, all outstanding removals succeeded. None of the 36 IDs remained listed.

The [test fixture](../../Tests/SearchTestSupport/ProfileFixture.swift) already tracked the stores it had created. I moved the bounded cleanup there and registered teardown for stores that had previously been removed inline, had removal errors ignored, or lacked cleanup. The deadline is three seconds for the owner. The fixture retries only failed removals and surfaces the error on expiry. It accepts a supplied identifier only if that fixture reserved it. A new test uses two independent owners and checks the other cookie survives. I ran 60 related cases and then six of them in each of 20 fresh processes. All 180 test invocations passed. The limit for saving before quit, the expected cookie and the production [profile cleanup](../../Sources/Search/App/Composition/LiveProfileDirectory.swift) are unchanged.

For the actual deletion path I ran the [profiles](../../Tests/profiles.py) and [first-space](../../Tests/space_delete_first.py) scenarios on separate copies of each Release build with temporary application identities. The first scenario checked that the old ID and its directory existed before deletion. I also required both to be gone along with the pending marker, and verified the replacement still had its own store. The first observations after requesting deletion were 6.58 and 6.57 seconds later. The ID was already gone on both, so these times are upper bounds on time to removal. The new profile with the same name was signed out and its neighbour stayed signed in. Deleting the home space preserved the next home and the last space's separate store across the relaunch. Both builds passed [72 checks each](follow-up/profile-removal.csv). I kept the [store observations](follow-up/profile-stores.csv) separate from the test-host diagnosis.

## Additional coverage

### Two earlier skips

The [Claude Code test](https://github.com/Skyline-23/Search/commit/6d91981d) accepts an explicit path to a signed binary. I supplied a separate copy of Claude Code 2.1.352. The signature check was read-only. I did not install or execute that binary. This exercise covers identity and path handling. A live Claude connection is outside its scope.

The [extension file-access test](../../Tests/SearchTests/Features/Extensions/ExtensionFileAccessTests.swift) previously stopped when WebKit denied access to a file URL. In this environment it still records an explicitly granted file pattern. The revised test checks that the Search restriction removes it, records the denial and preserves access to a named website. It still skips if the operating system grants neither the pattern nor URL access.

### The stand-alone dark-page probe

The [colour engine](../../Packages/SearchCore/Sources/ContentRules/DuskColours.swift) moved into SearchCore in [`aaf78aa1`](https://github.com/Skyline-23/Search/commit/aaf78aa1). The [probe](../../Tests/DuskHarness.swift) still looked for it next to [the Mac page script](../../Sources/Search/Features/Appearance/Dusk.swift). It built, then exited before testing a single page. I corrected both source references and removed the raw literals' closing indentation from the extracted text. I preserved the existing swiftc entry point, the site's configuration and the full fixture set.

The [build test](../../Tests/test_probe_build.py) runs the compiled probe with `--print-script` from a separate directory. This loads the two real inputs without launching an application. The check failed before the path correction and passed afterwards. For a separate comparison I copied the app's `script` and `whole` declarations unchanged into a small Swift program and compiled it with the package's `DuskColours.swift`. The two outputs were identical, down to all 67,188 UTF-8 bytes excluding the print newline. This comparison checks source assembly. The page tests also exercise the resulting code in WebKit.

### Outside the package test targets

The [additional checks](follow-up/other-checks.csv) use different units. The two address and history programs passed. The site identity program reported nine checks. Extension staging passed all five cases, including retry and retention of existing directories after an error.

The WebKit page finder passed 180 checks. The dark page harness passed its entire set of 52 pages. The Handoff scene test passed all nine assertions, including reproduction with the earlier scene and correct dispatch to Links with the current one. The relaunch helper returned five times in five attempts. These were local tests with synthetic inputs.

The Python runner tests passed all 39 checks. There were eight additional checks of composition and three of test probe construction. None of these programs contribute to the SwiftPM totals.

### Checks against the running application

These are separate from the Swift test totals. The [initial 24 scenarios](follow-up/smoke.csv) included 414 passing assertions and 13 failures across two scenarios. I kept the first results and ran [controls](follow-up/cross-flows.csv) for both. The other scenarios included the following.

- Reopening pinned splits, keeping a selected row visible after restoring a large column and moving between spaces with the keyboard and with quick swipes.
- Saving the same download twice, keeping the side panel's cookie policy and restoring cookies and local storage across restart. The restoration script exercised the named and default stores, including interruption of the disposable application. Its 98 assertions passed.
- Extension script recovery, port lifetimes, grouped tab events, frame and popup messaging, network rules and cookie handling. A local Manifest V3 fixture exercised normal socket opening and cancellation in both orders. The [socket tests](../../Tests/SearchTests/Features/Extensions/ExtensionWorkerPortTests.swift) also cover the worker protocol. The native messaging scenario used the original 170-second and 75-second waits and passed all 12 checks.
- Media routing used a local synthetic page and nested frame, with silent audio. It excluded YouTube, system hardware keys and any check that requires hearing playback.

**Interaction history.** I gave the application a separate bundle identifier to isolate its data. That deliberately selects the [default WebKit store](../../Sources/Search/App/Composition/LiveProfileDirectory.swift). The [interaction test](../../Tests/itp_interaction.py) reads a named store. Its three positive assertions saw no database there. I confirmed the setting was enabled and that WebKit had created the database in the default store instead. Specifying the setting directly on launch gave the same result. Both original executables passed all seven assertions with the original script. I also ran the three cases with a distinct application identifier and a fresh default store per case. All seven passed when reading the matching store. The cross-site cookie policy test passed in both configurations. I kept the maintainer's [default setting](https://github.com/driceroland/Search/commit/9db15c8b).

**Wheel delivery.** With the display asleep, both builds failed the same ten of 38 assertions in [column_scroll.py](../../Tests/column_scroll.py). Selecting a row still moved it into view. A separate hidden window with no Search code generated 32 pixel events. I sent the 32 events to each hit-tested view, AppKit and SwiftUI, with the same summed [scrollingDeltaY](https://developer.apple.com/documentation/appkit/nsevent/scrollingdeltay) of 320 points. In AppKit the offset moved from 170 to zero. In SwiftUI it stayed at 170. Directly positioning the clip view at 83 succeeded on both. The application test still sends wheel events. A direct scroll alone would miss this failure.

### What survives closing, sleeping and restarting?

I compared the [same seven scenarios](follow-up/restore-runs.csv) across the packaged upstream and fork builds. I checked each result by [assertion name and position](follow-up/restore-checks.csv). The total is 66 passing assertions per build across 12 launches each. These are application checks, separate from the 4,571 XCTest IDs and the first 24 smoke scenarios.

| Scenario | Checks per build | What the test exercises |
| --- | ---: | --- |
| [Reopen a tab](../../Tests/reopen_history.py) | 14 | Back and Forward entries, a 6,000-point scroll offset, a sleeping tab, clearing tabs, splits, a window and the last tab. Private visits stay out of reopening history. |
| [Reopen an internal page](../../Tests/reopen_own_pages.py) | 8 | History and the selected Settings section come back without duplicate tabs. |
| [Close a window](../../Tests/closed_windows.py) | 3 | Repeat 20 times, check the window count and button placement, then route a shortcut to the right window. |
| [Close all windows](../../Tests/closed_window_new_tab.py) | 6 | Open a private tab and create a window. Both actions restore a window inside the hidden probe. |
| [Wake a sleeping tab](../../Tests/sleep_inner_scroll.py) | 19 | Restore a scrollable element even when it appears late. Respect an earlier scroll by the reader or the page. A different document starts at its own position. |
| [Restore a signed-in tab](../../Tests/restored_tab_signin.py) | 8 | A loopback server received both synthetic cookies on the first restored request, with an eight-second wait before quitting and with no added wait. |
| [Switch the app proxy](../../Tests/proxy_live.py) | 8 | Turn the proxy on between two runs with it off. The page and its icon reached different test hosts through the proxy. Loopback traffic stayed direct. |

Each scenario ran in a disposable copy with a fresh application identifier and its own settings and WebKit storage. I verified the original executables before copying and signed the copies locally. I redirected test cleanup to temporary directories. The proxy fixture used the allocated copy and could only forward to the local page server. I kept the assertions, timeouts and application code intact. The proxy test checks routing. The separate connection burst exercises the extension relay.

The display was asleep at launch and exit. These tests check application state, including DOM offsets. They cannot validate the timing of a presented animation.
