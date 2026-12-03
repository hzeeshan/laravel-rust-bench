# shellcheck shell=bash
# Shared settings. Sourced by every script, on the Mac and on the servers.
# Everything that decides a result is pinned here, so a run can be repeated.

# Hetzner
HC_CONTEXT=benchmarks          # hcloud context; the project holds nothing else
HC_LOCATION=hel1               # Helsinki; every server in the same location
HC_IMAGE=ubuntu-24.04
HC_SSH_KEY=${HC_SSH_KEY:-bench}  # name of your SSH key in the hcloud project
HC_LABEL=purpose=laravel-rust-bench
HC_FIREWALL=bench-ssh-only     # inbound: TCP 22 only. Private network traffic is not filtered
HC_NETWORK=bench-net
HC_NETWORK_RANGE=10.77.0.0/16
HC_SUBNET=10.77.1.0/24
HC_NETWORK_ZONE=eu-central
# No IPv6: nothing here uses it, and the project allows only 6 primary IPs
HC_WITHOUT_IPV6=true

# name:type:role:private_ip
# loadgen  runs k6 and nothing else; 2 vCPU / 8 GB like the official generator
# db       MySQL 8.4 for the app server (the official setup gives MySQL its own box)
# app      the clean app server; the app is pinned to 1 vCPU and 4 GiB like the official test
# vps      a cheap shared-vCPU VPS: nginx, app and MySQL on one box, as readers run it
SERVERS="
bench-k6:ccx13:loadgen:10.77.1.10
bench-db:ccx13:db:10.77.1.20
bench-app:ccx23:app:10.77.1.30
bench-vps:cx23:vps:10.77.1.40
"

# Upstream code under test
OFFICIAL_REPO=https://github.com/laravel/laravel-framework-benchmarking-2026.git
OFFICIAL_COMMIT=c506879610e97635bfc5c197125fce49c95023a2
# sha256 of k6/benchmark.js at OFFICIAL_COMMIT. k6/check.sh compares the local copy
OFFICIAL_K6_SHA256=29e9c9deea8cf5d71d650011139c5f516e92e4a97418e78d97a6c0bcaa8c0ead

# Tool versions (sha256 from the GitHub release asset digests, read 2026-12-02)
K6_VERSION=v2.3.0
K6_SHA256_amd64=39c3117b6af817592dcd0ce4242105c0a7af10948c2a425306f0be8f7a8a8ab1
K6_SHA256_arm64=5ca3433e8201da72a284aaa241a1bb5fb47f4abb4e384d39410ddd8062f49b90
# FrankenPHP 1.13.6 embeds PHP 8.5.13. 1.14.0 (the "latest" Octane downloads) ships
# PHP 8.6, but the official run used PHP 8.5, so pin the last 8.5 build.
FRANKENPHP_VERSION=v1.13.6
FRANKENPHP_SHA256_amd64=f0639ab1cdb0dd8c311c1d37b3278952b3c2b328106e09672b23f344f01d110a
FRANKENPHP_SHA256_arm64=6c73e46cd3475098f93d9f1565e1867fe8d034e688c463d0f6d869401521fd1c
PHP_VERSION=8.5                # PHP-FPM and the PHP CLI, from packages.sury.org
MYSQL_SERIES=mysql-8.4-lts     # from repo.mysql.com, like the official MySQL 8.4

# Laravel Go (go.laravel.com v0.1.1, pinned in apps/laravel-go/go.mod and
# go.sum). The official repo has no Laravel Go app; apps/laravel-go ports
# laravel-rust. Go from go.dev, sha256 from go.dev/dl/?mode=json (2026-12-03).
GO_VERSION=1.27.4
GO_SHA256_amd64=7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840
GO_SHA256_arm64=3392582988a273a87ab5043ee1b2c9c17a2c3c00580bf9326c47a2e0aaaeac92

# Laravel Rust crate. Empty: the official Cargo.lock as committed (0.1.0, the
# 2 Dec runs). Set: `cargo update -p laravel-rust --precise` before the build,
# which changes the official Cargo.lock. 0.1.5 (crates.io, 2026-12-03) carries
# a performance patch, so the Go runs compare against it.
RUST_LARAVEL_VERSION=0.1.5

# CPU plan on bench-app (4 vCPUs): the app gets one vCPU and a 4 GiB memory cap,
# like the official 1 vCPU / 4 GiB container. nginx (gzip, the job Cloud's edge
# did) gets its own vCPU, and everything else (sshd, journald, the sampler) the
# other two. setup/app.sh records which vCPUs share a physical core.
APP_BOX_APP_CPUS=0
APP_BOX_PROXY_CPUS=2
APP_BOX_SYSTEM_CPUS=1,3
APP_BOX_MEMORY_MAX=4G

# App settings copied from the official README
RUST_DB_MAX_CONNECTIONS=20
GO_DB_MAX_CONNECTIONS=20       # Laravel Go's default is 10; same pool as Rust
OCTANE_WORKERS=4
FPM_CHILDREN=8                 # starting point only; bench/matrix.sh calibrates it

# Paths on the servers
BENCH_DIR=/opt/bench           # this repo
SRC_DIR=/srv/official          # the official repo at OFFICIAL_COMMIT
GO_DIR=/srv/laravel-go         # apps/laravel-go, copied and built here
INFO_DIR=/root/bench-info      # hardware, versions, build times
SECRETS_DIR=/root/bench-secrets
RUNS_DIR=/root/bench-runs      # raw output before it is copied to the Mac

# Gross prices in hel1 (EUR, incl. 22% VAT), read with `hcloud server-type describe`
# and `hcloud api /pricing` on 2026-12-02. Used for "requests per euro".
PRICE_MONTH_cx23=6.6978
PRICE_MONTH_ccx13=44.5178
PRICE_MONTH_ccx23=89.0478
PRICE_MONTH_IPV4=0.61          # each server's primary IPv4, billed on top

# Look up one field of a SERVERS row by server name or role.
# server_field <name-or-role> <field: name|type|role|ip>
server_field() {
  echo "$SERVERS" | awk -F: -v key="$1" -v f="$2" '
    NF == 4 && ($1 == key || $3 == key) {
      if (f == "name") print $1; else if (f == "type") print $2;
      else if (f == "role") print $3; else if (f == "ip") print $4;
      exit
    }'
}
