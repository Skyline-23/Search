"""Exercise profile discovery and preview counts on bookmark-only fixtures.

Set PERF_APP to an absolute path to an isolated local Search build. Use
--round 1 through 6 in order and alternate which build goes first.
"""

import argparse
import hashlib
from itertools import permutations
import json
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tests"))
import perf_tools
import split_view as sv


def make_profiles(root, total):
    for i in range(total):
        folder = root / f"Profile {i}"
        folder.mkdir(parents=True)
        record = {
            "type": "url",
            "name": f"Item {i}",
            "url": f"https://site-{i}.example/"
        }
        bar = {"type": "folder", "name": "Bar", "children": [record]}
        file = folder / "Bookmarks"
        file.write_text(json.dumps({"roots": {"bookmark_bar": bar}}))
        os.utime(file, (1000 + i, 1000 + i))


def validate(response, count, explicit):
    if response.get("keyAsked") != 0 or response.get("keyAskedEver") != 0:
        raise RuntimeError("Import preview asked for a key")
    sources = response["browsers"]
    if len(sources) != 1 or sources[0]["name"] != "Chrome":
        raise RuntimeError("Unexpected source in the probe")
    selected = sources[0]
    profiles = [p["id"] for p in selected["profiles"]]
    if profiles != [f"Profile {i}" for i in range(count)]:
        raise RuntimeError("Wrong profile list or order")
    if selected["default"] != f"Profile {0 if explicit else count - 1}":
        raise RuntimeError("Wrong profile selected")
    for key, n in (("counts", 1), ("all", count)):
        expected = {"bookmarks": n, "places": 0, "passwords": 0, "extensions": []}
        if selected[key] != expected:
            raise RuntimeError(f"Unexpected {key} in synthetic fixture: {selected[key]}")
    if type(response["safari"]) is not bool:
        raise RuntimeError("Missing Safari export flag")
    # The fixture on the fork deliberately cannot see /Applications.
    # Keep the raw digest and account for the export hint independently.
    def digest(payload):
        contents = json.dumps(payload, sort_keys=True, separators=(",", ":")).encode()
        return hashlib.sha256(contents).hexdigest()

    return digest(response), digest(dict(response, safari=False))


def footprint(pid):
    entries = perf_tools.sample(pid, 0)["procs"]
    return next(row["mb"] for row in entries if row["pid"] == pid)


def run(group, pilot):
    perf_tools.rsample()
    sv.launch(measure=True, env={"SEARCH_PERF": "1"}, arguments=sv.probe_arguments())
    owners = sv.pids()
    if len(owners) != 1 or str(owners[0]) not in sv.holding():
        raise RuntimeError("Expected one isolated app process")
    pid = int(owners[0])
    support = Path(sv.SUPPORT)
    if support.is_symlink() or not support.is_dir() or sv.W not in support.name:
        raise RuntimeError("Expected a separate test directory")
    parent = support / "Import" / "Google"
    parent.mkdir(parents=True)
    root = parent / "Chrome"
    results = []
    for n in ([100] if pilot else list(permutations([1, 20, 100]))[group - 1]):
        make_profiles(root, n)
        settings = root / "Local State"
        for explicit in ([False, True] if group % 2 else [True, False]):
            if explicit:
                settings.write_text(json.dumps({"profile": {"last_used": "Profile 0"}}))
            elif settings.exists():
                settings.unlink()
            for i in range(1 if pilot else 4):
                before = footprint(pid)
                request = {"do": "import-preview"}
                timed = sv.cmd({"do": "perftimed", "seconds": 1.8 if pilot else 0.8, "inner": request})
                after = footprint(pid)
                response = timed.pop("reply")
                if not timed["callMs"] or not timed["passes"]:
                    raise RuntimeError("Incomplete timing sample")
                digest, without_hint = validate(response, n, explicit)
                results.append(dict(profiles=n, explicit=explicit, iteration=i,
                                    beforeMiB=before, afterMiB=after, response=digest,
                                    noHint=without_hint, safariHint=response["safari"],
                                    selected=response["browsers"][0]["default"],
                                    bookmarks=response["browsers"][0]["all"]["bookmarks"],
                                    keyRequests=response["keyAskedEver"], **timed))
        root.rename(support / f"finished-{n}")
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--round", required=True, type=int, choices=range(1, 7))
    parser.add_argument("--pilot", action="store_true")
    args = parser.parse_args()
    bundle = Path(os.environ["PERF_APP"])
    if not bundle.is_absolute() or not (bundle / "Contents/MacOS/Search").is_file():
        raise SystemExit("Expected a local build in PERF_APP")
    sv.APP = str(bundle)
    if sv.running():
        raise SystemExit("The chosen build is in use")
    sv.fresh_world("catalog")
    try:
        print(json.dumps(run(args.round, args.pilot)))
    finally:
        sv.finish()


if __name__ == "__main__":
    main()
