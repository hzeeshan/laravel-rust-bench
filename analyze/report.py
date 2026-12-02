#!/usr/bin/env python3
"""One table across all runs: results/report.md and stdout.

    analyze/report.py results/runs

Runs with the same box, variant, profile and label (minus a trailing -rN
round number) form a group; a group with several runs reports the median.

"Requests per euro" = the sustained RPS held for a 30-day month, divided by the
monthly price of the compute it ran on:
- app box: a quarter of a ccx23 (one dedicated vCPU, the app's share)
- vps box: the whole cx23 plus its IPv4 (nginx, app and MySQL all on it)
"""
import json
import os
import re
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
MONTH_SECONDS = 30 * 24 * 3600


def config_prices():
    prices = {}
    with open(os.path.join(HERE, "..", "config.sh")) as f:
        for line in f:
            m = re.match(r"PRICE_MONTH_(\w+)=([0-9.]+)", line)
            if m:
                prices[m.group(1)] = float(m.group(2))
    return prices


def basis_eur(role, prices):
    if role == "app":
        return prices["ccx23"] / 4
    if role == "vps":
        return prices["cx23"] + prices["IPV4"]
    return None


def med(values):
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else None


def fmt(v, digits=0):
    if v is None:
        return "-"
    return ("{:,.%df}" % digits).format(v)


def main():
    runs_dir = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "results", "runs")
    prices = config_prices()
    groups = {}
    for run in sorted(os.listdir(runs_dir)):
        path = os.path.join(runs_dir, run, "summary.json")
        if not os.path.exists(path):
            continue
        with open(path) as f:
            s = json.load(f)
        # <stamp>-<role>-<variant>-<profile>[-label]
        parts = run.split("-", 4)
        role, variant, profile = parts[1], parts[2], parts[3]
        label = re.sub(r"-?r\d+$", "", parts[4]) if len(parts) > 4 else ""
        groups.setdefault((role, variant, profile, label), []).append(s)

    lines = ["| box | variant | profile | label | runs | RPS | p50 ms | p95 ms | p99 ms | failures | app CPU peak % | app MiB peak | requests per EUR |",
             "|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
    for (role, variant, profile, label), runs in sorted(groups.items()):
        heads = [r.get("ramp_best_window") or r.get("steady_best_window") for r in runs]
        rps = med([h["successful_rps"] if h else None for h in heads])
        p50 = med([h["latency_ms"]["p50"] if h else None for h in heads])
        p95 = med([h["latency_ms"]["p95"] if h else None for h in heads])
        p99 = med([h["latency_ms"]["p99"] if h else None for h in heads])
        failures = med([r["totals"]["http_failures"] for r in runs])
        app = [r["resources"].get("target", {}).get("app", {}) for r in runs]
        cpu = med([a.get("cpu_pct_of_one_vcpu_peak_10s") for a in app])
        mem = med([a.get("mem_mib_peak") for a in app])
        eur = basis_eur(role, prices)
        per_eur = rps * MONTH_SECONDS / eur if (rps and eur and profile.startswith("ramp")) else None
        lines.append("| %s | %s | %s | %s | %d | %s | %s | %s | %s | %s | %s | %s | %s |" % (
            role, variant, profile, label or "-", len(runs), fmt(rps, 1), fmt(p50, 1), fmt(p95, 1),
            fmt(p99, 1), fmt(failures), fmt(cpu, 1), fmt(mem, 1), fmt(per_eur)))

    text = "\n".join(lines) + "\n"
    print(text)
    with open(os.path.join(runs_dir, "..", "report.md"), "w") as f:
        f.write(text)


if __name__ == "__main__":
    main()
