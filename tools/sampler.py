#!/usr/bin/env python3
# sampler.py SECONDS NAME=PID... : CPU % and GPU % per process over the window, one summary line.
# CPU comes from ps cputime. GPU comes from ioreg accumulatedGPUTime (ns) per owning pid.
import re, subprocess, sys, time

secs = float(sys.argv[1])
names = dict(a.split("=") for a in sys.argv[2:])
pids = list(names.values())


def cpu():
    r = subprocess.run(["ps", "-o", "pid=,cputime=", "-p", ",".join(pids)], capture_output=True, text=True).stdout
    d = {}
    for line in r.splitlines():
        pid, t = line.split()
        parts = re.split(r"[:.]", t)
        if len(parts) == 3:
            s = int(parts[0]) * 60 + int(parts[1]) + int(parts[2]) / 100
        else:
            s = int(parts[0]) * 3600 + int(parts[1]) * 60 + int(parts[2]) + int(parts[3]) / 100
        d[pid] = s
    return d


def gpu():
    r = subprocess.run(["ioreg", "-r", "-c", "AGXDeviceUserClient", "-l"], capture_output=True, text=True).stdout
    d = {p: 0 for p in pids}
    cur = None
    for line in r.splitlines():
        if "IOUserClientCreator" in line:
            m = re.search(r"pid (\d+),", line)
            cur = m.group(1) if m else None
        elif cur in d and "accumulatedGPUTime" in line:
            d[cur] += sum(int(x) for x in re.findall(r'accumulatedGPUTime"=(\d+)', line))
    return d


t0, c0, g0 = time.time(), cpu(), gpu()
time.sleep(secs)
t1, c1, g1 = time.time(), cpu(), gpu()
w = t1 - t0
out = []
tot = 0.0
for n, p in names.items():
    c = (c1.get(p, 0) - c0.get(p, 0)) / w * 100
    g = (g1.get(p, 0) - g0.get(p, 0)) / (w * 1e9) * 100
    tot += c
    out.append("%s cpu %.1f%% gpu %.1f%%" % (n, c, g))
print(" | ".join(out) + " | total cpu %.1f%%" % tot)
