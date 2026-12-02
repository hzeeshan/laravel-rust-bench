#!/usr/bin/env bash
# Screenshots of a run's k6 HTML report, for the post, with headless Chrome:
#   <name>-k6-overview.png   the top chart (request rate, p95, failures)
#   <name>-k6-full.png       the whole report
#   analyze/screenshot.sh results/runs/<run-id> [name]
set -euo pipefail
run=$(cd "${1:?run dir}" && pwd)
name=${2:-$(basename "$run" | cut -d- -f2-)}
out="$(cd "$(dirname "$0")/.." && pwd)/results/screenshots"
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
mkdir -p "$out"
shot() { # file width height
  "$chrome" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=2 \
    --window-size="$2,$3" --virtual-time-budget=15000 \
    --screenshot="$out/$1" "file://$run/report.html" >/dev/null 2>&1
  echo "$out/$1"
}
shot "$name-k6-overview.png" 1200 640
shot "$name-k6-full.png" 1440 2600
