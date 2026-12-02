#!/usr/bin/env bash
# Remove the local dry-run containers and network.
set -euo pipefail
for n in bench-k6 bench-db bench-app bench-vps; do docker rm -f "$n" >/dev/null 2>&1 || true; done
docker network rm bench-local >/dev/null 2>&1 || true
echo "local containers removed"
