"""Exercise the real manifests without building the application."""
from pathlib import Path
import re
import unittest
from threading import Barrier, Lock

from swift_suites import duplicate_plugin_class, APP, CORE, FIXTURES, ROOT, TESTS, TestPlan, cases_in_suite, reported_cases, isolated_suites, process_groups
from compare_swift_runs import compare
from swift_workers import batches, capacity, execute


class SwiftSuitesTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.plan = TestPlan.read()
        cls.plan.audit()

    def test_cleanup_does_not_construct_a_window_fixture(self):
        teardown = re.compile(r"(?ms)^([ \t]*)override func tearDown\(\).*?^\1}")
        lazy = re.compile(r"\b(?:testWindows|isolatedWindows|isolatedApplication|reloadedPreferences)\b")
        for path in (ROOT / TESTS).rglob("*.swift"):
            for match in teardown.finditer(path.read_text()):
                body = re.sub(r"//[^\n]*", "", match[0])
                self.assertNotRegex(body, lazy, f"{path.name} should clean up only fixtures it already owns")

    def test_test_changes_stay_in_their_product(self):
        paths = [CORE / "Tests/HistorySearchTests/FuzzyTests.swift",
                 TESTS / "Features/Address/AddressCommandTests.swift"]
        self.assertEqual(self.plan.select(paths), {"HistorySearchTests", "SearchAddressTests"})

    def test_archive_changes_cover_settings_review_and_space_round_trips(self):
        chosen = self.plan.select([APP / "Features/Import/SearchArchive.swift"])
        self.assertTrue({"SearchTransferTests", "SearchSettingsTests", "SearchWindowTests"} <= chosen)
        self.assertNotEqual(chosen, self.plan.all)

    def test_relay_tests_build_without_search_and_rules_still_cover_the_host(self):
        self.assertEqual(self.plan.select([Path("Tests/ExtensionRelayTests/ExtensionPACTests.swift")]),
                         {"ExtensionRelayTests"})
        chosen = self.plan.select([Path("Sources/ExtensionRelay/ExtensionProxy.swift")])
        self.assertTrue({"SearchWindowTests", "SearchExtensionTests", "ExtensionRelayTests"} <= chosen)
        self.assertLess(chosen, self.plan.all)
        delivery = self.plan.select([Path("Sources/EventDelivery/Once.swift")])
        self.assertTrue(chosen | {"EventDeliveryTests"} <= delivery)

    def test_transient_preferences_reach_app_fixtures_without_pulling_in_plugins(self):
        chosen = self.plan.select([Path("Sources/TransientPreferences/MemoryDefaults.swift")])
        self.assertTrue({"TransientPreferencesTests", "SearchWindowTests", "SearchSettingsTests"} <= chosen)
        self.assertNotIn("DevToolsFullUnitTests", chosen)
        self.assertNotIn("ExtensionRelayTests", chosen)

    def test_folder_sync_covers_both_consumers_without_requiring_a_window_for_merge_tests(self):
        for path in ("Sources/FolderSync/SyncMerge.swift", "Tests/FolderSyncTestSupport/FolderPeer.swift"):
            chosen = self.plan.select([Path(path)])
            self.assertTrue({"FolderSyncTests", "SearchSyncTests"} <= chosen)
            self.assertNotIn("SearchDeveloperTests", chosen)
        self.assertIn("SearchWindowTests", self.plan.select([Path("Sources/FolderSync/SyncMerge.swift")]))
        self.assertEqual(self.plan.select([Path("Tests/FolderSyncTests/FolderMergeTests.swift")]), {"FolderSyncTests"})

    def test_extension_events_keep_their_own_tests_separate_from_webkit(self):
        chosen = self.plan.select([Path("Sources/ExtensionEvents/IdleWatch.swift")])
        self.assertTrue({"ExtensionEventsTests", "SearchExtensionTests"} <= chosen)
        self.assertNotIn("NativeMessagingTests", chosen)
        self.assertEqual(self.plan.select([Path("Tests/ExtensionEventsTests/ExtensionWatchTests.swift")]),
                         {"ExtensionEventsTests"})

    def test_native_messaging_covers_passwords_and_extensions_but_runs_independently(self):
        chosen = self.plan.select([Path("Sources/NativeMessaging/HostPipe.swift")])
        self.assertTrue({"SearchApplePasswordsTests", "SearchExtensionTests", "NativeMessagingTests"} <= chosen)
        self.assertNotIn("ExtensionRelayTests", chosen)
        self.assertEqual(self.plan.select([Path("Tests/NativeMessagingTests/HostPipeTests.swift")]),
                         {"NativeMessagingTests"})

    def test_playback_rules_run_the_players_and_their_consumers(self):
        chosen = self.plan.select([CORE / "Sources/PlaybackRules/MediaTimeline.swift"])
        self.assertEqual(chosen, {"PlaybackRulesTests", "SearchMediaTests", "SearchTabTests",
                                  "SearchWebTests", "SearchWindowTests"})
        test = CORE / "Tests/PlaybackRulesTests/PlaybackRulesTests.swift"
        self.assertEqual(self.plan.select([test]), {"PlaybackRulesTests"})

    def test_viewport_changes_run_capture_and_find_consumers(self):
        chosen = self.plan.select([CORE / "Sources/WebGeometry/SnapGeometry.swift"])
        # Includes the application dependents of both Find and Capture.
        self.assertEqual(chosen, {"WebGeometryTests", "PageRenderingTests", "SearchAddressTests", "SearchDocumentTests",
                                  "DevToolsFullUnitTests", "SearchDeveloperTests", "SearchExtensionTests",
                                  "SearchLibraryTests", "SearchSignInTests", "SearchWindowTests",
                                  "SearchWebTests", "SearchTabTests"})
        self.assertEqual(self.plan.select([CORE / "Tests/WebGeometryTests/CapturePlanTests.swift"]), {"WebGeometryTests"})

    def test_renderer_and_inspector_changes_reach_the_running_host(self):
        renderer = self.plan.select([Path("Sources/PageRendering/PageRaster.swift")])
        self.assertEqual(renderer, {"PageRenderingTests", "SearchDocumentTests", "SearchWebTests", "SearchTabTests",
                                    "DevToolsFullUnitTests", "SearchDeveloperTests", "SearchExtensionTests"})
        for path, product in (("PageRenderingTests", "CaptureRendererTests"), ("DevToolsFullUnitTests", "PanelKeyTests")):
            self.assertEqual(self.plan.select([Path(f"Tests/{path}/{product}.swift")]), {path})
        self.assertEqual(self.plan.select([Path("Sources/InspectorCommands/DeveloperPanelInput.swift")]),
                         {"InspectorCommandsTests", "DevToolsFullUnitTests", "SearchDeveloperTests",
                          "SearchExtensionTests", "SearchWebTests"})
        for module in ("DevToolsFull", "DevToolsShared", "SearchPluginAPI"):
            self.assertEqual(self.plan.select([Path(f"Sources/{module}/Example.swift")]),
                             {"DevToolsFullUnitTests", "SearchDeveloperTests", "SearchExtensionTests", "SearchWebTests"})

    def test_media_keys_can_run_apart_from_webkit(self):
        self.assertEqual(self.plan.select([Path("Tests/MediaKeyRoutingTests/MediaKeysKeeperTests.swift")]),
                         {"MediaKeyRoutingTests"})
        chosen = self.plan.select([Path("Sources/MediaKeyRouting/MediaKeysKeeper.swift")])
        self.assertTrue({"MediaKeyRoutingTests", "SearchTabTests", "SearchMediaTests", "SearchWindowTests"} <= chosen)

    def test_cloud_records_reach_sync_and_restore_without_loading_webkit_for_pure_tests(self):
        chosen = self.plan.select([CORE / "Sources/CloudRecords/BookmarkSync.swift"])
        self.assertTrue({"CloudRecordsTests", "SearchSyncTests", "SearchSettingsTests", "SearchWindowTests"} <= chosen)
        self.assertLess(chosen, self.plan.all)
        self.assertEqual(self.plan.select([CORE / "Tests/CloudRecordsTests/BookmarkRecordTests.swift"]),
                         {"CloudRecordsTests"})

    def test_saved_bookmark_formats_reach_home_tiles_as_well_as_the_library(self):
        chosen = self.plan.select([CORE / "Sources/BookmarkFormat/BookmarkNode.swift"])
        self.assertTrue({"SearchLayoutTests", "SearchLibraryTests"} <= chosen)
        self.assertLess(chosen, self.plan.all)

    def test_feeds_check_parsing_and_pin_integration(self):
        chosen = self.plan.select([CORE / "Sources/WebFeeds/Feed.swift"])
        self.assertEqual(chosen, {"WebFeedsTests", "SearchTabTests"})
        self.assertEqual(self.plan.select([CORE / "Tests/WebFeedsTests/FeedTests.swift"]), {"WebFeedsTests"})

    def test_content_rules_run_filters_webkit_and_page_appearance_consumers(self):
        chosen = self.plan.select([CORE / "Sources/ContentRules/BuiltInRules.swift"])
        self.assertEqual(chosen, {"ContentRulesTests", "SearchWebTests", "SearchLayoutTests",
                                  "SearchTabTests", "SearchWindowTests", "SearchSettingsTests"})
        self.assertEqual(self.plan.select([CORE / "Tests/ContentRulesTests/BuiltInRulesTests.swift"]),
                         {"ContentRulesTests"})

    def test_translation_runs_pure_rules_and_their_consumers(self):
        chosen = self.plan.select([CORE / "Sources/TranslationRules/TranslationLanguage.swift"])
        self.assertEqual(chosen, {"TranslationRulesTests", "SearchWindowTests", "SearchDocumentTests",
                                  "SearchWebTests", "SearchTabTests"})
        self.assertEqual(self.plan.select([CORE / "Tests/TranslationRulesTests/TranslateTests.swift"]),
                         {"TranslationRulesTests"})

    def test_page_limit_checks_logic_and_the_four_adapters(self):
        chosen = self.plan.select([CORE / "Sources/TabPolicy/PageLimit.swift"])
        self.assertEqual(chosen & self.plan.pure, {"TabPolicyTests"})
        self.assertTrue({"SearchTabTests", "SearchSessionTests", "SearchWebTests", "SearchSettingsTests"} <= chosen)
        self.assertNotIn("SearchSignInTests", chosen)

    def test_request_policies_include_their_adapters_and_run_alone_when_only_the_tests_change(self):
        chosen = self.plan.select([Path("Sources/RequestPolicies/SameSiteRedirects.swift")])
        self.assertTrue({"RequestPoliciesTests", "SearchAddressTests", "SearchWindowTests", "SearchDeveloperTests"} <= chosen)
        self.assertIn("RequestPoliciesTests", self.plan.select([CORE / "Sources/URLRules/OpenSearch.swift"]))
        self.assertEqual(self.plan.select([Path("Tests/RequestPoliciesTests/RequestPoliciesTests.swift")]),
                         {"RequestPoliciesTests"})

    def test_reverse_edges_cross_package_and_adapter_boundaries(self):
        chosen = self.plan.select([CORE / "Sources/URLRules/Registrable.swift"])
        self.assertEqual(chosen & self.plan.pure, {"URLRulesTests", "HistorySearchTests", "AutofillRulesTests"})
        self.assertTrue({"SearchAddressTests", "SearchSignInTests", "SearchLibraryTests",
                         "SearchLayoutTests", "SearchWindowTests"} <= chosen)
        self.assertNotIn("SearchDocumentTests", chosen)

    def test_adapter_only_import_selects_its_integration_suite(self):
        chosen = self.plan.select([CORE / "Sources/AutofillRules/AccountPolicy.swift"])
        self.assertEqual(chosen & self.plan.pure, {"AutofillRulesTests"})
        self.assertIn("SearchSignInTests", chosen)
        self.assertIn("SearchApplePasswordsTests", chosen)
        self.assertIn("SearchWebTests", chosen)

    def test_card_rules_reach_the_form_and_the_window_probe(self):
        chosen = self.plan.select([CORE / "Sources/AutofillRules/CardNumber.swift"])
        self.assertTrue({"AutofillRulesTests", "SearchSignInTests", "SearchWindowTests"} <= chosen)
        self.assertEqual(self.plan.select([CORE / "Tests/AutofillRulesTests/CardNumberTests.swift"]),
                         {"AutofillRulesTests"})

    def test_pairing_journeys_are_independent_of_a_ui_test_edit(self):
        path = Path("Features/Autofill")
        ui = TESTS / path / "SignInServicesTests.swift"
        apple = path / "Providers/ApplePasswords"
        self.assertEqual(self.plan.select([ui]), {"SearchSignInTests"})
        self.assertEqual(self.plan.select([TESTS / "Features/ApplePasswords/ApplePasswordsTests.swift"]), {"SearchApplePasswordsTests"})
        changed = self.plan.select([APP / apple / "ApplePasswords.swift"])
        self.assertEqual(changed, {"SearchApplePasswordsTests", "SearchSignInTests", "SearchSettingsTests", "SearchWindowTests"})

    def test_suites_own_disjoint_subtrees(self):
        for folder in self.plan.folders:
            self.assertFalse(set(folder.parents) & self.plan.folders.keys(), folder)

    def test_feature_changes_include_consumers(self):
        chosen = self.plan.select([APP / "Features/Bookmarks/Bookmark.swift"])
        self.assertTrue({"SearchLibraryTests", "SearchSyncTests", "SearchTransferTests"} <= chosen)
        self.assertLess(chosen, self.plan.all)

    def test_shared_fixtures_run_every_application_suite(self):
        chosen = self.plan.select([FIXTURES / "TestApplication.swift"])
        self.assertEqual(chosen, set(self.plan.folders.values()))
        self.assertFalse(chosen & self.plan.pure)

    def test_unknown_paths_and_shared_app_code_are_conservative(self):
        for path in [Path("Package.swift"), CORE / "Package.swift", APP / "Browser/Browser.swift",
                     APP / "Features/New/Feature.swift", TESTS / "New/Test.swift"]:
            with self.subTest(path=path):
                self.assertEqual(self.plan.select([path]), self.plan.all)
        self.assertFalse(self.plan.select([]))

    def test_all_webkit_journeys_must_be_discovered_once(self):
        case = "SearchDownloadTests.DownloadLifecycleTests/testJourney"
        other = "SearchDownloadTests.OtherTests/testNotAJourney"
        self.assertEqual(cases_in_suite(f"{case}\n{other}", "SearchDownloadTests", "DownloadLifecycleTests"), [case])
        for listing in (other, f"{case}\n{case}"):
            with self.assertRaises(RuntimeError):
                cases_in_suite(listing, "SearchDownloadTests", "DownloadLifecycleTests")

    def test_the_host_and_a_package_cannot_register_the_same_class(self):
        warning = ("objc[123]: Class Renderer is implemented in both "
                   "/tmp/Host.xctest/Contents/MacOS/Host (0x123) and "
                   "/tmp/DevToolsFull.bundle/Contents/MacOS/DevToolsFull (0x456)")
        self.assertEqual(duplicate_plugin_class(warning), "Renderer")
        self.assertIsNone(duplicate_plugin_class(warning.replace(".bundle/", ".framework/")))
        self.assertIsNone(duplicate_plugin_class("Test Case 'Renderer' passed"))

    def test_loaded_developer_packages_need_fresh_processes(self):
        product = "SearchDeveloperTests"
        self.assertFalse(isolated_suites({product}, packages_built=False))
        groups = isolated_suites(self.plan.all, packages_built=True)
        self.assertEqual(groups[product], ("DevToolsTests", "DevToolsFullTests", "SourceMapStallTests"))
        self.assertEqual(groups["SearchDownloadTests"], ("DownloadLifecycleTests",))

    def test_each_full_package_install_gets_a_clean_plugin_process(self):
        product = "SearchDeveloperTests"
        names = [f"{product}.{suite}/test{n}" for n, suite in enumerate(
            ("DevToolsTests", "DevToolsFullTests", "DevToolsFullTests", "SourceMapStallTests"))]
        groups = process_groups("\n".join(names), {product}, True)
        self.assertEqual(groups, [(product, [name]) for name in names])

    def test_processes_partition_the_complete_inventory(self):
        names = ["SearchWindowTests.ViewTests/testView",
                 "SearchDownloadTests.DownloadLifecycleTests/testOne",
                 "SearchDownloadTests.FileTests/testRegular",
                 "SearchDownloadTests.DownloadLifecycleTests/testTwo",
                 "SearchWindowTests.ProfileTests/testProfile"]
        listing = "\n".join(names)
        groups = process_groups(listing, {"SearchWindowTests", "SearchDownloadTests"}, False)
        self.assertEqual(sorted(case for _, group in groups for case in group), sorted(names))
        self.assertEqual([group for product, group in groups if product == "SearchWindowTests"],
                         [[names[0], names[4]]])
        self.assertEqual([group for product, group in groups if product == "SearchDownloadTests"],
                         [[names[2]], [names[1]], [names[3]]])

    def test_no_missing_or_duplicate_results_in_an_ordinary_product(self):
        case = "SearchTabTests.TabTests/testOne"
        for listing in ("", case + "\n" + case, "SearchTabTests.unrecognized"):
            with self.assertRaises(RuntimeError):
                process_groups(listing, {"SearchTabTests"}, False)

    def test_empty_filter_and_incomplete_test_do_not_count_as_success(self):
        started = "Test Case '-[Module.Suite testOne]' started."
        self.assertFalse(reported_cases("Executed 0 tests"))
        self.assertFalse(reported_cases(started))
        for result in ("passed", "skipped", "failed"):
            output = f"{started}\nTest Case '-[Module.Suite testOne]' {result} (0.3 seconds)."
            self.assertEqual(reported_cases(output), [("Module.Suite/testOne", result)])

    def test_keyboard_focus_is_serial_even_in_an_independent_product(self):
        names = ["SearchSignInTests.InputTests/testA", "SearchSignInTests.FormFieldCorpusTests/testB"]
        work = list(batches(Path("."), Path("."), [("SearchSignInTests", names)]))
        self.assertEqual([(b.cases, b.lane) for b in work], [([names[0]], "independent"), ([names[1]], "ui")])

    def test_report_comparison_requires_matching_inputs_and_real_concurrency(self):
        def run(start, pid, name, status):
            return {"start": start, "duration": 2, "pid": pid, "exit": 0, "product": "One",
                    "lane": "independent", "cases": {name: status}}

        serial = {"inputs": "same", "workers": 1, "app": {"cases": 2},
                  "runs": [run(0, 1, "A", "passed"), run(2, 2, "B", "skipped")]}
        parallel = dict(serial, workers=2, runs=[run(0, 1, "A", "passed"), run(1, 2, "B", "skipped")])
        self.assertEqual(compare(serial, parallel), ({"passed": 1, "skipped": 1}, 2))
        for broken in (serial, dict(parallel, inputs="other"), dict(parallel, workers=1),
                       dict(parallel, app={"cases": 3}), dict(parallel, runs=parallel["runs"][:1])):
            with self.assertRaises(ValueError):
                compare(serial, broken)
        for change in ({"exit": 1}, {"pid": 1}, {"lane": "alone"}, {"cases": {"B": "passed"}},
                       {"cases": {"C": "skipped"}}, {"cases": {"A": "skipped"}}):
            runs = [parallel["runs"][0], dict(parallel["runs"][1], **change)]
            with self.assertRaises(ValueError):
                compare(serial, dict(parallel, runs=runs))
        with self.assertRaises(ValueError):
            compare(serial, dict(parallel, runs=[dict(item, lane="ui") for item in parallel["runs"]]))

    def test_capacity_reserves_memory_and_respects_a_serial_run(self):
        gib = 1024 ** 3
        self.assertEqual(capacity(2, 32 * gib, 100), 1)
        self.assertEqual(capacity(12, 36 * gib, 5), 1)
        self.assertEqual(capacity(12, 36 * gib, 60), 3)
        self.assertEqual(capacity(12, 36 * gib, 60, 1), 1)

    def test_standalone_products_share_the_free_workers_while_tab_tests_run(self):
        products = ["SearchApplePasswordsTests", "SearchTabTests", "FolderSyncTests", "MediaKeyRoutingTests"]
        groups = [(name, [name + ".ExampleTests/testA"]) for name in products]
        work = list(batches(Path("."), Path("."), groups))
        # Hold the first wave until all three workers have started. A fast
        # product finishing early must not make a serial queue look parallel.
        ready = Barrier(3, timeout=5)
        lock = Lock()
        started = []

        def check(batch):
            with lock:
                started.append(batch.product)
                first = len(started) <= ready.parties
            if first:
                ready.wait()
            return batch.product

        self.assertCountEqual(execute(work, 3, check), products)
        self.assertCountEqual(started[:3], ["SearchTabTests", "FolderSyncTests", "MediaKeyRoutingTests"])

    def test_core_work_overlaps_one_ui_worker_and_measurements_run_alone(self):
        samples = [("SearchTabTests", ["SearchTabTests.A/testX", "SearchTabTests.RowTimingTests/testMove"]),
                   ("SearchWindowTests", ["SearchWindowTests.B/testY"])]
        work = list(batches(Path("."), Path("."), samples))
        work.extend(batches(Path("."), Path("."), [("URLRulesTests", ["URLRulesTests.C/testZ"])], core=True))
        self.assertEqual([b.lane for b in work], ["ui", "alone", "ui", "independent"])
        lock = Lock()
        active = []
        gate = Barrier(2, timeout=5)

        def check(batch):
            with lock:
                if batch.lane == "alone":
                    self.assertFalse(active)
                if batch.lane == "ui":
                    self.assertNotIn("ui", active)
                self.assertNotIn("alone", active)
                active.append(batch.lane)
            if batch is work[0] or batch is work[-1]:
                gate.wait()
            with lock:
                active.remove(batch.lane)
            return batch.cases

        expected = [case for _, cases in samples for case in cases] + ["URLRulesTests.C/testZ"]
        self.assertEqual(sorted(case for group in execute(work, 3, check) for case in group), sorted(expected))
        self.assertEqual(sorted(case for group in execute(work, 1, lambda b: b.cases) for case in group),
                         sorted(expected))


if __name__ == "__main__":
    unittest.main()
