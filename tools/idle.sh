#!/bin/bash
# idle.sh [FILE] : idle cost with the real nvim config, for the SPEC limit.
# Runs the built binary in test mode from the terminal, so it uses the terminal's
# folder access. The window shows without taking focus. 30 s to settle, then two
# 8 s samples. Each sample also says what nvim sent meanwhile.
# Results: /tmp/nvgui/base/idle.txt. Keep hands off the machine while it runs.
P=$(cd "$(dirname "$0")/.." && pwd)
B=/tmp/nvgui/base
FILE=${1:-$HOME/.config/rex/init.lua}
KEEL="$P/build/Keel.app/Contents/MacOS/Keel"
R=$B/idle.txt
mkdir -p $B
rm -f $B/i0.json $B/i1.json $B/i2.json
: > $R

"$KEEL" --no-activate --frame 1500,900,1400,120 --cwd "$(dirname "$FILE")" \
  --dump 30:$B/i0.json --dump 38.6:$B/i1.json --dump 47.2:$B/i2.json --quit-at 49 \
  -- -R "$FILE" > $B/idle.info 2>&1 &
APP=$!
(sleep 70; kill $APP 2>/dev/null) &
for _ in $(seq 1 100); do [ -s $B/idle.info ] && break; sleep 0.1; done
NV=$(sed -n 's/.* nvim=\([0-9]*\).*/\1/p' $B/idle.info)
for _ in $(seq 1 400); do [ -s $B/i0.json ] && break; sleep 0.1; done
A=$(python3 -I "$P/tools/sampler.py" 8 app=$APP nvim=$NV)
for _ in $(seq 1 100); do [ -s $B/i1.json ] && break; sleep 0.1; done
C=$(python3 -I "$P/tools/sampler.py" 8 app=$APP nvim=$NV)
for _ in $(seq 1 100); do [ -s $B/i2.json ] && break; sleep 0.1; done
{
  cat $B/idle.info | head -1
  python3 -I -c "import json; d=json.load(open('$B/i0.json')); print('at 30 s: ready=%s font=%s %s linespace=%s cell=%s grid=%s' % (d['ready'], d['font'], d['size'], d['linespace'], d['cell'], d['grid']))"
  echo "idle 30-38 s: $A"
  echo "              $(python3 -I "$P/tools/delta.py" $B/i0.json $B/i1.json)"
  echo "idle 39-47 s: $C"
  echo "              $(python3 -I "$P/tools/delta.py" $B/i1.json $B/i2.json)"
  echo "rss MB: $(ps -o rss= -p $APP | awk '{printf "%.0f", $1/1024}')"
} >> $R 2>&1
wait $APP 2>/dev/null
echo done >> $R
