"""Select SwiftPM test products. Unknown changes take the complete path."""
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
CORE = Path("Packages/SearchCore")
APP = Path("Sources/Search")
TESTS = Path("Tests/SearchTests")
FIXTURES = Path("Tests/SearchTestSupport")
IMPORT = re.compile(r"(?m)^\s*(?:@\w+\s+)*(?:(?:public|internal|private|package)\s+)?import\s+(\w+)")


def manifest(path):
    raw = subprocess.check_output(["swift", "package", "--package-path", str(ROOT / path), "dump-package"])
    return json.loads(raw)["targets"]


def dependencies(target):
    return {next(iter(item.values()))[0] for item in target["dependencies"]}


def changed_files(base):
    def paths(*args):
        raw = subprocess.check_output(["git", *args], cwd=ROOT)
        return {Path(p.decode("utf-8", "surrogateescape")) for p in raw.split(b"\0") if p}

    # Include both names of a move, staged and unstaged edits, and new files.
    return (paths("diff", "--name-only", "--no-renames", "-z", "--end-of-options", base, "--")
            | paths("ls-files", "--others", "--exclude-standard", "-z"))


# Integrations inside the Search module are invisible to SwiftPM.
# These are extra integration suites for local edits, not a replacement
# for CI. Cross-cutting changes to the tab model or window composition
# always take the full regression path.
CONSUMERS = {
    "Address": {"Library", "SignIn", "Window"},
    "ApplePasswords": {"SignIn", "Settings", "Window"},
    "Agent": {"Window", "Web", "SignIn"},
    "Developer": {"Extension", "Web"},
    "Document": {"Web", "Tab"},
    "Download": {"Web", "Transfer", "Window"},
    "Extension": {"Developer", "Web", "Layout", "Settings"},
    "Layout": {"Window", "Tab", "Settings", "Web"},
    "Library": {"Address", "Transfer", "Sync", "Tab", "Window"},
    "Media": {"Window", "Tab", "Web"},
    "Session": {"Tab", "Window", "Transfer", "Sync"},
    "SignIn": {"Transfer", "Web", "Agent", "Settings", "ApplePasswords"},
    "Sync": {"Library", "Session", "Window"},
    "Transfer": {"Library", "SignIn", "Session", "Download", "Settings", "Window"},
}


# SwiftPM test inputs must be disjoint, even when the feature itself
# lives under another one. The longest matching app folder owns a source.
ADAPTERS = {Path("Features/ApplePasswords"): Path("Features/Autofill/Providers/ApplePasswords")}


class TestPlan:
    def __init__(self, app, core):
        self.targets = {t["name"]: t for t in app if t["type"] == "test"}
        self.core = {t["name"]: t for t in core}
        self.pure = {n for n, t in self.core.items() if t["type"] == "test"}
        self.all = set(self.targets) | self.pure
        # Follow SwiftPM dependencies through independently buildable Mac
        # libraries too. The Search target is handled by feature below.
        libraries = {t["name"]: t for t in app if t["type"] == "regular"
                     and t["name"] not in {"Search", "NoWindows"}}
        self.modules = self.core | libraries
        self.inputs = {Path(t.get("path") or f"Sources/{name}"): name for name, t in libraries.items()}
        self.test_inputs = {Path(t.get("path") or f"Tests/{name}"): name for name, t in self.targets.items()
                            if t.get("path") != str(TESTS)}
        self.folders = {}
        for name, target in self.targets.items():
            if target.get("path") != str(TESTS):
                continue
            for source in target["sources"]:
                path = Path(source)
                if path.parts[0] != "Fixtures":
                    if path in self.folders:
                        raise ValueError(f"Test folder appears in more than one suite: {path}")
                    self.folders[path] = name
        self.adapters = {ADAPTERS.get(folder, folder): name for folder, name in self.folders.items()}

    @classmethod
    def read(cls):
        return cls(manifest("."), manifest(CORE))

    def owner(self, relative, root):
        folders = self.folders if root == TESTS else self.adapters
        return next((folders[p] for p in relative.parents if p in folders), None)

    def audit(self):
        # A newly added directory must not silently fall through an explicit
        # SwiftPM sources list. Symlinks to fixtures contain no test cases.
        for file in (ROOT / TESTS).rglob("*.swift"):
            relative = file.relative_to(ROOT / TESTS)
            if relative.parts[0] == "Fixtures":
                continue
            owners = [n for f, n in self.folders.items() if f in relative.parents]
            if len(owners) != 1:
                raise ValueError(f"Expected one suite for {relative}, got {owners}. Update Package.swift.")
        for name, target in self.targets.items():
            if target.get("path") == str(TESTS):
                link = ROOT / TESTS / "Fixtures" / name
                if (str(link.relative_to(ROOT / TESTS)) not in target["sources"]
                        or not link.is_dir() or link.resolve() != ROOT / FIXTURES):
                    raise ValueError(f"Missing test fixtures for {name}")
        for fixture in (ROOT / FIXTURES).rglob("*.swift"):
            if re.search(r"\bfunc\s+test\w*\s*\(\s*\)|@Test\b", fixture.read_text()):
                raise ValueError(f"Move test cases out of shared fixtures: {fixture.name}")
        for feature, others in CONSUMERS.items():
            for group in others | {feature}:
                if f"Search{group}Tests" not in self.targets:
                    raise ValueError(f"Unknown integration group {group}")
        # The adapter can import a module even if its tests only import
        # Search. A missing edge would quietly skip those integration tests.
        for relative, suite in self.folders.items():
            modules = dependencies(self.targets[suite]) & self.modules.keys()
            reachable = set(modules)
            while modules:
                modules = set().union(*(dependencies(self.modules[m]) for m in modules))
                modules = (modules & self.modules.keys()) - reachable
                reachable.update(modules)
            for root, folder in ((APP, ADAPTERS.get(relative, relative)), (TESTS, relative)):
                for source in (ROOT / root / folder).rglob("*.swift"):
                    if self.owner(source.relative_to(ROOT / root), root) != suite:
                        continue
                    imported = self.modules.keys() & IMPORT.findall(source.read_text())
                    if imported - reachable:
                        missing = sorted(imported - reachable)
                        raise ValueError(f"Declare {missing} on {suite} for {source.name} in Package.swift")

    def affected_module(self, source):
        # Walk reverse edges. A URL rule, for instance, is used both by
        # history search and by autofill, including their platform adapters.
        reached = {source}
        while True:
            next_modules = {n for n, t in self.modules.items() if dependencies(t) & reached} - reached
            if not next_modules:
                break
            reached.update(next_modules)
        chosen = reached & self.pure
        for name, target in self.targets.items():
            if dependencies(target) & reached:
                chosen.update(self.integration(name))
        # These packages are loaded at runtime. The host test target
        # cannot link either package without invalidating the test.
        if reached & {"DevToolsFull", "DevToolsLite"}:
            chosen.update(self.integration("SearchDeveloperTests"))
        return chosen or self.all

    def integration(self, name):
        feature = name.removeprefix("Search").removesuffix("Tests")
        return {name} | {f"Search{other}Tests" for other in CONSUMERS.get(feature, set())}

    def select(self, files):
        chosen = set()
        for file in files:
            if CORE in file.parents:
                parts = file.relative_to(CORE).parts
                if len(parts) >= 3 and parts[0] in ("Sources", "Tests") and parts[1] in self.core:
                    chosen.update(self.affected_module(parts[1]))
                    continue
                return self.all
            if TESTS in file.parents or APP in file.parents:
                test = TESTS in file.parents
                relative = file.relative_to(TESTS if test else APP)
                name = self.owner(relative, TESTS if test else APP)
                if not name:
                    return self.all
                if test:
                    chosen.add(name)
                elif relative.parts[0] == "Features" and name.removeprefix("Search").removesuffix("Tests") in CONSUMERS:
                    chosen.update(self.integration(name))
                else:
                    return self.all
                continue
            source = next((self.inputs[p] for p in file.parents if p in self.inputs), None)
            test = next((self.test_inputs[p] for p in file.parents if p in self.test_inputs), None)
            if source:
                chosen.update(self.affected_module(source))
            elif test:
                chosen.add(test)
            elif Path("Sources/DevToolsShared") in file.parents:
                chosen.update(self.affected_module("DevToolsFull"))
                chosen.update(self.affected_module("DevToolsLite"))
            elif any(d in file.parents for d in (FIXTURES, Path("Tests/NoWindows"))):
                chosen.update(self.folders.values())
            else:
                return self.all
        return chosen


def isolated_suites(products, packages_built):
    """WebKit state survives a download. Loaded plug-ins survive test cases."""
    groups = {}
    if "SearchDownloadTests" in products:
        groups["SearchDownloadTests"] = ("DownloadLifecycleTests",)
    if packages_built and "SearchDeveloperTests" in products:
        groups["SearchDeveloperTests"] = ("DevToolsTests", "DevToolsFullTests", "SourceMapStallTests")
    return groups


def cases_in_suite(listing, product, suite):
    prefix = f"{product}.{suite}/"
    cases = [s.strip() for s in listing.splitlines() if s.strip().startswith(prefix)]
    if not cases or len(set(cases)) != len(cases):
        raise RuntimeError(f"Expected distinct cases for {product}.{suite}")
    return cases


def process_groups(listing, products, packages_built):
    """Partition the complete XCTest inventory. A process owns one test product."""
    separate = isolated_suites(products, packages_built)
    groups = []
    for product in sorted(products):
        names = [s.strip() for s in listing.splitlines() if s.strip().startswith(product + ".")]
        if not names or len(names) != len(set(names)):
            raise RuntimeError(f"Expected distinct cases for {product}")
        if any(not re.fullmatch(r"\w+\.\w+/\w+", name) for name in names):
            raise RuntimeError(f"Unexpected XCTest identifier for {product}")
        isolated = []
        for suite in separate.get(product, ()):
            cases = cases_in_suite(listing, product, suite)
            # Every Full test installs its own bundle. Cocoa retains loaded
            # classes until exit, even if the bundle's files are removed.
            if suite in {"DownloadLifecycleTests", "DevToolsFullTests"}:
                isolated.extend([[case] for case in cases])
            else:
                isolated.append(cases)
        reserved = {case for group in isolated for case in group}
        ordinary = [case for case in names if case not in reserved]
        if ordinary:
            groups.append((product, ordinary))
        groups.extend((product, group) for group in isolated)
    return groups


def duplicate_plugin_class(line):
    """XCTest alone succeeds if a package and its host register the same class."""
    match = re.search(r"objc\[\d+\]: Class (\S+) is implemented in both ", line)
    if match and ".bundle/Contents/MacOS/" in line and ".xctest/Contents/MacOS/" in line:
        return match.group(1)
    return None


def reported_cases(output):
    # XCTest exits successfully for a filter that selected zero cases.
    return [(f"{suite}/{method}", outcome) for suite, method, outcome in re.findall(
        r"Test Case '-\[(\S+) (\w+)\]' (passed|failed|skipped)\b", output)]
