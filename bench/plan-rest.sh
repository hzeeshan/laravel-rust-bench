#!/usr/bin/env bash
# Everything after `matrix.sh replicate`, unattended and in order:
#   app-gzip, fpm-calibrate, fpm, vps-full, vps-small
# Waits for a running replicate phase to finish first.
#
# Numbers taken from earlier phases:
# - FPM_HOLD_RATE: 90% of Octane's best ramp window (the official worker test
#   also held one fixed rate near capacity).
# - FPM_CHILDREN: the calibration run with the fewest failures, then the lowest
#   p95. bench-vps uses it as-is when booted with 1 vCPU, doubled with 2 vCPUs.
set -euo pipefail
. "$(dirname "$0")/../lib.sh"
if [ -z "${BENCH_CAFFEINATED:-}" ] && command -v caffeinate >/dev/null; then
  BENCH_CAFFEINATED=1 exec caffeinate -i "$0" "$@"
fi
m="$ROOT/bench/matrix.sh"

while pgrep -f "matrix.sh replicate" >/dev/null; do sleep 30; done
log "replicate phase finished; starting the rest"

"$m" app-gzip

octane=$(ls -td "$RESULTS"/runs/*-app-octane-ramp | head -1)
rate=$(jq -r '(.ramp_best_window.successful_rps * 0.9) | floor' "$octane/summary.json")
log "FPM calibration rate: $rate RPS (90% of Octane's ramp result)"
FPM_HOLD_RATE=$rate "$m" fpm-calibrate

best=$(for c in 4 8 16; do
  d=$(ls -td "$RESULTS"/runs/*-app-fpm-hold-c"$c" | head -1)
  jq -r --arg c "$c" '"\(.totals.http_failures) \(.latency_ms_successful_whole_run.p95 // 999999) \($c)"' "$d/summary.json"
done | sort -n -k1,1 -k2,2 | head -1 | awk '{print $3}')
log "PHP-FPM workers chosen: $best"

FPM_CHILDREN=$best "$m" fpm
VPS_FPM_CHILDREN=$((best * 2)) "$m" vps-full
VPS_FPM_CHILDREN=$best "$m" vps-small
log "plan finished"
