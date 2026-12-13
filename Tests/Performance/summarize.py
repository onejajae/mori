"""Summarize Bench CSV files without pooling redraws and steady menu ticks."""
import csv
import statistics
import sys
from collections import defaultdict

rows = defaultdict(list)
for path in sys.argv[1:]:
    with open(path, newline="") as f:
        for r in csv.DictReader(f):
            rows[r["test"], r["backend"], int(r["skip_missing"])].append(r)


def median(group, key):
    return statistics.median(float(x[key]) for x in group)


def number(x):
    return f"{x:.6f}" if x is not None else ""


out = csv.writer(sys.stdout)
out.writerow(["test", "variant", "filter_missing", "blocks", "iterations", "median_wall_us",
              "median_cpu_us", "median_instructions", "median_energy_uj",
              "cpu_pct_of_core", "process_mw", "median_footprint_mib"])
for test in ("replay", "cores", "poll", "read", "steady", "redraw"):
    for mode in ("current", "swift", "c", "cpp", "rust"):
        for skip in (0, 1):
            group = rows.get((test, mode, skip))
            if not group:
                continue
            # Energy counters have insufficient resolution for nanosecond microbenchmarks.
            energy = None if test in ("replay", "cores", "read") else median(group, "energy_uj")
            cpu_pct = mw = memory = None
            if test in ("steady", "redraw"):
                elapsed = sum(float(r["wall_us"]) for r in group)
                cpu_pct = 100 * sum(float(r["cpu_us"]) for r in group) / elapsed
                mw = 1000 * sum(float(r["energy_uj"]) for r in group) / elapsed
                memory = median(group, "footprint_mib")
            out.writerow([test, mode, skip, len(group), sum(int(r["iterations"]) for r in group),
                          *[number(median(group, k)) for k in ("wall_us", "cpu_us", "instructions")],
                          *map(number, (energy, cpu_pct, mw, memory))])
