"""Time a real, hidden Search window in a disposable profile.

Set PERF_APP to an absolute .app path. Run once per independent sample.
The argument counts loose tabs. The three spaces add six pins each.
Pass --controls for separate tab switching, scrolling and space timings.
"""
import json
import os
from pathlib import Path
import sys
import time

import perf_many_tabs as perf
import perf_tools

sv = perf.sv


def command(name, **arguments):
    reply = sv.cmd(dict(do=name, **arguments))
    if "error" in reply:
        raise RuntimeError(reply["error"])
    return reply


def metrics(reply):
    values = {key: value for key, value in reply.items() if isinstance(value, (int, float))}
    if values.get("passes") == 0:
        for key in ("busyMs", "longestMs", "over16", "over50"):
            if key in values:
                values[key] = None
    return values


def memory(pid):
    """Physical footprint is distinct from the RSS samples in perf.watch."""
    procs = perf_tools.sample(pid, 0)["procs"]
    app = next(p for p in procs if p["pid"] == pid)
    web = [p for p in procs if "WebContent" in p["name"]]
    return dict(footprintMiB=app["mb"], webFootprintMiB=round(sum(p["mb"] for p in web), 1))


def settled(pid):
    return dict(**metrics(perf.watch(1.5)), **memory(pid))


def run(loose):
    perf_tools.rsample()
    arguments = sv.probe_arguments(sidebar=True, spaces=True, **{"tabs.groups": True})
    perf.world(loose)
    now = time.time() - 978307200
    visits = []
    for i in range(2000):
        url = f"https://site{i % 30}.test/news/{i}"
        visits.append(dict(url=url, key=url, title=f"Reading {i}", count=1, last=now - 1800 * i))
    (Path(sv.SUPPORT) / "history.json").write_text(json.dumps(visits))
    launch_ms = perf.launch(arguments)
    pid = perf.app_pid()
    if not pid or str(pid) not in sv.holding():
        raise RuntimeError("Test window did not start")
    command("resize", width=1280, height=820, steps=1)
    time.sleep(3)
    if not command("probe")["sidebar"] or len(command("tabs")["tabs"]) != perf.counts(loose)[0] + 6:
        raise RuntimeError("Unexpected sidebar or restored row size")
    out = {"tabs": loose + 18, "launchMs": launch_ms, "idle": settled(pid)}
    if "--controls" in sys.argv:
        controls(out, pid)
        out["settled"] = settled(pid)
        return out
    if len(command("history")["history"]) < len(visits):
        raise RuntimeError("History fixture did not load")
    out["beforeMiB"] = perf.ps([pid])[pid][0]
    out["history"] = []
    for _ in range(5):
        reply = command("perftimed", seconds=0.75, inner=dict(do="ui", history=True))
        if "error" in reply["reply"]:
            raise RuntimeError(reply["reply"]["error"])
        if not command("probe")["history"]:
            raise RuntimeError("History did not open")
        out["history"].append(dict(**metrics(reply), rssMiB=perf.ps([pid])[pid][0]))
        command("ui", history=False)
        time.sleep(0.5)
        if command("probe")["history"]:
            raise RuntimeError("History did not close")
    out["afterMiB"] = perf.ps([pid])[pid][0]
    out["settled"] = settled(pid)
    return out


def controls(out, pid):
    def reading(reply):
        return dict(**metrics(reply), rssMiB=perf.ps([pid])[pid][0])

    count = len(command("tabs")["tabs"])
    first = int(count * 0.42)
    for key in ["first", "repeat"]:
        out[key] = [reading(command("perfselect", index=i, seconds=0.36)) for i in range(first, first + 8)]
        if not all(row["wasBuilt"] == (key == "repeat") and not row["pinned"] for row in out[key]):
            raise RuntimeError("First visits and revisits did not use the expected pages")
    out["scroll"] = [reading(command("paceframes", kind="scroll", stage=False, dy=dy, steps=40, glide=50))
                     for dy in [-14, 14, -14, 14]]
    for row in out["scroll"]:
        if row["offsetFrom"] == row["offsetTo"] or row["ticks"] < 1:
            raise RuntimeError("The sidebar did not scroll")
    out["space"] = []
    for i in [2, 1, 2, 1]:
        cpu = perf.ps([pid])[pid][1]
        reply = command("spacetime", index=i)
        if reply["space"] != f"S{i-1}":
            raise RuntimeError("Space change did not finish")
        rss, after = perf.ps([pid])[pid]
        passes = reply["passes"]
        # The run loop can stay active all the way to the deadline.
        # Report missing observations explicitly instead of treating them as zero.
        out["space"].append(dict(callMs=reply["callMs"], passes=len(passes), rssMiB=rss,
                                 cpuMs=round((after - cpu) * 1000),
                                 longestMs=max((p["ms"] for p in passes), default=None)))


if __name__ == "__main__":
    sv.use(f"resp-{os.getpid()}")
    if Path(sv.SUPPORT).exists() or sv.pids():
        raise RuntimeError("This test world is already in use")
    try:
        print(json.dumps(run(int(sys.argv[1]))))
    finally:
        sv.finish()
