#!/usr/bin/env bash
# The Laravel Go follow-up, unattended and in order: go-app, go-vps-full,
# go-vps-small (see bench/matrix.sh). About 6 hours of runs.
set -euo pipefail
. "$(dirname "$0")/../lib.sh"
if [ -z "${BENCH_CAFFEINATED:-}" ] && command -v caffeinate >/dev/null; then
  BENCH_CAFFEINATED=1 exec caffeinate -i "$0" "$@"
fi
m="$ROOT/bench/matrix.sh"

"$m" go-app
"$m" go-vps-full
"$m" go-vps-small
log "Go plan finished"
