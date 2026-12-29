"""Exercise the real manifests without building the application."""
from pathlib import Path
import unittest

from swift_suites import APP, CORE, FIXTURES, TESTS, TestPlan, download_cases


class SwiftSuitesTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.plan = TestPlan.read()
        cls.plan.audit()

    def test_test_changes_stay_in_their_product(self):
        paths = [CORE / "Tests/HistorySearchTests/FuzzyTests.swift",
                 TESTS / "Features/Address/AddressCommandTests.swift"]
        self.assertEqual(self.plan.select(paths), {"HistorySearchTests", "SearchAddressTests"})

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
        self.assertIn("SearchWebTests", chosen)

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
        self.assertEqual(download_cases(f"{case}\n{other}"), [case])
        for listing in (other, f"{case}\n{case}"):
            with self.assertRaises(RuntimeError):
                download_cases(listing)


if __name__ == "__main__":
    unittest.main()
