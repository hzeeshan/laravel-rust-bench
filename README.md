# Laravel Rust vs Laravel PHP on Hetzner

An independent repeat of the [official Laravel Rust benchmark](https://laravel.com/blog/laravel-rust-benchmark)
([repo](https://github.com/laravel/laravel-framework-benchmarking-2026), by Sam Rose) on
plain VPS servers, extended with the setup most VPS owners run: nginx and PHP-FPM.

The official apps and the official k6 workload are used unchanged. Everything
that decides a result is pinned in [config.sh](config.sh). The result tables are
in [results/RESULTS.md](results/RESULTS.md).

## What is compared

| Part | Box | Variants | Question |
|---|---|---|---|
| 1. Replication | `bench-app`, app pinned to 1 dedicated vCPU and 4 GiB | Laravel Rust, Octane + FrankenPHP | Do the official numbers hold on a VPS? |
| 2. Real data | same | Rust and PHP ports of a real app's read path | Not built yet, see "Open items" |
| 3. PHP-FPM | same | nginx + PHP-FPM | What does the usual VPS setup do? |
| 4. Small VPS | `bench-vps`, everything on one box | all three | What does a EUR 7 VPS serve? And booted as 1 vCPU / 1 GB? |

Each run reports, like the official post: the best 10-second window with no
HTTP failures (ramp), p50, p95 and p99 latency, peak app CPU and memory,
and for the VPS: requests per euro per month.

## Servers

All in Hetzner `hel1`, Ubuntu 24.04, in a spread placement group (each on a
different physical host), on a private network. The firewall allows SSH only.

| Server | Type | Role | EUR/hour |
|---|---|---|---|
| bench-k6 | ccx13, 2 dedicated vCPU, 8 GB | k6 only | 0.0714 |
| bench-db | ccx13, 2 dedicated vCPU, 8 GB | MySQL 8.4 for bench-app | 0.0714 |
| bench-app | ccx23, 4 dedicated vCPU, 16 GB | app on 1 vCPU, nginx on another | 0.1427 |
| bench-vps | cx23, 2 shared vCPU, 4 GB | nginx, app and MySQL together | 0.0107 |

Plus EUR 0.001 per hour for each primary IPv4. Total EUR 0.30 per hour, gross
(22% VAT). The new project's limit allows 8 dedicated vCPUs, so the load
generator got the official generator's size and the app box kept its four. Prices from `hcloud`, 2026-12-02. `infra/create.sh` prints them live.

## Differences from the official setup, and why

| Official (Laravel Cloud) | Here | Why |
|---|---|---|
| App container with 1 vCPU / 4 GiB | App's systemd units pinned to vCPU 0 (`CPUAffinity`), slice capped at 4G (`MemoryMax`) | Same budget on a VPS. Rust's thread count and Go's GOMAXPROCS follow the affinity |
| Cloud's edge does TLS and gzip | nginx on its own vCPU does gzip, plain HTTP on the private network | The k6 preflight requires gzip. Neither app compresses by itself except Octane's Caddyfile (`encode zstd br gzip`). nginx drops `Accept-Encoding` towards the app by default, so no variant compresses on the app's vCPU. `matrix.sh app-gzip` measures Octane compressing in the app |
| k6 on 2 vCPU / 8 GiB arm64 | k6 on 2 dedicated vCPU / 8 GB x86 | Same size. Its CPU is sampled, to show it was not the limit |
| MySQL 8.4 Pro 4 GiB per app | MySQL 8.4 LTS on bench-db, one database per app | Same version, own box |
| PHP 8.5 on Cloud's Octane runtime | FrankenPHP 1.13.6 static binary (PHP 8.5.13), PHP 8.5 FPM from packages.sury.org | 1.14.0, which Octane downloads by default, ships PHP 8.6 |
| HTTPS origin required by `run.sh` | `bench/k6-run.sh`: same flags and output, accepts `http://` | Private network, no TLS |

Settings copied from the official README: `OCTANE_WORKERS=4`,
`DB_MAX_CONNECTIONS=20` for Rust, `APP_ENV=production`, `LOG_LEVEL=warning`,
the 10 authors and 200 chirps from the migrations.

PHP-FPM uses `pm = static`. Its worker count is measured first
(`matrix.sh fpm-calibrate`).
OPcache: on, `validate_timestamps=0`.

**MySQL and TLS.** Both apps reach MySQL the same way. Laravel Rust's driver
(sqlx 0.9, built without its `rsa` feature) cannot log in to MySQL 8.4 over
plain TCP, so it uses TLS whenever MySQL offers it. PDO uses no TLS unless
`MYSQL_ATTR_SSL_CA` is set. So:

- bench-app to bench-db: TLS for both, with the certificate checked. MySQL gets
  a certificate for its private IP from a throwaway CA (`setup/db.sh`), because
  PDO rejects the auto-generated one (it names no host). Rust:
  `ssl-mode=verify_ca`; PHP: `MYSQL_ATTR_SSL_CA`.
- bench-vps: MySQL on the same box, both apps on the Unix socket, no TLS.

## Run it

```bash
infra/create.sh                    # prints the plan and price, creates nothing
CONFIRM=yes infra/create.sh        # creates the servers (costs money)
bench/provision.sh                 # sets up every server, about 15 minutes
bench/matrix.sh replicate          # then the other phases, see bench/matrix.sh
analyze/report.py results/runs     # the table, also in results/report.md
CONFIRM=yes infra/destroy.sh       # deletes everything with the bench label
```

One run by hand:

```bash
bench/run.sh app rust ramp
bench/run.sh app fpm hold --rate 100 --label c16 -- --fpm-children 16
```

Phases and their length are listed at the top of [bench/matrix.sh](bench/matrix.sh).
The full plan takes about 10 hours of runs, so about EUR 3.

### Local dry run

The same scripts run against Docker containers with systemd, on the same
private IPs, before any server is paid for:

```bash
local/up.sh
TRANSPORT=docker bench/provision.sh bench-k6 bench-db bench-app
TRANSPORT=docker COOLDOWN=5 bench/run.sh app rust hold --rate 20 --duration 30s
local/down.sh
```

## Layout

| Path | What |
|---|---|
| `config.sh` | Servers, pinned versions and commits, prices |
| `infra/` | Create and delete the Hetzner resources |
| `setup/` | Server setup per role; nginx and FPM templates in `setup/files/` |
| `bench/` | `provision.sh`, `run.sh` (one run), `matrix.sh` (the plan), `switch.sh`, `sample.sh`, `k6-run.sh` |
| `k6/` | `benchmark.js` (official, checked by sha256), `benchmark-extended.js` (adds `hold`, `ramp500`, `ramp4k`) |
| `analyze/` | `analyze.py` (one run, official method), `report.py` (all runs), `results-table.py` (`results/RESULTS.md`) |
| `results/` | `RESULTS.md` (the tables), `runs/<id>/` raw data and `summary.json`, `servers/` hardware and versions, `screenshots/` k6 reports, `recordings/` htop during the 1 vCPU runs |

Each run directory holds the k6 output (`summary.txt`, `report.html`,
`samples.json.gz`), 1-second CPU and memory samples from every box
(`sample-*.csv`), the app's settings as applied (`settings.json`), its journal,
restarts and OOM kills.

`samples.json.gz` is not in this repo: it is up to 190 MB per run. `summary.json`
holds what `analyze.py` computed from it.

## Open items

- Part 2, real data: the same test with a real app's read path, ported to
  Laravel Rust. Not built yet.
- The local dry run uses Ubuntu's MySQL 8.0: Oracle publishes MySQL 8.4 for
  amd64 only. `setup/db.sh` stops on an x86 server that does not get 8.4.
