#!/usr/bin/env python3
"""phi_eval.py -- test phi-style weightings on human games (Gex data).

Rebuilds phi's terms from Gex extra stats for each team (8v8: summed over the ally team) at checkpoints:
  A  army value (metal; x1.16 for the energy part, bot_score's default army E/M 11.5 / 70)
  D  static defence value (metal)
  E  standing eco value (mex + energy buildings, metal) -- tracker: units.mex_mv + units.energy_mv
  I  metal income (m/s, 60 s average), EI energy income (e/s)
  sec = own A / (own A + k x max(0, enemy A - deadband))  (bot_score economy_security, v4)
phi = A + d*D + sec*(H*I + H*EI/70*ef) + e*E
Score = share of (game, checkpoint) pairs where the eventual winner's phi is higher (ties count half).

  python replay_study/phi_eval.py <data_dir> <ids_1v1> <ids_8v8>
"""
import itertools, json, math, os, sys, collections
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from gex_game import Game

CHECK = (300, 480, 600, 900, 1200)

def states(data, ids, team_game):
    out = []   # (checkpoint, winner_feats, loser_feats)
    for gid in ids:
        if not os.path.exists(f"{data}/events/{gid}.json.gz"): continue
        try: g = Game(data, gid)
        except Exception: continue
        if not g.created: continue
        allies = collections.defaultdict(list)
        for t, v in g.teams.items(): allies[v["ally"]].append(t)
        if len(allies) != 2: continue
        w = [a for a, ts in allies.items() if g.teams[ts[0]]["won"]]
        if len(w) != 1: continue
        w = w[0]; l = [a for a in allies if a != w][0]
        for c in CHECK:
            if c > g.duration - 90: continue
            f = {}
            ok = True
            for a in (w, l):
                s = dict(A=0, D=0, E=0, I=0, EI=0)
                for t in allies[a]:
                    A = g.at(t, c, "army"); D = g.at(t, c, "defense"); E = g.at(t, c, "ecov")
                    I = g.avg(t, c - 60, c, "m_inc"); EI = g.avg(t, c - 60, c, "e_inc")
                    if A is None or I is None: ok = False; break
                    s["A"] += A * 1.16; s["D"] += D or 0; s["E"] += E or 0; s["I"] += I; s["EI"] += EI or 0
                f[a] = s
            if ok: out.append((c, f[w], f[l], gid))
    return out

def phi(s, o, P):
    if P["sec"]:
        thr = max(0.0, o["A"] - P["dead"])
        sec = s["A"] / (s["A"] + P["k"] * thr) if s["A"] + P["k"] * thr > 0 else 1.0
    else:
        sec = 1.0
    return s["A"] * P["a"] + P["d"] * s["D"] + sec * (P["H"] * s["I"] + P["H"] * s["EI"] / 70 * P["ef"]) + P["e"] * s["E"]

def score(S, P, by=None):
    acc = collections.defaultdict(lambda: [0.0, 0])
    for c, w, l, gid in S:
        pw, pl = phi(w, l, P), phi(l, w, P)
        v = 1.0 if pw > pl * 1.0001 else 0.5 if abs(pw - pl) <= 1e-4 * max(pw, pl, 1) else 0.0
        acc[c][0] += v; acc[c][1] += 1
        acc["all"][0] += v; acc["all"][1] += 1
    return {k: (round(a / n, 3), n) for k, (a, n) in acc.items()}

def main():
    data = sys.argv[1]
    S1 = states(data, Path(sys.argv[2]).read_text().split(), False)
    S8 = states(data, Path(sys.argv[3]).read_text().split(), True)
    print(len(S1), "1v1 states;", len(S8), "8v8 states")
    base = dict(a=1.0, d=0.5, H=60, ef=1.0, e=0.0, sec=True, k=0.5, dead=1000)
    named = {
        "v4 (current)": base,
        "army only": dict(base, d=0, H=0, ef=0),
        "income only (H=60, no army)": dict(base, a=0, d=0, sec=False),
        "eco value only": dict(base, a=0, d=0, H=0, e=1.0),
        "legacy army + 60 x income": dict(base, d=0, ef=0, sec=False),
    }
    for n, P in named.items():
        print(f"{n:32s} 1v1 {score(S1, P)}\n{'':32s} 8v8 {score(S8, P)}")
    # grid
    res = []
    for d, H, e, ef, sec in itertools.product((0, 0.5, 1, 1.5, 2), (60, 120, 180, 300), (0, 0.5, 1, 1.5, 2), (0, 1), (True, False)):
        P = dict(base, d=d, H=H, e=e, ef=ef, sec=sec)
        s1 = score(S1, P)["all"][0]; s8 = score(S8, P)["all"][0]
        res.append(((s1 + s8) / 2, s1, s8, d, H, e, ef, sec))
    res.sort(reverse=True)
    print("\nbest of grid (mean, 1v1, 8v8, d, H, e, ef, sec):")
    for r in res[:15]: print("  ", r)
    v4 = (score(S1, base)["all"][0] + score(S8, base)["all"][0]) / 2
    print("v4 mean", round(v4, 3))
    json.dump([r for r in res], open(os.path.join(data, "phi_grid.json"), "w"))

if __name__ == "__main__":
    main()
