#!/usr/bin/env bash
# snapshot.sh <out.txt> [seconds]: until stopped, append a timestamped `top`
# (busiest processes first) and a socket summary every N seconds (default 30).
# Plain text that a post can quote: what the box was doing at a given load.
set -u
out=${1:?out.txt}; every=${2:-30}
mkdir -p "$(dirname "$out")"
while :; do
  {
    echo "=== $(date -u +%Y-%m-%dT%H:%M:%SZ) $(hostname)"
    top -b -n 1 -w 150 -o %CPU | head -n 20
    ss -s | head -n 2
    echo
  } >> "$out"
  sleep "$every"
done
