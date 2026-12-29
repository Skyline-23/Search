"""Check that a serial and a parallel run covered the same inputs and outcomes."""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path

from swift_suites import ROOT, CORE


def inputs(root=ROOT):
    """Also works for source archives and uncommitted work."""
    paths = [Path("Package.swift"), CORE / "Package.swift"]
    for directory in [Path("Sources"), Path("Tests"), CORE / "Sources", CORE / "Tests"]:
        paths.extend(path.relative_to(root) for path in (root / directory).rglob("*")
                     if path.is_file() and "__pycache__" not in path.parts and not path.name.startswith("."))
    digest = sha256()
    for path in sorted(paths):
        digest.update(bytes(path) + b"\0" + sha256((root / path).read_bytes()).digest())
    return digest.hexdigest()


def outcomes(report):
    """Validate the process schedule independently of the scheduler."""
    cases = {}
    active = []
    peak = 0
    for run in sorted(report["runs"], key=lambda r: r["start"]):
        if run["exit"]:
            raise ValueError(f'{run["product"]} exited with {run["exit"]}')
        active = [r for r in active if r["start"] + r["duration"] > run["start"]]
        lanes = {r["lane"] for r in active}
        if active and ("alone" in lanes or run["lane"] == "alone" or run["lane"] == "ui" and "ui" in lanes):
            raise ValueError(f'Unexpected concurrent use of {run["lane"]} by {run["product"]}')
        active.append(run)
        peak = max(peak, len(active))
        if len({r["pid"] for r in active}) != len(active) or peak > report["workers"]:
            raise ValueError("Invalid worker count or reused active process")
        for name, result in run["cases"].items():
            if name in cases:
                raise ValueError(f"Repeated test {name}")
            if result not in ("passed", "failed", "skipped"):
                raise ValueError(f"Unexpected outcome for {name}")
            cases[name] = result
    expected = sum(report[group]["cases"] for group in ("core", "app") if group in report)
    if not cases or len(cases) != expected:
        raise ValueError(f"Expected {expected} tests, found {len(cases)}")
    return cases, peak


def compare(serial, parallel):
    if not serial.get("inputs") or serial["inputs"] != parallel.get("inputs"):
        raise ValueError("Reports must use the same source and test files")
    before, first_peak = outcomes(serial)
    after, second_peak = outcomes(parallel)
    if first_peak != 1 or second_peak < 2:
        raise ValueError("Expected one serial run and an overlapping parallel run")
    changes = sorted(name for name in before.keys() | after.keys() if before.get(name) != after.get(name))
    if changes:
        raise ValueError("\n".join(f"{name} {before.get(name)} -> {after.get(name)}" for name in changes))
    return Counter(after.values()), second_peak


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("serial", type=Path)
    parser.add_argument("parallel", type=Path)
    args = parser.parse_args()
    serial, parallel = (json.loads(path.read_text()) for path in (args.serial, args.parallel))
    try:
        counts, peak = compare(serial, parallel)
    except ValueError as error:
        parser.error(str(error))
    print(f"{sum(counts.values())} matching tests, {counts['passed']} passed, {counts['skipped']} skipped, "
          f"{counts['failed']} failed, {peak} simultaneous workers")
    for report in (serial, parallel):
        phases = [report[group] for group in ("core", "app") if group in report]
        print(f"{report['workers']} workers, build {sum(p['build'] for p in phases):.2f}s, "
              f"discovery {sum(p['discovery'] for p in phases):.2f}s, execution {report['elapsed']:.2f}s")
    return int(bool(counts["failed"]))


if __name__ == "__main__":
    raise SystemExit(main())
