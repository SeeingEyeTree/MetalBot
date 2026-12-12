#!/usr/bin/env python3
"""report_game.py -- text report of one Gex game: per team eco curve, build order, spend split, trades.

  python replay_study/report_game.py <data_dir> <gid> [--bo 45] [--teams 0,1]
"""
import argparse, collections, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from gex_game import Game

PH = [(0, 180), (180, 360), (360, 600), (600, 900), (900, 1200), (1200, 1800), (1800, 3600), (3600, 99999)]
GROUPS = {
    "eco": ("mex", "energy", "converter", "storage"),
    "bp": ("con", "con_t2", "con_t3", "nano", "factory"),
    "army": ("army", "army_aa", "air", "air_aa", "util_mobile"),
    "static_def": ("def_gnd", "def_aa", "antinuke", "nuke"),
    "intel": ("util_static",),
}

def grp(cat):
    for g, cs in GROUPS.items():
        if cat in cs: return g
    return "other"

def fmt_t(t): return f"{int(t // 60)}:{int(t % 60):02d}"

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data"); ap.add_argument("gid")
    ap.add_argument("--bo", type=int, default=45); ap.add_argument("--teams")
    a = ap.parse_args()
    g = Game(a.data, a.gid)
    teams = [int(x) for x in a.teams.split(",")] if a.teams else sorted(g.teams)
    print(f"# {g.map}  {fmt_t(g.duration)}  avgOS {g.meta.get('averageOS'):.1f}  id {g.gid}")
    for t in teams:
        v = g.teams[t]
        print(f"  team {t}: {v['name']} ({v['skill']}) ally {v['ally']} {'WON' if v['won'] else 'lost'} start {v['start']} {v['faction']}")
    print("\n## eco curve (metal income / used / excess m/s, energy income, army value, eco value, BP avail/used, bank)")
    marks = [60, 120, 180, 240, 300, 360, 420, 480, 600, 720, 840, 960, 1200, 1500, 1800, 2400, 3000]
    for t in teams:
        print(f"-- {g.teams[t]['name']}")
        for m in marks:
            if m > g.duration: break
            r = None
            for row in g._eco_cache(t):
                if row["t"] <= m: r = row
            if not r: continue
            mi = g.avg(t, m - 60, m, "m_inc"); mx = g.avg(t, m - 60, m, "m_excess")
            ei = g.avg(t, m - 60, m, "e_inc")
            print(f"  {fmt_t(m):>6} m {mi:6.1f} exc {mx:5.1f} | e {ei:7.0f} | army {r['army']:7.0f} def {r['defense']:6.0f} eco {r['ecov']:7.0f} | bp {r['bp_av']:5.0f}/{r['bp_used']:5.0f} | bank {r['m_bank']:5.0f}m {r['e_bank']:6.0f}e")
    print("\n## build order (time, unit, category, prog/lat from own side)")
    for t in teams:
        print(f"-- {g.teams[t]['name']}")
        line = []
        for (tt, n, c, x, z) in g.build_order(t, a.bo):
            p = g.prog(t, x, z)
            line.append(f"{fmt_t(tt)} {n}({c[:4]}{'' if p is None else f' {p:.2f}'})")
        for i in range(0, len(line), 6): print("   " + "  ".join(line[i:i + 6]))
    print("\n## metal started per phase by group (and top units)")
    for t in teams:
        print(f"-- {g.teams[t]['name']}")
        for t0, t1 in PH:
            if t0 > g.duration: break
            s = g.spend(t, t0, t1); tot = sum(s.values()) or 1
            gs = collections.Counter()
            for c, v in s.items(): gs[grp(c)] += v
            top = g.spend_units(t, t0, t1, cats=("army", "army_aa", "air", "air_aa", "def_gnd", "def_aa", "util_mobile")).most_common(6)
            print(f"  {fmt_t(t0)}-{fmt_t(min(t1, g.duration))} total {tot:7.0f}: " + " ".join(f"{k} {100*v/tot:.0f}%" for k, v in gs.most_common()) +
                  "  | " + ", ".join(f"{n} x{c}" for n, c in top))
    print("\n## trades per phase: killed / lost metal (and what died)")
    for t in teams:
        print(f"-- {g.teams[t]['name']}")
        for t0, t1 in PH:
            if t0 > g.duration: break
            k, l = g.trades(t, t0, t1)
            print(f"  {fmt_t(t0)}-{fmt_t(min(t1, g.duration))} killed {sum(k.values()):7.0f} lost {sum(l.values()):7.0f}  | killed: " +
                  ", ".join(f"{c} {v:.0f}" for c, v in k.most_common(4)) + " | lost: " + ", ".join(f"{c} {v:.0f}" for c, v in l.most_common(4)))

if __name__ == "__main__":
    main()
