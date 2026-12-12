#!/usr/bin/env python3
"""unit_value.py -- what each unit type returns: metal killed by it vs metal spent on it (many games).

  python replay_study/unit_value.py <data_dir> <ids_file> [--by cat|name] [--t1 SECONDS] [--winners]

Kills are credited to the attacker's def (Gex attackerDefinitionID).  'spent' = metal of units of that def
started (each counted once).  ratio = killed / spent.  Also 'eco_killed' = how much of the kill was enemy
eco / build power (mex, energy, converters, cons, nanos, factories), the doctrine target.
"""
import argparse, collections, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from gex_game import Game

ECO_CATS = {"mex", "energy", "converter", "storage", "con", "con_t2", "con_t3", "nano", "factory", "commander"}

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("data"); ap.add_argument("ids"); ap.add_argument("--by", default="name")
    ap.add_argument("--t0", type=float, default=0); ap.add_argument("--t1", type=float, default=1e9)
    ap.add_argument("--winners", action="store_true"); ap.add_argument("--losers", action="store_true")
    ap.add_argument("--min-spent", type=float, default=2000); ap.add_argument("--top", type=int, default=60)
    a = ap.parse_args()
    spent = collections.Counter(); killed = collections.Counter(); eco_k = collections.Counter()
    cnt = collections.Counter(); lost = collections.Counter(); games = collections.Counter()
    hum = {}
    for gid in Path(a.ids).read_text().split():
        try: g = Game(a.data, gid)
        except Exception as e: print("skip", gid, e, file=sys.stderr); continue
        keep = lambda t: t in g.teams and ((not a.winners and not a.losers) or (a.winners and g.teams[t]["won"]) or (a.losers and not g.teams[t]["won"]))
        key = (lambda d: g.cat[d]) if a.by == "cat" else (lambda d: g.name(d))
        seen = set()
        for u in g.created:
            t = u["frame"] / 30
            if u["frame"] == 0 or not (a.t0 <= t < a.t1) or not keep(u["teamID"]): continue
            k = key(u["definitionID"]); spent[k] += g.cost(u["definitionID"]); cnt[k] += 1
            hum[k] = g.hname(u["definitionID"]) + " / " + g.cat[u["definitionID"]]; seen.add(k)
        for k in seen: games[k] += 1
        for kv in g.killed:
            t = kv["frame"] / 30
            if not (a.t0 <= t < a.t1): continue
            at, vt, ad = kv.get("attackerTeam"), kv["teamID"], kv.get("attackerDefinitionID")
            if vt in g.teams and keep(vt):
                lost[key(kv["definitionID"])] += g.cost(kv["definitionID"])
            if at is None or ad is None or ad not in g.defs or not keep(at) or vt not in g.teams: continue
            if g.teams[vt]["ally"] == g.teams.get(at, {}).get("ally"): continue
            k = key(ad); v = g.cost(kv["definitionID"])
            killed[k] += v
            if g.cat.get(kv["definitionID"]) in ECO_CATS: eco_k[k] += v
    rows = [(k, spent[k], killed[k], eco_k[k], lost[k], cnt[k], games[k]) for k in spent if spent[k] >= a.min_spent]
    rows.sort(key=lambda r: -r[1])
    print(f"{'unit':14s} {'what':38s} {'n':>5s} {'games':>5s} {'spent':>8s} {'killed':>8s} {'ratio':>6s} {'eco_k%':>6s} {'lost':>8s} {'surv':>5s}")
    for k, s, kl, ek, ls, n, gm in rows[:a.top]:
        print(f"{k[:14]:14s} {hum.get(k,'')[:38]:38s} {n:5d} {gm:5d} {s:8.0f} {kl:8.0f} {kl/s:6.2f} {100*ek/max(kl,1):6.0f} {ls:8.0f} {1-ls/s:5.2f}")

if __name__ == "__main__":
    main()
