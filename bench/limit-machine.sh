#!/usr/bin/env bash
# Runs on bench-vps. Makes the next boot see fewer vCPUs and less memory, to
# stand in for a smaller VPS (1 vCPU / 1 GB, which boots with 961 MiB).
#   limit-machine.sh <cpus> <mem>    e.g. limit-machine.sh 1 1G
#   limit-machine.sh off
# Then reboot. bench/matrix.sh does both and checks the result.
set -euo pipefail
cfg=/etc/default/grub.d/90-bench.cfg
if [ "${1:-}" = off ]; then
  rm -f "$cfg"
else
  cpus=${1:?cpus}; mem=${2:?mem}
  echo "GRUB_CMDLINE_LINUX_DEFAULT=\"\$GRUB_CMDLINE_LINUX_DEFAULT maxcpus=$cpus mem=$mem\"" > "$cfg"
fi
update-grub >/dev/null 2>&1
grep -m1 -E '^[[:space:]]+linux[[:space:]]' /boot/grub/grub.cfg | sed 's/^[[:space:]]*//'
