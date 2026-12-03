#!/usr/bin/env bash
# Runs on bench-app or bench-vps. Stops every variant, applies the limits,
# starts one variant behind nginx and checks it answers like the official
# k6 preflight expects (200, JSON, gzip, Vary). Prints the settings as JSON.
#
#   switch.sh <rust|go|octane|fpm> [options]
#     --app-cpus LIST        vCPUs for the app ('' = not pinned)
#     --proxy-cpus LIST      vCPUs for nginx ('' = not pinned)
#     --mem SIZE             memory cap for the app, e.g. 4G or infinity
#     --octane-workers N
#     --fpm-children N
#     --accept-encoding strip|pass
#         strip (default): nginx drops Accept-Encoding, so nginx does all gzip.
#         pass: Octane's Caddyfile compresses in the app, as it may on Cloud.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/../config.sh"
. /etc/bench/host.env

variant=${1:?usage: switch.sh <rust|go|octane|fpm> [options]}; shift
case "$variant" in rust|go|octane|fpm) ;; *) echo "unknown variant $variant" >&2; exit 2 ;; esac

if [ "$ROLE" = app ]; then
  app_cpus=$APP_BOX_APP_CPUS; proxy_cpus=$APP_BOX_PROXY_CPUS; mem=$APP_BOX_MEMORY_MAX
else
  app_cpus=; proxy_cpus=; mem=infinity
fi
octane_workers=$OCTANE_WORKERS; fpm_children=$FPM_CHILDREN; ae='strip'
while [ $# -gt 0 ]; do
  case "$1" in
    --app-cpus) app_cpus=$2; shift 2 ;;
    --proxy-cpus) proxy_cpus=$2; shift 2 ;;
    --mem) mem=$2; shift 2 ;;
    --octane-workers) octane_workers=$2; shift 2 ;;
    --fpm-children) fpm_children=$2; shift 2 ;;
    --accept-encoding) ae=$2; shift 2 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done

php=php$PHP_VERSION
systemctl stop bench-rust bench-go bench-octane "$php-fpm" nginx 2>/dev/null || true

# Limits: memory on the slice, vCPUs on each unit (children inherit them)
mkdir -p /etc/systemd/system/benchapp.slice.d
printf '[Slice]\nMemoryMax=%s\nMemorySwapMax=0\n' "$mem" > /etc/systemd/system/benchapp.slice.d/50-limits.conf
dropin() { # unit cpus slice
  mkdir -p "/etc/systemd/system/$1.d"
  printf '[Service]\nSlice=%s\nCPUAffinity=%s\n' "$3" "${2//,/ }" > "/etc/systemd/system/$1.d/50-bench.conf"
}
dropin bench-rust.service "$app_cpus" benchapp.slice
dropin bench-go.service "$app_cpus" benchapp.slice
dropin bench-octane.service "$app_cpus" benchapp.slice
dropin "$php-fpm.service" "$app_cpus" benchapp.slice
dropin nginx.service "$proxy_cpus" benchproxy.slice
systemctl daemon-reload

count_cpus() {
  local n=0 part parts
  IFS=, read -ra parts <<< "$1"
  for part in "${parts[@]}"; do
    if [[ $part == *-* ]]; then n=$((n + ${part#*-} - ${part%-*} + 1)); else n=$((n + 1)); fi
  done
  echo "$n"
}
if [ -n "$proxy_cpus" ]; then nginx_workers=$(count_cpus "$proxy_cpus"); else nginx_workers=auto; fi
sed -i -E "s/^worker_processes\s+[^;]+;/worker_processes $nginx_workers;/" /etc/nginx/nginx.conf

files=$here/../setup/files
case "$variant" in
  rust|go|octane)
    if [ "$ae" = strip ]; then ae_line='proxy_set_header Accept-Encoding "";'
    else ae_line='# Accept-Encoding passed to the app'; fi
    sed "s|@ACCEPT_ENCODING@|$ae_line|" "$files/nginx-proxy.conf" > /etc/nginx/sites-enabled/bench.conf ;;
  fpm)
    sed "s|@SRC_DIR@|$SRC_DIR|" "$files/nginx-fpm.conf" > /etc/nginx/sites-enabled/bench.conf
    sed "s|@FPM_CHILDREN@|$fpm_children|" "$files/fpm-pool.conf" > "/etc/php/$PHP_VERSION/fpm/pool.d/bench.conf" ;;
esac

if [ "$variant" = octane ]; then
  echo "OCTANE_WORKERS=$octane_workers" > /etc/bench/octane.env
  sed -i "s|^OCTANE_WORKERS=.*|OCTANE_WORKERS=$octane_workers|" "$SRC_DIR/laravel-php/.env"
  runuser -l bench -c "cd $SRC_DIR/laravel-php && php artisan config:cache -q"
fi

case "$variant" in
  rust) unit=bench-rust ;;
  go) unit=bench-go ;;
  octane) unit=bench-octane ;;
  fpm) unit=$php-fpm; "php-fpm$PHP_VERSION" -t 2>/dev/null ;;
esac
started=$(date +%s)
systemctl start "$unit"
nginx -t -q
systemctl start nginx

# Wait until the app answers through nginx
for i in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w '%{http_code}' "$ORIGIN/up" || true)
  [ "$code" = 200 ] && break
  [ "$i" = 60 ] && { echo "$variant did not answer /up (last: $code)" >&2; journalctl -u "$unit" -n 30 --no-pager >&2; exit 1; }
  sleep 1
done

# The k6 preflight needs: 200, JSON, gzip, Vary: Accept-Encoding, 50 rows
headers=$(curl -s -D - -o /tmp/bench-feed.gz -H 'Accept: application/json' -H 'Accept-Encoding: gzip' "$ORIGIN/api/v1/chirps")
echo "$headers" | grep -qi '^HTTP/1.1 200' || { echo "feed not 200" >&2; echo "$headers" >&2; exit 1; }
echo "$headers" | grep -qi '^content-encoding: gzip' || { echo "feed not gzipped" >&2; echo "$headers" >&2; exit 1; }
echo "$headers" | grep -qi '^vary:.*accept-encoding' || { echo "feed has no Vary: Accept-Encoding" >&2; echo "$headers" >&2; exit 1; }
rows=$(gzip -dc /tmp/bench-feed.gz | jq '.data | length')
[ "$rows" = 50 ] || { echo "feed has $rows rows, expected 50" >&2; exit 1; }
next=$(gzip -dc /tmp/bench-feed.gz | jq -r '.next_page_url')
case "$next" in
  "$ORIGIN/api/v1/chirps?page=2"|"/api/v1/chirps?page=2") ;;
  *) echo "next_page_url is $next, k6 expects $ORIGIN/api/v1/chirps?page=2" >&2; exit 1 ;;
esac

pid=$(systemctl show -p MainPID --value "$unit")
# Refuse to measure if the limits did not apply
cgroup=$(systemctl show -p ControlGroup --value "$unit")
[ "$cgroup" = "/benchapp.slice/$unit.service" ] || { echo "$unit runs in $cgroup, not benchapp.slice" >&2; exit 1; }
[ "$(systemctl show -p ControlGroup --value nginx)" = /benchproxy.slice/nginx.service ] || { echo "nginx is not in benchproxy.slice" >&2; exit 1; }
affinity=$(taskset -pc "$pid" | awk -F': ' '{print $2}')
if [ -n "$app_cpus" ] && [ "$affinity" != "$app_cpus" ]; then
  echo "$unit runs on vCPUs $affinity, expected $app_cpus" >&2; exit 1
fi
# Go sizes GOMAXPROCS from the affinity at start; the app logs it (main.go).
# It must equal the vCPUs the app may use, or Go runs more threads than vCPUs.
gomaxprocs=
if [ "$variant" = go ]; then
  gomaxprocs=$(journalctl -u "$unit" --since "@$started" --no-pager -o cat | grep -o 'GOMAXPROCS=[0-9]*' | tail -1 | cut -d= -f2)
  if [ -n "$app_cpus" ]; then want=$(count_cpus "$app_cpus"); else want=$(nproc); fi
  [ "$gomaxprocs" = "$want" ] || { echo "Go runs with GOMAXPROCS=${gomaxprocs:-unknown}, expected $want" >&2; exit 1; }
fi
jq -n \
  --arg variant "$variant" --arg role "$ROLE" --arg origin "$ORIGIN" --arg unit "$unit" \
  --arg app_cpus "$app_cpus" --arg proxy_cpus "$proxy_cpus" --arg mem "$mem" \
  --arg octane_workers "$octane_workers" --arg fpm_children "$fpm_children" \
  --arg accept_encoding "$ae" --arg nginx_workers "$nginx_workers" \
  --arg app_affinity "$affinity" \
  --arg app_threads "$(ls "/proc/$pid/task" | wc -l)" \
  --arg nproc "$(nproc)" --arg mem_total_kb "$(awk '/MemTotal/ {print $2}' /proc/meminfo)" \
  --arg cmdline "$(cat /proc/cmdline)" --arg official_commit "$OFFICIAL_COMMIT" \
  --arg php "$(cat "$INFO_DIR/php-version.txt" 2>/dev/null)" \
  --arg frankenphp "$(head -1 "$INFO_DIR/frankenphp-version.txt" 2>/dev/null)" \
  --arg rustc "$(tail -1 "$INFO_DIR/rustc-version.txt" 2>/dev/null)" \
  --arg laravel_rust "$(cat "$INFO_DIR/laravel-rust-version.txt" 2>/dev/null)" \
  --arg go "$(cat "$INFO_DIR/go-version.txt" 2>/dev/null)" \
  --arg laravel_go "$(head -1 "$INFO_DIR/laravel-go-version.txt" 2>/dev/null)" \
  --arg gomaxprocs "$gomaxprocs" \
  '{variant: $variant, role: $role, origin: $origin, unit: $unit,
    app_cpus: $app_cpus, proxy_cpus: $proxy_cpus, memory_max: $mem,
    octane_workers: ($octane_workers | tonumber), fpm_children: ($fpm_children | tonumber),
    accept_encoding: $accept_encoding, nginx_workers: $nginx_workers,
    app_affinity: $app_affinity, app_main_threads_at_start: ($app_threads | tonumber),
    nproc: ($nproc | tonumber), mem_total_kb: ($mem_total_kb | tonumber), kernel_cmdline: $cmdline,
    official_commit: $official_commit, php: $php, frankenphp: $frankenphp, rustc: $rustc,
    laravel_rust: $laravel_rust, go: $go, laravel_go: $laravel_go,
    gomaxprocs: (if $gomaxprocs == "" then null else ($gomaxprocs | tonumber) end)}'
