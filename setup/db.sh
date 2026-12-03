#!/usr/bin/env bash
# MySQL 8.4 LTS from Oracle's APT repo, like the official benchmark's MySQL 8.4.
# Defaults otherwise, as a reader would install it.
#   setup/db.sh <bind-address> <client-host>
#   bench-db:  setup/db.sh 10.77.1.20 '10.77.1.%'
#   bench-vps: setup/db.sh 127.0.0.1 localhost   (the apps use the Unix socket)
# Needs $SECRETS_DIR/db_password (bench/provision.sh puts it there).
set -euo pipefail
. "$(dirname "$0")/../config.sh"
bind=${1:?bind address}
client=${2:?client host}
pw=$(cat "$SECRETS_DIR/db_password")
export DEBIAN_FRONTEND=noninteractive

if ! command -v mysqld >/dev/null; then
  install -d -m 755 /etc/apt/keyrings
  # Oracle's current signing key (MySQL 8.4 packages from 2025 on)
  curl -fsSL https://repo.mysql.com/RPM-GPG-KEY-mysql-2025 | gpg --dearmor --yes -o /etc/apt/keyrings/mysql.gpg
  . /etc/os-release
  echo "deb [signed-by=/etc/apt/keyrings/mysql.gpg] http://repo.mysql.com/apt/ubuntu $VERSION_CODENAME $MYSQL_SERIES" \
    > /etc/apt/sources.list.d/mysql.list
  # Empty root password: root logs in through the local socket only
  debconf-set-selections <<'EOF'
mysql-community-server mysql-community-server/root-pass password
mysql-community-server mysql-community-server/re-root-pass password
EOF
  apt-get update -qq
  apt-get install -y -qq mysql-server >/dev/null
fi

# Oracle's repo has amd64 only. On arm64 (the local dry run on a Mac) apt falls
# back to Ubuntu's MySQL 8.0, which is fine for testing the scripts and wrong
# for a measurement.
if ! mysqld --version | grep -q ' 8\.4\.'; then
  if [ "$(uname -m)" = x86_64 ]; then
    echo "expected MySQL 8.4, got: $(mysqld --version)" >&2; exit 1
  fi
  echo "warning: $(mysqld --version) (no MySQL 8.4 for $(uname -m)); dry run only" >&2
fi

# Over the network both apps use TLS and check the certificate (README: MySQL
# and TLS). MySQL's auto-generated certificate names no host, which PDO rejects,
# so issue one for the private IP from a throwaway CA.
tls=/etc/mysql/bench-tls
tls_conf=
if [ "$bind" != 127.0.0.1 ]; then
  if [ ! -s "$tls/server-cert.pem" ]; then
    install -d -m 750 -g mysql "$tls"
    openssl req -x509 -newkey rsa:2048 -nodes -days 60 -subj "/CN=bench-mysql-ca" \
      -keyout "$tls/ca-key.pem" -out "$tls/ca.pem" 2>/dev/null
    openssl req -newkey rsa:2048 -nodes -subj "/CN=$bind" \
      -keyout "$tls/server-key.pem" -out "$tls/server.csr" 2>/dev/null
    printf 'subjectAltName=IP:%s\n' "$bind" > "$tls/ext.cnf"
    openssl x509 -req -in "$tls/server.csr" -CA "$tls/ca.pem" -CAkey "$tls/ca-key.pem" \
      -CAcreateserial -days 60 -extfile "$tls/ext.cnf" -out "$tls/server-cert.pem" 2>/dev/null
    chgrp mysql "$tls"/*.pem; chmod 640 "$tls"/*-key.pem
  fi
  install -m 644 "$tls/ca.pem" "$INFO_DIR/mysql-ca.pem"
  tls_conf="ssl_ca = $tls/ca.pem
ssl_cert = $tls/server-cert.pem
ssl_key = $tls/server-key.pem"
fi

# Named zz- so it is read after the package's mysqld.cnf (bind-address = 127.0.0.1)
rm -f /etc/mysql/mysql.conf.d/90-bench.cnf
cat > /etc/mysql/mysql.conf.d/zz-bench.cnf <<EOF
[mysqld]
bind-address = $bind
mysqlx = OFF
skip-name-resolve = ON
# Room for every app's pool and Octane's and FPM's workers at once
max_connections = 1000
$tls_conf
EOF
systemctl restart mysql
systemctl enable mysql >/dev/null 2>&1

mysql -uroot <<SQL
CREATE DATABASE IF NOT EXISTS chirper_rust;
CREATE DATABASE IF NOT EXISTS chirper_php;
CREATE DATABASE IF NOT EXISTS chirper_go;
CREATE USER IF NOT EXISTS 'bench'@'$client' IDENTIFIED BY '$pw';
ALTER USER 'bench'@'$client' IDENTIFIED BY '$pw';
GRANT ALL PRIVILEGES ON chirper_rust.* TO 'bench'@'$client';
GRANT ALL PRIVILEGES ON chirper_php.* TO 'bench'@'$client';
GRANT ALL PRIVILEGES ON chirper_go.* TO 'bench'@'$client';
FLUSH PRIVILEGES;
SQL

{
  mysqld --version
  mysql -uroot -N -e "SELECT @@version, @@innodb_buffer_pool_size, @@max_connections, @@have_ssl, @@default_authentication_plugin" 2>/dev/null \
    || mysql -uroot -N -e "SELECT @@version, @@innodb_buffer_pool_size, @@max_connections"
} > "$INFO_DIR/mysql-version.txt"
cat "$INFO_DIR/mysql-version.txt"
