#!/usr/bin/env python3
# stats.py STATS.json [FROM TO] : summarise flush cost and spring frames, optionally inside a time window.
# Frames hold the text position in points after each frame, so a step is real on-screen travel.
import json, sys

d = json.load(open(sys.argv[1]))
lo = float(sys.argv[2]) if len(sys.argv) > 2 else 0
hi = float(sys.argv[3]) if len(sys.argv) > 3 else 1e9
fl = [f for f in d["flushes"] if lo <= f[0] <= hi]
fr = d["frames"]
cell = d["cell"][1]
print("grid", d["grid"], "cell", d["cell"], "| flushes", len(fl), "| spring frames", len(fr))
if fl:
    ms = sorted(f[1] for f in fl)
    rows = sorted(f[2] for f in fl)
    print("flush ms: median %.2f  p95 %.2f  max %.2f | rows drawn per flush: median %d  max %d  total %d"
          % (ms[len(ms) // 2], ms[int(len(ms) * 0.95)], ms[-1], rows[len(rows) // 2], rows[-1], sum(rows)))
if len(fr) > 2:
    pairs = [(fr[i + 1][0] - fr[i][0], fr[i + 1][1] - fr[i][1]) for i in range(len(fr) - 1)]
    pairs = [(dt * 1000, dy) for dt, dy in pairs if dt < 0.1]  # gaps between separate scrolls are not frames
    dts = sorted(p[0] for p in pairs)
    steps = [abs(p[1]) for p in pairs]
    print("frame interval ms: median %.2f  p95 %.2f  max %.2f | later than 25 ms: %d of %d"
          % (dts[len(dts) // 2], dts[int(len(dts) * 0.95)], dts[-1], sum(1 for x in dts if x > 25), len(dts)))
    ss = sorted(steps)
    back = sum(1 for p in pairs if p[1] < -0.01)
    print("travel per frame pt: median %.1f  p95 %.1f  max %.1f (a line is %.0f pt) | frames moving backwards: %d"
          % (ss[len(ss) // 2], ss[int(len(ss) * 0.95)], ss[-1], cell, back))
    print("total travel %.0f pt = %.1f lines" % (fr[-1][1] - fr[0][1], (fr[-1][1] - fr[0][1]) / cell))
