# shellcheck shell=bash
# Helpers for the scripts that run on the Mac. Source it; do not run it.
#
# TRANSPORT=ssh     talks to the Hetzner servers (default)
# TRANSPORT=docker  talks to the local containers from local/up.sh (dry run)

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=config.sh
. "$ROOT/config.sh"

TRANSPORT=${TRANSPORT:-ssh}
INVENTORY=$ROOT/infra/inventory.env
KNOWN_HOSTS=$ROOT/infra/known_hosts
SECRETS=$ROOT/.secrets
# Dry-run output stays apart from real results
if [ "$TRANSPORT" = docker ]; then RESULTS=$ROOT/results-local; else RESULTS=$ROOT/results; fi

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
log() { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }

# Public IPv4 of a server, from infra/inventory.env (written by infra/create.sh)
public_ip() {
  [ -f "$INVENTORY" ] || die "no infra/inventory.env: create the servers first"
  local var="IP_${1//-/_}"
  # shellcheck disable=SC1090
  (. "$INVENTORY"; printf '%s' "${!var:-}")
}

# One shared connection per server (ControlMaster): many short SSH
# connections in a row ran into banner-exchange timeouts.
SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=accept-new
  -o UserKnownHostsFile="$KNOWN_HOSTS" -o ServerAliveInterval=15
  -o ConnectTimeout=20 -o LogLevel=ERROR
  -o ControlMaster=auto -o ControlPersist=10m -o "ControlPath=$HOME/.ssh/cm-lrb-%C")

# bx <server> <command>: run a shell command on a server as root
bx() {
  local host=$1; shift
  if [ "$TRANSPORT" = docker ]; then
    docker exec -i "$host" bash -c "$*"
  else
    local ip try=1 rc; ip=$(public_ip "$host")
    [ -n "$ip" ] || die "no IP for $host in infra/inventory.env"
    # 255 means ssh itself failed (no connection, dropped banner). A remote
    # command that exits 255 (PHP does on a fatal error) is reported as 254.
    while :; do
      rc=0; ssh "${SSH_OPTS[@]}" "root@$ip" "($*); rc=\$?; [ \$rc -eq 255 ] && rc=254; exit \$rc" || rc=$?
      [ "$rc" = 255 ] && [ "$try" -lt 6 ] || return "$rc"
      log "ssh to $host failed (try $try), retrying in 10 s"
      try=$((try + 1)); sleep 10
    done
  fi
}

# retry <command...>: up to 6 tries, for copies (idempotent) over a flaky SSH
retry() {
  local try=1
  until "$@"; do
    [ "$try" -lt 6 ] || return 1
    log "$1 failed (try $try), retrying in 10 s"
    try=$((try + 1)); sleep 10
  done
}

# sync_repo <server>: copy this repo to $BENCH_DIR (the containers bind-mount it)
sync_repo() {
  [ "$TRANSPORT" = docker ] && return 0
  local ip; ip=$(public_ip "$1")
  retry rsync -a --delete -e "ssh ${SSH_OPTS[*]}" \
    --exclude .git/ --exclude results/ --exclude results-local/ --exclude .secrets/ \
    --exclude infra/inventory.env --exclude infra/known_hosts \
    "$ROOT/" "root@$ip:$BENCH_DIR/"
}

# put <server> <local-file> <remote-path>: copy one file, mode 600
put() {
  if [ "$TRANSPORT" = docker ]; then
    docker cp "$2" "$1:$3" >/dev/null
  else
    local ip; ip=$(public_ip "$1")
    retry scp -q "${SSH_OPTS[@]}" "$2" "root@$ip:$3"
  fi
  bx "$1" "chmod 600 '$3'"
}

# fetch <server> <remote-dir> <local-dir>: copy a remote directory's contents
fetch() {
  mkdir -p "$3"
  if [ "$TRANSPORT" = docker ]; then
    docker cp "$1:$2/." "$3/" >/dev/null
  else
    local ip; ip=$(public_ip "$1")
    retry rsync -a -e "ssh ${SSH_OPTS[*]}" "root@$ip:$2/" "$3/"
  fi
}

# The origin k6 calls: the target's private IP, plain HTTP on the private network
origin_of() { printf 'http://%s' "$(server_field "$1" ip)"; }

# One random secret per name, kept in .secrets/ (gitignored) and reused.
secret() {
  mkdir -p "$SECRETS"; chmod 700 "$SECRETS"
  [ -s "$SECRETS/$1" ] || (umask 077; openssl rand -hex 24 > "$SECRETS/$1")
  printf '%s' "$SECRETS/$1"
}
