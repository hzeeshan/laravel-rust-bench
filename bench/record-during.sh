#!/usr/bin/env bash
# record-during.sh <run-pattern> <delay-seconds> <name> [seconds]
# Waits until plan-rest.log shows a run matching <run-pattern> and its k6
# start, waits <delay-seconds>, then records htop on bench-vps (record-htop.sh).
set -euo pipefail
. "$(dirname "$0")/../lib.sh"
pattern=${1:?pattern}; delay=${2:?delay}; name=${3:?name}; secs=${4:-60}
logf="$RESULTS/logs/plan-rest.log"
until grep -q "run [^ ]*$pattern" "$logf"; do sleep 2; done
n=$(grep -n "run [^ ]*$pattern" "$logf" | tail -1 | cut -d: -f1)
until tail -n +"$n" "$logf" | grep -q "k6 started"; do sleep 1; done
log "$name: k6 started, recording in ${delay}s"
sleep "$delay"
bx "$(server_field vps name)" "systemd-run --quiet --unit=bench-rec-$name --collect $BENCH_DIR/bench/record-htop.sh $name $secs"
sleep $((secs + 5))
fetch "$(server_field vps name)" /root/rec "$RESULTS/recordings/$name"
python3 "$ROOT/analyze/htop-gif.py" "$RESULTS/recordings/$name/$name.frames" "$RESULTS/recordings/$name.gif"
log "$name: recording saved"
