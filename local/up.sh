#!/usr/bin/env bash
# Local dry run: one systemd container per server, on a Docker network with the
# same private IPs as on Hetzner. The repo is mounted read-only at /opt/bench.
# Then run the normal scripts with TRANSPORT=docker:
#   local/up.sh [names...]          # default: bench-k6 bench-db bench-app
#   TRANSPORT=docker bench/provision.sh bench-k6 bench-db bench-app
#   TRANSPORT=docker COOLDOWN=5 bench/run.sh app rust hold --rate 20 --duration 30s
#   local/down.sh
set -euo pipefail
. "$(dirname "$0")/../lib.sh"
names=("$@"); [ ${#names[@]} -gt 0 ] || names=(bench-k6 bench-db bench-app)

docker build -q -t bench-systemd:24.04 "$ROOT/local" >/dev/null
docker network inspect bench-local >/dev/null 2>&1 || \
  docker network create --subnet "$HC_NETWORK_RANGE" bench-local >/dev/null
for n in "${names[@]}"; do
  docker rm -f "$n" >/dev/null 2>&1 || true
  docker run -d --name "$n" --hostname "$n" --privileged --cgroupns=private \
    --tmpfs /run --tmpfs /run/lock --network bench-local --ip "$(server_field "$n" ip)" \
    -v "$ROOT:$BENCH_DIR:ro" bench-systemd:24.04 >/dev/null
  log "$n up at $(server_field "$n" ip)"
done
