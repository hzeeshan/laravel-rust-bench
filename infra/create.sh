#!/usr/bin/env bash
# Create the private network, the firewall, a spread placement group and the
# servers in config.sh, all in the Hetzner project "benchmarks".
# This costs money. It prints the plan and stops unless CONFIRM=yes.
#
#   infra/create.sh                 # show the plan and the price
#   CONFIRM=yes infra/create.sh     # create everything
#   CONFIRM=yes infra/create.sh bench-vps   # create only some servers
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

hc() { hcloud --context "$HC_CONTEXT" "$@"; }
only=("$@")
wanted() { [ ${#only[@]} -eq 0 ] && return 0; local n; for n in "${only[@]}"; do [ "$n" = "$1" ] && return 0; done; return 1; }

# Plan and price, read live from the API
printf '%-10s %-6s %-8s %-12s %10s %10s\n' server type role private_ip EUR/hour EUR/month
total_h=0
ipv4_h=$(hc api /pricing | jq -r --arg l "$HC_LOCATION" '.pricing.primary_ips[] | select(.type=="ipv4") | .prices[] | select(.location==$l) | .price_hourly.gross')
while IFS=: read -r name type role ip; do
  [ -n "$name" ] || continue
  wanted "$name" || continue
  read -r h m < <(hc server-type describe "$type" -o json | jq -r --arg l "$HC_LOCATION" \
    '.prices[] | select(.location==$l) | "\(.price_hourly.gross) \(.price_monthly.gross)"')
  printf '%-10s %-6s %-8s %-12s %10.4f %10.2f\n' "$name" "$type" "$role" "$ip" "$h" "$m"
  total_h=$(echo "$total_h + $h + $ipv4_h" | bc -l)
done <<< "$(echo "$SERVERS" | tr ' ' '\n')"
printf 'Total incl. one primary IPv4 each: EUR %.4f per hour (gross, 22%% VAT)\n' "$total_h"
printf 'Location %s, image %s, firewall %s (SSH only), network %s\n' "$HC_LOCATION" "$HC_IMAGE" "$HC_FIREWALL" "$HC_NETWORK"

if [ "${CONFIRM:-}" != yes ]; then
  echo "Nothing created. Run again with CONFIRM=yes to create these servers."
  exit 0
fi

# Network
if ! hc network describe "$HC_NETWORK" >/dev/null 2>&1; then
  log "creating network $HC_NETWORK"
  hc network create --name "$HC_NETWORK" --ip-range "$HC_NETWORK_RANGE" --label "$HC_LABEL" >/dev/null
  hc network add-subnet "$HC_NETWORK" --type cloud --network-zone "$HC_NETWORK_ZONE" --ip-range "$HC_SUBNET" >/dev/null
fi

# Firewall: inbound SSH only. Hetzner firewalls do not filter the private network.
if ! hc firewall describe "$HC_FIREWALL" >/dev/null 2>&1; then
  log "creating firewall $HC_FIREWALL"
  rules=$(mktemp)
  cat > "$rules" <<'JSON'
[{"direction":"in","protocol":"tcp","port":"22","source_ips":["0.0.0.0/0","::/0"],"description":"ssh"}]
JSON
  hc firewall create --name "$HC_FIREWALL" --rules-file "$rules" --label "$HC_LABEL" >/dev/null
  rm -f "$rules"
fi

# Spread placement group: every server on a different physical host, so the
# load generator never shares hardware with the app it measures.
if ! hc placement-group describe bench-spread >/dev/null 2>&1; then
  hc placement-group create --name bench-spread --type spread --label "$HC_LABEL" >/dev/null
fi

touch "$INVENTORY"
while IFS=: read -r name type role ip; do
  [ -n "$name" ] || continue
  wanted "$name" || continue
  if hc server describe "$name" >/dev/null 2>&1; then
    log "$name exists, skipping"
  else
    log "creating $name ($type, $role)"
    hc server create --name "$name" --type "$type" --image "$HC_IMAGE" \
      --location "$HC_LOCATION" --ssh-key "$HC_SSH_KEY" --firewall "$HC_FIREWALL" \
      --placement-group bench-spread --label "$HC_LABEL" --label "role=$role" \
      --without-ipv6="$HC_WITHOUT_IPV6" --start-after-create=false >/dev/null
    # Fixed private IP, attached before first boot so cloud-init configures it
    hc server attach-to-network "$name" --network "$HC_NETWORK" --ip "$ip" >/dev/null
    hc server poweron "$name" >/dev/null
  fi
  pub=$(hc server ip "$name")
  var="IP_${name//-/_}"
  grep -v "^$var=" "$INVENTORY" > "$INVENTORY.tmp" || true
  echo "$var=$pub" >> "$INVENTORY.tmp"
  mv "$INVENTORY.tmp" "$INVENTORY"
done <<< "$(echo "$SERVERS" | tr ' ' '\n')"

# Wait for SSH
while IFS=: read -r name _ _ _; do
  [ -n "$name" ] || continue
  wanted "$name" || continue
  for i in $(seq 1 60); do
    if bx "$name" true 2>/dev/null; then log "$name: SSH up"; break; fi
    [ "$i" = 60 ] && die "$name: no SSH after 5 minutes"
    sleep 5
  done
done <<< "$(echo "$SERVERS" | tr ' ' '\n')"

hc server list -l "$HC_LABEL"
