#!/usr/bin/env bash
# benchmark.js must be byte-identical to the official file, and
# benchmark-extended.js may differ from it only in the header and profiles block.
set -euo pipefail
cd "$(dirname "$0")"
. ../config.sh
actual=$(shasum -a 256 benchmark.js 2>/dev/null | cut -d' ' -f1 || sha256sum benchmark.js | cut -d' ' -f1)
[ "$actual" = "$OFFICIAL_K6_SHA256" ] || { echo "benchmark.js differs from the official file" >&2; exit 1; }
diff benchmark.js benchmark-extended.js > /tmp/k6-extended.diff || true
# Changed lines must all sit in the header comment or the profiles block
if grep -E '^[<>]' /tmp/k6-extended.diff | grep -v -E "^[<>] *(//|const profiles|  (ramp|steady|ramp500|ramp4k|hold):|};|const profile =|if \(|  throw new Error|\}$|import http)" ; then
  echo "benchmark-extended.js changes more than the profiles block" >&2; exit 1
fi
echo "k6 scripts OK (benchmark.js is the official file)"
