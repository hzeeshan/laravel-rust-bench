#!/usr/bin/env bash
# Writes one CSV line per second until stopped: raw counters only, so the
# sampler costs almost nothing. analyze/analyze.py turns them into CPU % and MiB.
#
#   sample.sh <out.csv> [name=/sys/fs/cgroup/<path> ...]
#
# Columns: t (unix seconds), cpu_total and cpu_idle (jiffies, whole machine),
# mem_available_kb, then per cgroup: <name>_usage_usec, <name>_mem_bytes,
# <name>_anon_bytes. A cgroup that does not exist yet gives empty fields.
set -u
out=${1:?out.csv}; shift
names=(); paths=()
for arg in "$@"; do names+=("${arg%%=*}"); paths+=("${arg#*=}"); done

mkdir -p "$(dirname "$out")"
{
  printf 't,cpu_total,cpu_idle,mem_available_kb'
  for n in "${names[@]}"; do printf ',%s_usage_usec,%s_mem_bytes,%s_anon_bytes' "$n" "$n" "$n"; done
  printf '\n'
} > "$out"

while :; do
  t=$EPOCHREALTIME
  read -r _ u n s i iw irq sirq st _ < /proc/stat
  total=$((u + n + s + i + iw + irq + sirq + st)); idle=$((i + iw))
  avail=
  while read -r k v _; do [ "$k" = MemAvailable: ] && { avail=$v; break; }; done < /proc/meminfo
  line="$t,$total,$idle,$avail"
  for p in "${paths[@]}"; do
    usage=; memb=; anon=
    if [ -r "$p/cpu.stat" ]; then
      read -r _ usage < "$p/cpu.stat"            # first line: usage_usec
      read -r memb < "$p/memory.current" 2>/dev/null
      read -r _ anon < "$p/memory.stat" 2>/dev/null   # first line: anon
    fi
    line="$line,$usage,$memb,$anon"
  done
  echo "$line" >> "$out"
  sleep 1
done
