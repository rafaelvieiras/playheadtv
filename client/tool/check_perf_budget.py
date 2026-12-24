#!/usr/bin/env python3
"""Check a full-journey baseline against client/perf/budgets.json.

The ceilings catch regressions in the phases that matter; they are intentionally
looser than the committed snapshot so a noisy machine or a live backend does
not turn every run red. Exit code 0 means every phase in scope is within budget.

  tool/check_perf_budget.py
  tool/check_perf_budget.py --env web --baseline /tmp/run.json
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


def value_of(phase: dict, metric: str):
    if metric == "wall_ms":
        return phase.get("wall_ms")
    if metric == "jank_frames":
        return phase.get("jank_frames")
    if metric == "p95_ms":
        return (phase.get("frame_total_ms") or {}).get("p95")
    if metric == "script_ms":
        return (phase.get("browser") or {}).get("script_ms")
    if metric == "task_ms":
        return (phase.get("browser") or {}).get("task_ms")
    if metric == "cpu_percent":
        return phase.get("cpu_percent")
    if metric == "rss_peak_mb":
        mem = phase.get("memory_mb") or {}
        return mem.get("browser_rss_peak", mem.get("peak", phase.get("rss_mb")))
    if metric == "heap_peak_mb":
        return (phase.get("memory_mb") or {}).get("js_heap_peak")
    return None


def main() -> int:
    default_dir = Path(__file__).resolve().parent.parent / "perf"
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", type=Path, default=default_dir, help="directory with budgets.json and baselines")
    ap.add_argument("--env", action="append", help="environment to check (web, desktop, android-emulator); default all")
    ap.add_argument("--baseline", type=Path, help="check this baseline file instead of the one in budgets.json (needs --env)")
    args = ap.parse_args()

    budgets = json.loads((args.dir / "budgets.json").read_text())
    envs = budgets["environments"]
    selected = args.env or list(envs)
    if args.baseline and len(selected) != 1:
        ap.error("--baseline needs exactly one --env")
    failures = []
    checked = 0
    for env in selected:
        if env not in envs:
            failures.append(f"unknown environment: {env}")
            continue
        spec = envs[env]
        baseline_path = args.baseline or (args.dir / spec["baseline"])
        data = json.loads(baseline_path.read_text())
        phases = data.get("phases") or {}
        for phase_name, limits in spec["phases"].items():
            phase = phases.get(phase_name)
            if phase is None:
                failures.append(f"{env}/{phase_name}: missing from {baseline_path.name}")
                continue
            for metric, limit in limits.items():
                actual = value_of(phase, metric)
                checked += 1
                if actual is None:
                    failures.append(f"{env}/{phase_name}/{metric}: missing value (limit {limit})")
                elif actual > limit:
                    failures.append(f"{env}/{phase_name}/{metric}: {actual} > budget {limit}")
    if failures:
        print("FAIL: performance budget exceeded")
        for line in failures:
            print("  " + line)
        return 1
    print(f"OK: {checked} checks passed in {', '.join(selected)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
