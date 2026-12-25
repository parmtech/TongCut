#!/usr/bin/env python3
"""Self-tests for smoke_checklist.py. Run: python3 test_smoke_checklist.py
Exact tally printed; exit 1 on any failure. No device is involved:
these tests prove the harness mechanics only."""
import copy, json, os, subprocess, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import smoke_checklist as sc

passed = failed = 0
def check(name, cond):
    global passed, failed
    if cond: passed += 1
    else: failed += 1; print(f"FAIL: {name}")

def raises(fn):
    try: fn(); return False
    except ValueError: return True

rec = sc.new_record("macos", "MacBook Air M2", "macOS 15.0",
                    "0.2.0+1", "be186918", "Tester")
check("10 checklist items", len(sc.IDS) == 10)
check("all start NOT RUN", sc.tally(rec)["not-run"] == 10)
check("fresh record does not validate", len(sc.validate(rec)) == 10)
check("bad platform rejected", raises(
    lambda: sc.new_record("web", "x", "y", "1", "abc", "t")))
check("anonymous run rejected", raises(
    lambda: sc.new_record("macos", "x", "y", "1", "abc", " ")))
check("pass without evidence rejected", raises(
    lambda: sc.set_item(rec, "install_launch", "pass", "")))
check("blocked without reason rejected", raises(
    lambda: sc.set_item(rec, "install_launch", "blocked", "  ")))
check("unknown item rejected", raises(
    lambda: sc.set_item(rec, "nope", "pass", "evidence")))
check("bad result rejected", raises(
    lambda: sc.set_item(rec, "install_launch", "ok", "evidence")))

full = copy.deepcopy(rec)
for i in sc.IDS:
    sc.set_item(full, i, "pass", f"observed {i}")
check("all-pass evidenced record validates", sc.validate(full) == [])
check("all-pass tally", sc.tally(full) == {
    "pass": 10, "fail": 0, "blocked": 0, "not-run": 0})
check("summary says PASS", "| PASS |" in sc.summary_row(full))

mixed = copy.deepcopy(full)
sc.set_item(mixed, "export_1080p", "fail", "export error: no encoder")
sc.set_item(mixed, "beauty_slider", "blocked", "no landmark model in build")
check("evidenced fail/blocked still validates (complete, not pass)",
      sc.validate(mixed) == [])
check("mixed summary is FAIL/BLOCKED",
      "FAIL/BLOCKED" in sc.summary_row(mixed))
check("incomplete summary flagged",
      "INCOMPLETE" in sc.summary_row(rec))

tampered = copy.deepcopy(full)
tampered["items"]["install_launch"] = {"result": "pass", "evidence": ""}
check("hand-edited unevidenced pass caught",
      any("without evidence" in p for p in sc.validate(tampered)))
tampered2 = copy.deepcopy(full); del tampered2["items"]["large_text"]
check("deleted item caught",
      any("missing item" in p for p in sc.validate(tampered2)))

# CLI end-to-end in a temp dir (init -> set -> validate exit codes).
here = os.path.dirname(os.path.abspath(__file__))
with tempfile.TemporaryDirectory() as d:
    path = os.path.join(d, "record.json")
    def run(*a):
        return subprocess.run([sys.executable,
                               os.path.join(here, "smoke_checklist.py"), *a],
                              capture_output=True, text=True)
    r = run("init", "--platform", "android", "--device", "Pixel 8",
            "--os", "Android 15", "--build", "0.2.0+1",
            "--commit", "be186918", "--tester", "Tester", "--out", path)
    check("CLI init exit 0", r.returncode == 0 and os.path.exists(path))
    check("CLI validate incomplete exit 1",
          run("validate", path).returncode == 1)
    check("CLI set pass w/o evidence exit 2",
          run("set", path, "install_launch", "pass").returncode == 2)
    for i in sc.IDS:
        run("set", path, i, "pass", "--evidence", f"saw {i}")
    check("CLI validate complete exit 0",
          run("validate", path).returncode == 0)
    out = run("summary", path).stdout
    check("CLI summary row", "10 pass / 0 fail" in out and "| PASS |" in out)
    check("record JSON round-trips",
          json.load(open(path))["platform"] == "android")

print(f"smoke_checklist self-tests: passed={passed} failed={failed}")
sys.exit(1 if failed else 0)
