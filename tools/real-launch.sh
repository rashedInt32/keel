#!/bin/bash
# real-launch.sh : drives the installed Keel.app the way macOS would, and records what
# happened in /tmp/keel-debug/log.txt. The window shows in the background, without focus.
# A watchdog ends everything after 60 s.
APP="$HOME/Applications/Keel.app"
D=/tmp/keel-debug
W=/private/tmp/keel-real
L=$D/log.txt
rm -rf $D $W
mkdir -p $D $W/projA $W/projB
echo "alpha-file-content" > $W/projA/a.txt
echo "beta-file-content" > $W/projB/b.txt
: > $L
(sleep 60; pkill -x Keel) &
WATCH=$!

state() { # LABEL : ask the app for a dump and summarise it
  local pid; pid=$(pgrep -x Keel | head -1)
  [ -z "$pid" ] && { echo "$1: Keel not running" >> $L; return; }
  rm -f $D/app.json
  kill -USR1 "$pid"
  for _ in $(seq 1 30); do [ -s $D/app.json ] && break; sleep 0.1; done
  sleep 0.3
  python3 -I - "$1" >> $L <<'PY'
import json, sys, glob
label = sys.argv[1]
try:
    app = json.load(open('/tmp/keel-debug/app.json'))
except Exception as e:
    print(label, 'no app.json', e); sys.exit()
for i, w in enumerate(app['windows']):
    try:
        d = json.load(open(f'/tmp/keel-debug/win-{i}.json'))
    except Exception as e:
        print(label, i, 'no dump', e); continue
    body = "\n".join(l for g in d['grids'] for l in g['lines'])
    marks = [m for m in ('alpha-file-content', 'beta-file-content') if m in body]
    print(f"{label}: win{i} folder={w['folder']} title={d['title']} tabs={w['tabs']} ready={d['ready']} font={d['font']} {d['size']} "
          f"linespace={d['linespace']} cell={d['cell']} grid={d['grid']} topInset={w['topInset']} titleCenter={w['titleCenter']} "
          f"increments={w['increments']} bg={hex(d['bg'])} shows={marks}")
PY
}

open -g --env KEEL_DEBUG=$D -a "$APP" $W/projA
T0=$(python3 -I -c 'import time; print(time.time())')
for _ in $(seq 1 100); do pgrep -x Keel > /dev/null && pgrep -f 'nvim --embed' > /dev/null && break; sleep 0.05; done
echo "launch: Keel and nvim up after $(python3 -I -c "import time; print(round(time.time()-$T0, 2))") s" >> $L
sleep 5
state "1 folder"
PID=$(pgrep -x Keel | head -1)
echo "nvim children: $(pgrep -P $PID -f 'nvim --embed' | wc -l | tr -d ' ')" >> $L
for n in $(pgrep -P $PID -f 'nvim --embed'); do echo "  nvim $n cwd=$(lsof -a -p $n -d cwd -Fn 2>/dev/null | sed -n 's/^n//p') PATH has homebrew: $(ps eww -p $n | /usr/bin/grep -c '/opt/homebrew/bin')" >> $L; done

open -g -a "$APP" $W/projA $W/projA/a.txt
sleep 2
state "2 file in same folder"

open -g -a "$APP" $W/projB
sleep 5
state "3 second folder"

open -g -a "$APP" $W/projB/b.txt
sleep 2
state "4 lone file joins its folder"

# Idle cost with two windows open.
echo "idle: $(python3 -I "$(dirname "$0")/sampler.py" 5 app=$PID)" >> $L
echo "rss MB: $(ps -o rss= -p $PID | awk '{printf "%.0f", $1/1024}')" >> $L

KIDS=$(pgrep -P $PID -f 'nvim --embed' | tr '\n' ' ')
kill -USR2 "$PID"
for _ in $(seq 1 50); do pgrep -x Keel > /dev/null || break; sleep 0.1; done
LEFT=0
for k in $KIDS; do kill -0 $k 2>/dev/null && LEFT=$((LEFT + 1)); done
echo "quit: Keel running after Cmd+Q path: $(pgrep -x Keel | wc -l | tr -d ' '), its nvim children left: $LEFT of $(echo $KIDS | wc -w | tr -d ' ')" >> $L
kill $WATCH 2>/dev/null
pkill -x Keel 2>/dev/null
echo done >> $L
