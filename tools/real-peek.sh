#!/bin/bash
# real-peek.sh [FOLDER] [SECONDS] : launch the installed app in the background, wait,
# dump its state to /tmp/keel-debug, then quit it. Shows what nvim is doing at that moment.
APP="$HOME/Applications/Keel.app"
D=/tmp/keel-debug
W=${1:-/private/tmp/keel-real/projA}
S=${2:-6}
open -g --env KEEL_DEBUG=$D -a "$APP" "$W"
for _ in $(seq 1 200); do pgrep -x Keel > /dev/null && break; sleep 0.02; done
PID=$(pgrep -x Keel | head -1)
(sleep $((S + 30)); kill $PID 2>/dev/null) &
sleep "$S"
rm -f $D/win-0.json $D/app.json
kill -USR1 $PID
sleep 0.8
NV=$(pgrep -P $PID -f 'nvim --embed' | head -1)
python3 -I - <<'PY'
import json
try:
    d = json.load(open('/tmp/keel-debug/win-0.json'))
except Exception as e:
    print('no dump', e); raise SystemExit
print('ready', d['ready'], '| mode', d['mode'], '| font', d['font'], d['size'], 'linespace', d['linespace'], '| grid', d['grid'], '| bg', hex(d['bg']))
print('events', dict(sorted(d['events'].items(), key=lambda kv: -kv[1])[:12]))
for g in d['grids']:
    if g['kind'] == 'none' or g['hidden']: continue
    txt = [l.rstrip() for l in g['lines'] if l.strip()]
    print(f"grid {g['id']} {g['kind']} {g['cols']}x{g['rows']} at {g['pos']}: {len(txt)} non-empty rows")
    for l in txt[:6]: print('   |', l[:110])
PY
echo "nvim pid $NV state: $(ps -o stat=,etime=,%cpu= -p $NV 2>/dev/null)"
echo "nvim children:"; pgrep -P $NV 2>/dev/null | while read -r c; do echo "   $(ps -o pid=,etime=,command= -p $c | cut -c1-150)"; done
kill -USR2 $PID
sleep 1.5
kill $PID 2>/dev/null
echo "left: $(pgrep -x Keel | wc -l | tr -d ' ')"
