"""Time a real, hidden Search window in a disposable profile.

Set PERF_APP to an absolute .app path. Run once per independent sample.
The argument counts loose tabs. The three spaces add six pins each.
Pass --controls for separate tab switching, scrolling and space timings.
"""
import json
from pathlib import Path
import sys
import time

import perf_many_tabs as perf

sv = perf.sv


def command(name, **arguments):
    reply = sv.cmd(dict(do=name, **arguments))
    if "error" in reply:
        raise RuntimeError(reply["error"])
    return reply


def metrics(reply):
    return {key: value for key, value in reply.items() if isinstance(value, (int, float))}


def run(loose):
    sv.setup(sidebar=True, spaces=True, **{"tabs.groups": True})
    perf.world(loose)
    now = time.time() - 978307200
    visits = []
    for i in range(2000):
        url = f"https://site{i % 30}.test/news/{i}"
        visits.append(dict(url=url, key=url, title=f"Reading {i}", count=1, last=now - 1800 * i))
    (Path(sv.SUPPORT) / "history.json").write_text(json.dumps(visits))
    perf.launch()
    pid = perf.app_pid()
    if not pid or str(pid) not in sv.holding():
        raise RuntimeError("Test window did not start")
    command("resize", width=1280, height=820, steps=1)
    time.sleep(3)
    out = {"tabs": loose + 18, "idle": perf.watch(1.5)}
    if "--controls" in sys.argv:
        controls(out)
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
    return out


def controls(out):
    count = len(command("tabs")["tabs"])
    first = int(count * 0.42)
    for key in ["first", "repeat"]:
        out[key] = [metrics(command("perfselect", index=i, seconds=0.36)) for i in range(first, first + 8)]
    out["scroll"] = [metrics(command("paceframes", kind="scroll", stage=False, dy=dy, steps=40, glide=50))
                     for dy in [-14, 14, -14, 14]]
    out["space"] = []
    for i in [2, 1, 2, 1]:
        reply = command("spacetime", index=i)
        out["space"].append(dict(callMs=reply["callMs"], longestMs=max(p["ms"] for p in reply["passes"])))


if __name__ == "__main__":
    sv.use("responsiveness")
    try:
        print(json.dumps(run(int(sys.argv[1]))))
    finally:
        sv.finish()
