# Which tests does a change in Search need?

[Test commands](../../Tests/README.md) · [Product dependencies](../../Package.swift) · [SearchCore](../../Packages/SearchCore/Package.swift)

I timed two different questions on one M3 Pro Mac. For the cost of editing a single test I kept [the same nine test names](follow-up/cycle-cases.csv) across three revisions. For the cost of selecting the affected code I ran the public test runner with two paths on [`905e86ae`](https://github.com/Skyline-23/Search/commit/905e86aebde4a0619fe82e9bb1d01b012cc231e2). These commands have different coverage and overhead.

The three revisions for the direct comparison were [upstream](https://github.com/driceroland/Search/commit/92ae8dfb771c00b4b7eb3764d0001888b1a53f38), [the first split by feature](https://github.com/Skyline-23/Search/commit/e1aa9c988c4e51b1560be5d32aae7351a1b01d66) and [the standalone product](https://github.com/Skyline-23/Search/commit/063f2813a3a9bbdced03e38523df97ec011e621d). The label `head` in the cycle tables refers to that standalone product. The test sources, target manifest and media-key implementation used by that product are unchanged in `905e86ae`.

## Selecting products

A developer editing a leaf test can compile and run its test product. Changes in a shared library also select dependent products, including application integration suites. The [selector](../../Tests/swift_suites.py) checks source membership. The [runner](../../Tests/run-ci-tests.py) also accepts `--changed` and `--suite`. These commands show the difference between checking one test file and changing production code.

```sh
python3 -B Tests/run-ci-tests.py --paths Tests/MediaKeyRoutingTests/MediaKeysKeeperTests.swift --plan
python3 -B Tests/run-ci-tests.py --paths Packages/SearchCore/Sources/CloudRecords/BookmarkPublication.swift --plan
```

An independent feature product such as `MediaKeyRoutingTests` omits the browser and the UI host. A window integration suite still compiles its application dependency on a cold build. Its sibling integration tests have separate products. SearchCore stays in its own package. AppKit and WebKit work runs in separate test processes from the portable logic.

### What can a focused run omit?

I sent every Swift file to the selector individually and compared the result with the compiler inputs and the package graphs at `905e86ae`. The [per-group results](follow-up/selection-checks.csv) include an example path for each selection.

| Changes considered one at a time | Files | Result |
| --- | ---: | --- |
| Test code owned by one product | 751 | Each file selected exactly its own product. |
| Integration test fixtures | 12 | Each selected all 18 application test products that compile it. |
| Libraries, plug-ins and dedicated support | 282 | The plans included every test with a declared dependency, following intermediate libraries and the host tests that load plug-ins. |
| Application sources | 593 | 212 selected specific features. 381 selected the complete suite. |
| Launcher, manifests and other Swift inputs | 18 | All selected the complete suite. |

Each of the 1,656 plans included the required products. For the `Search` target, the check uses folder ownership, explicit imports and the known integration rules. SwiftPM sees all of `Search` as one library. Late-bound calls within that library may cross the folder boundaries. I kept the full CI run.

A test-only change and a change to the implementation can differ a great deal. Editing `MediaKeysKeeperTests.swift` in the standalone test product selects 11 cases. Editing `MediaKeysKeeper.swift` selects 4,006. The integration suites all compile [TestApplication](../../Tests/SearchTestSupport/TestApplication.swift), which imports that module. The latter plan includes those suites.

### What ran for two real paths?

I ran each command above twice, replacing `--plan` with `--jobs 5 --workers 3 --report "$OUT/file.json"`, using a different output per run. I used one fresh archive, starting with the two test-file invocations. The first shared-library run could reuse artifacts from the standalone builds. It had no compiled Search app or test bundle for any selected product yet. Within each pair I made no edits. These runs measure the effect of the path selection and the available build cache.

| Selection | Tests | Build | Discovery | Execution | Other | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Test file, first | 11 | 8.68 s | 1.52 s | 0.063 s | 2.10 s | 12.36 s |
| Test file, again | 11 | 1.04 s | 1.23 s | 0.058 s | 0.99 s | 3.31 s |
| Library file, first | 1,217 | 94.00 s | 10.79 s | 115.038 s | 1.20 s | 221.03 s |
| Library file, again | 1,217 | 10.24 s | 5.76 s | 113.393 s | 1.05 s | 130.44 s |

The [measurements](follow-up/change-times.csv) include the whole command. Other time includes reading both manifests, checking ownership, computing the input digest, launching the runner and writing the report. Rounded phase durations may not add up exactly to the total.

Only `MediaKeyRoutingTests` appeared in the build output for the test file. All 11 cases passed twice. For `BookmarkPublication.swift` the selected products were `CloudRecordsTests` and the integration tests for Library, Session, Settings, Sync and Window. In each invocation 1,199 passed and 18 were skipped. Up to three processes ran at once. Each run's IDs and results matched the corresponding subset of both full runs at that commit. The full runs had an unrelated failure in a downloads animation test with the display asleep. That test was outside these two selections.

## Is a local edit any faster to check?

A full build measures a different cost from editing a test. I used [nine media-key cases](follow-up/cycle-cases.csv) present in all three versions and invoked just the product that owned them. The assertions exercise the same named behaviours. The fork uses an injected clock where the upstream tests interact with timers. The tests' internals and the amount of other code built into each product differ.

Each cycle started in a new archive, then ran four more builds in the same directory. I left the file untouched for one, added `XCTAssertEqual(tab.handed, 0)` immediately after constructing the fake tab in `testInFrontThePausedTabKeepsTheKeysForGood` for the next, removed that assertion for the third and repeated once without edits. I recorded the build, listing and execution phases separately, compared timestamps and digests for the object and executable files, and inspected the test bundle with `otool -L`. The change stayed in those archives.

```sh
swift build --jobs 6 --product "$PRODUCT"
swift test list --skip-build --test-product "$PRODUCT"
xcrun xctest -XCTest "$CASES" ".build/debug/$PRODUCT.xctest"
```

`PRODUCT` is `SearchTests` upstream, `SearchMediaTests` in the earlier fork and `MediaKeyRoutingTests` on this branch. `CASES` is the comma-separated list of the same nine IDs, each prefixed with the selected product name and a dot. A fresh run starts with an empty package build directory. Toolchain and filesystem caches can survive across runs.

For each source tree I ran two cycles. I reversed the order for the second cycle. All 30 invocations ran each selected test once and passed. [Per-phase medians](follow-up/cycle-summary.csv) use two fresh, four edited and four untouched runs per tree. The edit group includes removing the assertion. The untouched group includes the last build after the file returned to its original contents.

| Product | Fresh build | List | Run | Fresh, all phases | One edit, all phases | No edits, all phases |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Upstream `SearchTests` | 139.52 s | 2.47 s | 0.151 s | 142.14 s | 8.97 s | 2.65 s |
| Earlier `SearchMediaTests` | 55.04 s | 2.38 s | 0.151 s | 57.58 s | 5.51 s | 3.46 s |
| `MediaKeyRoutingTests` | 8.16 s | 1.78 s | 0.091 s | 10.04 s | 3.78 s | 3.23 s |

The first two products built Search and linked AppKit, SwiftUI and WebKit. The last one built without Search and linked none of those frameworks. [Object and executable checks](follow-up/cycle-samples.csv) used modification times and content hashes. On the unchanged runs neither file changed. For such a run the fork was 0.57 s slower than upstream. SwiftPM's reported build interval was similar (0.26 vs 0.28 s). The rest of the build command took 1.49 vs 1.06 s. Listing took 1.39 vs 1.16 s. Executing the selected cases took 0.087 vs 0.148 s. The experiment localizes the cost to the command and discovery phases. It cannot isolate the cause inside SwiftPM.

This is one test product. A browser integration test still has to build the browser. Use a complete run for shared changes and before merging.
