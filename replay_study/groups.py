#!/usr/bin/env python3
"""groups.py -- how a player's army is split into groups and how the groups (and teammates) act together.

    python groups.py <ids.txt> <out.jsonl>

Every 10 s, per player: army units (micro.where) clustered by single linkage at 600 elmos; a group = a cluster worth
>= 200 metal.  Per group: value, units, centroid prog, engaged (an enemy combatant or building within 900).
Per snapshot: n groups, share of army value in the largest group / near home / in the enemy half, engaged groups and the
largest distance between two engaged groups.  Team games also get, per engaged group, how many allied players have an
engaged group within 1500 of it (fighting together).
"""
import sys, json, math, collections
from multiprocessing import Pool
from micro import Micro, FPS, ARMY_CATS
from unit_control import Snaps, dist, D

STEP = 300
LINK = 600


def clusters(pts):
    n = len(pts); parent = list(range(n))
    def find(i):
        while parent[i] != i: parent[i] = parent[parent[i]]; i = parent[i]
        return i
    # grid hash
    cell = collections.defaultdict(list)
    for i, p in enumerate(pts): cell[(int(p[0] // LINK), int(p[1] // LINK))].append(i)
    for (cx, cz), idx in cell.items():
        for dx in (-1, 0, 1):
            for dz in (-1, 0, 1):
                for j in cell.get((cx + dx, cz + dz), []):
                    for i in idx:
                        if i < j and dist(pts[i], pts[j]) <= LINK:
                            a, b = find(i), find(j)
                            if a != b: parent[a] = b
    g = collections.defaultdict(list)
    for i in range(n): g[find(i)].append(i)
    return list(g.values())


def one(gid):
    try: m = Micro(D / 'data', D / 'orders', gid)
    except Exception: return []
    S = Snaps(m)
    buildings = [(u["unitID"], u["teamID"], u["unitX"], u["unitZ"], u["frame"]) for u in m.created if (m.defs[u["definitionID"]].get("speed") or 0) == 0]
    out = []
    last = int(max(m.pos))
    for f in range(1800, last, STEP):
        snap = S.at(f)
        per = {}
        for team in m.teams:
            allies = set(m.ally_teams(team))
            mine = [s for s in snap if s[1] == team and s[6] in ARMY_CATS]
            if not mine: continue
            en = [s for s in snap if s[1] not in allies and s[6] != "commander"]
            eb = [b for b in buildings if b[1] not in allies and b[4] <= f and m.alive(b[0], f)]
            gs = []
            for c in clusters([(s[2], s[3]) for s in mine]):
                v = sum(mine[i][4] for i in c)
                if v < 200: continue
                cx = sum(mine[i][2] for i in c) / len(c); cz = sum(mine[i][3] for i in c) / len(c)
                eng = any(dist((cx, cz), (s[2], s[3])) < 900 for s in en) or any(dist((cx, cz), (b[2], b[3])) < 700 for b in eb)
                gs.append(dict(v=round(v), n=len(c), x=round(cx), z=round(cz), prog=round(m.prog(team, cx, cz), 3), eng=eng))
            tot = sum(s[4] for s in mine)
            per[team] = dict(tot=round(tot), groups=gs)
        for team, d in per.items():
            gs = d["groups"]
            engd = [g for g in gs if g["eng"]]
            spread = max((dist((a["x"], a["z"]), (b["x"], b["z"])) for a in engd for b in engd), default=0)
            together = []
            if len(m.teams) > 2:
                for g in engd:
                    k = 0
                    for t2 in m.ally_teams(team):
                        if t2 == team or t2 not in per: continue
                        if any(h["eng"] and dist((g["x"], g["z"]), (h["x"], h["z"])) < 1500 for h in per[t2]["groups"]): k += 1
                    together.append(k)
            out.append(dict(gid=gid, f=f, team=team, won=m.teams[team]["won"], mode="1v1" if len(m.teams) == 2 else "team",
                            tot=d["tot"], n_groups=len(gs), largest=round(max([g["v"] for g in gs], default=0) / max(1, d["tot"]), 3),
                            in_groups=round(sum(g["v"] for g in gs) / max(1, d["tot"]), 3),
                            n_eng=len(engd), eng_spread=round(spread), together=together,
                            enemy_half=round(sum(g["v"] for g in gs if g["prog"] > 0.5) / max(1, d["tot"]), 3),
                            home=round(sum(g["v"] for g in gs if g["prog"] < 0.3) / max(1, d["tot"]), 3),
                            groups=gs))
    return out


def main():
    ids = [l.strip() for l in open(sys.argv[1]) if l.strip()]
    with Pool(8) as p, open(sys.argv[2], "w") as fo:
        for recs in p.imap_unordered(one, ids):
            for r in recs: fo.write(json.dumps(r) + "\n")


if __name__ == "__main__":
    main()
