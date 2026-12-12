#!/usr/bin/env python3
"""narrative.py -- minute-by-minute story of one Gex game.

Per window and team: what was started (by unit), what was lost and where (prog: 0 = own side, 1 = enemy
side, along the line between the two sides' start centres; lat = sideways offset), army position
(prog quartiles of the mobile armed units Gex sampled), income, army / eco value.

  python replay_study/narrative.py <data_dir> <gid> [--step 60] [--t1 1200] [--teams 0,1]
"""
import argparse, collections, statistics, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from gex_game import Game

ARMYC = {"army", "army_aa", "air", "air_aa", "commander"}

def ft(t): return f"{int(t // 60)}:{int(t % 60):02d}"

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data"); ap.add_argument("gid"); ap.add_argument("--step", type=int, default=60)
    ap.add_argument("--t0", type=int, default=0); ap.add_argument("--t1", type=int, default=100000); ap.add_argument("--teams")
    a = ap.parse_args()
    g = Game(a.data, a.gid)
    teams = [int(x) for x in a.teams.split(",")] if a.teams else sorted(g.teams)
    print(f"# {g.map} {ft(g.duration)} avgOS {g.meta.get('averageOS'):.1f}")
    for t in teams: print(f"  T{t} {g.teams[t]['name']} {'WON' if g.teams[t]['won'] else 'lost'} {g.teams[t]['faction']}")
    frames = sorted(g.pos)
    for w0 in range(a.t0, int(min(a.t1, g.duration)) + 1, a.step):
        w1 = w0 + a.step
        print(f"\n== {ft(w0)}-{ft(w1)}")
        for t in teams:
            nm = g.teams[t]["name"][:12]
            st = collections.Counter(g.name(u["definitionID"]) for u in g.started(t, w0, w1))
            inc = g.avg(t, w0, w1, "m_inc"); army = g.at(t, w1, "army"); eco = g.at(t, w1, "ecov")
            # army position: sampled frames in window
            progs = []
            for f in frames:
                if w0 * 30 <= f < w1 * 30:
                    for (uid, tm, x, z) in g.pos[f]:
                        if tm == t and g.cat.get(g.unit_def.get(uid)) in ("army", "army_aa"):
                            p = g.prog(t, x, z)
                            if p is not None: progs.append(p)
            pq = ""
            if len(progs) >= 3:
                q = statistics.quantiles(progs, n=4); pq = f"army@prog q1 {q[0]:.2f} med {q[1]:.2f} q3 {q[2]:.2f} (n {len(progs)})"
            lost = collections.defaultdict(list); kills = collections.defaultdict(list)
            for k in g.killed:
                tt = k["frame"] / 30
                if not (w0 <= tt < w1): continue
                p = g.prog(t, k["killedX"], k["killedZ"])
                if k["teamID"] == t:
                    lost[g.name(k["definitionID"])].append(p)
                elif k.get("attackerTeam") == t:
                    kills[g.name(k["definitionID"])].append(p)
            fmtl = lambda dd: ", ".join(f"{n} x{len(v)}@{statistics.median([x for x in v if x is not None] or [0]):.2f}" for n, v in sorted(dd.items(), key=lambda kv: -len(kv[1]) * g.cost(next(i for i in g.defs if g.name(i) == kv[0])))[:7])
            inc_s = f"{inc:5.1f}" if inc is not None else "  -  "
            army_s = f"{army:6.0f}" if army is not None else "-"
            eco_s = f"{eco:6.0f}" if eco is not None else "-"
            print(f"  [{nm}] inc {inc_s} army {army_s} eco {eco_s} {pq}")
            if st: print(f"     built: " + ", ".join(f"{n} {c}" for n, c in st.most_common(12)))
            if kills: print(f"     KILLED: " + fmtl(kills))
            if lost: print(f"     lost:   " + fmtl(lost))

if __name__ == "__main__":
    main()
