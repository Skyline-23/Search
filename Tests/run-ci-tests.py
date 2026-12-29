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
from swift_suites import CORE, ROOT, TestPlan, changed_files, finished_cases, process_groups


def run(command, folder, phase, expected=None, env=None):
    """Keep progress visible even on a long run. Only retain test identifiers."""
    started = time.monotonic()
    if expected is None:
        print("+", *command, flush=True)
        status = subprocess.run(command, cwd=folder).returncode
    else:
        print(f"Running {len(expected)} tests in {phase}", flush=True)
        actual = []
        with subprocess.Popen(command, cwd=folder, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, errors="replace") as process:
            for line in process.stdout:
                print(line, end="")
                if "Test Case " in line:
                    actual.extend(finished_cases(line))
            status = process.wait()
        # A valid XCTest process can run zero cases after a bad filter.
        if sorted(actual) != sorted(expected):
            print(f"{phase}: missing {sorted(set(expected) - set(actual))}, "
                  f"extra {sorted(set(actual) - set(expected))}, "
                  f"duplicates {len(actual) - len(set(actual))}", file=sys.stderr, flush=True)
            status = 1
    print(f"{phase} took {time.monotonic() - started:.2f}s", flush=True)
    return status == 0


def suite(folder, products, all_products, jobs):
    if not products:
        return True
    everything = products == all_products
    if folder == ROOT / CORE:
        # Portable SwiftPM tests have no application home or loaded plug-ins.
        passed = True
        for target in [None] if everything else sorted(products):
            only = ["--test-product", target] if target else []
            passed &= run(["swift", "test", *jobs, *only], folder, target or "SearchCore")
        return passed

    selected = [None] if everything else sorted(products)
    for target in selected:
        flags = ["--product", target] if target else ["--build-tests"]
        if not run(["swift", "build", *jobs, *flags], folder, f"Build {target or 'all tests'}"):
            return False

    started = time.monotonic()
    directory = Path(subprocess.check_output(["swift", "build", "--show-bin-path"], cwd=folder, text=True).strip())
    inventory = []
    for target in selected:
        only = ["--test-product", target] if target else []
        inventory.append(subprocess.check_output(
            ["swift", "test", "list", "--skip-build", *only], cwd=folder, text=True
        ))
    groups = process_groups("\n".join(inventory), products, "SEARCH_TEST_DEVTOOLS" in os.environ)
    count = sum(len(cases) for _, cases in groups)
    print(f"Discovered {count} tests in {time.monotonic() - started:.2f}s", flush=True)
    started = time.monotonic()
    passed = True
    for index, (product, cases) in enumerate(groups):
        bundle = directory / f"{product}.xctest"
        if bundle.is_dir():
            command = ["xcrun", "xctest", "-XCTest", ",".join(cases), str(bundle)]
        else:
            # Some toolchains link one combined test bundle.
            pattern = "^(" + "|".join(map(re.escape, cases)) + ")$"
            command = ["swift", "test", "--skip-build", "--filter", pattern]
        env = dict(os.environ, SEARCH_PROBE=f"ci-{os.getpid()}-{index}")
        passed &= run(command, folder, product, cases, env)
    print(f"Execution of {len(groups)} groups took {time.monotonic() - started:.2f}s", flush=True)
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
