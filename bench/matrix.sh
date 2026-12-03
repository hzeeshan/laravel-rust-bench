#!/usr/bin/env bash
# The whole test plan, in order. bench/plan-rest.sh runs every phase after
# `replicate` unattended and passes in the numbers that come from earlier phases.
#
#   bench/matrix.sh replicate      official tests on bench-app (1 vCPU / 4 GiB)      ~55 min
#   bench/matrix.sh app-gzip       Octane compressing in the app, as Cloud may do   ~8 min
#   bench/matrix.sh fpm-calibrate  PHP-FPM worker count, 3-min holds (FPM_HOLD_RATE) ~15 min
#   bench/matrix.sh fpm            PHP-FPM ramp and steady (FPM_CHILDREN)            ~15 min
#   bench/matrix.sh beyond-2k      Rust on a steeper ramp (not run: see README)      ~25 min
#   bench/matrix.sh vps-full       bench-vps as sold (2 shared vCPU, 4 GB)           ~1.5-2.5 h
#   bench/matrix.sh vps-small      bench-vps booted as 1 vCPU / 1 GB                 ~1.5-2.5 h
#
# The Laravel Go follow-up (bench/plan-go.sh runs all three). Rust is the
# crate version in RUST_LARAVEL_VERSION. Every run is labelled with its phase,
# so none mixes with the 2 Dec runs above. Each phase ends with one Octane
# control run: it must land near the 2 Dec result on that box, or the 2 Dec
# PHP numbers cannot sit next to the new runs.
#   bench/matrix.sh go-app         Go and Rust on ramp4k and steady, bench-app      ~75 min
#   bench/matrix.sh go-vps-full    Go and Rust, 3 ramps each, bench-vps as sold     ~2.5 h
#   bench/matrix.sh go-vps-small   the same, bench-vps booted as 1 vCPU / 1 GB      ~2.5 h
#
# Time savers, each one leaves the result unchanged:
# - PHP ramps use ramp500: the official slope (100 RPS more each minute)
#   stopped at 500 RPS after 5 minutes. Until then the offered load is the
#   official ramp's, so an app that fails below 500 gets the same result in a
#   quarter of the time. A run still healthy near 500 repeats with the full ramp.
# - On bench-vps, Rust's rounds 2 and 3 are skipped when round 1 holds the
#   official ramp's 2,000 RPS cap: a repeat can only show the cap again.
# - On bench-vps the steady 50 RPS test runs once: it measures CPU and memory
#   at light load, which barely vary between rounds.
#
# Every run waits COOLDOWN seconds (default 30 here) afterwards. The Mac must
# stay awake: this script runs itself under caffeinate.
set -euo pipefail
. "$(dirname "$0")/../lib.sh"
if [ -z "${BENCH_CAFFEINATED:-}" ] && command -v caffeinate >/dev/null; then
  BENCH_CAFFEINATED=1 exec caffeinate -i "$0" "$@"
fi
export COOLDOWN=${COOLDOWN:-30}
run() { "$ROOT/bench/run.sh" "$@"; }

# best_rps <role> <variant> <profile> <label>: best clean window of the latest such run
best_rps() {
  local dir
  dir=$(ls -td "$RESULTS"/runs/*-"$1"-"$2"-"$3"-"$4" | head -1)
  jq -r '.ramp_best_window.successful_rps // 0' "$dir/summary.json"
}
at_least() { [ "$(echo "$1 >= $2" | bc -l)" = 1 ]; }

# php_ramp <role> <variant> <label> [-- switch options]: ramp500, and the full
# ramp as well if the best clean window came within 5% of the 500 RPS cap.
php_ramp() {
  local role=$1 variant=$2 label=$3 best; shift 3
  run "$role" "$variant" ramp500 --label "$label" "$@"
  best=$(best_rps "$role" "$variant" ramp500 "$label")
  if at_least "$best" 475; then
    log "$variant held $best RPS at the 500 cap: repeating with the full ramp"
    run "$role" "$variant" ramp --label "$label" "$@"
  fi
}

# Defined outside the case below: bash 3.2 (macOS) misparses some $(...) in case arms
describe_box() {
  local cpus mib
  cpus=$(bx "$1" nproc)
  mib=$(bx "$1" "free -m | awk 'NR==2 {print \$2}'")
  log "$1 now has $cpus vCPU(s) and $mib MiB"
}
boot_vps() { # limit-machine arguments: "1 1G" or "off"
  local vps i
  vps=$(server_field vps name)
  [ "$TRANSPORT" = ssh ] || die "the bench-vps phases need the real server (they reboot it)"
  bx "$vps" "$BENCH_DIR/bench/limit-machine.sh $1 && systemd-run --quiet --on-active=3 /bin/systemctl reboot"
  sleep 20
  for i in $(seq 1 60); do bx "$vps" true 2>/dev/null && break; sleep 5; done
  describe_box "$vps"
}
vps_phase() { # phase-name
  local phase=$1 fpm_c=${VPS_FPM_CHILDREN:-${FPM_CHILDREN:-8}} round rust_capped=0 best
  # Three rounds; the variants alternate so slow drift on a shared host hits all three.
  for round in 1 2 3; do
    if [ "$rust_capped" = 0 ]; then
      run vps rust ramp --label "$phase-r$round"
      best=$(best_rps vps rust ramp "$phase-r$round")
      if at_least "$best" 1950; then
        rust_capped=1
        log "Rust held $best RPS, the official ramp's cap: no more Rust rounds in $phase"
      fi
    fi
    php_ramp vps octane "$phase-r$round"
    php_ramp vps fpm "$phase-r$round" -- --fpm-children "$fpm_c"
  done
  run vps rust steady --label "$phase-r1"
  run vps octane steady --label "$phase-r1"
  run vps fpm steady --label "$phase-r1" -- --fpm-children "$fpm_c"
}

# Go and Rust: three rounds of the official ramp, the order flipped each
# round so slow drift on a shared host hits both. A runtime that holds the
# 2,000 RPS cap skips its later rounds. Then the steady test once each, and
# the Octane control (ramp500, as on 2 Dec).
go_vps_phase() { # phase-name
  local phase=$1 round v best go_capped=0 rust_capped=0 order
  for round in 1 2 3; do
    if [ "$round" = 2 ]; then order="rust go"; else order="go rust"; fi
    for v in $order; do
      if [ "$v" = go ] && [ "$go_capped" = 1 ]; then continue; fi
      if [ "$v" = rust ] && [ "$rust_capped" = 1 ]; then continue; fi
      run vps "$v" ramp --label "$phase-r$round"
      best=$(best_rps vps "$v" ramp "$phase-r$round")
      if at_least "$best" 1950; then
        log "$v held $best RPS, the official ramp's cap: no more $v rounds in $phase"
        if [ "$v" = go ]; then go_capped=1; else rust_capped=1; fi
      fi
    done
  done
  run vps go steady --label "$phase-r1"
  run vps rust steady --label "$phase-r1"
  run vps octane ramp500 --label "$phase-control"
}

phase=${1:?phase}
case "$phase" in
  replicate)
    # The official ramp once per runtime, then the official steady 50 RPS.
    run app rust ramp
    run app octane ramp
    run app rust steady
    run app octane steady
    ;;
  app-gzip)
    php_ramp app octane app-gzip -- --accept-encoding pass
    ;;
  fpm-calibrate)
    # Like the official Octane worker test: same fixed rate, different counts.
    rate=${FPM_HOLD_RATE:?set FPM_HOLD_RATE, about 90 percent of the Octane ramp result}
    for c in 4 8 16; do
      run app fpm hold --rate "$rate" --duration 3m --label "c$c" -- --fpm-children "$c"
    done
    ;;
  fpm)
    c=${FPM_CHILDREN:?set FPM_CHILDREN from fpm-calibrate}
    php_ramp app fpm "c$c" -- --fpm-children "$c"
    run app fpm steady --label "c$c" -- --fpm-children "$c"
    ;;
  beyond-2k)
    run app rust ramp4k
    ;;
  vps-full)
    boot_vps off
    vps_phase vps-full
    ;;
  vps-small)
    boot_vps "1 1G"
    vps_phase vps-small
    ;;
  go-app)
    # ramp4k: Rust held the official ramp's 2,000 RPS cap on this box on 2 Dec.
    # The control is the official Octane ramp (2 Dec: 166.9 RPS).
    run app go ramp4k --label go-app
    run app rust ramp4k --label go-app
    run app go steady --label go-app
    run app rust steady --label go-app
    run app octane ramp --label go-app-control
    ;;
  go-vps-full)
    boot_vps off
    go_vps_phase go-vps-full
    ;;
  go-vps-small)
    boot_vps "1 1G"
    go_vps_phase go-vps-small
    ;;
  *) die "unknown phase $phase" ;;
esac
log "phase $phase done"
"$ROOT/analyze/report.py" "$RESULTS/runs"
