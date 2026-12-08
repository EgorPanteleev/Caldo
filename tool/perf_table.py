#!/usr/bin/env python3
"""Lays runs of tool/perf.sh side by side: each part's frames, and their
build and raster times in milliseconds, the middle and the worst tenth.

    tool/perf_table.py before.json after.json
"""

import json
import sys

runs = [json.load(open(p))["parts"] for p in sys.argv[1:]]
print(f"{'part':24}" + "".join(
    f"| {'frames':>6} {'build p50/p90':>14} {'raster p50/p90':>15} " for _ in runs))
for name in runs[0]:
    row = f"{name:24}"
    for run in runs:
        d = run.get(name)
        if not d:
            row += "| -"
            continue
        b, r = d["build"], d["raster"]
        row += (f"| {d['frames']:>6} {b['p50']:>6.1f}/{b['p90']:<7.1f}"
                f" {r['p50']:>6.1f}/{r['p90']:<8.1f}")
    print(row)
