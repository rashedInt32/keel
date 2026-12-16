#!/bin/bash
# idle-own.sh : Keel's own idle cost, with the plain test config so nothing in nvim
# animates. A real window, shown without focus. 8 s to settle, then one 8 s sample.
P=$(cd "$(dirname "$0")/.." && pwd)
B=/tmp/nvgui/base
mkdir -p $B
rm -f $B/q0.json $B/q1.json $B/q.info
"$P/build/Keel.app/Contents/MacOS/Keel" --no-activate --frame 1500,900,1400,120 --cwd "$P/tests/fixtures" \
  --dump 8:$B/q0.json --dump 16.6:$B/q1.json --quit-at 18 \
  -- -u "$P/tests/init.lua" -i NONE plain.txt > $B/q.info 2>&1 &
APP=$!
(sleep 30; kill $APP 2>/dev/null) &
for _ in $(seq 1 200); do [ -s $B/q0.json ] && break; sleep 0.1; done
NV=$(sed -n 's/.* nvim=\([0-9]*\).*/\1/p' $B/q.info)
echo "own idle, visible window, nothing animating: $(python3 -I "$P/tools/sampler.py" 8 app=$APP nvim=$NV)"
for _ in $(seq 1 60); do [ -s $B/q1.json ] && break; sleep 0.1; done
echo "   $(python3 -I "$P/tools/delta.py" $B/q0.json $B/q1.json)"
python3 -I -c "import json; d=json.load(open('$B/q1.json')); print('   display link ticking:', d['ticking'])"
wait $APP 2>/dev/null
