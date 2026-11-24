"""army_baseline.py -- does a bot spend as much on its army as the baseline game? (user 2026-11-23: "the bot needs to be able to spend that much on
army through the game"; baseline = knowledge/baselines/army_spend_slimegirl_2026-11-21.json, slimegirl3's army spend per minute in the 11-21 game)

    python army_baseline.py ecosim/runs/<tag>            # eco_sim run dir (median over its seeds of spent_army per 2-min window)
    python army_baseline.py <eco_sim dir> --baseline knowledge/baselines/<other>.json

Prints army m/s per checkpoint, the baseline's, the ratio, and a SHORT flag where the bot is under 90% of it.  eco_sim's spent_army is metal/s
spent on army units in the window (armed units self-destruct there, so spending is the measure, not army value).
"""
import argparse
import json
import statistics
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
DEFAULT = ROOT / "knowledge" / "baselines" / "army_spend_slimegirl_2026-11-21.json"


def eco_sim_army(run_dir):
    """{minute: median spent_army} from `eco_sim.py compare` against itself (its table has the per-window medians)."""
    out = subprocess.run([sys.executable, str(ROOT / "eco_sim.py"), "compare", str(run_dir), str(run_dir)],
                         capture_output=True, text=True, cwd=ROOT).stdout
    head, row = None, None
    for line in out.splitlines():
        if line.strip().startswith("2:00"):
            head = [int(t.split(":")[0]) for t in line.split()]
        if line.startswith("spent_army"):
            row = [int(c.split(">")[0]) for c in line.split()[1:]]
    if not head or not row:
        raise SystemExit("no spent_army row in eco_sim compare output")
    return dict(zip(head, row))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--baseline", default=str(DEFAULT))
    a = ap.parse_args()
    base = json.load(open(a.baseline, encoding="utf-8"))
    bm = {int(k): v for k, v in base["army_mps"].items()}
    bot = eco_sim_army(a.run)
    short = 0
    print(f"{'min':>4} {'bot':>7} {'baseline':>9} {'ratio':>6}")
    for mn in sorted(bot):
        b = statistics.mean([bm[m] for m in (mn - 1, mn) if m in bm]) if mn in bm else None   # the 2-min window's mean
        if not b:
            continue
        r = bot[mn] / b if b > 0 else float("inf")
        flag = "SHORT" if r < 0.9 and b >= 20 else ""
        short += flag == "SHORT"
        print(f"{mn:4d} {bot[mn]:7.0f} {b:9.0f} {r:6.2f} {flag}")
    print(f"\n{short} checkpoint(s) under 90% of the baseline's army spend")
    return 1 if short else 0


if __name__ == "__main__":
    sys.exit(main())
