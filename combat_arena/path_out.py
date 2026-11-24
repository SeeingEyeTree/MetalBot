"""combat_arena/path_out.py -- run the forward spine's pathing test (combat_arena/path_out.lua) and print a table.

    python combat_arena/path_out.py [--max-speed 100] [--out knowledge/combat/path_out.jsonl]

Pass = every tested lab's units exit (no stuck), and the engine agrees with spine_grid.DoorPaths (bfs) for every lab of the spine's own layouts.
The Demonstrative case is a control (the user's drawing; several of its labs are boxed in as drawn).  Exit code 0 = pass.
"""
import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import combat_arena as CA  # noqa: E402

ROW = re.compile(r"\[PATH\] (\{.*\})\s*$")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--max-speed", type=float, default=100)
    ap.add_argument("--out", default=str(ROOT / "knowledge" / "combat" / "path_out.jsonl"))
    a = ap.parse_args()
    text = CA.run_arena((ROOT / "combat_arena" / "path_out.lua").read_text(encoding="utf-8"), duration=900, max_speed=a.max_speed)
    rows = []
    for line in text.splitlines():
        m = ROW.search(line)
        if m:
            rows.append(json.loads(m.group(1)))
        elif "[PATHSAY]" in line or ("Combat Arena" in line and "rror" in line):
            print(line.strip())
    if not rows:
        print("no [PATH] rows: the referee did not finish")
        return 2
    base = {}
    for r in rows:
        if r["case"] == "open" and r["med_s"] >= 0:
            base[(r["lab"], r["phase"])] = r["med_s"]
    print(f"{'case':14} {'phase':5} {'lab':8} {'key':16} {'made':>4} {'exit':>4} {'stuck':>5} {'slow':>4} {'med_s':>6} {'max_s':>6} {'x_open':>6} bfs  verdict")
    bad = 0
    for r in rows:
        b = base.get((r["lab"], r["phase"]))
        ratio = (r["max_s"] / b) if (b and r["max_s"] >= 0) else None
        engine_ok = r["stuck"] == 0 and r["exited"] > 0
        control = r["case"] == "demonstrative"
        agree = engine_ok == r["bfs"]
        verdict = "ok"
        if not engine_ok:
            verdict = "STUCK"
        if not agree:
            verdict += " (bfs disagrees)"
        if not control and (not engine_ok or not agree):
            bad += 1
        print(f"{r['case']:14} {r['phase']:5} {r['lab']:8} {r['key'][:16]:16} {r['made']:4} {r['exited']:4} {r['stuck']:5} {r.get('slow',0):4} "
              f"{r['med_s']:6.1f} {r['max_s']:6.1f} {(f'{ratio:.1f}x' if ratio else '-'):>6} {str(r['bfs'])[0]}    {verdict}")
    Path(a.out).parent.mkdir(parents=True, exist_ok=True)
    with open(a.out, "a", encoding="utf-8") as fh:
        for r in rows:
            fh.write(json.dumps(r) + "\n")
    print(f"\n{bad} failing labs outside the control case" if bad else "\nPASS: every spine layout lab exits, and the BFS agrees")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
