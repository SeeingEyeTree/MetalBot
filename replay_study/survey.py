#!/usr/bin/env python3
"""survey.py -- per-team key facts for many Gex games (json lines + a compact table).

  python replay_study/survey.py <data_dir> <ids_file> <out.jsonl>
"""
import json, sys, collections
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from gex_game import Game

T2_LAB = ("avp", "alab", "aap", "amsub", "asy")      # suffixes of T2 plant names (coravp, armalab, coraap, ...)
FUSION = ("armfus", "corfus", "legfus", "armckfus", "armuwfus", "coruwfus", "legckfus")
AFUS = ("armafus", "corafus", "legafus")
MARKS = (180, 300, 480, 600, 900, 1200, 1500, 1800)

def is_t2lab(n): return any(n.endswith(s) for s in T2_LAB) and not n.endswith("nanotc")

def team_facts(g, t):
    f = dict(gid=g.gid, map=g.map, dur=round(g.duration), team=t, name=g.teams[t]["name"], skill=g.teams[t]["skill"],
             won=g.teams[t]["won"], ally=g.teams[t]["ally"], faction=g.teams[t]["faction"], avgOS=g.meta.get("averageOS"),
             nplayers=len(g.teams))
    labs = [(round(tt), n) for (tt, n, c, x, z) in g.build_order(t, 9999, cats=("factory",))]
    f["labs"] = labs[:8]
    f["first_lab"] = labs[0] if labs else None
    f["t2_lab"] = next(((tt, n) for tt, n in labs if is_t2lab(n)), None)
    f["air_lab"] = next(((tt, n) for tt, n in labs if n.endswith("ap") and not is_t2lab(n)), None)
    f["t_fusion"] = g.first(t, lambda d: g.name(d) in FUSION)
    f["t_afus"] = g.first(t, lambda d: g.name(d) in AFUS)
    f["t_t2con"] = g.first(t, lambda d: g.cat[d] == "con_t2")
    f["t_nano"] = g.first(t, lambda d: g.cat[d] == "nano")
    f["t_first_def"] = g.first(t, lambda d: g.cat[d] == "def_gnd")
    f["t_first_army"] = g.first(t, lambda d: g.cat[d] in ("army",))
    for m in MARKS:
        if m > g.duration: break
        k = f"{m // 60}m"
        f[f"inc_{k}"] = g.avg(t, m - 60, m, "m_inc")
        f[f"einc_{k}"] = g.avg(t, m - 60, m, "e_inc")
        f[f"army_{k}"] = g.at(t, m, "army"); f[f"def_{k}"] = g.at(t, m, "defense"); f[f"eco_{k}"] = g.at(t, m, "ecov")
        f[f"bp_{k}"] = g.at(t, m, "bp_av"); f[f"bpu_{k}"] = g.at(t, m, "bp_used"); f[f"bank_{k}"] = g.at(t, m, "m_bank")
        f[f"mex_{k}"] = sum(1 for u in g.started(t, 0, m) if g.cat[u["definitionID"]] == "mex")
        f[f"cons_{k}"] = sum(1 for u in g.started(t, 0, m) if g.cat[u["definitionID"]] in ("con", "con_t2"))
        s = g.spend(t, 0, m); tot = sum(s.values()) or 1
        f[f"sp_{k}"] = {c: round(v) for c, v in s.items()}
        kk, ll = g.trades(t, 0, m)
        f[f"kill_{k}"] = sum(kk.values()); f[f"lost_{k}"] = sum(ll.values())
    # army composition by name (count, metal) up to 10 / 20 min
    for m in (600, 1200):
        f[f"units_{m//60}m"] = g.spend_units(t, 0, m, cats=("army", "army_aa", "air", "air_aa", "util_mobile")).most_common(12)
    return f

def main():
    d, ids, out = sys.argv[1], Path(sys.argv[2]).read_text().split(), Path(sys.argv[3])
    with out.open("w") as fo:
        for gid in ids:
            try:
                g = Game(d, gid)
            except Exception as e:
                print("skip", gid, e, file=sys.stderr); continue
            for t in sorted(g.teams):
                fo.write(json.dumps(team_facts(g, t)) + "\n")
            print("ok", gid, g.map, file=sys.stderr)

if __name__ == "__main__":
    main()
