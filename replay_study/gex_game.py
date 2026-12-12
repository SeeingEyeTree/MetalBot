#!/usr/bin/env python3
"""gex_game.py -- load one Gex game-event dump and derive per-team facts.

A Gex dump (fetch_gex.py events) is the engine's own record of a replay played back headless:
unit created (type, position, frame), unit killed (killer type, both positions), factory output,
positions of mobile units every 900 frames, team stats + extra stats (army / eco / defence value,
build power available / used, banked metal) every 450 frames.

    from gex_game import Game
    g = Game(data_dir, gid)          # meta + events
    g.teams                          # {teamID: {name, skill, ally, won, start:(x,z), faction}}
    g.eco(team)                      # list of 15 s rows: t, m_inc, e_inc, m_used, m_excess, army, eco, bp_av, bp_used, bank
    g.build_order(team, n)           # first n things the team started: (t, name, cat, x, z)
    g.spend(team, t0, t1)            # metal started per category in [t0, t1) seconds
    g.trades(team, t0, t1)           # metal killed / lost by category

Times are game seconds (frame / 30).  "Started" = unit_created (the nanoframe), not finished.
Categories: see cat_of().
"""
import gzip, json, math, collections
from pathlib import Path

FPS = 30.0

# ---- categories ---------------------------------------------------------------------------------
def cat_of(d):
    """One coarse category per unit def (dict from unitDefinitions)."""
    n = d["definitionName"]; g = d.get("unitGroup") or ""
    static = (d.get("speed") or 0) == 0
    if any(k in n for k in ("_hat_", "shoulder", "necklace", "_xmas", "halloween")): return "cosmetic"
    if d.get("isCommander"): return "commander"
    if d.get("isFactory"): return "factory"
    if d.get("isMetalExtractor") or d.get("extractsMetal"): return "mex"
    if static and (d.get("energyConversionCapacity") or 0) > 0: return "converter"
    if static and ((d.get("energyProduction") or 0) > 0 or (d.get("windGenerator") or 0) > 0 or (d.get("tidalGenerator") or 0) > 0 or g == "energy"):
        return "energy"
    if static and (d.get("metalStorage") or 0) + (d.get("energyStorage") or 0) > 0 and (d.get("weaponCount") or 0) == 0:
        return "storage"
    if static and (d.get("buildPower") or 0) > 0 and (d.get("weaponCount") or 0) == 0: return "nano"
    if not static and (d.get("buildPower") or 0) > 0:
        return "con_t2" if g == "buildert2" else ("con_t3" if g == "buildert3" else "con")
    if static:
        if g in ("nuke",): return "nuke"
        if g in ("antinuke",): return "antinuke"
        if g in ("aa",): return "def_aa"
        if (d.get("weaponCount") or 0) > 0: return "def_gnd"
        if (d.get("radarDistance") or 0) > 0 or g == "util": return "util_static"
        return "static_other"
    # mobile, armed or not
    if n in AIR: return "air_aa" if g in ("aa", "weaponaa") else "air"
    if g in ("aa", "weaponaa"): return "army_aa"
    if (d.get("weaponCount") or 0) == 0: return "util_mobile"
    return "army"

# air units by name (Gex defs carry no canFly flag); filled from name patterns + known list
AIR = set()
AIR_HINT = ("armpeep", "corfink", "armfig", "corveng", "armthund", "corshad", "armkam", "corbw", "armca", "corca",
            "armatlas", "corvalk", "armhawk", "corvamp", "armbrawl", "corape", "armpnix", "corhurc", "armawac", "corawac",
            "armlance", "cortitan", "armdfly", "corseah", "armblade", "armliche", "corcrw", "corcrwh", "armsfig",
            "corsfig", "armsaber", "corcut", "armsb", "corsb", "armseap", "corseap", "armsehak", "corhunt", "armaca",
            "coraca", "armstil", "armhvytrans", "corhvytrans", "legca", "legaca", "legfig", "legkam", "legmos", "legatrans",
            "legcib", "legnap", "legphoenix", "legionnaire", "legvenator", "legwhisper", "legatorpbomber", "legstronghold",
            "legmineb", "legheavydrone", "legfort", "armfify", "corfify")

def is_air(d):
    n = d["definitionName"]
    if n in AIR_HINT: return True
    tip = (d.get("tooltip") or "").lower()
    return any(k in tip for k in ("fighter", "bomber", "gunship", "air ", "aircraft", "transport", "scout plane", "drone",
                                  "radar plane", "seaplane", "airship", "flying"))

# ---- game ---------------------------------------------------------------------------------------
class Game:
    def __init__(self, data_dir, gid):
        data_dir = Path(data_dir)
        self.gid = gid
        self.meta = json.loads((data_dir / "meta" / f"{gid}.json").read_text())
        self.ev = json.loads(gzip.decompress((data_dir / "events" / f"{gid}.json.gz").read_bytes()))
        self.defs = {d["definitionID"]: d for d in self.ev["unitDefinitions"]}
        for d in self.defs.values():
            if is_air(d) and (d.get("speed") or 0) > 0: AIR.add(d["definitionName"])
        self.cat = {i: cat_of(d) for i, d in self.defs.items()}
        self.map = self.meta["map"]
        self.duration = self.meta["durationMs"] / 1000.0
        md = self.meta.get("mapData") or {}
        self.map_w = (md.get("width") or 0) * 512 or None
        self.map_h = (md.get("height") or 0) * 512 or None
        self._teams()
        self._index()

    def _teams(self):
        won = {a["allyTeamID"]: a.get("won") for a in self.meta["allyTeams"]}
        self.teams = {}
        starts = {}
        for c in self.ev["commanderPositionUpdates"]:
            pass
        for u in self.ev["unitsCreated"]:
            if u["frame"] < 900 and self.defs.get(u["definitionID"], {}).get("isCommander") and u["teamID"] not in starts:
                starts[u["teamID"]] = (u["unitX"], u["unitZ"])
        for p in self.meta["players"]:
            t = p["teamID"]
            self.teams[t] = dict(name=p["name"], skill=p.get("skill"), ally=p["allyTeamID"], won=bool(won.get(p["allyTeamID"])),
                                 start=starts.get(t), faction=p.get("faction"))
        for tm in self.meta.get("teams", []):
            t = tm.get("teamID")
            if t in self.teams and tm.get("faction"): self.teams[t]["faction"] = tm["faction"]
        # ally centers
        self.ally_center = {}
        by = collections.defaultdict(list)
        for t, v in self.teams.items():
            if v["start"]: by[v["ally"]].append(v["start"])
        for a, pts in by.items():
            self.ally_center[a] = (sum(p[0] for p in pts) / len(pts), sum(p[1] for p in pts) / len(pts))

    def _index(self):
        self.created = sorted(self.ev["unitsCreated"], key=lambda u: u["frame"])
        self.killed = sorted(self.ev["unitsKilled"], key=lambda u: u["frame"])
        self.unit_def = {u["unitID"]: u["definitionID"] for u in self.created}
        self.unit_team = {u["unitID"]: u["teamID"] for u in self.created}
        self.unit_born = {u["unitID"]: u["frame"] / FPS for u in self.created}
        self.unit_pos0 = {u["unitID"]: (u["unitX"], u["unitZ"]) for u in self.created}
        self.ts = collections.defaultdict(list)
        for r in self.ev["teamStats"]: self.ts[r["teamID"]].append(r)
        self.xs = collections.defaultdict(list)
        for r in self.ev["extraStats"]: self.xs[r["teamID"]].append(r)
        for d in (self.ts, self.xs):
            for t in d: d[t].sort(key=lambda r: r["frame"])
        self.pos = collections.defaultdict(list)       # frame -> [(uid, team, x, z)]
        for p in self.ev["unitPosition"]:
            self.pos[p["frame"]].append((p["unitID"], p["teamID"], p["x"], p["z"]))

    # -- helpers --
    def name(self, did): return self.defs[did]["definitionName"]
    def hname(self, did): return self.defs[did].get("name") or self.name(did)
    def cost(self, did): return self.defs[did].get("metalCost") or 0
    def ecost(self, did): return self.defs[did].get("energyCost") or 0

    def enemy_center(self, team):
        a = self.teams[team]["ally"]
        others = [c for k, c in self.ally_center.items() if k != a]
        return others[0] if others else None

    def prog(self, team, x, z):
        """0 at the team's ally center, 1 at the enemy ally center (projection on the axis)."""
        a = self.ally_center.get(self.teams[team]["ally"]); b = self.enemy_center(team)
        if not a or not b: return None
        dx, dz = b[0] - a[0], b[1] - a[1]; L2 = dx * dx + dz * dz or 1
        return ((x - a[0]) * dx + (z - a[1]) * dz) / L2

    def lat(self, team, x, z):
        a = self.ally_center.get(self.teams[team]["ally"]); b = self.enemy_center(team)
        dx, dz = b[0] - a[0], b[1] - a[1]; L = math.hypot(dx, dz) or 1
        return ((x - a[0]) * -dz + (z - a[1]) * dx) / L

    # -- economy rows --
    def eco(self, team):
        rows = []
        ts, xs = self.ts[team], {r["frame"]: r for r in self.xs[team]}
        prev = None
        for r in ts:
            x = xs.get(r["frame"], {})
            if prev is not None:
                dt = (r["frame"] - prev["frame"]) / FPS or 1
                rows.append(dict(
                    t=r["frame"] / FPS,
                    m_inc=(r["metalProduced"] - prev["metalProduced"]) / dt,
                    e_inc=(r["energyProduced"] - prev["energyProduced"]) / dt,
                    # NOTE: Gex's metalUsed holds the frame number (broken); spend = bp_used / build-time maths instead
                    e_used=(r["energyUsed"] - prev["energyUsed"]) / dt,
                    m_excess=(r["metalExcess"] - prev["metalExcess"]) / dt,
                    e_excess=(r["energyExcess"] - prev["energyExcess"]) / dt,
                    m_recv=(r["metalReceived"] - prev["metalReceived"]) / dt,
                    m_sent=(r["metalSent"] - prev["metalSent"]) / dt,
                    m_prod_cum=r["metalProduced"], dmg_dealt=r["damageDealt"], dmg_recv=r["damageReceived"],
                    army=x.get("armyValue"), defense=x.get("defenseValue"), ecov=x.get("ecoValue"), util=x.get("utilValue"),
                    other=x.get("otherValue"), total=x.get("totalValue"),
                    bp_av=x.get("buildPowerAvailable"), bp_used=x.get("buildPowerUsed"),
                    m_bank=x.get("metalCurrent"), e_bank=x.get("energyCurrent"), actions=x.get("actions")))
            prev = r
        return rows

    def at(self, team, t, key):
        """value of an eco() field at game second t (nearest row at or before)."""
        rows = self._eco_cache(team)
        best = None
        for r in rows:
            if r["t"] <= t + 1e-6: best = r
            else: break
        return best[key] if best else None

    def _eco_cache(self, team):
        if not hasattr(self, "_ec"): self._ec = {}
        if team not in self._ec: self._ec[team] = self.eco(team)
        return self._ec[team]

    def avg(self, team, t0, t1, key):
        rows = [r for r in self._eco_cache(team) if t0 < r["t"] <= t1 and r[key] is not None]
        return sum(r[key] for r in rows) / len(rows) if rows else None

    # -- builds --
    def started(self, team, t0=0, t1=1e9):
        for u in self.created:
            if u["teamID"] == team and t0 <= u["frame"] / FPS < t1 and not (u["frame"] < 900 and self.cat[u["definitionID"]] == "commander") and self.cat[u["definitionID"]] != "cosmetic":
                yield u

    def build_order(self, team, n=40, cats=None):
        out = []
        for u in self.started(team):
            c = self.cat[u["definitionID"]]
            if cats and c not in cats: continue
            out.append((u["frame"] / FPS, self.name(u["definitionID"]), c, u["unitX"], u["unitZ"]))
            if len(out) >= n: break
        return out

    def first(self, team, pred):
        for u in self.started(team):
            if pred(u["definitionID"]): return u["frame"] / FPS
        return None

    def spend(self, team, t0, t1):
        s = collections.Counter()
        for u in self.started(team, t0, t1):
            s[self.cat[u["definitionID"]]] += self.cost(u["definitionID"])
        return s

    def spend_units(self, team, t0, t1, cats=None):
        s = collections.Counter()
        for u in self.started(team, t0, t1):
            if cats is None or self.cat[u["definitionID"]] in cats:
                s[self.name(u["definitionID"])] += 1
        return s

    def trades(self, team, t0=0, t1=1e9):
        """metal value this team killed (of enemies) and lost, by victim category, in [t0,t1)."""
        a = self.teams[team]["ally"]
        killed, lost = collections.Counter(), collections.Counter()
        for k in self.killed:
            t = k["frame"] / FPS
            if not (t0 <= t < t1): continue
            vt = k["teamID"]; at = k.get("attackerTeam")
            if vt not in self.teams: continue
            c = self.cat.get(k["definitionID"], "?"); v = self.cost(k["definitionID"])
            if vt == team: lost[c] += v
            elif at == team and self.teams[vt]["ally"] != a: killed[c] += v
        return killed, lost
