#!/usr/bin/env python3
"""fights.py -- cluster kills into fights and ask what wins a fight (1v1 games).

A fight = kills chained within GAP seconds and R elmos of the running centre.  Per fight: metal each side lost,
where it was (prog from side A: 0 = A's side, 1 = B's side), whether static defence or a commander got kills.
Then: share of fights won by the side nearer its own base, by the side with towers in it, by size.

  python replay_study/fights.py <data_dir> <ids_file> [--min 600]
"""
import argparse, collections, math, statistics, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from gex_game import Game

GAP, R = 20.0, 1200.0

def fights(g):
    out = []; cur = None
    for k in g.killed:
        if k["teamID"] not in g.teams: continue
        at = k.get("attackerTeam")
        if at is None or at == k["teamID"]: continue
        t = k["frame"] / 30; x, z = k["killedX"], k["killedZ"]
        if cur and t - cur["t1"] <= GAP and math.hypot(x - cur["x"], z - cur["z"]) <= R:
            n = cur["n"]; cur["x"] = (cur["x"] * n + x) / (n + 1); cur["z"] = (cur["z"] * n + z) / (n + 1); cur["n"] += 1
        else:
            cur = dict(t0=t, t1=t, x=x, z=z, n=1, lost=collections.Counter(), deflost=collections.Counter(),
                       defk=collections.Counter(), comk=collections.Counter(), ecolost=collections.Counter(), kinds=collections.Counter())
            out.append(cur)
        cur["t1"] = t
        v = g.cost(k["definitionID"]); vt = k["teamID"]
        cur["lost"][vt] += v
        vc = g.cat.get(k["definitionID"])
        if vc in ("mex", "energy", "con", "nano", "factory", "converter"): cur["ecolost"][vt] += v
        ad = k.get("attackerDefinitionID")
        if ad in g.defs:
            ac = g.cat[ad]
            if ac in ("def_gnd", "def_aa"): cur["defk"][at] += v
            if ac == "commander": cur["comk"][at] += v
            cur["kinds"][g.name(ad)] += v
    return out

def main():
    ap = argparse.ArgumentParser(); ap.add_argument("data"); ap.add_argument("ids"); ap.add_argument("--min", type=float, default=600)
    a = ap.parse_args()
    rows = []
    for gid in Path(a.ids).read_text().split():
        try: g = Game(a.data, gid)
        except Exception: continue
        if len(g.teams) != 2: continue
        ta, tb = sorted(g.teams)
        for f in fights(g):
            tot = f["lost"][ta] + f["lost"][tb]
            if tot < a.min: continue
            p = g.prog(ta, f["x"], f["z"])
            winner = ta if f["lost"][ta] < f["lost"][tb] else tb
            home = ta if p < 0.5 else tb             # side the fight is nearer to
            near = abs(p - 0.5)
            rows.append(dict(t=f["t0"], tot=tot, ratio=max(f["lost"][ta], f["lost"][tb]) / max(1, min(f["lost"][ta], f["lost"][tb])),
                             winner_home=(winner == home), near=near, prog=p,
                             tower_side=(max(f["defk"], key=f["defk"].get) if f["defk"] else None), winner=winner,
                             com_side=(max(f["comk"], key=f["comk"].get) if f["comk"] else None),
                             game_winner=(ta if g.teams[ta]["won"] else tb), eco=sum(f["ecolost"].values())))
    print(f"{len(rows)} fights >= {a.min:.0f} metal lost in total")
    def share(sel, pred, label):
        s = [r for r in rows if sel(r)]
        if s: print(f"  {label}: {sum(pred(r) for r in s)}/{len(s)} = {sum(pred(r) for r in s)/len(s):.2f}  (median size {statistics.median(r['tot'] for r in s):.0f}, ratio {statistics.median(r['ratio'] for r in s):.2f})")
    share(lambda r: r["near"] < 0.1, lambda r: r["winner_home"], "fights in the middle (0.4-0.6): won by the nearer side")
    share(lambda r: 0.1 <= r["near"] < 0.3, lambda r: r["winner_home"], "fights at 0.2-0.4 / 0.6-0.8: won by the side nearer home")
    share(lambda r: r["near"] >= 0.3, lambda r: r["winner_home"], "fights deep in one half (<0.2 / >0.8): won by the defender")
    share(lambda r: r["tower_side"] is not None, lambda r: r["winner"] == r["tower_side"], "fights where towers killed: won by the tower side")
    share(lambda r: r["com_side"] is not None, lambda r: r["winner"] == r["com_side"], "fights where a commander killed: won by its side")
    share(lambda r: True, lambda r: r["winner"] == r["game_winner"], "all fights: won by the eventual game winner")
    for lo, hi in [(0, 300), (300, 600), (600, 900), (900, 1500), (1500, 9999)]:
        share(lambda r, lo=lo, hi=hi: lo <= r["t"] < hi, lambda r: r["winner"] == r["game_winner"], f"  fights at {lo//60}-{hi//60} min won by game winner")
    big = sorted(rows, key=lambda r: -r["tot"])[: max(10, len(rows) // 10)]
    print(f"  biggest 10% of fights won by the game winner: {sum(r['winner']==r['game_winner'] for r in big)}/{len(big)}; median ratio {statistics.median(r['ratio'] for r in big):.2f}")

if __name__ == "__main__":
    main()
