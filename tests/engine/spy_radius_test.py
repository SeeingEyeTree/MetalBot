"""Engine measurement of the spy bot's (corspy) self-destruct EMP radius (user 2026-11-23).  Two cloaked spies, each ringed by enemy units at
100-540 elmos (Grunts round one, Brutes round the other), self-destruct; the fixture logs every unit's distance, stunned flag, paralyse damage
and hp.  Prints the [SR] rows and the farthest stunned distance per ring.  Uses single_client.py like transport_test.py (~2 min).

    python tests/engine/spy_radius_test.py
"""
import os
import re
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
os.chdir(ROOT)

import bot_testing as bt          # noqa: E402
import single_client as sc        # noqa: E402

FIXTURE = Path(__file__).parent / "spy_radius_fixture"


def main():
    t0 = time.time()
    sc.run_match_single(FIXTURE, FIXTURE, duration=300, map_name=bt.MAP_NAME, save_replay=False, verbose=False,
                        end_frame=2 * 60 * 30, eco_weight=60, max_speed=20)
    tmp = Path(os.environ.get("LOCALAPPDATA", "")) / "Temp"
    runs = [d for d in tmp.glob("bottest_*") if d.stat().st_mtime >= t0 - 5]
    if not runs:
        print("no run directory found")
        return 2
    log = max(runs, key=lambda d: d.stat().st_mtime) / "solo" / "infolog.txt"
    text = log.read_text(encoding="utf-8", errors="replace") if log.exists() else ""
    rows = [l[l.index("[SR]"):] for l in text.splitlines() if "[SR]" in l]
    seen, out = set(), []
    for r in rows:
        if r not in seen:
            seen.add(r)
            out.append(r)
    print("\n".join(out) if out else f"no [SR] rows in {log}")
    for ring in ("A", "B"):
        st = [int(m.group(1)) for m in (re.search(rf"\[SR\] {ring} \S+ d=(\d+) stunned=true", r) for r in out) if m]
        no = [int(m.group(1)) for m in (re.search(rf"\[SR\] {ring} \S+ d=(\d+) stunned=false", r) for r in out) if m]
        print(f"ring {ring}: farthest stunned {max(st) if st else None}, nearest not stunned {min(no) if no else None}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
