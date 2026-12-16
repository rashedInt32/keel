#!/bin/bash
# real-idle.sh [FOLDER] [SETTLE] : launch the installed app in the background, time it to
# ready, let it settle, then sample idle CPU twice. Each sample also reports what nvim
# sent in that window. Results: /tmp/keel-debug/idle.txt. The watchdog ends only the
# process this script started.
APP="$HOME/Applications/Keel.app"
D=/tmp/keel-debug
W=${1:-/private/tmp/keel-real/projA}
SETTLE=${2:-30}
R=$D/idle.txt
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p $D "$W"
rm -f $D/want-png
: > $R

snap() { # NAME : state without a picture, copied aside
  rm -f $D/win-0.json
  kill -USR1 $PID 2>/dev/null
  for _ in $(seq 1 30); do [ -s $D/app.json ] && [ -s $D/win-0.json ] && break; sleep 0.05; done
  sleep 0.1
  cp $D/win-0.json $D/$1.json 2>/dev/null
}
delta() { # A B
  python3 -I "$HERE/delta.py" "$D/$1.json" "$D/$2.json"
}

T0=$(python3 -I -c 'import time; print(time.time())')
open -g --env KEEL_DEBUG=$D -a "$APP" "$W"
for _ in $(seq 1 200); do pgrep -x Keel > /dev/null && break; sleep 0.02; done
PID=$(pgrep -x Keel | head -1)
(sleep $((SETTLE + 60)); kill $PID 2>/dev/null) &
READY=never
for _ in $(seq 1 60); do
  sleep 0.25
  snap poll
  if python3 -I -c "import json,sys; sys.exit(0 if json.load(open('$D/poll.json'))['ready'] else 1)" 2>/dev/null; then
    READY=$(python3 -I -c "import time; print(round(time.time()-$T0, 2))")
    break
  fi
done
NV=$(pgrep -P $PID -f 'nvim --embed' | head -1)
{
  echo "ready after: $READY s (polled about every 0.4 s)"
  python3 -I -c "import json; a=json.load(open('$D/app.json')); print('shell probe: %.0f ms, ok=%s' % (a['env_probe_ms'], a['env_probe_ok']))"
} >> $R
sleep "$SETTLE"
snap s0
A=$(python3 -I "$HERE/sampler.py" 8 app=$PID nvim=$NV)
snap s1
B=$(python3 -I "$HERE/sampler.py" 8 app=$PID nvim=$NV)
snap s2
if kill -0 $PID 2>/dev/null && [ -n "$NV" ]; then
  {
    echo "valid: Keel $PID and nvim $NV alive through both samples"
    echo "idle 1: $A"
    echo "        $(delta s0 s1)"
    echo "idle 2: $B"
    echo "        $(delta s1 s2)"
    echo "rss MB: $(ps -o rss= -p $PID | awk '{printf "%.0f", $1/1024}')"
  } >> $R
else
  echo "invalid: the app was gone before sampling ended" >> $R
fi
kill -USR2 $PID 2>/dev/null
sleep 1.5
kill $PID 2>/dev/null
echo "left running after quit: $(pgrep -x Keel | wc -l | tr -d ' ')" >> $R
echo done >> $R
