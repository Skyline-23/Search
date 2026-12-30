#!/usr/bin/env python3
"""Run the complete suite, or choose individual SwiftPM test products for local work."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from threading import Lock

sys.dont_write_bytecode = True
from swift_suites import duplicate_plugin_class, CORE, ROOT, TestPlan, changed_files, process_groups, reported_cases
from compare_swift_runs import inputs
from swift_workers import batches, execute, worker_limit


def prepare(folder, products, all_products, jobs, report):
    if not products:
        return []
    selected = [None] if products == all_products else sorted(products)
    started = time.monotonic()
    for target in selected:
        flags = ["--product", target] if target else ["--build-tests"]
        subprocess.run(["swift", "build", *jobs, *flags], cwd=folder, check=True)
    build = time.monotonic() - started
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
    discovery = time.monotonic() - started
    report["core" if folder == ROOT / CORE else "app"] = {"build": build, "discovery": discovery, "cases": count}
    print(f"{folder.name} built in {build:.2f}s and discovered {count} tests in {discovery:.2f}s", flush=True)
    return list(batches(folder, directory, groups, core=folder == ROOT / CORE))


# TextIOWrapper cannot safely combine writes from concurrent worker threads.
output = Lock()


def run(batch):
    """Stream the run and keep only the completed test identifiers and outcomes."""
    if batch.bundle.is_dir():
        command = ["xcrun", "xctest", "-XCTest", ",".join(batch.cases), str(batch.bundle)]
    else:
        # Some toolchains link one combined test bundle.
        pattern = "^(" + "|".join(map(re.escape, batch.cases)) + ")$"
        command = ["swift", "test", "--skip-build", "--filter", pattern]
    with output:
        print(f"Running {len(batch.cases)} tests in {batch.product} ({batch.lane})", flush=True)
    results = []
    collisions = set()
    started = time.monotonic()
    env = dict(os.environ, SEARCH_PROBE=f"ci-{os.getpid()}-{time.monotonic_ns()}")
    with subprocess.Popen(command, cwd=batch.folder, env=env, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, errors="replace") as process:
        for line in process.stdout:
            with output:
                print(line, end="")
            if "is implemented in both" in line:
                if name := duplicate_plugin_class(line):
                    collisions.add(name)
            if "Test Case " in line:
                results.extend(reported_cases(line))
        status = process.wait()
    seconds = time.monotonic() - started
    if collisions:
        print(f"{batch.product} and a loaded plugin both registered {sorted(collisions)}", file=sys.stderr, flush=True)
        status = 1
    actual = [name for name, _ in results]
    if sorted(actual) != sorted(batch.cases):
        print(f"{batch.product}: missing {sorted(set(batch.cases) - set(actual))}, "
              f"extra {sorted(set(actual) - set(batch.cases))}, "
              f"duplicates {len(actual) - len(set(actual))}", file=sys.stderr, flush=True)
        status = 1
    with output:
        print(f"{batch.product} took {seconds:.2f}s", flush=True)
    return {"product": batch.product, "lane": batch.lane, "pid": process.pid, "start": started,
            "duration": seconds, "exit": status, "cases": dict(results)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--changed", metavar="BASE", nargs="?", const="HEAD",
                       help="include staged, unstaged and untracked changes since BASE (default HEAD)")
    group.add_argument("--paths", nargs="+", type=Path, help="repository-relative paths to check")
    group.add_argument("--suite", nargs="+", help="test products to run")
    parser.add_argument("--plan", action="store_true", help="print the products without running tests")
    parser.add_argument("--jobs", type=int, help="Swift build jobs")
    parser.add_argument("--workers", type=int, help="upper bound on concurrent test processes (1 for serial)")
    parser.add_argument("--report", type=Path, help="write per-case outcomes and phase durations as JSON")
    args = parser.parse_args()
    if args.workers is not None and args.workers < 1:
        parser.error("--workers must be positive")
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
    report = {"inputs": inputs()} if args.report else {}
    try:
        work = prepare(ROOT / CORE, selected & plan.pure, plan.pure, jobs, report)
        work += prepare(ROOT, selected - plan.pure, set(plan.targets), jobs, report)
    except subprocess.CalledProcessError as error:
        return error.returncode or 1

    limit = worker_limit(args.workers)
    print(f"Scheduling {len(work)} processes with up to {limit} workers", flush=True)
    started = time.monotonic()
    results = list(execute(work, limit, run))
    elapsed = time.monotonic() - started
    print(f"Test execution took {elapsed:.2f}s", flush=True)
    if args.report:
        if report["inputs"] != inputs():
            parser.error("Inputs changed during the run. Repeat before comparing reports.")
        report.update(workers=limit, elapsed=elapsed, runs=results)
        args.report.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    return int(any(result["exit"] or "failed" in result["cases"].values() for result in results))


if __name__ == "__main__":
    sys.exit(main())
