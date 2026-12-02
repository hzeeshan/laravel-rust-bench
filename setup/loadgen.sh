#!/usr/bin/env bash
# Load generator: k6 at the version the official benchmark used, checksum verified.
set -euo pipefail
. "$(dirname "$0")/../config.sh"

case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  aarch64) arch=arm64 ;;
  *) echo "unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac
sha_var="K6_SHA256_$arch"
asset="k6-$K6_VERSION-linux-$arch"

if ! /usr/local/bin/k6 version 2>/dev/null | grep -q "${K6_VERSION#v}"; then
  tmp=$(mktemp -d)
  curl -fsSL "https://github.com/grafana/k6/releases/download/$K6_VERSION/$asset.tar.gz" -o "$tmp/k6.tgz"
  echo "${!sha_var}  $tmp/k6.tgz" | sha256sum -c - >/dev/null
  tar -xzf "$tmp/k6.tgz" -C "$tmp" --strip-components=1 "$asset/k6"
  install -m 755 "$tmp/k6" /usr/local/bin/k6
  rm -rf "$tmp"
fi

/usr/local/bin/k6 version > "$INFO_DIR/k6-version.txt"
cat "$INFO_DIR/k6-version.txt"
