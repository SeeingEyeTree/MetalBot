#!/usr/bin/env python3
"""micro.py -- a Gex game (gex_game.Game) joined with the replay's order stream (tools/orders.mjs).

The replay holds every order every player gave: SELECT + COMMAND (applies to the selection), AICOMMAND(S) (widget
orders with explicit unit ids: BAR's line-drag formation sends one MOVE per unit, flag 'r').  Gex holds every unit's
position every 900 frames, creation / death positions and both positions at each kill.  Unit ids are the engine's, the
same in both (checked: 537/537 ids, 0 team mismatches in a BPL game).

    from micro import Micro
    m = Micro(data_dir, orders_dir, gid)
    m.orders                     # [Order] sorted by frame: f, team, kind, cmd, params, flags, units
    m.unit_orders[uid]           # that unit's orders
    m.pos(uid, frame)            # estimated (x, z): order-driven dead reckoning between the 30 s samples,
                                 # drift-corrected to the next sample; None if the unit is not alive
    m.alive(uid, frame)
    m.army_units(team, frame)    # mobile armed (cat army / army_aa) ground units alive at frame

Position estimate: from the last known sample, the unit walks at its def speed along its order queue (MOVE / FIGHT /
PATROL / position ATTACK targets; a non-shift order replaces the queue, shift appends); the error at the next sample is
spread linearly back over the interval.  Kill events add exact samples for the victim and the killer.
"""
import json, math, bisect, collections
from pathlib import Path
from gex_game import Game, cat_of, is_air, FPS

POS_CMDS = {"MOVE", "FIGHT", "PATROL", "ATTACK", "AREA_ATTACK"}
ARMY_CATS = {"army", "army_aa"}


class Order:
    __slots__ = ("f", "team", "pn", "kind", "cmd", "params", "flags", "units")

    def __init__(self, r, team):
        self.f, self.pn, self.kind, self.cmd, self.params, self.flags, self.units = r[0], r[1], r[2], r[3], r[4] or [], r[5] or "", r[6] or []
        self.team = team
        if isinstance(self.cmd, int) and self.cmd > 2 ** 31: self.cmd = "BUILD"

    @property
    def shift(self): return "s" in self.flags

    def target(self):
        """(x, z) for a position order, else None."""
        if self.cmd in POS_CMDS and len(self.params) >= 3: return (self.params[0], self.params[2])
        return None

    def target_unit(self):
        if self.cmd in ("ATTACK", "GUARD", "REPAIR", "RECLAIM", "CAPTURE") and len(self.params) == 1: return int(self.params[0])
        return None


class Micro(Game):
    def __init__(self, data_dir, orders_dir, gid):
        super().__init__(data_dir, gid)
        od = json.loads((Path(orders_dir) / f"{gid}.json").read_text())
        name2team = {v["name"]: t for t, v in self.teams.items()}
        self.pn_team = {}
        for p in od["players"]:
            if p["name"] in name2team: self.pn_team[p["pn"]] = name2team[p["name"]]
            elif p.get("team") is not None and p["team"] in self.teams: self.pn_team[p["pn"]] = p["team"]
        self.orders = []
        for r in od["orders"]:
            if r[2] == "D": continue
            t = self.pn_team.get(r[1])
            if t is None: continue
            self.orders.append(Order(r, t))
        self.orders.sort(key=lambda o: o.f)
        self.unit_orders = collections.defaultdict(list)
        for o in self.orders:
            for u in o.units:
                if self.unit_team.get(u) == o.team: self.unit_orders[u].append(o)
        self.draws = [r for r in od["orders"] if r[2] == "D"]
        self._samples()
        self.died = {k["unitID"]: k["frame"] for k in self.killed}
        self.cat = {did: ("air" if is_air(d) and cat_of(d) in ("army", "army_aa", "util_mobile") else cat_of(d)) for did, d in self.defs.items()}
        self._pc = {}

    # ---- samples ---------------------------------------------------------------------------------
    def _samples(self):
        s = collections.defaultdict(list)
        for u in self.created: s[u["unitID"]].append((u["frame"], u["unitX"], u["unitZ"]))
        for p in self.ev["unitPosition"]: s[p["unitID"]].append((p["frame"], p["x"], p["z"]))
        for k in self.killed:
            s[k["unitID"]].append((k["frame"], k["killedX"], k["killedZ"]))
            if k.get("attackerID") and k.get("attackerX") is not None:
                s[k["attackerID"]].append((k["frame"], k["attackerX"], k["attackerZ"]))
        self.samp = {}
        for u, v in s.items():
            v.sort()
            self.samp[u] = (v, [x[0] for x in v])

    def alive(self, uid, f):
        b = self.unit_born.get(uid)
        if b is None or f < b * FPS: return False
        d = self.died.get(uid)
        return d is None or f <= d

    def speed(self, uid):
        return (self.defs.get(self.unit_def.get(uid), {}).get("speed") or 0)

    def ucat(self, uid): return self.cat.get(self.unit_def.get(uid))

    def ucost(self, uid): return self.cost(self.unit_def.get(uid))

    def _walk(self, uid, f0, p0, f1):
        """Dead-reckon from (f0, p0) to f1 along the unit's queue."""
        v = self.speed(uid) / FPS
        if v <= 0: return p0
        ords = self.unit_orders.get(uid, [])
        # queue active at f0 = targets of the last non-shift order before f0 and its shift followers
        i = bisect.bisect_right([o.f for o in ords], f0)
        q = []
        j = i - 1
        while j >= 0:
            o = ords[j]
            if o.target(): q.insert(0, o.target())
            if not o.shift: break
            j -= 1
        x, z = p0; f = f0
        events = [o for o in ords[i:] if o.f <= f1]
        k = 0
        while f < f1:
            nf = events[k].f if k < len(events) else f1
            # walk from f to nf
            budget = (nf - f) * v
            while budget > 0 and q:
                tx, tz = q[0]; d = math.hypot(tx - x, tz - z)
                if d <= budget: x, z = tx, tz; budget -= d; q.pop(0)
                else: x += (tx - x) * budget / d; z += (tz - z) * budget / d; budget = 0
            f = nf
            if k < len(events):
                o = events[k]; k += 1
                if not o.shift: q = []
                if o.target(): q.append(o.target())
                elif not o.shift and o.cmd in ("STOP", "WAIT"): q = []
        return (x, z)

    def where(self, uid, f):
        if not self.alive(uid, f): return None
        key = (uid, f)
        if key in self._pc: return self._pc[key]
        sm = self.samp.get(uid)
        if not sm: return None
        v, fr = sm
        i = bisect.bisect_right(fr, f) - 1
        if i < 0: return None
        f0, x0, z0 = v[i]
        if f0 == f: r = (x0, z0)
        else:
            est = self._walk(uid, f0, (x0, z0), f)
            if i + 1 < len(v):
                f1, x1, z1 = v[i + 1]
                e1 = self._walk(uid, f0, (x0, z0), f1)
                w = (f - f0) / max(1, f1 - f0)
                r = (est[0] + (x1 - e1[0]) * w, est[1] + (z1 - e1[1]) * w)
            else: r = est
        if len(self._pc) > 400000: self._pc.clear()
        self._pc[key] = r
        return r

    def units_of(self, team, f, cats=None):
        out = []
        for u in self.created:
            if u["frame"] > f: break
            uid = u["unitID"]
            if u["teamID"] != team or not self.alive(uid, f): continue
            if cats and self.ucat(uid) not in cats: continue
            out.append(uid)
        return out

    def army_units(self, team, f): return self.units_of(team, f, ARMY_CATS)

    def enemy_teams(self, team):
        a = self.teams[team]["ally"]
        return [t for t, v in self.teams.items() if v["ally"] != a]

    def ally_teams(self, team):
        a = self.teams[team]["ally"]
        return [t for t, v in self.teams.items() if v["ally"] == a]
