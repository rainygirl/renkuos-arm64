#!/usr/bin/env python3
"""Boot time and memory against the builds before (Build ISO, boot-smoke).

    trend.py CURRENT.json EARLIER_DIR [--accept]

CURRENT.json is what tests/desktop-e2e.sh wrote (metrics.json): seconds
from the launcher's start to the first SSH login and to Tracker and
Deskbar running, and the memory the guest used with the desktop up.
EARLIER_DIR holds one directory per earlier build (its run id), each with
its metrics.json, newest first by run id.

Fails (exit 1) when a number is clearly worse than the median of up to the
last 7 builds: the runners' own noise (a few seconds, a few MB) is below
the margins. --accept reports the same, but passes (a change known to cost
what it costs). Writes a Markdown table for the step summary to stdout.
"""
import json
import os
import statistics
import sys

# name: (label, unit, factor, slack): worse when > median * factor + slack
LIMITS = {
    "login_seconds": ("first SSH login", "s", 1.25, 10),
    "desktop_seconds": ("Tracker and Deskbar", "s", 1.25, 10),
    "memory_used_mb": ("memory used, desktop up", "MB", 1.10, 32),
}
HISTORY = 7
NEEDED = 3


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    accept = "--accept" in sys.argv
    current = json.load(open(args[0]))
    earlier = []
    if os.path.isdir(args[1]):
        for run in sorted(os.listdir(args[1]), key=lambda r: int(r) if r.isdigit() else 0, reverse=True):
            path = os.path.join(args[1], run, "metrics.json")
            if os.path.exists(path):
                try:
                    earlier.append((run, json.load(open(path))))
                except ValueError:
                    pass
    earlier = earlier[:HISTORY]

    worse = []
    print("| | this build | median of the last %d | limit | builds before (newest first) |" % len(earlier))
    print("|---|---|---|---|---|")
    for name, (label, unit, factor, slack) in LIMITS.items():
        values = [m[name] for _, m in earlier if name in m]
        now = current.get(name)
        if len(values) < NEEDED or now is None:
            shown = "-" if now is None else f"{now} {unit}"
            print(f"| {label} | {shown} | (fewer than {NEEDED} builds) | | {', '.join(map(str, values))} |")
            continue
        median = statistics.median(values)
        limit = median * factor + slack
        mark = ""
        if now > limit:
            worse.append(f"{label}: {now} {unit}, over {limit:.0f} ({median:g} the median)")
            mark = " **worse**"
        print(f"| {label} | {now} {unit}{mark} | {median:g} {unit} | {limit:.0f} {unit} | {', '.join(map(str, values))} |")

    print()
    for line in worse:
        print(f"- {line}")
    if worse and not accept:
        print("\nWorse than the builds before. A change that is known to cost this: run again with trend_accept.")
        return 1
    if worse:
        print("\nAccepted (trend_accept).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
