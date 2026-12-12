#!/usr/bin/env python3
"""paths.py -- the routes army units take into the enemy base, and what they do when they get there.

    python paths.py <ids.txt> <out.jsonl>

A trip = one army unit going from prog < 0.4 (our side) to prog > 0.75 (deep in the enemy side) without coming back.
Its track is the estimated position every 3 s (micro.Micro.where).  Per trip, compared with the straight line between
the same two points walked at the same pace:
  detour   path length / straight distance
  lat      the largest sideways offset of the track from the straight line (elmos)
  tw_min   closest approach to a live enemy ground tower (edge of its range: distance - range), track vs straight
  en_min   closest approach to an enemy army unit (snapshot), track vs straight
  edge     share of the track within 1000 elmos of a map edge, track vs straight
Then the first 3 enemy things it killed after arriving (category), and how long it lived after arriving.
"""
import sys, json, math, collections, bisect
from multiprocessing import Pool
from micro import Micro, FPS, ARMY_CATS
from unit_control import Snaps, dist, D

STEP = 90


def edge_d(m, p):
    if not m.map_w: return None
    return min(p[0], p[1], m.map_w - p[0], m.map_h - p[1])


def one(gid):
    try: m = Micro(D / 'data', D / 'orders', gid)
    except Exception: return []
    S = Snaps(m)
    kills_by = collections.defaultdict(list)
    for k in m.killed:
        if k.get("attackerID"): kills_by[k["attackerID"]].append(k)
    out = []
    for u in m.created:
        uid = u["unitID"]
        if m.ucat(uid) not in ARMY_CATS: continue
        team = u["teamID"]
        if team not in m.teams: continue
        f_end = m.died.get(uid, int(max(m.pos)) + 900)
        f = u["frame"]; last_home = None; trip = None
        while f <= f_end:
            p = m.where(uid, f)
            if p:
                pr = m.prog(team, *p)
                if pr is None: break
                if pr < 0.4: last_home = f
                elif pr > 0.75 and last_home is not None:
                    trip = (last_home, f); break
            f += STEP
        if not trip: continue
        f0, f1 = trip
        track = [(ff, m.where(uid, ff)) for ff in range(f0, f1 + 1, STEP)]
        track = [(ff, p) for ff, p in track if p]
        if len(track) < 3: continue
        a, b = track[0][1], track[-1][1]
        L = sum(dist(track[i][1], track[i + 1][1]) for i in range(len(track) - 1))
        Ls = dist(a, b) or 1
        ax = ((b[0] - a[0]) / Ls, (b[1] - a[1]) / Ls)
        lat = max(abs((p[0] - a[0]) * -ax[1] + (p[1] - a[1]) * ax[0]) for _, p in track)
        allies = set(m.ally_teams(team))
        tw_t = tw_s = en_t = en_s = 1e9; ed_t = ed_s = 0
        n = len(track)
        for i, (ff, p) in enumerate(track):
            w = i / (n - 1); ps = (a[0] + (b[0] - a[0]) * w, a[1] + (b[1] - a[1]) * w)
            for s in S.towers(ff):
                if s[1] in allies: continue
                tw_t = min(tw_t, dist(p, (s[2], s[3])) - s[5]); tw_s = min(tw_s, dist(ps, (s[2], s[3])) - s[5])
            for s in S.at(ff):
                if s[1] in allies or s[6] == "commander": continue
                en_t = min(en_t, dist(p, (s[2], s[3]))); en_s = min(en_s, dist(ps, (s[2], s[3])))
            e1, e2 = edge_d(m, p), edge_d(m, ps)
            if e1 is not None:
                ed_t += e1 < 1000; ed_s += e2 < 1000
        ks = [k for k in kills_by.get(uid, []) if k["frame"] >= f1][:3]
        lived = (m.died.get(uid, 10 ** 9) - f1) / FPS
        out.append(dict(gid=gid, uid=uid, team=team, name=m.name(u["definitionID"]), mode="1v1" if len(m.teams) == 2 else "team",
                        won=m.teams[team]["won"], f0=f0, f1=f1, dur=round((f1 - f0) / FPS), detour=round(L / Ls, 2), lat=round(lat),
                        Ls=round(Ls), tw_t=round(tw_t), tw_s=round(tw_s), en_t=round(en_t), en_s=round(en_s),
                        edge_t=round(ed_t / n, 2), edge_s=round(ed_s / n, 2), kills=[m.ucat(k["unitID"]) for k in ks],
                        lived=round(min(lived, 9999)), spd=m.speed(uid), cost=m.ucost(uid)))
    return out


def main():
    ids = [l.strip() for l in open(sys.argv[1]) if l.strip()]
    with Pool(8) as p, open(sys.argv[2], "w") as fo:
        for recs in p.imap_unordered(one, ids):
            for r in recs: fo.write(json.dumps(r) + "\n")


if __name__ == "__main__":
    main()
