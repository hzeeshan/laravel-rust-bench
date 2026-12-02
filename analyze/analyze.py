#!/usr/bin/env python3
"""Summarise one run directory with the method in the official README.

    analyze/analyze.py results/runs/<run-id>

Reads samples.json.gz (k6), start-utc.txt, end-utc.txt, settings.json and the
sample-*.csv files, and writes summary.json next to them.

Method (official README, "Read the results"):
- Only phase=load points count, except dropped_iterations, which are summed
  over all points.
- 10-second windows, non-overlapping, from the recorded k6 start time. A window
  is full when it ends before the recorded end time.
- Ramp: among full windows with zero HTTP failures, the one with the most
  successful requests (http_req_failed == 0). RPS = successes / 10.
- Steady: the full window with the most successful requests (earliest on a
  tie). Percentiles from that window's http_req_duration points, failures
  included. HTTP failures over the whole run.
- Percentiles: sorted samples, linear interpolation at (n - 1) * p / 100.

Python 3.9+, standard library only.
"""
import calendar
import csv
import gzip
import json
import os
import sys
import time
from collections import defaultdict

WINDOW = 10.0
RAMPS = {"ramp": (1, 2000, 1200), "ramp500": (1, 500, 300), "ramp4k": (1, 4000, 1200)}

_epoch_cache = {}


def to_epoch(stamp):
    """RFC 3339 with up to nanoseconds and a Z or +hh:mm offset -> unix seconds."""
    stamp = stamp.strip()
    offset = 0
    if stamp.endswith("Z"):
        stamp = stamp[:-1]
    elif len(stamp) > 6 and stamp[-6] in "+-" and stamp[-3] == ":":
        sign = 1 if stamp[-6] == "+" else -1
        offset = sign * (int(stamp[-5:-3]) * 3600 + int(stamp[-2:]) * 60)
        stamp = stamp[:-6]
    whole, _, frac = stamp.partition(".")
    base = _epoch_cache.get(whole)
    if base is None:
        base = calendar.timegm(time.strptime(whole, "%Y-%m-%dT%H:%M:%S"))
        _epoch_cache[whole] = base
    return base + (float("0." + frac) if frac else 0.0) - offset


def percentile(sorted_values, p):
    n = len(sorted_values)
    if n == 0:
        return None
    pos = (n - 1) * p / 100.0
    lo = int(pos)
    hi = min(lo + 1, n - 1)
    return sorted_values[lo] + (sorted_values[hi] - sorted_values[lo]) * (pos - lo)


def pcts(values):
    s = sorted(values)
    return {"p50": percentile(s, 50), "p95": percentile(s, 95), "p99": percentile(s, 99), "n": len(s)}


def read_text(path, default=None):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return default


def parse_k6(run_dir, start):
    ok = defaultdict(int)
    fail = defaultdict(int)
    check_fail = defaultdict(int)
    drops = defaultdict(float)
    durs = defaultdict(list)
    ok_durations = []
    totals = defaultdict(float)
    status_counts = defaultdict(int)
    error_codes = defaultdict(int)
    seen = 0
    wanted = (
        ('"metric":"http_req_duration"', "dur"),
        ('"metric":"http_req_failed"', "failed"),
        ('"metric":"checks"', "checks"),
        ('"metric":"dropped_iterations"', "dropped"),
    )
    with gzip.open(os.path.join(run_dir, "samples.json.gz"), "rt") as f:
        for line in f:
            if '"type":"Point"' not in line:
                continue
            kind = None
            for needle, name in wanted:
                if needle in line:
                    kind = name
                    break
            if kind is None:
                continue
            seen += 1
            data = json.loads(line)["data"]
            tags = data.get("tags") or {}
            value = data["value"]
            w = int((to_epoch(data["time"]) - start) // WINDOW)
            if kind == "dropped":
                drops[w] += value
                totals["dropped_iterations"] += value
                continue
            if tags.get("phase") != "load":
                continue
            if kind == "failed":
                status_counts[tags.get("status", "")] += 1
                if value == 0:
                    ok[w] += 1
                    totals["ok"] += 1
                else:
                    fail[w] += 1
                    totals["failed"] += 1
                    if tags.get("error_code"):
                        error_codes[tags["error_code"]] += 1
            elif kind == "checks":
                totals["checks"] += 1
                if value == 0:
                    check_fail[w] += 1
                    totals["checks_failed"] += 1
            else:
                durs[w].append(value)
                if tags.get("expected_response") == "true":
                    ok_durations.append(value)
    if seen == 0:
        raise SystemExit("no k6 points found in samples.json.gz")
    return ok, fail, check_fail, drops, durs, ok_durations, totals, status_counts, error_codes


def window_info(w, ok, fail, check_fail, drops, durs, profile):
    info = {
        "window": w,
        "offset_s": w * WINDOW,
        "successful_rps": ok.get(w, 0) / WINDOW,
        "http_failures": fail.get(w, 0),
        "failed_checks": check_fail.get(w, 0),
        "dropped_iterations": drops.get(w, 0),
        "latency_ms": pcts(durs.get(w, [])),
    }
    if profile in RAMPS:
        start_rps, end_rps, seconds = RAMPS[profile]
        mid = (w + 0.5) * WINDOW
        info["offered_rps_at_window"] = start_rps + (end_rps - start_rps) * min(mid, seconds) / seconds
    return info


def resources(run_dir, start, end):
    """Peak and mean CPU (% of one vCPU) and memory for each sampled cgroup."""
    out = {}
    for name in sorted(os.listdir(run_dir)):
        if not (name.startswith("sample-") and name.endswith(".csv")):
            continue
        box = name[len("sample-"):-len(".csv")]
        with open(os.path.join(run_dir, name)) as f:
            rows = list(csv.DictReader(f))
        rows = [r for r in rows if r.get("t")]
        if len(rows) < 2:
            continue
        groups = sorted({k[: -len("_usage_usec")] for k in rows[0] if k.endswith("_usage_usec")})
        stats = {}
        machine = []
        series = defaultdict(list)
        for prev, cur in zip(rows, rows[1:]):
            t0, t1 = float(prev["t"]), float(cur["t"])
            if t1 < start or t0 > end or t1 <= t0:
                continue
            dt = t1 - t0
            dtot = int(cur["cpu_total"]) - int(prev["cpu_total"])
            didle = int(cur["cpu_idle"]) - int(prev["cpu_idle"])
            if dtot > 0:
                machine.append(100.0 * (dtot - didle) / dtot)
            if cur["mem_available_kb"]:
                series["_mem_available_mib"].append(int(cur["mem_available_kb"]) / 1024.0)
            for g in groups:
                u0, u1 = prev[g + "_usage_usec"], cur[g + "_usage_usec"]
                if u0 and u1:
                    series[g + "_cpu"].append(100.0 * (int(u1) - int(u0)) / (dt * 1e6))
                if cur[g + "_mem_bytes"]:
                    series[g + "_mem"].append(int(cur[g + "_mem_bytes"]) / 1048576.0)
                if cur[g + "_anon_bytes"]:
                    series[g + "_anon"].append(int(cur[g + "_anon_bytes"]) / 1048576.0)
        for g in groups:
            cpu = series.get(g + "_cpu", [])
            if not cpu:
                continue
            smooth = [sum(cpu[i:i + 10]) / len(cpu[i:i + 10]) for i in range(0, len(cpu), 10)]
            stats[g] = {
                "cpu_pct_of_one_vcpu_peak_1s": round(max(cpu), 1),
                "cpu_pct_of_one_vcpu_peak_10s": round(max(smooth), 1),
                "cpu_pct_of_one_vcpu_mean": round(sum(cpu) / len(cpu), 1),
                "mem_mib_peak": round(max(series.get(g + "_mem", [0])), 1),
                "anon_mib_peak": round(max(series.get(g + "_anon", [0])), 1),
                "samples": len(cpu),
            }
        if machine:
            stats["_machine"] = {
                "cpu_pct_of_all_vcpus_peak_1s": round(max(machine), 1),
                "cpu_pct_of_all_vcpus_mean": round(sum(machine) / len(machine), 1),
                "mem_available_mib_min": round(min(series.get("_mem_available_mib", [0])), 1),
            }
        out[box] = stats
    return out


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    run_dir = sys.argv[1].rstrip("/")
    start = to_epoch(read_text(os.path.join(run_dir, "start-utc.txt")))
    end = to_epoch(read_text(os.path.join(run_dir, "end-utc.txt")))
    profile = read_text(os.path.join(run_dir, "profile.txt"), "")
    settings = json.loads(read_text(os.path.join(run_dir, "settings.json"), "{}") or "{}")

    ok, fail, check_fail, drops, durs, ok_durations, totals, statuses, codes = parse_k6(run_dir, start)
    windows = sorted(set(ok) | set(fail))
    full = [w for w in windows if w >= 0 and start + (w + 1) * WINDOW <= end]

    def best(candidates):
        # most successes, earliest on a tie
        return min(candidates, key=lambda w: (-ok.get(w, 0), w)) if candidates else None

    summary = {
        "run": os.path.basename(run_dir),
        "profile": profile,
        "settings": settings,
        "start_utc": read_text(os.path.join(run_dir, "start-utc.txt")),
        "end_utc": read_text(os.path.join(run_dir, "end-utc.txt")),
        "k6_exit_code": read_text(os.path.join(run_dir, "exit-code.txt")),
        "app_restarts": read_text(os.path.join(run_dir, "restarts.txt")),
        # One kill logs several lines; count the "Killed process" line only
        "oom_kills": len([l for l in (read_text(os.path.join(run_dir, "kernel-oom.txt"), "") or "").splitlines()
                          if "Killed process" in l]),
        "oom_killed": [l.split("Killed process", 1)[1].split(",")[0].strip()
                       for l in (read_text(os.path.join(run_dir, "kernel-oom.txt"), "") or "").splitlines()
                       if "Killed process" in l],
        "full_windows": len(full),
        "totals": {
            "successful_requests": int(totals["ok"]),
            "http_failures": int(totals["failed"]),
            "http_5xx": sum(c for s, c in statuses.items() if s.startswith("5")),
            "timeouts_1050": codes.get("1050", 0),
            "error_codes": dict(codes),
            "status_counts": dict(statuses),
            "checks": int(totals["checks"]),
            "failed_checks": int(totals["checks_failed"]),
            "dropped_iterations": int(totals["dropped_iterations"]),
        },
        "latency_ms_successful_whole_run": pcts(ok_durations),
    }

    if profile in RAMPS:
        clean = [w for w in full if fail.get(w, 0) == 0 and ok.get(w, 0) > 0]
        w = best(clean)
        summary["ramp_best_window"] = window_info(w, ok, fail, check_fail, drops, durs, profile) if w is not None else None
        first_fail = next((x for x in full if fail.get(x, 0) > 0), None)
        summary["ramp_first_failing_window"] = (
            window_info(first_fail, ok, fail, check_fail, drops, durs, profile) if first_fail is not None else None)
        headline = summary["ramp_best_window"]
    else:
        w = best(full)
        summary["steady_best_window"] = window_info(w, ok, fail, check_fail, drops, durs, profile) if w is not None else None
        seconds = max(end - start, 1e-9)
        summary["mean_successful_rps"] = totals["ok"] / seconds
        headline = summary["steady_best_window"]

    summary["resources"] = resources(run_dir, start, end)

    with open(os.path.join(run_dir, "summary.json"), "w") as f:
        json.dump(summary, f, indent=2)

    app = summary["resources"].get("target", {}).get("app", {})
    if headline:
        lat = headline["latency_ms"]
        print("%s: %.1f RPS (window at %ds), p50 %s ms, p95 %s ms, p99 %s ms, failures %d, app CPU peak %s%%, app memory peak %s MiB" % (
            summary["run"], headline["successful_rps"], headline["offset_s"],
            _r(lat["p50"]), _r(lat["p95"]), _r(lat["p99"]), summary["totals"]["http_failures"],
            app.get("cpu_pct_of_one_vcpu_peak_10s"), app.get("mem_mib_peak")))
    else:
        print("%s: no window qualified (failures from the start?)" % summary["run"])


def _r(v):
    return "-" if v is None else "%.1f" % v


if __name__ == "__main__":
    main()
