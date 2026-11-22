"""Lab throughput sweep in the real engine (user 2026-11-22, KPF 27 / KPF 44): how output scales with nanos per lab, 1 vs 2 labs.

    python lab_sweep.py                 # runs combat_arena/lab_sweep.lua in one spectator game, writes knowledge/combat/lab_sweep.jsonl
    python lab_sweep.py --table FILE    # print the table from saved rows

The referee (combat_arena/lab_sweep.lua) gives each team a big eco, then team 0 runs one lab and team 1 two labs per setup: the lab(s) on
REPEAT for one unit, N nanos guarding, finished units removed once clear of the pad.  Per setup: seconds per unit per lab, the time build
power alone would give (bp_s = build time / BP per lab), util = bp_s / s_per_unit (1 = build power is all that limits it; lower = the pad /
roll-off limits it, so more nanos add little).
"""
import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))

OUT = ROOT / "knowledge" / "combat" / "lab_sweep.jsonl"
ROW = re.compile(r"\[LABS\] (\{.*\})\s*$")


def table(rows):
    rows = sorted(rows, key=lambda r: (r["unit"], r["labs"], r["nanos"]))
    print(f"{'unit':10} {'labs':>4} {'nanos':>5} {'BP/lab':>7} {'bt':>6} {'n':>4} {'s/unit':>7} {'bp_s':>6} {'util':>5} {'+out/nano':>9} {'stall m/e':>9}")
    prev = {}
    for r in rows:
        key = (r["unit"], r["labs"])
        rate = r["n"] / r["secs"] if r["secs"] else 0          # units per second, all labs
        gain = ""
        if key in prev and r["nanos"] > prev[key][0]:
            gain = f"{(rate - prev[key][1]) / (r['nanos'] - prev[key][0]) * 60:.2f}/min"
        prev[key] = (r["nanos"], rate)
        spu = r["s_per_unit"] if r["s_per_unit"] > 0 else float("nan")
        print(f"{r['unit']:10} {r['labs']:>4} {r['nanos']:>5} {r['bp_per_lab']:>7.0f} {r['build_time']:>6.0f} {r['n']:>4} {spu:>7.2f} "
              f"{r['bp_s']:>6.2f} {r['util']:>5.2f} {gain:>9} {r['stall_m']:.2f}/{r['stall_e']:.2f}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--table", default=None)
    ap.add_argument("--duration", type=int, default=3600, help="wall-clock backstop, s")
    ap.add_argument("--max-speed", type=float, default=100)
    a = ap.parse_args()
    if a.table:
        table([json.loads(l) for l in Path(a.table).read_text().splitlines() if l.strip()])
        return 0
    import combat_arena as CA
    src = (ROOT / "combat_arena" / "lab_sweep.lua").read_text(encoding="utf-8")
    text = CA.run_arena(src, duration=a.duration, max_speed=a.max_speed)
    rows = []
    for line in text.splitlines():
        m = ROW.search(line)
        if m:
            rows.append(json.loads(m.group(1)))
        elif "[LABSAY]" in line or ("Combat Arena" in line and "rror" in line):
            print(line.strip()[:220])
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as fh:
        for r in rows:
            fh.write(json.dumps(r) + "\n")
    print(f"{len(rows)} setups -> {OUT}")
    table(rows)
    return 0


if __name__ == "__main__":
    sys.exit(main())
