#!/usr/bin/env python3
"""Run the complete suite, or choose individual SwiftPM test products for local work."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import time

sys.dont_write_bytecode = True
from swift_suites import (CORE, ROOT, TestPlan, cases_in_suite, changed_files,
                          finished_cases, isolated_suites)


def run(command, folder, env=None, expected=None):
    print("+", *command, flush=True)
    started = time.monotonic()
    if expected:
        result = subprocess.run(command, cwd=folder, env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, errors="replace")
        print(result.stdout, end="")
        if finished_cases(result.stdout) != sorted(expected):
            print(f"Expected exactly these XCTest results: {expected}", file=sys.stderr, flush=True)
            return False
    else:
        result = subprocess.run(command, cwd=folder, env=env)
    print(f"{time.monotonic() - started:.2f}s elapsed", flush=True)
    return result.returncode == 0


def isolated(folder, product, suites):
    directory = subprocess.check_output(["swift", "build", "--show-bin-path"], cwd=folder, text=True)
    bundle = Path(directory.strip()) / f"{product}.xctest"
    selection = ["--test-product", product] if bundle.is_dir() else []
    listing = subprocess.check_output(
        ["swift", "test", "list", "--skip-build", *selection], cwd=folder, text=True
    )
    passed = True
    for name in suites:
        cases = cases_in_suite(listing, product, name)
        # WebKit downloads get one process per journey (#579). A developer
        # tools package stays loaded, and its tests run in order as a class.
        groups = [[case] for case in cases] if name == "DownloadLifecycleTests" else [cases]
        print(f"Isolating {len(cases)} {name} cases in {len(groups)} processes", flush=True)
        for index, group in enumerate(groups):
            env = dict(os.environ, SEARCH_PROBE=f"ci-{name}-{os.getpid()}-{index}")
            if bundle.is_dir():
                command = ["xcrun", "xctest", "-XCTest", ",".join(group), str(bundle)]
            else:
                pattern = "^(" + "|".join(map(re.escape, group)) + ")$"
                command = ["swift", "test", "--skip-build", "--filter", pattern]
            passed &= run(command, folder, env, group)
    return passed


def suite(folder, products, all_products, jobs):
    if not products:
        return True
    everything = products == all_products
    # An unfiltered build uses the package's usual full test command.
    selected = [None] if everything else sorted(products)
    passed = True
    for target in selected:
        selection = ["--test-product", target] if target else []
        separate = isolated_suites({target} if target else products, "SEARCH_TEST_DEVTOOLS" in os.environ)
        names = [name for group in separate.values() for name in group]
        skip = ["--skip", "|".join(names)] if names else []
        passed &= run(["swift", "test", *jobs, *selection, *skip], folder)
        for product, suites in separate.items():
            passed &= isolated(folder, product, suites)
    return passed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--changed", metavar="BASE", nargs="?", const="HEAD",
                       help="include staged, unstaged and untracked changes since BASE (default HEAD)")
    group.add_argument("--paths", nargs="+", type=Path, help="repository-relative paths to check")
    group.add_argument("--suite", nargs="+", help="test products to run")
    parser.add_argument("--plan", action="store_true", help="print the products without running tests")
    parser.add_argument("--jobs", type=int, help="Swift build jobs")
    args = parser.parse_args()
    if args.jobs is not None and args.jobs < 1:
        parser.error("--jobs must be positive")
    plan = TestPlan.read()
    plan.audit()
    if args.suite:
        selected = set(args.suite)
        if selected - plan.all:
            parser.error("Unknown suite: " + ", ".join(sorted(selected - plan.all)))
    elif args.paths or args.changed:
        files = args.paths or changed_files(args.changed)
        selected = plan.select(files)
    else:
        selected = plan.all
    print("SearchCore:", ", ".join(sorted(selected & plan.pure)) or "none")
    print("Application:", ", ".join(sorted(selected - plan.pure)) or "none", flush=True)
    if args.plan:
        return 0
    jobs = ["--jobs", str(args.jobs)] if args.jobs is not None else []
    passed = suite(ROOT / CORE, selected & plan.pure, plan.pure, jobs)
    passed &= suite(ROOT, selected - plan.pure, set(plan.targets), jobs)
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
