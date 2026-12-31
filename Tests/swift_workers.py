"""Bound Swift test processes. Keep shared UI and timing measurements isolated."""
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from dataclasses import dataclass
import os
from pathlib import Path
import re
import subprocess

# These products use process-local fixtures. Be conservative with new suites:
# the remaining app tests share one lane for the pasteboard, focus and events.
STANDALONE = {
    "MediaKeyRoutingTests",
    "ExtensionEventsTests",
    "FolderSyncTests",
    "InspectorCommandsTests",
    "RequestPoliciesTests",
    "TransientPreferencesTests",
    "SitePermissionsTests",
    "NativeMessagingTests",
    "ExtensionRelayTests",
    "EventDeliveryTests",
    "PageRenderingTests",
    "DevToolsFullUnitTests",
}

INDEPENDENT = STANDALONE | {
    "SearchApplePasswordsTests", "SearchSignInTests",
    "SearchLibraryTests", "SearchAgentTests", "SearchTransferTests", "SearchSyncTests",
}

# These suites take key-window or event ownership even though the other
# suites in their products only need process-local fixtures.
SHARED_UI = re.compile(r"(?:FormFieldCorpus|HistoryClick|BookmarkExtensionsDoor)Tests/")


# Keep measurements clear of competing workloads. The proxy burst deliberately
# exercises a one-second admission deadline. The download and plug-in processes
# have their own lifetime and ordering requirements.
EXCLUSIVE = re.compile(r"(?:Timing|Responsiveness|SpeedBench|WakeLatency|SourceMapStall|"
                       r"ExtensionProxy|DownloadLifecycle|DevToolsFull|DevTools)Tests/")


@dataclass
class Batch:
    folder: Path
    product: str
    bundle: Path
    cases: list
    lane: str


def batches(folder, directory, groups, core=False):
    for product, cases in groups:
        bundle = directory / (product + ".xctest")
        ordinary = [case for case in cases if not EXCLUSIVE.search(case) and not SHARED_UI.search(case)]
        shared = [case for case in cases if SHARED_UI.search(case)]
        alone = [case for case in cases if EXCLUSIVE.search(case)]
        if ordinary:
            lane = "independent" if core or product in INDEPENDENT else "ui"
            yield Batch(folder, product, bundle, ordinary, lane)
        if shared:
            yield Batch(folder, product, bundle, shared, "ui")
        if alone:
            yield Batch(folder, product, bundle, alone, "alone")


def capacity(cpus, memory_bytes, free_percent, requested=None):
    # Leave two logical CPUs and a third of the memory budget for other apps,
    # and allow for WebKit children as well as the XCTest process itself.
    budget = memory_bytes * max(0, min(100, free_percent)) / 100 * 2 / 3
    return max(1, min(3, requested or 3, (cpus - 2) // 2, int(budget // (3 * 1024 ** 3))))


def worker_limit(requested):
    if requested == 1:
        return 1
    try:
        ram = int(subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.memsize"], text=True))
        status = subprocess.check_output(["/usr/bin/memory_pressure", "-Q"], text=True)
        free = re.search(r"([0-9]+)%", status)
        if free:
            return capacity(os.cpu_count() or 1, ram, int(free[1]), requested)
    except (OSError, ValueError, subprocess.CalledProcessError):
        pass
    return 1


def execute(work, limit, run):
    """Only one UI job at a time. Drain all work before measuring anything."""
    normal = [batch for batch in work if batch.lane != "alone"]
    # Keep the single UI lane busy. Starting both long browser products
    # first would leave just one worker for all the standalone Mac tests.
    # Start the long non-UI product as soon as those tests are dispatched.
    def order(batch):
        if batch.folder.name == "SearchCore":
            return 0
        if batch.product == "SearchTabTests":
            return 1
        if batch.product in STANDALONE:
            return 2
        return 3 if batch.product == "SearchApplePasswordsTests" else 4

    normal.sort(key=order)
    pending = {}
    with ThreadPoolExecutor(max_workers=limit) as pool:
        while normal or pending:
            busy = {b.lane for b in pending.values()}
            for batch in normal[:]:
                if len(pending) == limit:
                    break
                if batch.lane == "ui" and "ui" in busy:
                    continue
                normal.remove(batch)
                pending[pool.submit(run, batch)] = batch
                busy.add(batch.lane)
            done, _ = wait(pending, return_when=FIRST_COMPLETED)
            for future in done:
                pending.pop(future)
                yield future.result()
    for batch in work:
        if batch.lane == "alone":
            yield run(batch)
