"""Measure full-page capture in one hidden Search window on an isolated page.

Use an absolute PERF_APP path to a private build. Run builds sequentially.
Samples include one cold capture, then five repeats. Busy and longest pass
cover two seconds from the request, CPU is process CPU over that interval.
"""
import hashlib
import json
import os
from pathlib import Path
import tempfile
import time
import uuid

import perf_tools
import split_view as sv


def footprint(pid):
    app = next(p for p in perf_tools.sample(pid, 0)["procs"] if p["pid"] == pid)
    return app["mb"]


def run():
    perf_tools.rsample()
    sv.launch(measure=True, env={"SEARCH_PERF": "1"}, arguments=sv.probe_arguments())
    owners = sv.pids()
    if len(owners) != 1:
        raise RuntimeError("Expected one isolated test process")
    pid = int(owners[0])
    if str(pid) not in sv.holding():
        raise RuntimeError("No isolated process owns the test socket")
    sv.cmd({"do": "resize", "width": 1280, "height": 820, "steps": 1})
    tab = sv.page("tall")
    sv.cmd({"do": "ui", "captures": True})
    sv.ev(tab, "window.scrollTo(0, 1500); 1")
    time.sleep(1.5)
    samples = []
    with tempfile.TemporaryDirectory(prefix="search-capture-") as root:
        for i in range(6):
            path = Path(root) / f"capture-{i}.png"
            before = footprint(pid)
            inner = {"do": "snap", "id": tab, "mode": "page", "path": str(path)}
            timed = sv.cmd({"do": "perftimed", "seconds": 2.0, "inner": inner})
            after = footprint(pid)
            reply = timed.pop("reply")
            if (not timed["passes"] or not timed["callMs"] or not path.exists()
                    or reply.get("points", [0, 0])[1] < 5000 or reply.get("cropped", True)):
                raise RuntimeError(f"Incomplete capture or timing sample: {reply}, {timed}")
            samples.append(dict(timed, pixels=[reply["width"], reply["height"]],
                                beforeMiB=before, afterMiB=after, pngBytes=path.stat().st_size,
                                pngDigest=hashlib.sha256(path.read_bytes()).hexdigest()))
    if len({(tuple(s["pixels"]), s["pngDigest"]) for s in samples}) != 1:
        raise RuntimeError("PNG size or content changed between captures")
    return samples


if __name__ == "__main__":
    path = Path(os.environ["PERF_APP"])
    if not path.is_absolute() or not (path / "Contents/MacOS/Search").is_file():
        raise SystemExit("PERF_APP must be the absolute path to a test build")
    sv.APP = str(path)
    sv.use("cap" + uuid.uuid4().hex[:10])
    if sv.running() or Path(sv.SUPPORT).exists():
        raise SystemExit("The test app or profile is already in use")
    try:
        print(json.dumps(run()))
    finally:
        sv.finish()
