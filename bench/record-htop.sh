#!/usr/bin/env bash
# record-htop.sh <name> [seconds]: run htop (1 s refresh) in a detached
# 110x28 tmux window and capture the screen, colours included, once a second
# for N seconds (default 60). Frames go to /root/rec/<name>.frames, each after
# a line "@@FRAME <seconds since start>". analyze/htop-gif.py makes the GIF.
set -eu
name=${1:?name}; secs=${2:-60}
out=/root/rec/$name.frames
mkdir -p /root/rec /root/.config/htop; : > "$out"
# One line per program (no threads), short names, busiest first
cat > /root/.config/htop/htoprc <<'RC'
hide_kernel_threads=1
hide_userland_threads=1
show_program_path=0
tree_view=0
RC
tmux kill-session -t "rec-$name" 2>/dev/null || true
tmux new-session -d -s "rec-$name" -x 110 -y 28 "htop -d 10"
sleep 2
start=$(date +%s.%N)
for _ in $(seq 1 "$secs"); do
  printf '@@FRAME %s\n' "$(echo "$(date +%s.%N) - $start" | bc)" >> "$out"
  tmux capture-pane -t "rec-$name" -e -p >> "$out"
  sleep 1
done
tmux kill-session -t "rec-$name"
