#!/usr/bin/env python3
"""TongCut device smoke checklist automation (stdlib only).

Records one real-device smoke run as JSON so docs/DEVICE_MATRIX.md
can be filled from evidence. Rules enforced here, not by memory:
- every checklist line starts NOT RUN;
- PASS/FAIL require non-empty evidence text;
- BLOCKED requires a reason;
- validate() fails while any line is NOT RUN or evidence is missing,
  so an incomplete run can never be summarized as a pass.

Usage:
  smoke_checklist.py init --platform macos --device "MacBook Air M2" \
      --os "macOS 15.x" --build "0.2.0+1" --commit be186918 \
      --tester "Ramanpreet" --out record.json
  smoke_checklist.py set record.json install_launch pass \
      --evidence "launched offline, home screen shown, screenshot IMG_1"
  smoke_checklist.py show record.json
  smoke_checklist.py validate record.json        # exit 1 if incomplete
  smoke_checklist.py summary record.json          # markdown matrix row
"""
import argparse, json, sys
from datetime import date

PLATFORMS = ["android", "ios", "ipad", "windows", "macos", "linux"]
RESULTS = ["pass", "fail", "blocked", "not-run"]

# id, title, what to do / what evidence counts. Keep ids stable:
# records in the wild reference them.
CHECKLIST = [
    ("install_launch", "Install + offline launch",
     "Install the recorded build, enable aeroplane mode / disconnect, "
     "launch to home screen, create a project. Evidence: build+commit, "
     "screenshot or exact error text."),
    ("synthetic_media_import", "Import synthetic media",
     "Import tools/device_smoke synthetic clip/photo/audio (or own "
     "sample). Evidence: file names + timeline shows clips with "
     "correct duration; rejection of a bad file noted if tried."),
    ("edit_timeline", "Edit: split/trim/reorder/undo",
     "Split at playhead, trim, reorder, undo/redo each once. "
     "Evidence: before/after clip count+order or screen recording."),
    ("preview_filter_text", "Preview with filter + text",
     "Apply a filter preset and a text layer; play preview. "
     "Evidence: preview visibly filtered, jank/thermal noted, "
     "fps only if actually measured."),
    ("beauty_slider", "Beauty slider (if build includes it)",
     "Move one beauty strength slider, before/after compare. "
     "Evidence: visible change or honest 'no face/model' state; "
     "never claim real-time without a measured fps."),
    ("export_1080p", "Export 1080p + play back",
     "Export 1080p, play the file in the platform player, check "
     "audio sync and duration. Evidence: exported file name, "
     "ffprobe/player duration+resolution, sync verdict."),
    ("autosave_recovery", "Kill + relaunch recovery",
     "Force-quit/kill mid-edit, relaunch. Evidence: project/"
     "autosave state after relaunch vs before, exact loss if any."),
    ("screen_reader", "Screen-reader traversal",
     "Full pass per docs/SCREEN_READER_TRAVERSAL.md for this "
     "platform's reader. Evidence: reader+version, controls "
     "reached/unreachable list, verbatim wrong labels."),
    ("large_text", "Large text / display zoom",
     "Largest system text size (or 200% zoom desktop): home + "
     "editor usable, no clipped critical controls. Evidence: "
     "setting value + screenshot or clipped-control list."),
    ("record_complete", "Record filed",
     "Device model, OS, build, commit, date, tester recorded and "
     "issues filed for every fail/blocked line. Evidence: issue "
     "numbers/URLs or 'none needed'."),
]
IDS = [c[0] for c in CHECKLIST]


def new_record(platform, device, os_version, build, commit, tester):
    if platform not in PLATFORMS:
        raise ValueError(f"platform must be one of {PLATFORMS}")
    for name, val in [("device", device), ("os", os_version),
                      ("build", build), ("commit", commit),
                      ("tester", tester)]:
        if not val or not str(val).strip():
            raise ValueError(f"--{name} is required (no anonymous runs)")
    return {
        "schema": 1, "platform": platform, "device": device,
        "os": os_version, "build": build, "commit": commit,
        "tester": tester, "date": date.today().isoformat(),
        "items": {i: {"result": "not-run", "evidence": ""} for i in IDS},
    }


def set_item(record, item_id, result, evidence):
    if item_id not in IDS:
        raise ValueError(f"unknown item {item_id!r}; ids: {IDS}")
    if result not in RESULTS:
        raise ValueError(f"result must be one of {RESULTS}")
    evidence = (evidence or "").strip()
    if result in ("pass", "fail", "blocked") and not evidence:
        raise ValueError(
            f"{result} requires --evidence (what you saw / why blocked); "
            "an unevidenced result is NOT RUN")
    record["items"][item_id] = {"result": result, "evidence": evidence}
    return record


def validate(record):
    """Return list of problems; empty means a complete honest record.
    Complete != all pass: fails/blocked are complete if evidenced."""
    problems = []
    for field in ("platform", "device", "os", "build", "commit",
                  "tester", "date"):
        if not str(record.get(field, "")).strip():
            problems.append(f"missing field: {field}")
    if record.get("platform") not in PLATFORMS:
        problems.append(f"bad platform: {record.get('platform')!r}")
    items = record.get("items", {})
    for i in IDS:
        item = items.get(i)
        if item is None:
            problems.append(f"missing item: {i}")
            continue
        r = item.get("result")
        if r not in RESULTS:
            problems.append(f"{i}: bad result {r!r}")
        elif r == "not-run":
            problems.append(f"{i}: still NOT RUN")
        elif not str(item.get("evidence", "")).strip():
            problems.append(f"{i}: {r} without evidence")
    for extra in sorted(set(items) - set(IDS)):
        problems.append(f"unknown item in record: {extra}")
    return problems


def tally(record):
    counts = {r: 0 for r in RESULTS}
    for i in IDS:
        counts[record["items"][i]["result"]] += 1
    return counts


def summary_row(record):
    c = tally(record)
    verdict = ("PASS" if c["fail"] == 0 and c["blocked"] == 0
               and c["not-run"] == 0 else
               "INCOMPLETE (NOT RUN lines remain)" if c["not-run"]
               else "FAIL/BLOCKED — see record")
    return (f"| {record['device']} ({record['platform']}, {record['os']}) "
            f"| {record['build']} @ {record['commit']} | {record['date']} "
            f"| {record['tester']} | {c['pass']} pass / {c['fail']} fail / "
            f"{c['blocked']} blocked / {c['not-run']} NOT RUN "
            f"| {verdict} |")


def load(path):
    with open(path) as f:
        return json.load(f)


def save(record, path):
    with open(path, "w") as f:
        json.dump(record, f, indent=2, ensure_ascii=False)
        f.write("\n")


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="cmd", required=True)
    pi = sub.add_parser("init")
    for a in ("platform", "device", "os", "build", "commit", "tester", "out"):
        pi.add_argument(f"--{a}", required=True)
    ps = sub.add_parser("set")
    ps.add_argument("record"); ps.add_argument("item")
    ps.add_argument("result", choices=RESULTS)
    ps.add_argument("--evidence", default="")
    for name in ("show", "validate", "summary"):
        sub.add_parser(name).add_argument("record")
    sub.add_parser("list")
    args = p.parse_args(argv)
    try:
        if args.cmd == "list":
            for i, title, how in CHECKLIST:
                print(f"{i}\t{title}\n\t{how}")
        elif args.cmd == "init":
            rec = new_record(args.platform, args.device, args.os,
                             args.build, args.commit, args.tester)
            save(rec, args.out)
            print(f"wrote {args.out}: {len(IDS)} items, all NOT RUN")
        elif args.cmd == "set":
            rec = set_item(load(args.record), args.item, args.result,
                           args.evidence)
            save(rec, args.record)
            print(f"{args.item} = {args.result}; tally {tally(rec)}")
        elif args.cmd == "show":
            rec = load(args.record)
            print(summary_row(rec))
            for i, title, _ in CHECKLIST:
                it = rec["items"][i]
                print(f"  {it['result']:8} {i}: {it['evidence']}")
        elif args.cmd == "validate":
            problems = validate(load(args.record))
            if problems:
                print("INCOMPLETE record:")
                [print(f"  - {x}") for x in problems]
                return 1
            print("complete record (every line evidenced; "
                  "pass/fail as recorded)")
        elif args.cmd == "summary":
            rec = load(args.record)
            print(summary_row(rec))
            if validate(rec):
                print("<!-- incomplete: do not flip DEVICE_MATRIX "
                      "cells from this record -->")
    except (ValueError, FileNotFoundError, json.JSONDecodeError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
