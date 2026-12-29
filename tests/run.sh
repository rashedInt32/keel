#!/bin/bash
# tests/run.sh : build, unit tests, then headless snapshot cases. No window ever shows.
# UPDATE=1 tests/run.sh rewrites the golden pixel hashes in tests/golden.
set -e
T=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$T")
OUT=${OUT:-/tmp/keel-tests}
KEEL="$ROOT/build/Keel.app/Contents/MacOS/Keel"

[ "$NOBUILD" = 1 ] || sh "$ROOT/build.sh" > /dev/null
rm -rf "$OUT"
mkdir -p "$OUT"
(cd "$ROOT" && blood test)

# An open event can carry any file name. This one tries to be a command.
ODD="$OUT/a|b \"c\" \$(touch pwned) ;d.txt"
rm -f "$T/fixtures/pwned"
echo "odd-file-content" > "$ODD"

run() { # NAME CASE then Keel flags; nvim gets the test config
  local name=$1 kase=$2
  shift 2
  local args=() rest=()
  local seen=0
  for a in "$@"; do
    if [ "$seen" = 1 ]; then rest+=("$a"); elif [ "$a" = -- ]; then seen=1; else args+=("$a"); fi
  done
  KEEL_CASE=$kase "$KEEL" --hidden --scale 2 --frame 1000,600,0,0 --cwd "$T/fixtures" \
    --dump "1.2:$OUT/$name.json" --snap "1.2:$OUT/$name.png" --stats "$OUT/$name.stats" --quit-at 1.5 \
    "${args[@]}" -- -u "$T/init.lua" -i NONE "${rest[@]}" > "$OUT/$name.out" 2>&1 &
}

run basic    ""      -- plain.txt
run default  default -- plain.txt
run font     font    -- plain.txt
run tune     tune    -- plain.txt
run float    float   -- plain.txt
run layout   layout  -- plain.txt
run glass    glass   -- plain.txt
# A setting changed at the command line applies when the command line closes.
run tuneline ""      --keys '0.4:1:1::let g:keel_opacity = 0.7 | let g:keel_blur = 9<CR>' -- plain.txt
run tuneoff  ""      --keys '0.4:1:1::let g:keel_opacity = 0.7<CR>' --keys '0.7:1:1::let g:keel_opacity = 1<CR>' -- plain.txt
# nvim's own popup menu with pumblend: Ctrl+N completion in insert mode.
run pum      pum     --keys '0.4:1:1:Go<C-n>' -- plain.txt
run glyphs   ""      -- glyphs.txt
run nolig    nolig   -- glyphs.txt
run scroll   ""      --keys '0.4:100:20:@wheeldown' -- plain.txt
run jump     ""      --keys '0.4:1:1:G' -- plain.txt
run fontkey  ""      --keys '0.4:1:1::set guifont=Menlo:h18<CR>' -- plain.txt
run open     ""      --open "0.4:$ODD" -- plain.txt
run type     ""      --type '0.4:ohello <b> ünï 漢' -- plain.txt
# Select mode: Cmd+C must copy, not type over the selection.
run copyv    copy    --keys '0.4:1:1:gg0vllll' --action 0.6:copy --keys '0.9:1:1:<Esc>ggO<C-r>+<Esc>' -- plain.txt
run copy     copy    --keys '0.4:1:1:gg0vllll<C-g>' --action 0.6:copy --keys '0.9:1:1:<Esc>ggO<C-r>+<Esc>' -- plain.txt
# The close button's dot, and File > Save through the default <D-s> mapping.
cp "$T/fixtures/plain.txt" "$OUT/save.txt"
run edited   ""      --keys '0.4:1:1:x' -- plain.txt
run save     ""      --keys '0.4:1:1:x' --action 0.7:save -- "$OUT/save.txt"
# Keel's own nvim hooks must leave an idle nvim idle: count SafeState for half a second.
run quiet    ""      --keys '0.5:1:1::lua vim.g.ss = 0; vim.api.nvim_create_autocmd("SafeState", { callback = function() vim.g.ss = vim.g.ss + 1 end })<CR>' --keys "1.0:1:1::lua vim.fn.writefile({ tostring(vim.g.ss) }, '$OUT/quiet.txt')<CR>" -- plain.txt
run rescale  ""      --action 0.6:scale1 -- plain.txt
# A quit asks nvim to close. A save prompt still open is not "the user stayed"; Cancel is.
run closewait ""     --keys '0.4:1:1:x' --action 0.6:close -- plain.txt
run closecancel ""   --keys '0.4:1:1:x' --action 0.6:close --keys '1.0:1:1:c' -- plain.txt
# A window 41 pt taller, not a whole number of rows: the statusline stays on the bottom edge, floats follow.
run grow     float   --action 0.6:grow -- plain.txt
run crash    ""      --keys '0.4:1:1::cq<CR>' -- plain.txt
wait

python3 -I "$T/check.py" "$OUT" "$T/golden"
