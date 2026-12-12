#!/usr/bin/env python3
"""fight_micro.py -- per fight: what each side brought, how it controlled its units, what it got.

    python fight_micro.py <ids.txt> <out.jsonl>

Fights come from fights.fights() (kills chained within 20 s and 1200 elmos).  For each side:
  force    armed mobile value within 1500 of the fight centre at the start (snapshot), plus towers in range
  orders   orders its army units in the fight got from 20 s before the first kill to the last kill
           (per unit-second; split MOVE / FIGHT / ATTACK; back / side / forward relative to the nearest enemy)
  lost     metal lost in the fight;  survived = share of its starting army value still alive 30 s after the end
  left     share of its surviving army that ended > 1500 from the centre (it pulled out)
"""
import sys, json, math, collections
from pathlib import Path
from multiprocessing import Pool
from micro import Micro, FPS, ARMY_CATS
from fights import fights
from unit_control import Snaps, dist, D


def one(gid):
    try: m = Micro(D / 'data', D / 'orders', gid)
    except Exception as ex: return []
    S = Snaps(m)
    out = []
    for fg in fights(m):
        tot = sum(fg["lost"].values())
        if tot < 300: continue
        f0, f1 = int(fg["t0"] * FPS), int(fg["t1"] * FPS)
        c = (fg["x"], fg["z"])
        snap = S.at(max(0, f0 - 300))           # 10 s before the first kill
        rec = dict(gid=gid, t0=fg["t0"], t1=fg["t1"], x=round(c[0]), z=round(c[1]), mode="1v1" if len(m.teams) == 2 else "team", sides={})
        allies = collections.defaultdict(list)
        for t in m.teams: allies[m.teams[t]["ally"]].append(t)
        for a, teams in allies.items():
            ts = set(teams)
            units = [s for s in snap if s[1] in ts and s[6] != "commander" and dist(c, (s[2], s[3])) < 1500]
            uids = {s[0] for s in units}
            force = sum(s[4] for s in units)
            towers = sum(s[4] for s in S.towers(f0) if s[1] in ts and dist(c, (s[2], s[3])) < s[5] + 400)
            lost = sum(fg["lost"][t] for t in ts)
            # orders to these units in the window
            n_ord = collections.Counter(); per_unit = collections.Counter()
            dirs = collections.Counter()
            for u in uids:
                for o in m.unit_orders.get(u, []):
                    if f0 - 600 <= o.f <= f1:
                        n_ord[o.cmd] += 1; per_unit[u] += 1
            # distinct order frames (a click = one frame), per unit
            frames = set()
            for u in uids:
                for o in m.unit_orders.get(u, []):
                    if f0 - 600 <= o.f <= f1: frames.add(o.f)
            dur = max(10.0, (f1 - (f0 - 600)) / FPS)
            alive_after = [u for u in uids if m.alive(u, f1 + 900)]
            surv_v = sum(m.ucost(u) for u in alive_after)
            far = 0.0
            for u in alive_after:
                p = m.where(u, f1 + 900)
                if p and dist(c, p) > 1500: far += m.ucost(u)
            rec["sides"][a] = dict(teams=teams, won_game=m.teams[teams[0]]["won"], force=round(force), towers=round(towers), n_units=len(uids),
                                   lost=round(lost), surv=round(surv_v / force, 3) if force else None,
                                   left=round(far / surv_v, 3) if surv_v else None,
                                   ord_per_unit_s=round(sum(per_unit.values()) / max(1, len(uids)) / dur, 3),
                                   clicks_per_s=round(len(frames) / dur, 3),
                                   share_move=round(n_ord["MOVE"] / max(1, sum(n_ord.values())), 3), n_orders=sum(n_ord.values()),
                                   prog=round(m.prog(teams[0], *c), 3), players=[m.teams[t]["name"] for t in teams])
        out.append(rec)
    return out


def main():
    ids = [l.strip() for l in open(sys.argv[1]) if l.strip()]
    with Pool(8) as p, open(sys.argv[2], "w") as fo:
        for recs in p.imap_unordered(one, ids):
            for r in recs: fo.write(json.dumps(r) + "\n")


if __name__ == "__main__":
    main()
