#!/bin/bash
# app-quit.sh : runs the built binary in app mode from the terminal (so it uses the
# terminal's folder access), waits until nvim is ready, then takes the Cmd+Q path and
# checks that the app and its nvim both end. The window opens without focus.
P=$(cd "$(dirname "$0")/.." && pwd)
D=/tmp/keel-debug
mkdir -p $D /private/tmp/keel-real/projA
rm -f $D/want-png $D/win-0.json $D/app.json
# An ignored signal stays ignored in a child. Without this, a dump request that lands
# before the app has set up its handlers kills it. That happens on the first launch
# after a rebuild, when macOS takes a moment to check the new binary.
trap '' USR1 USR2
KEEL_DEBUG=$D "$P/build/Keel.app/Contents/MacOS/Keel" > $D/app-quit.out 2>&1 &
PID=$!
(sleep 45; kill -9 $PID 2>/dev/null) &
READY=no
for _ in $(seq 1 60); do
  sleep 0.3
  rm -f $D/win-0.json
  kill -USR1 $PID 2>/dev/null
  sleep 0.2
  if python3 -I -c "import json,sys; sys.exit(0 if json.load(open('$D/win-0.json'))['ready'] else 1)" 2>/dev/null; then READY=yes; break; fi
done
NV=$(pgrep -P $PID -f 'nvim --embed' | head -1)
if [ "$READY" != yes ]; then
  echo "NOT READY after 30 s. app alive: $(kill -0 $PID 2>/dev/null && echo yes || echo no). children:"
  pgrep -P $PID | while read -r c; do echo "   $(ps -o pid=,stat=,etime=,command= -p $c | cut -c1-120)"; done
  echo "   app output: $(head -c 400 $D/app-quit.out)"
  echo "   dump files: $(/bin/ls $D | tr '\n' ' ' | cut -c1-200)"
fi
python3 -I -c "
import json
a=json.load(open('$D/app.json')); d=json.load(open('$D/win-0.json'))
print('ready=$READY after %.1f s | shell probe %.0f ms ok=%s | folder=%s | font=%s %s cell=%s' % (a['uptime_s'], a['env_probe_ms'], a['env_probe_ok'], a['windows'][0]['folder'], d['font'], d['size'], d['cell']))"
T0=$(python3 -I -c 'import time; print(time.time())')
kill -USR2 $PID
for _ in $(seq 1 100); do kill -0 $PID 2>/dev/null || break; sleep 0.05; done
T=$(python3 -I -c "import time; print(round(time.time()-$T0, 2))")
if kill -0 $PID 2>/dev/null; then echo "quit: app STILL RUNNING after 5 s"; else echo "quit: app ended $T s after the quit request"; fi
sleep 0.5
if kill -0 $NV 2>/dev/null; then echo "quit: nvim $NV STILL RUNNING"; else echo "quit: its nvim ($NV) ended too"; fi
kill -9 $PID 2>/dev/null
echo "stray probe shells: $(pgrep -f '__KEEL_ENV_BEGIN__' | wc -l | tr -d ' ')"
