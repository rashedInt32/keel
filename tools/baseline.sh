#!/bin/bash
# baseline.sh [CASES] : the same scripted scroll in Rex, the spike and Neovide.
# CASES defaults to "rex gui neovide". Each case gets an idle sample and a scroll sample.
# The Rex case opens a tab in the current Rex window; it closes when nvim quits.
# Keep hands off the machine while this runs. DELAY (seconds) holds the start back.
P=$(cd "$(dirname "$0")/.." && pwd)
B=/tmp/nvgui/base
CASES=${1:-"rex gui neovide"}
DRV="$P/tools/drive.lua"
CWD=$HOME/.config/rex
FILE=$CWD/init.lua  # absolute: Neovide may start nvim in another folder
NEOVIDE=/Applications/Neovide.app/Contents/MacOS/neovide
mkdir -p $B
rm -f $B/*.idle $B/*.go $B/*.done
R=$B/results.txt
: > $R
WS=$(pgrep -x WindowServer)
COLS=123
LINES=55

waitfor() {
  for _ in $(seq 1 450); do
    [ -e "$1" ] && return 0
    sleep 0.1
  done
  echo "timeout waiting for $1" >> $R
  return 1
}

sample() { # LABEL then NAME=PID...
  local label=$1
  shift
  echo "$label: $(python3 -I "$P/tools/sampler.py" 7.5 "$@")" >> $R
}

phases() { # CASE then extra NAME=PID... ; reads the markers the driver writes
  local c=$1
  shift
  waitfor $B/$c.idle || return 1
  read -r NV PP C L < $B/$c.idle
  sample "$c idle" "$@" nvim=$NV ws=$WS
  waitfor $B/$c.go || return 1
  sample "$c scroll" "$@" nvim=$NV ws=$WS
  waitfor $B/$c.done || return 1
  echo "$c: grid ${C}x${L}, top line after scroll $(cat $B/$c.done)" >> $R
}

sleep "${DELAY:-25}"
echo "floor: $(python3 -I "$P/tools/sampler.py" 7.5 ws=$WS)" >> $R

for c in $CASES; do
  case $c in
  rex)
    args=(rexapp=$(pgrep -x Rex | head -1))
    i=0
    for p in $(pgrep -f 'Rex Server'); do
      i=$((i + 1))
      args+=(rexsrv$i=$p)
    done
    # REXS / REXB name a session and block that the Rex APP created (client.tab.new makes one).
    # A tab made by the CLI stays 80x24 and is never rendered, so it cannot serve as a baseline.
    BACK=$(rex whoami --json | python3 -I -c "import json,sys; d=json.load(sys.stdin); print(d['session_id'], d['window_id'])")
    rex -C rashed do session.select session_id="$REXS" > $B/rex.win 2>&1
    sleep 1
    rex send --submit -s "$REXS" -b "$REXB" "NVBASE=rex ${NVFAST:+NVFAST=1 }nvim -R -c 'luafile $DRV' $FILE" >> $B/rex.win 2>&1
    waitfor $B/rex.idle && read -r NV PP C L < $B/rex.idle && args+=(tui=$PP) && COLS=$C && LINES=$L
    phases rex "${args[@]}"
    sleep 1
    rex kill "$REXS" >> $B/rex.win 2>&1
    rex -C rashed do session.select session_id="${BACK% *}" window_id="${BACK#* }" >> $B/rex.win 2>&1
    ;;
  gui)
    W=$((COLS * 12 + 24))
    H=$((LINES * 28 + 44))
    NVBASE=gui "$P/nvgui" ${HIDDEN:+--hidden} --no-activate --frame $W,$H,1400,60 --cwd "$CWD" --stats $B/gui.json \
      -- -R -c "luafile $DRV" $FILE > $B/gui.info 2>&1 &
    (sleep 80; pkill -f "$P/nvgui") &  # hard stop, in case the driver never quits
    waitfor $B/gui.idle && read -r NV PP C L < $B/gui.idle
    phases gui app=$PP
    ;;
  neovide)
    (cd "$CWD" && NVBASE=neovide "$NEOVIDE" --no-fork --grid ${COLS}x${LINES} -- -R -c "luafile $DRV" $FILE > $B/neovide.info 2>&1 &)
    (sleep 80; pkill -x neovide) &  # hard stop: Neovide froze once in testing
    waitfor $B/neovide.idle
    phases neovide app=$(pgrep -x neovide | head -1)
    ;;
  esac
  sleep 4
  [ $c = neovide ] && pkill -x neovide
  [ $c = gui ] && pkill -f "$P/nvgui"
done
echo "floor2: $(python3 -I "$P/tools/sampler.py" 7.5 ws=$WS)" >> $R
echo done >> $R
