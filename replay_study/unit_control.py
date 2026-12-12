#!/usr/bin/env python3
"""unit_control.py -- how top players control their army, from replay orders + Gex positions (micro.py).

    python unit_control.py extract <ids.txt> <out.jsonl>     # one record per army order event, per game, in parallel
    python unit_control.py snap <ids.txt> <out.jsonl>        # per-player 10 s snapshots: groups, contact, spread

An "order event" = one player's order at one frame to army units (a line-drag formation sends one MOVE per unit;
those are merged).  Each event is described by its situation (where the units are, the nearest enemy combatants, local
force within 900 elmos, losses near them in the last 15 s, enemy towers in reach) and by what it does (advance /
retreat / lateral relative to the nearest enemy, queue length, formation, focus fire target).
"""
import sys, json, math, collections, statistics
from pathlib import Path
from multiprocessing import Pool
from micro import Micro, FPS, ARMY_CATS

D = Path('/tmp/claude-0/s/508563436054/scratchpad')
SNAP = 60          # snapshot step (frames)
R_LOCAL = 900


def dist(a, b): return math.hypot(a[0] - b[0], a[1] - b[1])


class Snaps:
    """Positions of every combat unit and static defence every SNAP frames."""
    def __init__(self, m):
        self.m = m
        self.frames = {}
        last = max([k["frame"] for k in m.killed] + [max(m.pos)])
        alive_ids = [u["unitID"] for u in m.created]
        self.static = []   # (uid, team, x, z, cost, range, born_f, died_f)
        for u in m.created:
            uid = u["unitID"]; c = m.ucat(uid)
            if c in ("def_gnd",):
                d = m.defs[u["definitionID"]]
                self.static.append((uid, u["teamID"], u["unitX"], u["unitZ"], d.get("metalCost") or 0, d.get("attackRange") or 0,
                                    u["frame"], m.died.get(uid, 10 ** 9)))
        self.mob = [u["unitID"] for u in m.created if m.ucat(u["unitID"]) in ARMY_CATS or m.ucat(u["unitID"]) == "commander"]
        self.last = last

    def at(self, f):
        f = (f // SNAP) * SNAP
        if f in self.frames: return self.frames[f]
        m = self.m; out = []
        for uid in self.mob:
            p = m.where(uid, f)
            if p is None: continue
            d = m.defs[m.unit_def[uid]]
            out.append((uid, m.unit_team[uid], p[0], p[1], d.get("metalCost") or 0, d.get("attackRange") or 0, m.ucat(uid)))
        self.frames[f] = out
        return out

    def towers(self, f):
        return [s for s in self.static if s[6] <= f <= s[7]]


def summarize_event(m, S, f, team, units, targets, cmd, flags, n_queue, tunit):
    """Describe one army order event."""
    m_allies = set(m.ally_teams(team))
    pts = [m.where(u, f) for u in units]
    pts = [p for p in pts if p]
    if not pts: return None
    cx = sum(p[0] for p in pts) / len(pts); cz = sum(p[1] for p in pts) / len(pts)
    snap = S.at(f)
    en = [s for s in snap if s[1] not in m_allies and s[6] != "commander"]
    fr = [s for s in snap if s[1] in m_allies]
    near_en = sorted(((dist((cx, cz), (s[2], s[3])), s) for s in en), key=lambda x: x[0])
    nd = near_en[0][0] if near_en else None
    ne = near_en[0][1] if near_en else None
    own_v = sum(s[4] for s in fr if dist((cx, cz), (s[2], s[3])) < R_LOCAL)
    en_v = sum(s[4] for d_, s in near_en if d_ < R_LOCAL)
    # wider ring: what is coming
    en_v2 = sum(s[4] for d_, s in near_en if d_ < 2 * R_LOCAL)
    own_v2 = sum(s[4] for s in fr if dist((cx, cz), (s[2], s[3])) < 2 * R_LOCAL)
    tw = [s for s in S.towers(f) if s[1] not in m_allies]
    tw_v = sum(s[4] for s in tw if dist((cx, cz), (s[2], s[3])) < s[5] + 300)
    # losses in the last 15 s within 1200
    lo = le = 0.0
    for k in m.kills_between(f - 450, f):
        if dist((cx, cz), (k["killedX"], k["killedZ"])) > 1200: continue
        c = m.cost(k["definitionID"])
        if k["teamID"] in m_allies: lo += c
        else: le += c
    rec = dict(uids=sorted(units)[:60], f=f, team=team, cmd=cmd, flags=flags, n=len(units), q=n_queue, cx=round(cx), cz=round(cz),
               prog=round(m.prog(team, cx, cz), 3), nd=round(nd) if nd is not None else None,
               own_v=round(own_v), en_v=round(en_v), own_v2=round(own_v2), en_v2=round(en_v2), tw_v=round(tw_v),
               lost15=round(lo), killed15=round(le),
               val=round(sum(m.ucost(u) for u in units)),
               rng=round(statistics.median([m.defs[m.unit_def[u]].get("attackRange") or 0 for u in units])),
               spd=round(statistics.median([m.speed(u) for u in units])),
               names=collections.Counter(m.name(m.unit_def[u]) for u in units).most_common(3))
    if ne is not None:
        rec["ne_rng"] = ne[5]; rec["ne_name"] = m.name(m.unit_def[ne[0]])
    if targets:
        tx = sum(t[0] for t in targets) / len(targets); tz = sum(t[1] for t in targets) / len(targets)
        rec["tx"], rec["tz"] = round(tx), round(tz)
        rec["tprog"] = round(m.prog(team, tx, tz), 3)
        rec["tdist"] = round(dist((cx, cz), (tx, tz)))
        if ne is not None:
            ep = (ne[2], ne[3])
            rec["d_en_after"] = round(dist((tx, tz), ep))      # how far the target is from the nearest enemy
        # formation width (line drag): spread of per-unit targets
        if len(targets) > 2:
            rec["fw"] = round(max(dist(a, b) for a in targets[:30] for b in targets[:30]))
    if tunit is not None:
        rec["tu"] = tunit
        did = m.unit_def.get(tunit)
        if did is not None:
            rec["tu_cat"] = m.ucat(tunit); rec["tu_name"] = m.name(did); rec["tu_cost"] = m.cost(did)
            rec["tu_team_en"] = m.unit_team.get(tunit) not in m_allies
    return rec


def order_events(m):
    """Merge per-unit orders of one frame/player (line formations) into events; army units only."""
    ev = collections.OrderedDict()
    for o in m.orders:
        if o.cmd not in ("MOVE", "FIGHT", "ATTACK", "PATROL", "STOP", "AREA_ATTACK", "GUARD", "SET_TARGET", "UNIT_SET_TARGET") and not (isinstance(o.cmd, int)):
            continue
        army = [u for u in o.units if m.ucat(u) in ARMY_CATS and m.unit_team.get(u) == o.team]
        if not army: continue
        key = (o.f, o.pn, o.cmd if o.kind in ("P", "M") else (o.cmd, id(o)))
        e = ev.setdefault(key, dict(f=o.f, team=o.team, cmd=o.cmd, flags=set(), units=[], targets=[], tunit=None, kinds=set()))
        e["flags"].update(o.flags); e["kinds"].add(o.kind)
        e["units"].extend(army)
        t = o.target()
        if t: e["targets"].append(t)
        if o.target_unit() is not None: e["tunit"] = o.target_unit()
    return list(ev.values())


def game_records(gid):
    try:
        m = Micro(D / 'data', D / 'orders', gid)
    except Exception as ex:
        return [dict(gid=gid, error=str(ex))]
    m.kills_between = _kills_between(m)
    S = Snaps(m)
    out = []
    evs = order_events(m)
    # queue length: shift-appended position orders to the same unit set within 2 frames
    for e in evs:
        units = list(dict.fromkeys(e["units"]))
        r = summarize_event(m, S, e["f"], e["team"], units, e["targets"], str(e["cmd"]), "".join(sorted(e["flags"])) + "|" + "".join(sorted(e["kinds"])),
                            0, e["tunit"])
        if r is None: continue
        r["gid"] = gid; r["won"] = m.teams[e["team"]]["won"]; r["player"] = m.teams[e["team"]]["name"]
        r["mode"] = "1v1" if len(m.teams) == 2 else "team"
        out.append(r)
    return out


def _kills_between(m):
    fr = [k["frame"] for k in m.killed]
    import bisect
    def kb(f0, f1):
        return m.killed[bisect.bisect_left(fr, f0):bisect.bisect_right(fr, f1)]
    return kb


def main():
    mode, ids_file, out = sys.argv[1], sys.argv[2], sys.argv[3]
    ids = [l.strip() for l in open(ids_file) if l.strip()]
    fn = {"extract": game_records}[mode]
    with Pool(8) as p, open(out, "w") as fo:
        for recs in p.imap_unordered(fn, ids):
            for r in recs: fo.write(json.dumps(r) + "\n")
            print(recs[0].get("gid") if recs else "?", len(recs), flush=True)


if __name__ == "__main__":
    main()
