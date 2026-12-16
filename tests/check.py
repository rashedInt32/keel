#!/usr/bin/env python3
"""check.py OUT GOLDEN : assertions over the dumps that tests/run.sh produced."""
import json
import os
import sys

out, golden = sys.argv[1], sys.argv[2]
update = os.environ.get("UPDATE") == "1"
fails = []
ran = 0


def check(name, ok, detail=""):
    global ran
    ran += 1
    if not ok:
        fails.append(f"{name} {detail}".strip())


def dump(name):
    try:
        with open(f"{out}/{name}.json") as f:
            return json.load(f)
    except (OSError, ValueError) as e:
        fails.append(f"{name}: no dump ({e})")
        return None


def text(d):
    return "\n".join(line for g in d["grids"] for line in g["lines"])


def stats(name):
    try:
        with open(f"{out}/{name}.stats") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {"frames": [], "flushes": []}


def sha(name):
    try:
        with open(f"{out}/{name}.png.sha") as f:
            return f.read().strip()
    except OSError:
        return None


def pixels(name):
    """The picture must match the stored hash. UPDATE=1 stores the new one."""
    got = sha(name)
    path = f"{golden}/{name}.sha"
    if got is None:
        fails.append(f"{name}: no snapshot")
        return
    if update:
        with open(path, "w") as f:
            f.write(got + "\n")
        return
    try:
        with open(path) as f:
            want = f.read().strip()
    except OSError:
        fails.append(f"{name}: no golden hash; run UPDATE=1 tests/run.sh and look at {out}/{name}.png")
        return
    check(f"{name}: pixels match golden", got == want, f"(see {out}/{name}.png)")


d = dump("basic")
if d:
    check("basic: nvim reached VimEnter", d["ready"])
    check("basic: guifont from the config", d["font"] == "JetBrainsMono Nerd Font" and d["size"] == 20, d["font"])
    check("basic: cell", d["cell"] == [12, 26], str(d["cell"]))
    check("basic: grid fills the window", d["grid"] == [81, 21], str(d["grid"]))
    check("basic: defaults", d["scroll_ms"] == 200 and d["smooth"] and d["ligatures"])
    check("basic: title is the folder name", d["title"] == "fixtures", d["title"])
    check("basic: file is shown", "line 001  the quick brown fox" in text(d))
    check("basic: vim.g.keel was set before the config ran", "keel=yes plain.txt" in text(d))
    check("basic: colours come from the colorscheme", d["bg"] == 0x1C1C1C, hex(d["bg"]))
    check("basic: idle, nothing ticking", not d["ticking"])
    pixels("basic")

n0 = dump("default")
if n0:
    check("default: nvim's own guifont list is honoured", n0["guifont"].startswith("SF Mono,Menlo") and n0["font"] == "Menlo",
          f"{n0['guifont']} -> {n0['font']}")
    check("default: a list without a size uses 20", n0["size"] == 20)

f = dump("font")
if f and d:
    check("font: guifont picks the font", f["font"] == "Menlo", f["font"])
    check("font: guifont picks the size", f["size"] == 14)
    check("font: linespace is read", f["linespace"] == 3)
    check("font: cell follows font and linespace", f["cell"] == [8.5, 19], str(f["cell"]))
    check("font: smaller cells give a bigger grid", f["grid"][0] > d["grid"][0] and f["grid"][1] > d["grid"][1], str(f["grid"]))
    check("font: text survived the resize", "line 001" in text(f))
    pixels("font")

t = dump("tune")
if t:
    check("tune: vim.g.keel_scroll_ms", t["scroll_ms"] == 80, str(t["scroll_ms"]))
    check("tune: vim.g.keel_smooth", t["smooth"] is False)
    check("tune: vim.g.keel_ligatures", t["ligatures"] is False)

fl = dump("float")
if fl:
    floats = [g for g in fl["grids"] if g["kind"] == "float"]
    rounded = [g for g in floats if g["lines"] and g["lines"][0].startswith("╭")]
    single = [g for g in floats if g["lines"] and g["lines"][0].startswith("┌")]
    check("float: both floats arrived", len(rounded) == 1 and len(single) == 1, str([g["lines"][:1] for g in floats]))
    if rounded:
        r = rounded[0]
        check("float: a rounded border shapes the float", r["shaped"] and not r["translucent"], str(r))
        check("float: the title sits on the border", " Files " in r["lines"][0], r["lines"][0])
        check("float: a solid float casts a full shadow", abs(r["shadow"] - 0.36) < 0.01, str(r["shadow"]))
        check("float: the cut-away edge shows plain background", r["plate"], str(r))
    if single:
        s1 = single[0]
        check("float: winblend makes the float see-through", s1["translucent"], str(s1))
        check("float: a see-through float casts a faint shadow", abs(s1["shadow"] - 0.12) < 0.01, str(s1["shadow"]))
        check("float: a see-through float has no plate", not s1["plate"], str(s1))
    splits = [g for g in fl["grids"] if g["kind"] == "window" and g["id"] != 1]
    check("float: two splits", len(splits) == 2, str(len(splits)))
    check("float: the split without the cursor fades", sorted(g["dim"] for g in splits) == [0, 0.25], str([g["dim"] for g in splits]))
    check("float: defaults for the little motions", fl["fade"] is True and fl["dim"] == 0.25)
    pixels("float")

ly = dump("layout")
if ly:
    fs = [g for g in ly["grids"] if g["kind"] == "float" and not g["hidden"]]
    def size(c, r):
        return [g for g in fs if g["cols"] == c and g["rows"] == r]
    wide = [g for g in fs if g["cols"] == ly["grid"][0]]
    backdrop, bar = [g for g in wide if g["rows"] > 1], [g for g in wide if g["rows"] == 1]
    root, panes, inner, docked = size(44, 10), size(22, 10), size(20, 5), size(20, 4)
    check("layout: every float arrived",
          [len(x) for x in (backdrop, bar, root, panes, inner, docked)] == [1, 1, 1, 2, 1, 1],
          str([(g["cols"], g["rows"]) for g in fs]))
    if bar:
        check("layout: a bar across the bottom edge casts no shadow", bar[0]["shadow"] == 0, str(bar[0]["shadow"]))
    if root:
        check("layout: a root box hidden under its panes is covered", root[0]["covered"], str(root[0]))
        check("layout: a covered root box casts no shadow", root[0]["shadow"] == 0, str(root[0]["shadow"]))
    if backdrop:
        check("layout: a backdrop over the whole editor casts no shadow", backdrop[0]["shadow"] == 0, str(backdrop[0]["shadow"]))
    for p in panes:
        check("layout: each rounded pane casts its own shadow", abs(p["shadow"] - 0.36) < 0.01, str(p["shadow"]))
        # habamax Normal is #1c1c1c. The backdrop is black and lets 60% through: 0x1c * 0.6 = 0x11.
        check("layout: a pane's cut-away edge shows the dimmed editor, not the root box", p["plate_ring"] == [0x111111],
              str([hex(c) for c in p["plate_ring"]]))
    if inner:
        check("layout: a float inside a pane casts no shadow", inner[0]["shadow"] == 0, str(inner[0]["shadow"]))
    if docked:
        check("layout: a float docked across a split casts no shadow", docked[0]["shadow"] == 0, str(docked[0]["shadow"]))
    pixels("layout")

gl = dump("glass")
if gl:
    check("glass: keel_opacity and keel_blur are read", gl["opacity"] == 0.8 and gl["blur"] == 12 and gl["glass"],
          f"{gl['opacity']} {gl['blur']} {gl['glass']}")
    check("glass: the window is see-through", not gl["window_opaque"] and abs(gl["view_alpha"] - 0.8) < 0.01,
          f"{gl['window_opaque']} {gl['view_alpha']}")
    gs = [g for g in gl["grids"] if g["kind"] in ("window", "float") and not g["hidden"]]
    check("glass: no row is drawn opaque", not any(g["opaque_rows"] for g in gs), str([g["id"] for g in gs if g["opaque_rows"]]))
    fs = [g for g in gs if g["kind"] == "float"]
    split = [g for g in gs if g["kind"] == "window" and g["id"] != 1 and g["pos"][1] == 0]
    check("glass: the split under the picker is cut where the panes are", split and split[0]["cut"], str(split[:1]))
    panes = [g for g in fs if g["cols"] == 22 and g["rows"] == 10]
    for p in panes:
        # Over a clear window, the backdrop keeps only its own share: black at 40%.
        check("glass: a pane's cut-away edge is the backdrop's veil over glass", p["plate_ring"] == [0x66000000],
              str([hex(c) for c in p["plate_ring"]]))
        check("glass: a pane still casts its shadow", abs(p["shadow"] - 0.36) < 0.01, str(p["shadow"]))
    backdrop = [g for g in fs if g["cols"] == gl["grid"][0] and g["rows"] > 1]
    check("glass: keel_blur frosts what shows through a blended float", backdrop and backdrop[0]["frost"], str(backdrop[:1]))
    pixels("glass")
tl = dump("tuneline")
if tl:
    check("tuneline: a :let applies when the command line closes", tl["opacity"] == 0.7 and tl["blur"] == 9 and tl["glass"],
          f"{tl['opacity']} {tl['blur']}")
to = dump("tuneoff")
if to:
    ws = [g for g in to["grids"] if g["kind"] == "window" and not g["hidden"]]
    check("tuneoff: opacity 1 turns glass off again", not to["glass"] and to["window_opaque"] and to["view_alpha"] == 1,
          f"{to['glass']} {to['window_opaque']} {to['view_alpha']}")
    check("tuneoff: rows are drawn opaque again", any(g["opaque_rows"] for g in ws), str([g["opaque_rows"] for g in ws]))
    pixels("tuneoff")
ly2 = dump("layout")
if ly2:
    check("layout: glass is off by default", ly2["opacity"] == 1 and ly2["blur"] == 0 and ly2["window_opaque"],
          f"{ly2['opacity']} {ly2['blur']} {ly2['window_opaque']}")

pm = dump("pum")
if pm:
    menus = [g for g in pm["grids"] if g["kind"] == "float" and not g["hidden"]]
    check("pum: the completion menu is a float", len(menus) >= 1, str([g["kind"] for g in pm["grids"]]))
    check("pum: pumblend makes the menu see-through", any(g["translucent"] for g in menus), str([(g["lines"][:1], g["translucent"]) for g in menus]))
    pixels("pum")

g = dump("glyphs")
if g:
    body = text(g)
    check("glyphs: wide characters present", "漢字" in body and "한글" in body)
    check("glyphs: emoji present", "😀" in body)
    check("glyphs: box drawing present", "╭──╮" in body)
    pixels("glyphs")
    n = dump("nolig")
    if n:
        check("nolig: ligatures off changes the picture", sha("glyphs") != sha("nolig"))
        check("nolig: same text", text(n) == body)
        pixels("nolig")

s = dump("scroll")
if s:
    st = stats("scroll")
    frames = st["frames"]
    tops = [g["lines"][0] for g in s["grids"] if g["kind"] == "window" and g["lines"] and g["lines"][0].startswith("line")]
    check("scroll: 20 wheel steps moved 20 lines", bool(tops) and tops[0].startswith("line 021"), str(tops))
    check("scroll: the spring animated", len(frames) >= 15, f"{len(frames)} frames")
    check("scroll: the spring stopped", not s["ticking"])
    if frames:
        pos = [p for _, p in frames]
        check("scroll: never moved backwards", all(b >= a - 0.01 for a, b in zip(pos, pos[1:])))
        check("scroll: landed on the line", abs(pos[-1] - 20 * s["cell"][1]) < 0.5, str(pos[-1]))

j = dump("jump")
if j:
    check("jump: G went to the end", "line 300" in text(j))
    check("jump: a far jump does not animate", len(stats("jump")["frames"]) == 0, f"{len(stats('jump')['frames'])} frames")

k = dump("fontkey")
if k and d:
    check("fontkey: a live guifont change applies", k["font"] == "Menlo" and k["size"] == 18, f"{k['font']} {k['size']}")
    check("fontkey: the grid was resized", k["grid"] != d["grid"], str(k["grid"]))

o = dump("open")
if o:
    check("open: the odd file name opened as a file", "odd-file-content" in text(o))
    check("open: nothing in the name ran as a command", not os.path.exists(f"{out}/pwned") and not os.path.exists(os.path.join(os.path.dirname(golden), "fixtures", "pwned")))

ty = dump("type")
if ty:
    check("type: key presses reach nvim through the text input path", "hello <b> ünï 漢" in text(ty), text(ty)[:200])
    check("type: typing left nvim in insert mode", ty["mode"] == "insert", ty["mode"])

cv = dump("copyv")
if cv:
    lines = [l for g in cv["grids"] if g["kind"] == "window" for l in g["lines"]]
    check("copyv: Visual mode copies the selection", any(l.rstrip() == "line" for l in lines), str(lines[:2]))

cp = dump("copy")
if cp:
    lines = [l for g in cp["grids"] if g["kind"] == "window" for l in g["lines"]]
    check("copy: Select mode keeps the selected text", any(l.startswith("line 001  the quick") for l in lines), str(lines[:2]))
    check("copy: Select mode copies the selection", any(l.rstrip() == "line" for l in lines), str(lines[-6:]))

try:
    settled = int(open(f"{out}/quiet.txt").read().strip())
except (OSError, ValueError):
    settled = -1
check("quiet: an idle nvim stays idle", 0 <= settled < 20, f"SafeState fired {settled} times in half a second")

def hangs(name, d):
    """The grid hangs from the bottom edge, and every grid sits on its own cells."""
    W, H, top = d["view"]
    cw, ch = d["cell"]
    g1 = next(g for g in d["grids"] if g["id"] == 1)
    x, y, w, h = g1["frame"]
    check(f"{name}: the statusline sits 5 pt above the bottom edge", y == 5, str(g1["frame"]))
    room = H - (y + h) - top - 6
    check(f"{name}: the first row clears the title bar, and no row more would fit", 0 <= room < ch, f"{room} {d['view']}")
    off = [g["id"] for g in d["grids"] if g["kind"] in ("window", "float") and not g["hidden"] and g["frame"]
           and (abs(g["frame"][0] - (x + g["pos"][1] * cw)) > 0.01
                or abs(g["frame"][1] + g["frame"][3] - (y + h - g["pos"][0] * ch)) > 0.01)]
    check(f"{name}: every grid sits on its cells", not off, str(off))


for n in ("basic", "float", "pum"):
    if (dn := dump(n)) is not None:
        hangs(n, dn)
gr = dump("grow")
if gr is not None and fl is not None:
    check("grow: the window gained rows", gr["grid"][1] > fl["grid"][1], f"{fl['grid']} {gr['grid']}")
    check("grow: both floats still there", sum(g["kind"] == "float" and not g["hidden"] for g in gr["grids"]) == 2)
    hangs("grow", gr)

def output(name):
    try:
        with open(f"{out}/{name}.out") as f:
            return f.read()
    except OSError:
        return ""


cw = dump("closewait")
if cw is not None:
    check("closewait: nvim shows its save prompt", "Save changes" in text(cw), text(cw)[-200:])
    check("closewait: a prompt still open does not count as staying", "stayed" not in output("closewait"))
cc = dump("closecancel")
if cc is not None:
    check("closecancel: Cancel at the prompt counts as staying", "stayed" in output("closecancel"))
    check("closecancel: the edit is still there", cc["edited"] or "ine 001" in text(cc), text(cc)[:80])

rs = dump("rescale")
if rs and d:
    check("rescale: a display change redraws at the new density", rs["scale"] == 1 and rs["rows_drawn"] > 0, str(rs["scale"]))
    check("rescale: same cells, same grid", rs["cell"] == d["cell"] and rs["grid"] == d["grid"], f"{rs['cell']} {rs['grid']}")
    check("rescale: text still shown", "line 001" in text(rs))
    pixels("rescale")

ed = dump("edited")
if ed:
    check("edited: a change shows the unsaved dot", ed["edited"] is True)
sv = dump("save")
if sv:
    check("save: File > Save writes the buffer", open(f"{out}/save.txt").readline().startswith("ine 001"))
    check("save: the dot goes once saved", sv["edited"] is False)

try:
    with open(f"{out}/crash.out") as fh:
        crash = fh.read()
except OSError:
    crash = ""
check("crash: a failing nvim exit is noticed", "nvim-exit status=1 signaled=false" in crash, crash[-200:])

if fails:
    print(f"snapshot tests FAILED ({len(fails)} of {ran})")
    for x in fails:
        print("  FAIL", x)
    sys.exit(1)
print(f"snapshot tests ok ({ran} checks){' - golden hashes updated' if update else ''}")
