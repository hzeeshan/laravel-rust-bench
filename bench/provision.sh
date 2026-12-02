#!/usr/bin/env bash
# Set up the servers: copy this repo and the DB password, run the setup script
# for each role, reboot (the app box's CPU plan applies at boot), and copy
# each box's hardware and version record to results/servers/<name>/.
# The load generator and DB box go first; the two app boxes then build in parallel.
#   bench/provision.sh            # all servers
#   bench/provision.sh bench-vps  # some servers
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

"$ROOT/k6/check.sh"
pwfile=$(secret db_password)
logs="$RESULTS/provision"
mkdir -p "$logs"

wait_for() { # server
  local i
  for i in $(seq 1 60); do bx "$1" true 2>/dev/null && return 0; sleep 5; done
  die "$1 did not come back"
}

# remote_job <server> <command>: run a long command on the server as a
# systemd unit, so a dropped SSH connection cannot kill it. Polls until it
# ends, prints its output, and fails if it failed.
remote_job() {
  local host=$1 cmd=$2 rc state misses=0
  bx "$host" "systemctl stop bench-setup >/dev/null 2>&1; systemctl reset-failed bench-setup >/dev/null 2>&1; \
    rm -f /root/bench-setup.rc; : > /root/bench-setup.log; \
    systemd-run --quiet --unit=bench-setup --collect -p StandardOutput=append:/root/bench-setup.log \
    -p StandardError=append:/root/bench-setup.log /bin/bash -c $(printf %q "($cmd); echo \$? > /root/bench-setup.rc")"
  while :; do
    sleep 10
    state=$(bx "$host" "test -f /root/bench-setup.rc && echo done || systemctl is-active bench-setup" 2>/dev/null || true)
    case "$state" in
      done) break ;;
      active|activating) misses=0 ;;
      "") misses=$((misses + 1)); [ $misses -lt 30 ] || die "$host: lost contact for 5 minutes" ;;
      *) break ;;   # the unit is gone without writing a result
    esac
  done
  bx "$host" "cat /root/bench-setup.log"
  rc=$(bx "$host" "cat /root/bench-setup.rc 2>/dev/null || echo 99")
  [ "$rc" = 0 ] || die "$host: setup failed (exit $rc)"
}

provision_one() { # name
  local name=$1 role ip db_ip
  role=$(server_field "$name" role); ip=$(server_field "$name" ip); db_ip=$(server_field db ip)
  sync_repo "$name"
  bx "$name" "install -d -m 700 $SECRETS_DIR"
  put "$name" "$pwfile" "$SECRETS_DIR/db_password"
  local setup="$BENCH_DIR/setup"
  case "$role" in
    loadgen) remote_job "$name" "$setup/common.sh $role && $setup/loadgen.sh" ;;
    db)      remote_job "$name" "$setup/common.sh $role && $setup/db.sh $ip '10.77.1.%'" ;;
    app)
      # The DB box's CA, so both apps can check MySQL's TLS certificate
      bx "$(server_field db name)" "cat $INFO_DIR/mysql-ca.pem" > "$SECRETS/mysql-ca.pem"
      put "$name" "$SECRETS/mysql-ca.pem" "$SECRETS_DIR/mysql-ca.pem"
      remote_job "$name" "$setup/common.sh $role && $setup/app.sh $db_ip" ;;
    vps)     remote_job "$name" "$setup/common.sh $role && $setup/db.sh 127.0.0.1 localhost && $setup/app.sh socket" ;;
  esac
  if [ "$TRANSPORT" = docker ]; then
    bx "$name" "systemctl daemon-reexec"
  else
    # Scheduled, so the command returns before the connection drops
    bx "$name" "systemd-run --quiet --on-active=3 /bin/systemctl reboot"
    sleep 20
    wait_for "$name"
  fi
  fetch "$name" "$INFO_DIR" "$RESULTS/servers/$name"
  log "$name ready"
}

names=("$@")
if [ ${#names[@]} -eq 0 ]; then
  names=()
  while IFS=: read -r n _; do [ -n "$n" ] && names+=("$n"); done <<< "$(echo "$SERVERS" | tr ' ' '\n')"
fi

first=(); second=()
for n in "${names[@]}"; do
  case "$(server_field "$n" role)" in loadgen|db) first+=("$n") ;; *) second+=("$n") ;; esac
done

run_batch() {
  local pids=() n failed=0
  for n in "$@"; do
    log "provisioning $n (log: $RESULTS/provision/$n.log)"
    provision_one "$n" > "$logs/$n.log" 2>&1 &
    pids+=($!)
  done
  for n in "${pids[@]}"; do wait "$n" || failed=1; done
  [ $failed = 0 ] || die "a server failed to provision; see $RESULTS/provision/*.log"
}
[ ${#first[@]} -gt 0 ] && run_batch "${first[@]}"
[ ${#second[@]} -gt 0 ] && run_batch "${second[@]}"
log "all servers ready"
