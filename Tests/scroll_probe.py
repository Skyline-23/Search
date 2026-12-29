"""Check frame delivery in a tab and a separate WebKit view on local pages."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv


def measure(**params):
    return sv.cmd({"do": "scrollframes", **params})


def run(t):
    sv.setup(sidebar=True)
    sv.launch()
    tab = sv.page("tall")
    sv.sp("select", id=tab)
    url = f"{sv.BASE}/tall"
    t.ok("a bare view was staged", measure(action="bare", url=url).get("bare"))
    loaded = measure(action="load", bare=True, url=url, limit=5)
    t.ok("the bare view loaded the local page", loaded.get("url") == url and not loaded["timedOut"], loaded)
    sv.ev(tab, "window.__sf = 'page owned'; 1")
    for label, bare in [("tab", False), ("bare", True), ("tab again", False)]:
        report = measure(action="scroll", bare=bare, flings=1)
        page = report["page"]
        t.ok(f"{label} delivered display and page frames",
             report["ticks"] > 40 and page.get("rafs", 0) > 2, [report["ticks"], page])
        t.ok(f"{label} actually scrolled", page.get("travel", 0) > 0 and page.get("moves", 0) > 0, page)
    t.ok("page-owned state survived", sv.ev(tab, "window.__sf === 'page owned'"))
    t.ok("the page cannot see timing data", sv.ev(tab, "typeof window.__searchScrollFrames === 'undefined'"))


if __name__ == "__main__":
    sv.use("scroll-probe")
    checks = sv.T()
    try:
        run(checks)
    finally:
        checks.done()
        sv.finish()
    sys.exit(1 if checks.failed else 0)
