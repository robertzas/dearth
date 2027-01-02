#!/usr/bin/env python3
"""Print the app test files belonging to shard N/M, balanced by size.

    python3 tool/shard_app_tests.py 2 16

Flutter's own --total-shards split scans every test file and leaves some
shards with most of the slow Toybox tests; on a slow CI runner those shards
exceed the job window. Assigning whole files greedily by line count keeps each
shard's work even and avoids compiling files a shard never runs.
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
APP = ROOT / "apps" / "dearth_app"
TESTS = APP / "test"


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print("usage: shard_app_tests.py N M", file=sys.stderr)
        return 2
    try:
        index, total = int(argv[1]), int(argv[2])
    except ValueError:
        print("shard arguments must be integers", file=sys.stderr)
        return 2
    if not (1 <= index <= total):
        print(f"shard index must be 1..{total}", file=sys.stderr)
        return 2
    files = sorted(TESTS.rglob("*_test.dart"))
    if not files:
        print("no app test files found", file=sys.stderr)
        return 2
    weighted = []
    for path in files:
        try:
            lines = sum(1 for _ in path.open(encoding="utf-8"))
        except OSError:
            lines = 1
        weighted.append((lines + 120, path.relative_to(APP).as_posix()))
    weighted.sort(key=lambda item: (-item[0], item[1]))
    loads = [0] * total
    buckets: list[list[str]] = [[] for _ in range(total)]
    for weight, rel in weighted:
        slot = min(range(total), key=lambda i: (loads[i], i))
        buckets[slot].append(rel)
        loads[slot] += weight
    for rel in sorted(buckets[index - 1]):
        print(rel)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
