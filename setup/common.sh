#!/usr/bin/env bash
# Base setup for every server: packages, kernel limits, a quiet system, and a
# record of the hardware. Runs as root. Safe to run twice.
#   setup/common.sh <role: loadgen|db|app|vps>
set -euo pipefail
. "$(dirname "$0")/../config.sh"
role=${1:?role}
export DEBIAN_FRONTEND=noninteractive

# needrestart would restart sshd (and our services) after apt upgrades a
# library, which drops the SSH session driving this setup. List only.
install -d /etc/needrestart/conf.d
echo "\$nrconf{restart} = 'l';" > /etc/needrestart/conf.d/90-bench.conf

apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  ca-certificates curl gnupg git jq rsync sysstat tmux unzip xz-utils bc \
  python3 htop less procps iproute2 openssl >/dev/null

# Nothing scheduled may run during a measurement.
for unit in unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer \
            motd-news.timer man-db.timer fstrim.timer e2scrub_all.timer \
            sysstat-collect.timer sysstat-summary.timer; do
  systemctl disable --now "$unit" >/dev/null 2>&1 || true
done

# Many short-lived connections at 2,000 requests per second.
cat > /etc/sysctl.d/90-bench.conf <<'EOF'
net.core.somaxconn = 65535
net.ipv4.tcp_max_syn_backlog = 65535
net.core.netdev_max_backlog = 16384
net.ipv4.ip_local_port_range = 1024 65535
net.ipv4.tcp_tw_reuse = 1
fs.file-max = 2097152
fs.nr_open = 2097152
EOF
sysctl -q --system || echo "warning: some sysctls not applied (container?)"

install -d /etc/systemd/system.conf.d /etc/security/limits.d
cat > /etc/security/limits.d/90-bench.conf <<'EOF'
* soft nofile 1048576
* hard nofile 1048576
root soft nofile 1048576
root hard nofile 1048576
EOF
{
  echo '[Manager]'
  echo 'DefaultLimitNOFILE=1048576'
  # On the app box, keep the rest of the system off the app's and nginx's vCPUs.
  # Units that need other vCPUs set CPUAffinity themselves (bench/switch.sh).
  if [ "$role" = app ]; then echo "CPUAffinity=${APP_BOX_SYSTEM_CPUS//,/ }"; fi
} > /etc/systemd/system.conf.d/90-bench.conf

install -d -m 700 "$INFO_DIR" "$SECRETS_DIR"
install -d "$RUNS_DIR"
echo "$role" > "$INFO_DIR/role"

# Record the machine. Results are only comparable with this next to them.
{
  echo "# $(hostname) role=$role recorded $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "## uname";  uname -a
  echo "## os";     . /etc/os-release && echo "$PRETTY_NAME"
  echo "## virt";   systemd-detect-virt 2>/dev/null || true
  echo "## nproc";  nproc
  echo "## lscpu";  lscpu
  echo "## thread siblings per vCPU"
  for c in /sys/devices/system/cpu/cpu[0-9]*; do
    printf '%s: %s\n' "${c##*/}" "$(cat "$c/topology/thread_siblings_list" 2>/dev/null || echo '?')"
  done
  echo "## memory"; free -m
  echo "## disks";  lsblk -d -o NAME,SIZE,ROTA,MODEL 2>/dev/null || true
} > "$INFO_DIR/host.txt" 2>&1

echo "common setup done ($role)"
