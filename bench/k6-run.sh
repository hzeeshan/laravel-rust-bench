#!/bin/sh
# The official k6/run.sh, adapted for a VPS. Same k6 flags and output files.
# Differences: the origin may be plain HTTP (private network), the results go
# to a given directory, the script may be the extended copy (k6/README.md),
# and the exit code is written to exit-code.txt.
#
#   k6-run.sh <origin> <profile> <run-dir> [--env RATE=n --env DURATION=3m]
set -eu

if [ "$#" -lt 3 ]; then
  printf 'Usage: %s <http(s)-origin> <profile> <run-dir> [k6 run flags...]\n' "$0" >&2
  exit 2
fi
base_url=$1; profile=$2; run=$3
shift 3
here=$(CDPATH= cd "$(dirname "$0")" && pwd)
case "$profile" in
  ramp|steady) script="$here/../k6/benchmark.js" ;;
  hold|ramp500|ramp4k) script="$here/../k6/benchmark-extended.js" ;;
  *) printf 'Unknown benchmark profile: %s\n' "$profile" >&2; exit 2 ;;
esac
k6=/usr/local/bin/k6
mkdir -p "$run"

if ! ulimit -n 65536; then
  printf 'Could not set the open-file limit to 65536; using %s.\n' "$(ulimit -n)" >&2
fi

cp "$script" "$run/benchmark.js"
cd "$run"
printf '{}\n' > k6-config.json
"$k6" version > k6-version.txt
git -C "$here/.." rev-parse HEAD > generator-commit.txt 2>/dev/null || printf '\n' > generator-commit.txt
printf '%s\n' "$base_url" > target-origin.txt
printf '%s\n' "$profile" > profile.txt
date -u +%Y-%m-%dT%H:%M:%S.%3NZ > start-utc.txt

status=0
env -i PATH="$PATH" HOME=/tmp TMPDIR=/tmp \
  K6_WEB_DASHBOARD=true K6_WEB_DASHBOARD_PORT=-1 K6_WEB_DASHBOARD_PERIOD=1s \
  K6_WEB_DASHBOARD_EXPORT="$run/report.html" \
  "$k6" run --config "$run/k6-config.json" --include-system-env-vars=false \
  --quiet --no-color --log-output none --summary-mode full \
  --summary-trend-stats 'avg,min,med,max,p(50),p(90),p(95),p(99),p(99.9)' \
  --out "json=$run/samples.json.gz" \
  "$@" --env "BASE_URL=$base_url" --env "PROFILE=$profile" \
  "$run/benchmark.js" > summary.txt || status=$?

date -u +%Y-%m-%dT%H:%M:%S.%3NZ > end-utc.txt
printf '%s\n' "$status" > exit-code.txt
printf 'Results: %s\n' "$run"
exit "$status"
