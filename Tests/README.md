# Swift tests

Run these commands from the checkout root on macOS.

```sh
# Preview the products affected by staged, unstaged and untracked files.
python3 Tests/run-ci-tests.py --changed --plan
# Include committed work since a common ancestor.
python3 Tests/run-ci-tests.py --changed "$(git merge-base HEAD main)"
# Exercise one or more products by name.
python3 Tests/run-ci-tests.py --suite HistorySearchTests SearchAddressTests
# Check composition boundaries, selection rules and both packages.
python3 -B Tests/test_composition.py
python3 -B Tests/test_swift_suites.py
python3 Tests/run-ci-tests.py
```

The composition checks inspect both SwiftPM manifests and first-party Swift sources, including standalone helpers. They catch common global lookups and concurrency opt-outs. The compiler and the independent application tests check actual isolation. The separate pasteboard guard is a command-line tool, outside the XCTest fixtures.

A change in a [SearchCore](../Packages/SearchCore/Package.swift) library selects its tests, dependent libraries and their app adapters. A test-only change selects its own target. Inside the Search module, SwiftPM cannot see individual feature dependencies. For local changes [the selector](swift_suites.py) includes known integration suites. Changes to window composition, shared tab code, manifests or unrecognized paths run the complete plan. CI should always use the last command without a filter.

The [root manifest](../Package.swift) assigns each directory under SearchTests to one product. Each product imports the Search module and has a relative link to [test-only fixtures](SearchTestSupport). Keep cases out of the shared directory. Add a folder to its suite and declare any new SearchCore imports in the manifest. The runner checks ownership, links and imports before running tests. The macOS suites build the app module. They do not require the launcher or its entry point. For the fastest loop on portable rules, use the nested package directly.

```sh
swift test --package-path Packages/SearchCore --test-product HistorySearchTests --filter FuzzyTests
swift test --test-product SearchWindowTests --filter IndependentApplicationTests
```

The application runner reports compilation, discovery and execution separately. It launches each test product in a fresh process with its own test home. Within a product, use `isolatedWindows()` or `isolatedPreferences()` for independent state. Discovery must match the actual passed, skipped and failed XCTest cases exactly, including on a focused run.

The individual product examples use a SwiftPM toolchain that emits per-target test bundles. The full runner also supports a combined bundle for discovery. WebKit download lifecycle tests must run in separate processes [due to shared WebKit state](https://github.com/driceroland/Search/pull/579). Choose SearchDownloadTests through the runner to preserve this behavior. An empty journey list or a filter that ran zero tests fails the run.

To verify the Claude Code signing requirement without installing the command in a test home, set `SEARCH_TEST_CLAUDE` to the absolute path of an unmodified, signed macOS binary. The test reads its signature and never launches it. A missing explicit fixture fails the test.

To include the optional developer packages, build local test bundles and provide their directory to the runner.

```sh
SEARCH_SIGN_IDENTITY=- ./build.sh debug devtools
SEARCH_TEST_DEVTOOLS="$PWD/build/devtools" python3 Tests/run-ci-tests.py --suite SearchDeveloperTests
```

A loaded package stays in the process. With this setting the runner gives Lite, Full and the source-map probe one fresh process each, preserving the order of the methods within a suite. Running the package tests together through a single filter can leave Full loaded while Lite checks its initial state.

## Test processes and timing

Use `--jobs` to limit Swift compiler jobs and `--workers` to lower the test process limit. The runner starts at most three workers. It reserves two logical CPUs and one third of reported free memory, then budgets three GiB per worker for XCTest and its WebKit children. If it cannot measure the machine it uses one worker.

SearchCore test products and the [audited independent products](swift_workers.py) may overlap. The remaining UI products take turns because they can change focus, the pasteboard or window state. New app suites enter this group by default. Benchmarks, the proxy admission deadline test, download journeys and developer package probes run alone. Each process gets a separate test home.

With three workers, the tab suite starts the UI lane while the standalone Mac products share the other two slots. The long Apple Passwords suite can start as soon as those products have been dispatched and a slot is free. Starting both long browser suites together previously left a single worker for every standalone Mac product. The order changes when tests start, without changing which tests may overlap.

For a comparison at one revision, run both commands with the same developer packages and build settings. Reports include a digest of the app, core, manifests and tests, phase timings, process intervals and per-test outcomes. The comparison checks coverage, duplicate IDs, pass/fail/skip status, actual overlap, the worker limit and exclusive access for UI tests and benchmarks. Console output stays out of the reports.

```sh
python3 Tests/run-ci-tests.py --workers 1 --report /tmp/search-serial.json
python3 Tests/run-ci-tests.py --report /tmp/search-parallel.json
python3 Tests/compare_swift_runs.py /tmp/search-serial.json /tmp/search-parallel.json
```
