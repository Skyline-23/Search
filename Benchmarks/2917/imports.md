# Browser profile discovery and import preview

## Where does a browser profile survey take time?

The upstream [Welcome screen](https://github.com/driceroland/Search/blob/92ae8dfb771c00b4b7eb3764d0001888b1a53f38/Sources/Search/Welcome.swift#L182) looked for installed browsers from the view body. The [import panel](https://github.com/driceroland/Search/blob/92ae8dfb771c00b4b7eb3764d0001888b1a53f38/Sources/Search/ImportPanel.swift#L511) already dispatched its directory work off the main queue. Both now request a catalogue from [BrowserImports](../../Sources/Search/Features/Import/BrowserImports.swift). One directory survey supplies profile availability, names and the default choice.

| Operation | Profiles | Reply, ms | Longest pass, ms | CPU, ms |
| --- | ---: | ---: | ---: | ---: |
| Welcome listing | 1 | 11.30 → 3.00 | 11.40 → 0.10 | 11.68 → 3.33 |
| Welcome listing | 20 | 17.88 → 8.03 | 18.08 → 0.13 | 18.45 → 8.50 |
| Welcome listing | 100 | 45.78 → 28.58 | 46.08 → 0.10 | 46.18 → 29.28 |
| Import panel listing | 1 | 14.05 → 2.98 | 0.10 → 0.10 | 14.30 → 3.35 |
| Import panel listing | 20 | 37.13 → 8.08 | 0.10 → 0.10 | 37.70 → 8.58 |
| Import panel listing | 100 | 99.28 → 28.68 | 0.10 → 0.10 | 100.00 → 29.85 |
| Probe with previews | 1 | 25.50 → 10.83 | 25.70 → 0.13 | 26.50 → 11.33 |
| Probe with previews | 20 | 98.30 → 68.23 | 98.70 → 0.13 | 98.80 → 69.08 |
| Probe with previews | 100 | 274.90 → 182.03 | 276.40 → 0.15 | 276.55 → 184.10 |

Numbers are upstream → fork. Both hidden apps ran on the same M3 Pro Mac. The main display was asleep at the start and end of each process. With 100 profiles the panel list arrived sooner in all six pairs. Upstream, Welcome only asks for sources and unreadable locations. The panel also needs profile names and the most recent valid selection. The fork assembles one catalogue for either request. The two new timings sample that path separately.

Across all three sizes, 72 of 108 timed Welcome requests included at least one pass longer than 16 ms upstream, compared with 0 on the fork. For panel listing the counts were 0 and 0. This measures work on the main loop. Displayed frames were outside the scope of the experiment.

I built two diagnostic Release copies for the listing comparison. I added a test-only entry in the existing import preview command in each archive. The entry calls the discovery functions with the dispatch and task arrangements used by each view. I compared the [build inputs](follow-up/import-builds.csv) under `Sources`, `Packages` and `Tests` together with the package manifest and build script against the Git objects. Removing the one insertion recovered every checked file byte for byte. The import routines were unchanged. The reply checks the list of browsers, the missing-source count and, for the panel, the ordered profiles and selected ID. These measurements end at the reply, before SwiftUI draws the result.

The last three rows use the original Release builds. [The stock probe](measure_import_preview.py) also requests counts for the selected profile and for every profile together. Its upstream handler performs synchronous work on the main thread. Its [counterpart](../../Sources/Search/App/Automation/Commands/BenchTransfer.swift) asks the import worker. That command is separate from opening the panel. The timing ends at the response and excludes UI rendering.

All profiles were synthetic, with one bookmark each. I checked both an explicit last choice and a fallback to file dates. I reconstructed the expected response from each fixture and checked its digest. Both builds returned the same ordered IDs, counts and selection. All 864 requests, warmups included, made zero requests for an import key. A deliberate test difference affected one field. The old fixture still checked for Safari in `/Applications`. The [new fixture](../../Tests/SearchTests/Features/Import/BrowserDiscoveryTests.swift) hides host applications. I compared the rest of each preview response separately while checking that flag.

Each group had six fresh pairs in alternating build order. I varied the order of the three profile counts across all six permutations and alternated the order of metadata and file dates. Each condition had one warmup and three timed requests. I took the median of the three, averaged the two default-selection conditions within each process and used the median of six processes for each [summary](follow-up/import-summary.csv). The command windows for listing and preview were 350 and 800 ms respectively. The CPU and longest pass include work throughout that interval. No actual browser data, password reading or remote services were involved.

## How to repeat the preview

Use separate Release builds from [upstream](https://github.com/driceroland/Search/commit/92ae8dfb771c00b4b7eb3764d0001888b1a53f38) and [the fork](https://github.com/Skyline-23/Search/commit/063f2813a3a9bbdced03e38523df97ec011e621d). The [controller](measure_import_preview.py) uses a separate test world in a private local build. It creates directories under the probe's `Import` folder, puts one synthetic link in each and asks Search to preview the selection. It checks the IDs and order, active profile, bookmark totals and requests for a decryption key. No command to perform an import is sent.

```sh
PERF_APP="$UPSTREAM_RELEASE/Search.app" python3 -B Benchmarks/2917/measure_import_preview.py --round 1
PERF_APP="$FORK_RELEASE/Search.app" python3 -B Benchmarks/2917/measure_import_preview.py --round 1
```

Repeat with `--round 2` through `--round 6`. Start the fork first on even rounds. Run each command to completion before the next, keeping other probes idle. Use the same system and build settings for every pair. The full-response digest includes the Safari export hint. `noHint` hashes a separate copy with that flag set to false.

The listing-only results require a separate diagnostic build. I added a branch inside the test guard for `import-preview`. For the old Welcome operation the branch calls `ImportSource.installed()` and `Chromium.unreadable()` in the request handler. For the old panel it also collects the profile lists and default IDs, doing all that work on the global user-initiated queue before replying on the main queue. For the new paths it starts a main-actor task and awaits `discover()`. The reply only reports browser availability for Welcome. For the panel it includes the profile IDs and default choice too. I excluded the two count calls, SwiftUI updates and view rendering from both listing-only comparisons.
