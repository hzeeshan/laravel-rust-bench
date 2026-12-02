#!/usr/bin/env python3
"""Turn an htop recording from bench/record-htop.sh into a GIF for the post.

    analyze/htop-gif.py <name.frames> <out.gif> [agg options...]

Each frame becomes one screen redraw at its real time offset (asciicast v2),
and agg renders the cast. Needs agg (brew install agg).
"""
import json
import os
import subprocess
import sys
import tempfile

COLS, ROWS = 110, 28


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    frames, current = [], None
    with open(sys.argv[1], encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("@@FRAME "):
                current = [float(line.split()[1]), []]
                frames.append(current)
            elif current is not None:
                current[1].append(line)
    if not frames:
        raise SystemExit("no frames in " + sys.argv[1])
    cast = tempfile.NamedTemporaryFile("w", suffix=".cast", delete=False)
    cast.write(json.dumps({"version": 2, "width": COLS, "height": ROWS}) + "\n")
    t0 = frames[0][0]
    for t, lines in frames:
        # Reset colours at each line end, or a highlight bleeds into the next line
        screen = "\x1b[0m\x1b[H\x1b[2J" + "\x1b[0m\r\n".join(lines[:ROWS]) + "\x1b[0m"
        cast.write(json.dumps([round(t - t0, 3), "o", screen]) + "\n")
    # hold the last frame for a second
    cast.write(json.dumps([round(frames[-1][0] - t0 + 1, 3), "o", ""]) + "\n")
    cast.close()
    subprocess.run(["agg", "--font-size", "16", *sys.argv[3:], cast.name, sys.argv[2]], check=True)
    os.unlink(cast.name)
    print("%s: %d frames, %.0f s" % (sys.argv[2], len(frames), frames[-1][0] - t0))


if __name__ == "__main__":
    main()
