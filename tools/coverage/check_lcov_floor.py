#!/usr/bin/env python3
"""Coverage floor gate for tongcut_core (slice 15, blueprint 9.8).

Parses an lcov file (format_coverage --lcov output), reports
per-file and total line coverage for lib/, and fails closed if
the total is below the floor in core_coverage_floor.txt (or
--floor). A missing/empty lcov, or one with no lib/ lines, is a
failure -- never a pass. The floor is a measured regression
floor, not an aspiration: see docs/PACKAGING_CI_DEPTH.md for the
measurement it came from. Raise it only with a new measurement.
"""
import argparse
import pathlib
import sys


def parse_lcov(text):
    files = {}
    current = None
    for line in text.splitlines():
        if line.startswith("SF:"):
            current = line[3:].strip()
            files.setdefault(current, [0, 0])  # hit, found
        elif line.startswith("DA:") and current is not None:
            parts = line[3:].split(",")
            if len(parts) >= 2:
                files[current][1] += 1
                if int(parts[1]) > 0:
                    files[current][0] += 1
        elif line.startswith("end_of_record"):
            current = None
    return files


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("lcov")
    parser.add_argument(
        "--floor-file",
        default=str(pathlib.Path(__file__).with_name(
            "core_coverage_floor.txt")),
    )
    parser.add_argument("--floor", type=float, default=None)
    args = parser.parse_args()

    floor = args.floor
    if floor is None:
        floor = float(pathlib.Path(args.floor_file).read_text().strip())

    lcov_path = pathlib.Path(args.lcov)
    if not lcov_path.is_file() or lcov_path.stat().st_size == 0:
        print(f"FAIL: coverage file missing/empty: {lcov_path}",
              file=sys.stderr)
        return 1
    files = parse_lcov(lcov_path.read_text())
    # Only the package's lib/ counts; test/harness lines never
    # inflate the number.
    lib_files = {
        name: counts for name, counts in files.items()
        if "/lib/" in name or name.startswith("lib/")
    }
    if not lib_files:
        print("FAIL: no lib/ coverage records in lcov", file=sys.stderr)
        return 1
    total_hit = sum(c[0] for c in lib_files.values())
    total_found = sum(c[1] for c in lib_files.values())
    if total_found == 0:
        print("FAIL: zero coverable lib/ lines recorded", file=sys.stderr)
        return 1
    for name in sorted(lib_files):
        hit, found = lib_files[name]
        pct = 100.0 * hit / found if found else 0.0
        print(f"  {pct:6.2f}%  {hit}/{found}  {name}")
    pct = 100.0 * total_hit / total_found
    print(f"tongcut_core line coverage: {pct:.2f}% "
          f"({total_hit}/{total_found} lines, floor {floor:.2f}%)")
    if pct < floor:
        print(f"FAIL: coverage {pct:.2f}% below floor {floor:.2f}%",
              file=sys.stderr)
        return 1
    print("OK: coverage at or above floor")
    return 0


if __name__ == "__main__":
    sys.exit(main())
