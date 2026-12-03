#!/usr/bin/env bash
# Checks that Laravel Go and Laravel Rust answer alike, through nginx as k6
# sees them: same status, same JSON (keys sorted), and the gzipped size of
# each body. Saves everything to results/compare/<role>/ and prints the diff.
#   bench/compare-apps.sh <app|vps>
set -euo pipefail
. "$(dirname "$0")/../lib.sh"
role=${1:?usage: bench/compare-apps.sh <app|vps>}
target=$(server_field "$role" name)
origin=$(origin_of "$role")
out="$RESULTS/compare/$role"
mkdir -p "$out"

paths="/api/v1/chirps /api/v1/chirps?page=2 /api/v1/chirps?page=4 /api/v1/chirps?page=5 \
/api/v1/chirps/1 /api/v1/chirps/200 /api/v1/chirps/201 /api/v1/chirps/abc /up"

for v in rust go; do
  log "switching $target to $v"
  bx "$target" "$BENCH_DIR/bench/switch.sh $v > /tmp/compare-settings.json"
  mkdir -p "$out/$v"
  bx "$target" "cat /tmp/compare-settings.json" > "$out/$v/settings.json"
  for p in $paths; do
    name=$(printf '%s' "$p" | tr '/?=' '___')
    # status, content type and gzipped size, then the decompressed body
    bx "$target" "curl -s -o /tmp/c.gz -w '%{http_code} %{content_type} %{size_download}' \
      -H 'Accept: application/json' -H 'Accept-Encoding: gzip' '$origin$p'; echo; \
      gzip -dc /tmp/c.gz 2>/dev/null || cat /tmp/c.gz" > "$out/$v/$name.raw"
    head -1 "$out/$v/$name.raw" > "$out/$v/$name.meta"
    tail -n +2 "$out/$v/$name.raw" > "$out/$v/$name.body"
    rm -f "$out/$v/$name.raw"
    jq -S . "$out/$v/$name.body" > "$out/$v/$name.json" 2>/dev/null || cp "$out/$v/$name.body" "$out/$v/$name.json"
  done
done

status=0
for p in $paths; do
  name=$(printf '%s' "$p" | tr '/?=' '___')
  printf '%-24s rust: %-40s go: %s\n' "$p" "$(cat "$out/rust/$name.meta")" "$(cat "$out/go/$name.meta")"
  if ! diff -u "$out/rust/$name.json" "$out/go/$name.json" > "$out/$name.diff"; then
    status=1
    head -40 "$out/$name.diff"
  else
    rm -f "$out/$name.diff"
  fi
done
[ "$status" = 0 ] && log "same JSON for every path" || log "differences above (saved in $out/*.diff)"
exit "$status"
