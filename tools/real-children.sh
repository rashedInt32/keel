#!/bin/bash
# real-children.sh : launch the installed app and show its child process tree over the
# first seconds. No signals are sent. Watchdog tied to the pid.
APP="$HOME/Applications/Keel.app"
D=/tmp/keel-debug
open -g --env KEEL_DEBUG=$D -a "$APP" /private/tmp/keel-real/projA
for _ in $(seq 1 200); do pgrep -x Keel > /dev/null && break; sleep 0.02; done
PID=$(pgrep -x Keel | head -1)
(sleep 40; kill $PID 2>/dev/null) &
tree() { # PID DEPTH
  for c in $(pgrep -P $1); do
    printf '%*s%s\n' $2 '' "$(ps -o pid=,stat=,etime=,command= -p $c | cut -c1-140)"
    tree $c $(($2 + 2))
  done
}
for t in 0.4 1.5 2.8 4.5 8; do
  sleep $(python3 -I -c "print(max(0.1, $t - ${LAST:-0}))")
  LAST=$t
  echo "--- t=$t s"
  tree $PID 2
done
kill -USR1 $PID; sleep 0.5
python3 -I -c "
import json
a=json.load(open('$D/app.json')); d=json.load(open('$D/win-0.json'))
print('probe ms %.0f ok=%s | ready=%s font=%s linespace=%s' % (a['env_probe_ms'], a['env_probe_ok'], d['ready'], d['font'], d['linespace']))"
kill -USR2 $PID; sleep 1.2; kill $PID 2>/dev/null
