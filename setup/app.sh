#!/usr/bin/env bash
# App server (bench-app and bench-vps): PHP 8.5 CLI and FPM, Composer, nginx,
# Rust, Go, the official repo at its pinned commit, the official apps and the
# Laravel Go port (apps/laravel-go) built and migrated, and the systemd units
# that bench/switch.sh starts one at a time.
# Build times go to $INFO_DIR/builds.txt.
#   setup/app.sh <db-host>    MySQL on another box: TLS for both apps
#   setup/app.sh socket       MySQL on this box: the Unix socket for both apps
# FORCE_BUILD=1 rebuilds and re-times the apps when they are built already.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/../config.sh"
db_host=${1:?db host}
role=$(cat "$INFO_DIR/role")
origin="http://$(server_field "$role" ip)"
pw=$(cat "$SECRETS_DIR/db_password")
export DEBIAN_FRONTEND=noninteractive
# bench/provision.sh runs this under systemd-run, which sets no HOME, and the
# Composer installer refuses to run without one
export HOME=${HOME:-/root}
. /etc/os-release

case "$(uname -m)" in
  x86_64) arch=amd64; fp_arch=x86_64 ;;
  aarch64) arch=arm64; fp_arch=aarch64 ;;
  *) echo "unsupported architecture" >&2; exit 1 ;;
esac

as_bench() { runuser -l bench -c "$*"; }

# --- Packages ---------------------------------------------------------------
install -d -m 755 /etc/apt/keyrings
if [ ! -f /etc/apt/sources.list.d/sury-php.list ]; then
  curl -fsSL https://packages.sury.org/php/apt.gpg -o /etc/apt/keyrings/sury-php.gpg
  echo "deb [signed-by=/etc/apt/keyrings/sury-php.gpg] https://packages.sury.org/php/ $VERSION_CODENAME main" \
    > /etc/apt/sources.list.d/sury-php.list
fi
apt-get update -qq
p="php$PHP_VERSION"
apt-get install -y -qq --no-install-recommends nginx build-essential pkg-config libssl-dev \
  sqlite3 "$p-cli" "$p-fpm" "$p-mysql" "$p-sqlite3" "$p-mbstring" "$p-xml" "$p-curl" \
  "$p-zip" "$p-bcmath" "$p-intl" >/dev/null

# nginx and FPM only run when bench/switch.sh starts them
systemctl disable --now nginx "$p-fpm" >/dev/null 2>&1 || true
rm -f /etc/nginx/sites-enabled/default
[ -f "/etc/php/$PHP_VERSION/fpm/pool.d/www.conf" ] && \
  mv "/etc/php/$PHP_VERSION/fpm/pool.d/www.conf" "/etc/php/$PHP_VERSION/fpm/pool.d/www.conf.disabled"

# Production OPcache for FPM, as a careful VPS owner sets it
cat > "/etc/php/$PHP_VERSION/fpm/conf.d/90-bench.ini" <<'EOF'
opcache.enable=1
opcache.memory_consumption=256
opcache.interned_strings_buffer=16
opcache.max_accelerated_files=20000
opcache.validate_timestamps=0
realpath_cache_size=4096K
realpath_cache_ttl=600
EOF

# nginx: enough connections for k6's 1,500 VUs (each needs two)
sed -i -E 's/^(\s*)worker_connections\s+[0-9]+;/\1worker_connections 16384;/' /etc/nginx/nginx.conf
grep -q '^worker_rlimit_nofile' /etc/nginx/nginx.conf || \
  sed -i '1i worker_rlimit_nofile 65535;' /etc/nginx/nginx.conf

# Composer, installer signature checked
if ! command -v composer >/dev/null; then
  expected=$(curl -fsSL https://composer.github.io/installer.sig)
  curl -fsSL https://getcomposer.org/installer -o /tmp/composer-setup.php
  actual=$(php -r "echo hash_file('sha384', '/tmp/composer-setup.php');")
  [ "$expected" = "$actual" ] || { echo "composer installer checksum mismatch" >&2; exit 1; }
  php /tmp/composer-setup.php --quiet --install-dir=/usr/local/bin --filename=composer
  rm -f /tmp/composer-setup.php
fi

# --- User, Rust, source ----------------------------------------------------
id bench >/dev/null 2>&1 || useradd --create-home --shell /bin/bash bench
if [ ! -x /home/bench/.cargo/bin/rustup ]; then
  as_bench "curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain none" >/dev/null
fi
if [ ! -d "$SRC_DIR/.git" ]; then
  install -d -o bench -g bench "$SRC_DIR"
  as_bench "git clone -q $OFFICIAL_REPO $SRC_DIR"
fi
as_bench "cd $SRC_DIR && git fetch -q origin && git checkout -q $OFFICIAL_COMMIT"
# The toolchain pinned in laravel-rust/rust-toolchain.toml
as_bench "cd $SRC_DIR/laravel-rust && . ~/.cargo/env && (rustup toolchain install 2>/dev/null || rustup show) >/dev/null && rustc --version" \
  > "$INFO_DIR/rustc-version.txt"
# A newer laravel-rust than the official Cargo.lock pins (see config.sh). The
# lock change is the only change to the official repo; the diff is recorded.
if [ -n "${RUST_LARAVEL_VERSION:-}" ]; then
  as_bench "cd $SRC_DIR/laravel-rust && . ~/.cargo/env && cargo update -q -p laravel-rust --precise $RUST_LARAVEL_VERSION"
fi
as_bench "cd $SRC_DIR && git diff -- laravel-rust/Cargo.lock" > "$INFO_DIR/rust-cargo-lock.diff"
awk '/^name = "laravel-rust"$/ {getline; gsub(/version = |"/, ""); print; exit}' \
  "$SRC_DIR/laravel-rust/Cargo.lock" > "$INFO_DIR/laravel-rust-version.txt"
echo "laravel-rust crate: $(cat "$INFO_DIR/laravel-rust-version.txt")"

# FrankenPHP, pinned (see config.sh); Octane finds it in the app's base path
fp="$SRC_DIR/laravel-php/frankenphp"
sha_var="FRANKENPHP_SHA256_$arch"
if ! { [ -x "$fp" ] && echo "${!sha_var}  $fp" | sha256sum -c - >/dev/null 2>&1; }; then
  curl -fsSL "https://github.com/php/frankenphp/releases/download/$FRANKENPHP_VERSION/frankenphp-linux-$fp_arch" -o "$fp"
  echo "${!sha_var}  $fp" | sha256sum -c - >/dev/null
  chmod 755 "$fp"; chown bench:bench "$fp"
fi
"$fp" version > "$INFO_DIR/frankenphp-version.txt"

# Go, pinned (see config.sh), and the Laravel Go port copied out of this repo
# (which is read-only in the local dry run)
if ! { [ -x /usr/local/go/bin/go ] && /usr/local/go/bin/go version | grep -q "go$GO_VERSION "; }; then
  sha_var="GO_SHA256_$arch"
  curl -fsSL "https://go.dev/dl/go$GO_VERSION.linux-$arch.tar.gz" -o /tmp/go.tgz
  echo "${!sha_var}  /tmp/go.tgz" | sha256sum -c - >/dev/null
  rm -rf /usr/local/go && tar -C /usr/local -xzf /tmp/go.tgz && rm -f /tmp/go.tgz
fi
/usr/local/go/bin/go version > "$INFO_DIR/go-version.txt"
install -d -o bench -g bench "$GO_DIR"
rsync -a --delete --exclude /chirper-laravel-go --exclude /storage/ "$here/../apps/laravel-go/" "$GO_DIR/"
install -d "$GO_DIR/storage/logs"
chown -R bench:bench "$GO_DIR"
# GOTOOLCHAIN=local: never download another toolchain; -mod=readonly: go.sum as committed
go_env='export PATH=/usr/local/go/bin:$PATH GOTOOLCHAIN=local GOFLAGS=-mod=readonly'

# --- Environment -------------------------------------------------------------
install -d -m 750 -g bench /etc/bench
rust_key_file=$SECRETS_DIR/rust_app_key
[ -s "$rust_key_file" ] || (umask 077; printf 'base64:%s\n' "$(openssl rand -base64 32)" > "$rust_key_file")
# DB connections, the same kind for both apps (README: "MySQL and TLS").
# Laravel Rust's driver (sqlx) cannot log in to MySQL 8.4 over plain TCP, and
# PDO does not use TLS unless told to, so: TLS for both, or the socket for both.
sock=/var/run/mysqld/mysqld.sock
ca=/etc/bench/mysql-ca.pem
if [ "$db_host" = socket ]; then
  rust_db_url="mysql://bench:$pw@localhost/chirper_rust?socket=$sock"
else
  install -m 644 "$SECRETS_DIR/mysql-ca.pem" "$ca"
  rust_db_url="mysql://bench:$pw@$db_host:3306/chirper_rust?ssl-mode=verify_ca&ssl-ca=$ca"
fi
cat > /etc/bench/rust.env <<EOF
APP_ENV=production
APP_DEBUG=false
APP_KEY=$(cat "$rust_key_file")
APP_URL=$origin
DB_CONNECTION=mysql
DATABASE_URL="$rust_db_url"
DB_MAX_CONNECTIONS=$RUST_DB_MAX_CONNECTIONS
LOG_CHANNEL=stderr
LOG_LEVEL=warning
SERVER_HOST=127.0.0.1
SERVER_PORT=8000
EOF
# Laravel Go: the same database, pool size and transport as Rust. Over the
# network, go-sql-driver's tls=true checks the certificate against the system
# roots and the host name; SSL_CERT_FILE makes the throwaway CA the only root.
# On the same box, the socket. Both need apps/laravel-go/mysqlpatch.
go_key_file=$SECRETS_DIR/go_app_key
[ -s "$go_key_file" ] || (umask 077; printf 'base64:%s\n' "$(openssl rand -base64 32)" > "$go_key_file")
if [ "$db_host" = socket ]; then
  go_db_url="mysql://bench:$pw@localhost/chirper_go?socket=$sock"
  go_tls_line=
else
  go_db_url="mysql://bench:$pw@$db_host:3306/chirper_go?tls=true"
  go_tls_line="SSL_CERT_FILE=$ca"
fi
cat > /etc/bench/go.env <<EOF
APP_ENV=production
APP_DEBUG=false
APP_KEY=$(cat "$go_key_file")
APP_URL=$origin
DATABASE_URL="$go_db_url"
DB_MAX_CONNECTIONS=$GO_DB_MAX_CONNECTIONS
LOG_CHANNEL=stderr
LOG_LEVEL=warning
SERVER_HOST=127.0.0.1
SERVER_PORT=8000
$go_tls_line
EOF
echo "OCTANE_WORKERS=$OCTANE_WORKERS" > /etc/bench/octane.env
cat > /etc/bench/host.env <<EOF
ROLE=$role
ORIGIN=$origin
DB_HOST=$db_host
EOF
chown root:bench /etc/bench/*.env; chmod 640 /etc/bench/*.env

php_env="$SRC_DIR/laravel-php/.env"
[ -f "$php_env" ] || as_bench "cp $SRC_DIR/laravel-php/.env.example $php_env"
setenv() { # key value: replace the KEY= line or append it
  if grep -q "^$1=" "$php_env"; then sed -i "s|^$1=.*|$1=$2|" "$php_env"; else echo "$1=$2" >> "$php_env"; fi
}
setenv APP_ENV production
setenv APP_DEBUG false
setenv APP_URL "$origin"
setenv LOG_CHANNEL stderr
setenv LOG_LEVEL warning
setenv DB_CONNECTION mysql
if [ "$db_host" = socket ]; then
  setenv DB_HOST localhost
  setenv DB_SOCKET "$sock"
else
  setenv DB_HOST "$db_host"
  setenv DB_PORT 3306
  setenv MYSQL_ATTR_SSL_CA "$ca"
fi
setenv DB_DATABASE chirper_php
setenv DB_USERNAME bench
setenv DB_PASSWORD "$pw"
setenv OCTANE_SERVER frankenphp
setenv OCTANE_WORKERS "$OCTANE_WORKERS"
setenv BENCHMARK_CPU_PROFILE false
chown bench:bench "$php_env"; chmod 600 "$php_env"

# --- Builds, timed -----------------------------------------------------------
builds=$INFO_DIR/builds.txt
[ -f "$builds" ] && [ "${FORCE_BUILD:-}" != 1 ] || \
  echo "# builds on $(hostname), $(nproc) vCPUs, $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$builds"
timed() { # label command...
  local t0 t1; t0=$(date +%s.%N)
  "${@:2}"
  t1=$(date +%s.%N)
  printf '%s %.1f s\n' "$1" "$(echo "$t1 - $t0" | bc -l)" | tee -a "$builds"
}

bin="$SRC_DIR/laravel-rust/target/release/chirper-laravel-rust"
# Each app is built when its output is missing (or with FORCE_BUILD=1)
rust_built=$INFO_DIR/laravel-rust-built.txt
if [ ! -x "$bin" ] || [ "${FORCE_BUILD:-}" = 1 ] || ! cmp -s "$rust_built" "$INFO_DIR/laravel-rust-version.txt"; then
  # Rust: dependencies downloaded first, then a clean release build (compile only)
  as_bench "cd $SRC_DIR/laravel-rust && . ~/.cargo/env && cargo fetch --locked -q"
  as_bench "cd $SRC_DIR/laravel-rust && . ~/.cargo/env && cargo clean -q"
  timed rust_release_build as_bench "cd $SRC_DIR/laravel-rust && . ~/.cargo/env && cargo build --release --locked -q"
  echo "rust_binary_bytes $(stat -c %s "$bin")" | tee -a "$builds"
  cp "$INFO_DIR/laravel-rust-version.txt" "$rust_built"
fi
gobin="$GO_DIR/chirper-laravel-go"
if [ ! -x "$gobin" ] || [ "${FORCE_BUILD:-}" = 1 ]; then
  # Go: modules downloaded first, then a build with an empty build cache
  # (compile only), with the command from Laravel Go's deployment guide
  as_bench "$go_env; cd $GO_DIR && go mod download && go mod verify >/dev/null"
  as_bench "$go_env; go clean -cache"
  timed go_build as_bench "$go_env; cd $GO_DIR && go build -o chirper-laravel-go ."
  echo "go_binary_bytes $(stat -c %s "$gobin")" | tee -a "$builds"
fi
as_bench "$go_env; cd $GO_DIR && go list -m go.laravel.com github.com/go-sql-driver/mysql" > "$INFO_DIR/laravel-go-version.txt"
if [ ! -f "$SRC_DIR/laravel-php/vendor/autoload.php" ] || [ "${FORCE_BUILD:-}" = 1 ]; then
  # PHP: the official Cloud build command (Composer downloads included)
  as_bench "rm -rf $SRC_DIR/laravel-php/vendor"
  timed php_composer_install as_bench "cd $SRC_DIR/laravel-php && composer install --no-dev --prefer-dist --optimize-autoloader --no-interaction -q"
  echo "php_vendor_bytes $(du -sb "$SRC_DIR/laravel-php/vendor" | cut -f1)" | tee -a "$builds"
fi
grep -q '^APP_KEY=base64:' "$php_env" || as_bench "cd $SRC_DIR/laravel-php && php artisan key:generate --force -q"
timed php_config_route_cache as_bench "cd $SRC_DIR/laravel-php && php artisan config:cache -q && php artisan route:cache -q"
php -v | head -1 > "$INFO_DIR/php-version.txt"

# --- Migrations (the official dataset: 10 authors, 200 chirps) ---------------
as_bench "set -a; . /etc/bench/rust.env; set +a; cd $SRC_DIR/laravel-rust && $bin migrate --force"
as_bench "cd $SRC_DIR/laravel-php && php artisan migrate --force"
as_bench "set -a; . /etc/bench/go.env; set +a; cd $GO_DIR && $gobin migrate --force"

# --- systemd -----------------------------------------------------------------
for s in benchapp benchproxy; do
  printf '[Slice]\nCPUAccounting=yes\nMemoryAccounting=yes\n' > "/etc/systemd/system/$s.slice"
done
cat > /etc/systemd/system/bench-rust.service <<EOF
[Unit]
Description=Laravel Rust, official chirper app
After=network-online.target

[Service]
User=bench
Group=bench
WorkingDirectory=$SRC_DIR/laravel-rust
EnvironmentFile=/etc/bench/rust.env
ExecStart=$bin serve
Restart=on-failure
LimitNOFILE=1048576
TimeoutStopSec=30
EOF
cat > /etc/systemd/system/bench-go.service <<EOF
[Unit]
Description=Laravel Go, port of the official chirper app
After=network-online.target

[Service]
User=bench
Group=bench
WorkingDirectory=$GO_DIR
EnvironmentFile=/etc/bench/go.env
ExecStart=$gobin
Restart=on-failure
LimitNOFILE=1048576
TimeoutStopSec=30
EOF
cat > /etc/systemd/system/bench-octane.service <<EOF
[Unit]
Description=Laravel PHP on Octane + FrankenPHP, official chirper app
After=network-online.target

[Service]
User=bench
Group=bench
WorkingDirectory=$SRC_DIR/laravel-php
EnvironmentFile=/etc/bench/octane.env
ExecStart=/usr/bin/php$PHP_VERSION artisan octane:start --server=frankenphp --host=127.0.0.1 --port=8000 --workers=\${OCTANE_WORKERS}
Restart=on-failure
LimitNOFILE=1048576
TimeoutStopSec=30
EOF
systemctl daemon-reload

as_bench "cd $SRC_DIR && git status --short" > "$INFO_DIR/official-repo-status.txt"
echo "app setup done ($role); builds:"
cat "$builds"
