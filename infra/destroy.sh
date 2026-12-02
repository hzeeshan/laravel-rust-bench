#!/usr/bin/env bash
# Delete every benchmark server, the firewall, the network and the placement
# group. Only touches resources labelled purpose=laravel-rust-bench in the
# "benchmarks" project. Copy the results to the Mac first (bench/run.sh does).
#
#   infra/destroy.sh                # list what would be deleted
#   CONFIRM=yes infra/destroy.sh    # delete it
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

hc() { hcloud --context "$HC_CONTEXT" "$@"; }

echo "Servers with label $HC_LABEL:"
hc server list -l "$HC_LABEL"
servers=$(hc server list -l "$HC_LABEL" -o noheader -o columns=name)

if [ "${CONFIRM:-}" != yes ]; then
  echo "Nothing deleted. Run again with CONFIRM=yes to delete the servers above,"
  echo "firewall $HC_FIREWALL, network $HC_NETWORK and placement group bench-spread."
  exit 0
fi

for name in $servers; do
  log "deleting $name"
  hc server delete "$name" >/dev/null
done
hc firewall delete "$HC_FIREWALL" >/dev/null 2>&1 || true
hc network delete "$HC_NETWORK" >/dev/null 2>&1 || true
hc placement-group delete bench-spread >/dev/null 2>&1 || true
rm -f "$INVENTORY" "$KNOWN_HOSTS"

echo "Left in the project (should be empty):"
hc server list
hc primary-ip list
