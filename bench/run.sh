#!/usr/bin/env bash
# One measured run, driven from the Mac:
#   1. switch the target box to one variant (bench/switch.sh)
#   2. start the 1-second samplers on the target, the DB box and the load generator
#   3. run k6 on the load generator as a systemd unit (survives an SSH drop)
#   4. stop the samplers, collect logs, copy everything to results/runs/<id>/
#   5. summarise it (analyze/analyze.py)
#
#   bench/run.sh <app|vps> <rust|go|octane|fpm> <ramp|steady|hold|ramp500|ramp4k> \
#       [--label NAME] [--rate N] [--duration 3m] [-- switch.sh options]
#
# Example: bench/run.sh app fpm hold --rate 100 --label c16 -- --fpm-children 16
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

[ $# -ge 3 ] || die "usage: bench/run.sh <app|vps> <rust|go|octane|fpm> <profile> [--label L] [--rate N] [--duration D] [-- switch options]"
role=$1; variant=$2; profile=$3; shift 3
label=; k6_args=(); switch_opts=()
while [ $# -gt 0 ]; do
  case "$1" in
    --label) label=$2; shift 2 ;;
    --rate) k6_args+=(--env "RATE=$2"); shift 2 ;;
    --duration) k6_args+=(--env "DURATION=$2"); shift 2 ;;
    --) shift; switch_opts=("$@"); break ;;
    *) die "unknown option $1" ;;
  esac
done
if [ "$profile" = hold ]; then
  printf '%s\n' "${k6_args[@]+"${k6_args[@]}"}" | grep -q '^RATE=' || die "hold needs --rate"
fi

target=$(server_field "$role" name)
loadgen=$(server_field loadgen name)
db=$(server_field db name)
origin=$(origin_of "$role")
run_id="$(date -u +%Y%m%dT%H%M%SZ)-$role-$variant-$profile${label:+-$label}"
rdir="$RUNS_DIR/$run_id"
out="$RESULTS/runs/$run_id"
quote() { local a s=''; for a in "$@"; do s+=" $(printf '%q' "$a")"; done; printf '%s' "$s"; }

log "run $run_id"
log "switching $target to $variant$(quote "${switch_opts[@]+"${switch_opts[@]}"}")"
bx "$target" "mkdir -p $rdir && $BENCH_DIR/bench/switch.sh $variant$(quote "${switch_opts[@]+"${switch_opts[@]}"}") > $rdir/settings.json"
unit=$(bx "$target" "jq -r .unit $rdir/settings.json")

start_sampler() { # host file name=cgroup...
  local host=$1 file=$2; shift 2
  bx "$host" "systemctl stop bench-sample >/dev/null 2>&1; systemctl reset-failed bench-sample >/dev/null 2>&1; \
    mkdir -p $rdir && systemd-run --quiet --unit=bench-sample --collect $BENCH_DIR/bench/sample.sh $rdir/$file$(quote "$@")"
}
cg=/sys/fs/cgroup
if [ "$role" = app ]; then
  start_sampler "$target" sample-target.csv app=$cg/benchapp.slice proxy=$cg/benchproxy.slice
  start_sampler "$db" sample-db.csv mysql=$cg/system.slice/mysql.service
else
  start_sampler "$target" sample-target.csv app=$cg/benchapp.slice proxy=$cg/benchproxy.slice mysql=$cg/system.slice/mysql.service
fi
start_sampler "$loadgen" sample-loadgen.csv k6=$cg/system.slice/bench-k6.service
# Plain-text evidence for the post: top on the target and the load generator
start_snapshots() { # host file
  bx "$1" "systemctl stop bench-snap >/dev/null 2>&1; systemctl reset-failed bench-snap >/dev/null 2>&1; \
    systemd-run --quiet --unit=bench-snap --collect $BENCH_DIR/bench/snapshot.sh $rdir/$2 30"
}
start_snapshots "$target" top-target.txt
start_snapshots "$loadgen" top-loadgen.txt
sleep 3   # a few idle samples before the load starts

start_epoch=$(bx "$target" "date +%s")
bx "$loadgen" "systemctl stop bench-k6 >/dev/null 2>&1; systemctl reset-failed bench-k6 >/dev/null 2>&1; \
  systemd-run --quiet --unit=bench-k6 -p LimitNOFILE=1048576 \
  $BENCH_DIR/bench/k6-run.sh $origin $profile $rdir$(quote "${k6_args[@]+"${k6_args[@]}"}")"
log "k6 started ($profile against $origin)"

misses=0; t0=$SECONDS
while :; do
  state=$(bx "$loadgen" "systemctl is-active bench-k6" 2>/dev/null || true)
  case "$state" in
    active|activating) misses=0 ;;
    "") misses=$((misses + 1)); [ $misses -ge 20 ] && die "lost the load generator for 5 minutes" ;;
    *) break ;;
  esac
  printf '\r  k6 running, %d s' $((SECONDS - t0)) >&2
  sleep 15
done
printf '\n' >&2
sleep 3   # a few idle samples after the load stops
k6_exit=$(bx "$loadgen" "cat $rdir/exit-code.txt 2>/dev/null || echo none")
bx "$loadgen" "systemctl reset-failed bench-k6 >/dev/null 2>&1 || true"
log "k6 finished (exit $k6_exit)"

for h in "$target" "$loadgen" $([ "$role" = app ] && echo "$db"); do
  bx "$h" "systemctl stop bench-sample bench-snap >/dev/null 2>&1 || true"
done
bx "$target" "journalctl -u $unit -u nginx --since @$start_epoch --no-pager > $rdir/journal-target.txt 2>&1; \
  systemctl show -p NRestarts --value $unit > $rdir/restarts.txt; \
  (journalctl -k --since @$start_epoch --no-pager | grep -i -E 'out of memory|oom-kill|killed process' || true) > $rdir/kernel-oom.txt; \
  cp /var/log/nginx/error.log $rdir/nginx-error.log 2>/dev/null; : > /var/log/nginx/error.log; true"

log "copying results to $out"
fetch "$loadgen" "$rdir" "$out"
fetch "$target" "$rdir" "$out"
[ "$role" = app ] && fetch "$db" "$rdir" "$out"

python3 "$ROOT/analyze/analyze.py" "$out"

cooldown=${COOLDOWN:-60}
log "cooldown ${cooldown}s"
sleep "$cooldown"
