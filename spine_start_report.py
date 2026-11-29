"""Spine start measure (needs clean-up package A, 2026-11-29).

    python spine_start_report.py ecosim/runs/<tag> [more run dirs...]

Per seed, from run.json (finished events) and the [SLOT] rows of log.txt:
  open1   when the first main-lattice block opened
  nanos   block 1's nanos: finished time and build time (creation -> finished)
  lab1/2  the first two spine labs to stand (type @ time), counted from the spine's own slots (not the adopted line labs)
  slow    spine nanos + labs (inside a main-lattice block, first 10 min) that took over 20 s, of all spine nanos + labs
Then the mean over seeds.  Target (plan A): open1 <= 4:15, both spine vehicle labs <= 5:00, no spine build over 20 s.
"""
import json
import os
import re
import sys

OPEN_RE = re.compile(r"opened block #(\d+) at \((-?\d+), (-?\d+)\) \[(-?\d+):(-?\d+)\] toward the (\w+)")
FRAME_RE = re.compile(r" f(\d+) \[SLOT\]")


def clock(f):
    if f is None:
        return "-"
    s = int(f / 30)
    return "%d:%02d" % (s // 60, s % 60)


def seed_report(d):
    run = json.load(open(os.path.join(d, "run.json")))
    team = run.get("my_team", 0)
    blocks = []
    for line in open(os.path.join(d, "log.txt"), encoding="utf-8", errors="replace"):
        m = OPEN_RE.search(line)
        fm = FRAME_RE.search(line)
        if m and fm and m.group(6) != "out":       # "out" = an offshoot block
            blocks.append({"n": int(m.group(1)), "x": int(m.group(2)), "z": int(m.group(3)), "f": int(fm.group(1))})
    ev = [e for e in run.get("events", []) if e.get("kind") == "finished" and e.get("team", team) == team]

    def in_block(e, b, r=120):
        return abs(e["x"] - b["x"]) <= r and abs(e["z"] - b["z"]) <= r and e["born"] >= b["f"] - 30

    out = {"open1": blocks[0]["f"] if blocks else None, "nanos": [], "labs": [], "slow": 0, "n": 0}
    if not blocks:
        return out
    b1 = blocks[0]
    for e in ev:
        if e["name"] == "cornanotc" and in_block(e, b1):
            out["nanos"].append((e["frame"], (e["frame"] - e["born"]) / 30.0))
    labs = []
    for e in ev:
        if e["frame"] > 10 * 60 * 30:
            continue
        for b in blocks:
            if in_block(e, b, 150):
                if e["name"] == "cornanotc" or e.get("cat") == "lab":
                    out["n"] += 1
                    if (e["frame"] - e["born"]) / 30.0 > 20:
                        out["slow"] += 1
                if e.get("cat") == "lab":
                    labs.append((e["frame"], e["name"], (e["frame"] - e["born"]) / 30.0))
                break
    labs.sort()
    out["labs"] = labs[:2]
    out["nanos"].sort()
    return out


def main(dirs):
    for root in dirs:
        seeds = sorted(p for p in os.listdir(root) if p.startswith("s") and os.path.isdir(os.path.join(root, p)))
        print("== %s" % root)
        agg = {"open1": [], "lab1": [], "lab2": [], "vp2": [], "slow": 0, "n": 0, "nano_bt": []}
        for s in seeds:
            r = seed_report(os.path.join(root, s))
            nanos = " ".join("%s(%.0fs)" % (clock(f), bt) for f, bt in r["nanos"][:4])
            labs = " ".join("%s@%s(%.0fs)" % (n, clock(f), bt) for f, n, bt in r["labs"])
            print("  %-3s open1 %-5s  block1 nanos %-40s  labs %-40s  slow %d/%d" % (s, clock(r["open1"]), nanos, labs, r["slow"], r["n"]))
            if r["open1"]:
                agg["open1"].append(r["open1"])
            if len(r["labs"]) >= 1:
                agg["lab1"].append(r["labs"][0][0])
            if len(r["labs"]) >= 2:
                agg["lab2"].append(r["labs"][1][0])
                if r["labs"][0][1] == "corvp" and r["labs"][1][1] == "corvp":
                    agg["vp2"].append(1)
            agg["slow"] += r["slow"]
            agg["n"] += r["n"]
            agg["nano_bt"] += [bt for _, bt in r["nanos"]]

        def mean(xs):
            return sum(xs) / len(xs) if xs else None
        print("  mean open1 %s  lab1 %s  lab2 %s  both first labs corvp %d/%d  block-1 nano build mean %.0fs max %.0fs  spine slow %d/%d"
              % (clock(mean(agg["open1"])), clock(mean(agg["lab1"])), clock(mean(agg["lab2"])), len(agg["vp2"]), len(seeds),
                 mean(agg["nano_bt"]) or 0, max(agg["nano_bt"] or [0]), agg["slow"], agg["n"]))


if __name__ == "__main__":
    main(sys.argv[1:] or ["ecosim/runs/p0_base_10"])
