#!/bin/bash
# real-desk.sh : the desk and quit flows in the real app, driven from outside.
# Runs build/Keel.app in the background without focus, against throwaway folders.
# Keel's settings are exported first and imported back at the end, so the real
# recents and window frames survive. nvim is driven through its own server socket.
#   1. a seeded desk comes back as windows of tabs; a hostile entry is dropped
#   2. Cmd+Q, then a save prompt answered after the three second fallback: the desk
#      must still hold every window that was open when the quit began
#   3. Cmd+Q, Cancel at the prompt: the app stays with that window, the desk keeps all
#      three; a second Cmd+Q, No: the app ends
P=$(cd "$(dirname "$0")/.." && pwd)
APP="$P/build/Keel.app"
D=/tmp/keel-debug
W=/private/tmp/keel-real
DOM=io.github.rashedint32.keel
BACKUP=$(mktemp /tmp/keel-defaults.XXXXXX)
pgrep -x Keel >/dev/null && { echo "Keel is running; quit it first"; exit 1; }
defaults export $DOM "$BACKUP" || exit 1
# import only adds and overwrites keys, so the domain is cleared first: keys a run added go.
trap 'pkill -x Keel 2>/dev/null; sleep 0.5; defaults delete $DOM 2>/dev/null; defaults import $DOM "$BACKUP"; rm -f "$BACKUP"' EXIT
trap '' USR1 USR2
rm -rf $D $W
mkdir -p $D $W/projA $W/projB $W/projC
echo "gamma" > $W/projC/c.txt

launch() {
  open -g --stderr $D/err.txt --env KEEL_DEBUG=$D -a "$APP"
  for _ in $(seq 1 100); do pgrep -x Keel >/dev/null && break; sleep 0.05; done
  sleep 6
}
desk() { # what the app shows, as folder:tabs
  local pid; pid=$(pgrep -x Keel | head -1); [ -z "$pid" ] && { echo "not running"; return; }
  rm -f $D/app.json; kill -USR1 $pid
  for _ in $(seq 1 40); do [ -s $D/app.json ] && break; sleep 0.1; done; sleep 0.3
  python3 -I -c "import json; print(' '.join('%s:%d' % (w['folder'].split('/')[-1], w['tabs']) for w in json.load(open('$D/app.json'))['windows']))"
}
socket() { # nvim server socket of the window for FOLDER
  local pid; pid=$(pgrep -x Keel | head -1)
  for n in $(pgrep -P $pid -f 'nvim --embed'); do
    if [ "$(lsof -a -p $n -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')" = "$1" ]; then
      lsof -a -p $n -U -Fn 2>/dev/null | sed -n 's/^n//p' | grep "nvim.$n" | head -1
    fi
  done
}
stored() { defaults read $DOM openFolders 2>/dev/null | tr -d ' \n' | sed "s#$W/##g"; }
running() { pgrep -x Keel >/dev/null && echo yes || echo no; }

python3 -I - <<PY
import plistlib
plistlib.dump({"openFolders": [["$W/projA", "$W/projB"], ["$W/projC"], ["/dev/null", "relative"]],
               "recentFolders": ["$W/projB"]}, open("$D/seed.plist", "wb"))
PY
defaults import $DOM $D/seed.plist
launch
echo "1 restored: $(desk)   (want projA:2 projB:2 projC:1)"

S=$(socket $W/projC)
nvim --server "$S" --remote-send ':e c.txt<CR>ix<Esc>'; sleep 1
kill -USR2 $(pgrep -x Keel); sleep 4.5
nvim --server "$S" --remote-send 'n'
for _ in $(seq 1 60); do pgrep -x Keel >/dev/null || break; sleep 0.1; done
echo "2 slow answer: running=$(running) stored=$(stored)   (want no, ((projA,projB),(projC)))"

launch
S=$(socket $W/projC)
nvim --server "$S" --remote-send ':e c.txt<CR>ix<Esc>'; sleep 1
kill -USR2 $(pgrep -x Keel); sleep 1.5
nvim --server "$S" --remote-send 'c'; sleep 1.5
# Windows with nothing unsaved closed at once; the desk still holds them for next time.
echo "3 cancel: running=$(running) desk=$(desk) stored=$(stored)   (want yes, projC:1, ((projA,projB),(projC)))"
kill -USR2 $(pgrep -x Keel); sleep 1.5
nvim --server "$S" --remote-send 'n'
for _ in $(seq 1 60); do pgrep -x Keel >/dev/null || break; sleep 0.1; done
echo "3 then No: running=$(running) c.txt=$(cat $W/projC/c.txt)   (want no, gamma)"
