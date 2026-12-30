"""Guard the ownership boundaries shared by the Mac app, helpers and tests."""
import json
from pathlib import Path
import re
import subprocess
import unittest

from swift_suites import APP, CORE, ROOT


def swift_files():
    # Include standalone helpers and fixture sources. Links under the
    # individual XCTest products refer to the same test support files.
    for folder in (Path("Sources"), Path("Tests"), CORE / "Sources", CORE / "Tests",
                   Path("Installer"), Path("Icon"), Path("Prototype"), Path("scripts")):
        for path in (ROOT / folder).rglob("*.swift"):
            if not path.is_symlink():
                yield path.relative_to(ROOT), path.read_text()


class CompositionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sources = dict(swift_files())

    def check_sources(self, expression, include=lambda path: True):
        pattern = re.compile(expression)
        found = []
        for path, text in self.sources.items():
            if include(path):
                for match in pattern.finditer(text):
                    line = text.count("\n", 0, match.start()) + 1
                    found.append(f"{path}:{line} {match[0]}")
        self.assertFalse(found, "\n".join(found))

    def test_both_packages_use_swift_six_without_target_downgrades(self):
        for directory in (ROOT, ROOT / CORE):
            manifest = json.loads(subprocess.check_output(
                ["swift", "package", "dump-package"], cwd=directory))
            self.assertEqual(manifest["swiftLanguageVersions"], ["6"])
            for target in manifest["targets"]:
                for setting in target.get("settings", ()):
                    if setting["tool"] == "swift":
                        self.assertNotRegex(json.dumps(setting),
                                            r"swiftLanguageMode|-swift-version|-strict-concurrency=(minimal|targeted)",
                                            target["name"])

    def test_standalone_tools_use_the_same_language_mode(self):
        # Direct swift(c) invocations bypass both package manifests. Include
        # the inline Swift programs passed to xcrun by the Python probes.
        tools = [ROOT / "test-find", ROOT / "scripts/mldsa-keygen",
                 *ROOT.glob("*.sh"), *(ROOT / "Tests").rglob("*.sh"), *(ROOT / "Tests").rglob("*.py")]
        for tool in tools:
            text = tool.read_text().replace("\\\n", " ")
            if tool.suffix == ".py":
                # Only argument lists with swift or xcrun swift as the executable.
                commands = re.findall(r"""\[\s*(?:["']xcrun["'],\s*)?["']swiftc?["'],\s*([^\]]+)""", text)
                commands = [re.sub(r"""[,"']""", " ", args) for args in commands]
            else:
                commands = re.findall(r"(?:^|[\s(])swiftc?\s+([^\n;|&]+)", text, re.MULTILINE)
            for args in commands:
                flags = args.split()
                if not flags or flags[0] in {"build", "test", "run", "package"}:
                    continue
                with self.subTest(tool=tool.relative_to(ROOT), args=args[:80]):
                    self.assertEqual([version for flag, version in zip(flags, flags[1:]) if flag == "-swift-version"],
                                     ["6"])
                    self.assertEqual([flag for flag in flags if flag.startswith("-strict-concurrency=")],
                                     ["-strict-concurrency=complete"])

    def test_isolation_is_checked(self):
        self.check_sources(r"@unchecked\s+Sendable\b|nonisolated\s*\(\s*unsafe\s*\)|"
                           r"@preconcurrency\b|\buncheckedState\s*:")

    def test_services_are_owned_by_their_composition(self):
        self.check_sources(r"\bShared\s*\.|\b(?:static|class)\s+(?:(?:\w+)(?:\(set\))?\s+)*"
                           r"(?:let|var|func)\s+(?:shared|instance|singleton)\b")
        self.check_sources(r"\b(?:AppDependencies|ApplicationSource|LiveApplication|WebServices)\b",
                           lambda p: p.is_relative_to(APP) and not (
                               p.is_relative_to(APP / "App/Composition") or p in {APP / "App/Links.swift", APP / "App/Windows.swift"}))

    def test_static_properties_do_not_construct_application_objects(self):
        # A renderer held in a property named "dark" is just as global as
        # one named "shared". Check direct constructors, including actors
        # and typed initializers. Computed factories may return fresh values.
        declarations = re.compile(r"\b(?:class|actor)\s+([A-Z]\w*)\s*(?:[:{<]|where\b)")
        types = {name for source in self.sources.values() for name in declarations.findall(source)}
        stored = re.compile(
            r"\b(?:static|class)\s+(?:let|var)\s+\w+\s*(?::\s*([A-Z]\w*)\??\s*)?=\s*"
            r"([A-Z]\w*|\.init)\s*\("
        )
        found = []
        for path, text in self.sources.items():
            for match in stored.finditer(text):
                value = match[1] if match[2] == ".init" else match[2]
                if value in types:
                    line = text.count("\n", 0, match.start()) + 1
                    found.append(f"{path}:{line} {match[0]}")
        self.assertFalse(found, "\n".join(found))

    def test_app_features_do_not_look_up_platform_singletons(self):
        self.check_sources(r"\b[A-Z]\w*\.shared\b|\b(?:UserDefaults\.standard|NSPasteboard\.general)\b",
                           lambda p: p.is_relative_to(APP) and p.parts[2] in {"Browser", "Features", "Web", "Profiles"})

    def test_common_fixtures_do_not_create_or_sweep_persistent_preferences(self):
        # One settings suite per fixture lets a single sync or window test
        # create hundreds of domains in the user's preferences service.
        self.check_sources(r"\bUserDefaults\s*\(\s*suiteName:|\bremovePersistentDomain\s*\(|"
                           r"\bCFPreferences\w+|Library/Preferences",
                           lambda path: path.is_relative_to("Tests/SearchTestSupport"))

    def test_fixtures_never_copy_the_production_graph_or_touch_the_clipboard(self):
        self.check_sources(r"\bLiveApplication\b|\b(?:AppDependencies|WebServices)\s*\.\s*live\b|"
                           r"\bNSPasteboard\.general\b",
                           lambda p: p.parts[0] == "Tests" and p.name != "pbguard.swift")


if __name__ == "__main__":
    unittest.main()
