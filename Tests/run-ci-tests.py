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
from swift_suites import CORE, ROOT, TestPlan, changed_files, download_cases


def run(command, folder, env=None, journey=None):
    print("+", *command, flush=True)
    started = time.monotonic()
    if journey:
        result = subprocess.run(command, cwd=folder, env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, errors="replace")
        print(result.stdout, end="")
        # Both test drivers can exit successfully when the filter matched
        # nothing. Count a skipped case but never an empty invocation.
        name = journey.replace("/", " ")
        if f"-[{name}]" not in result.stdout or "Executed 1 test," not in result.stdout:
            print(f"Expected one XCTest result for {journey}", file=sys.stderr, flush=True)
            return False
    else:
        result = subprocess.run(command, cwd=folder, env=env)
    print(f"{time.monotonic() - started:.2f}s elapsed", flush=True)
    return result.returncode == 0


def downloads(folder):
    # Hosted Macs can retain WebKit state across journeys (#579). Keep
    # every discovered case in a fresh process even in a focused run.
    directory = subprocess.check_output(["swift", "build", "--show-bin-path"], cwd=folder, text=True)
    bundle = Path(directory.strip()) / "SearchDownloadTests.xctest"
    # Avoid reloading the unrelated suites on toolchains with per-target bundles.
    selection = ["--test-product", "SearchDownloadTests"] if bundle.is_dir() else []
    listing = subprocess.check_output(
        ["swift", "test", "list", "--skip-build", *selection], cwd=folder, text=True
    )
    cases = download_cases(listing)
    print(f"Isolating {len(cases)} WebKit download journeys", flush=True)
    passed = True
    for index, case in enumerate(cases):
        env = dict(os.environ, SEARCH_PROBE=f"ci-download-{os.getpid()}-{index}")
        command = (["xcrun", "xctest", "-XCTest", case, str(bundle)] if bundle.is_dir()
                   else ["swift", "test", "--skip-build", *selection, "--filter", f"^{re.escape(case)}$"])
        passed &= run(command, folder, env, case)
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
        isolates = folder == ROOT and target in (None, "SearchDownloadTests")
        skip = ["--skip", "DownloadLifecycleTests"] if isolates else []
        passed &= run(["swift", "test", *jobs, *selection, *skip], folder)
        if isolates:
            passed &= downloads(folder)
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
