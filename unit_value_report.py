"""unit_value_report.py -- Layer 2 of the tempo measures: what each armed unit was WORTH, in tempo-seconds, against what it cost.

    python unit_value_report.py <playback infolog.txt> --result <result.json> [--team N] [--from M --to M] [--top 20] [--units]
                                [--par-scale X] [--horizon S] [--json out.json]

  infolog.txt  a replay played back with order_log.lua (replay_logs.py <demo> --out <dir> --log-teams "" --extra order_log.lua):
               [OL] B / C / S / K rows for BOTH teams
  result.json  the same replay played back with the stats tracker (replay_logs.py <demo> --out <dir>): P(t), intrusions, the spend
               return (tempo.py) and the state dump's unit defs (sight, weapon range)

(2026-11-24, user: "track the tempo of individual units ... find units that did not provide much ... quantify the 'value' that a unit
gets for being built".  knowledge/tracking_log.md #5; the three layers: tempo.py's docstring.)

CURRENCY: tempo-seconds.  V on side X's books = V / P_X(t) (tempo.production_rate): seconds of X's army production.
  cost_s       the unit's value (knowledge/combat/unit_value_class.json; a commander victim counts 25k, as value_weights.lua) / its OWN
               side's P at its build frame
  kill_s       per enemy death: victim value / the VICTIM side's P; half to the killer, the other half shared by the killer's team-mates
               within max(700, their weapon range) of the victim (5-s snapshots).  When the killer was out of its own sight of the victim
               (or is not a tracked unit), SPOT_SHARE of the shared half goes to the team's units with the victim in their sight (spot_s).
  attention_s  enemy armed value within 1000 of the unit while it is in the enemy half, shared among the team-mates near the same enemy,
               x 5 s / the enemy's P / HOLD_REF  (HOLD_REF 120 s: holding V for 2 minutes counts as much as killing it).  Split traded
               (a death within 1000 of the enemy unit in the same 30 s) / held (pinned without a fight).
  pull_s       an enemy armed unit in its own half moved >= 400 toward this unit in one snapshot (this unit the nearest of its team within
               2000, the enemy further than 1000 away): its value x 5 s / the enemy's P / HOLD_REF
  protect_s    the mirror in OUR half: enemy intruders within 1000 that this unit stood between (nearer our start than they are), shared,
               x 5 s / the enemy's P / HOLD_REF.  (The plan's second part -- our eco in reach that survived -- is not in yet.)
  return       (kill + spot + attention + pull + protect) / cost_s
  par          DEFAULT (2026-11-25): the fixed line PAR_K x HORIZON / PAYBACK = 1.5 for every side (from the side's own spend return it read
               6.0 in one game and 1.5 in the others -- one tuned number, not a per-game one).  --par-from-spend: the old rule, the side's
               own SPEND RETURN per metal
               (tempo.spend_return(per="m"): extra income, m/s, per metal of army it did not build in its spend windows) x HORIZON (120 s).
               Never spent: PAR_K (0.25) x HORIZON / PAYBACK (20 s) = 1.5.  par_s = par x cost_s.  x --par-scale (tune so the human
               games' median unit sits at par; the report prints that scale).  Return is in ENEMY tempo-seconds per own tempo-second, par in
               OWN tempo-seconds per own tempo-second: setting the enemy back one second counts the same as moving yourself ahead one.
  fate         why an under-par unit did little (first match): late, idle_home, no_contact, walked_into_static, caught_alone, traded_down,
               alive_unused (then "other"); units alive at the end with < 60 s of life are "new" and not judged
  group        the order batch that launched it (its first order batch after it was built: same team, same command, within 15 frames,
               targets linked within 300)
Owner (which bot controller had the unit) needs the bot's own logs (replay_logs.py --bot-team / --bot-dir): not joined yet.
"""
import argparse
import bisect
import collections
import json
import math
import statistics
import sys
from pathlib import Path

import order_report as OR
import tempo as TP

UV = OR.UV
SNAP = 150                 # frames between S rows
DT = SNAP / 30.0           # seconds per snapshot
HOLD_REF = 120.0
SPOT_SHARE = 0.25
PAR_K, PAYBACK, HORIZON = 0.25, 20.0, 120.0
NEAR_R, IDLE_R, PULL_R, PULL_D, ALONE_R = 1000, 1500, 2000, 400, 700
BP_TAIL = ("lab", "vp", "ap", "hp", "gant", "nanotc", "nanotct2", "ck", "cv", "ca", "aca", "acv", "ack", "acsub", "csub")


def vclass(name):
    c = UV.get(name, {}).get("c", "eco")
    if c == "eco" and name.endswith(BP_TAIL):
        return "bp"
    return c


COMMANDER = 25000.0        # bar_framework/value_weights.lua COMMANDER: killing it ends the game


def value(name):
    if UV.get(name, {}).get("c") == "cmdr":
        return max(COMMANDER, UV[name].get("v", 0.0))
    return UV.get(name, {}).get("v", 0.0)


class PGrid:
    """points (x, z, payload) bucketed by `cell`; within(x, z, r) -> payloads within r"""
    def __init__(self, pts, cell=1000):
        self.c, self.g = cell, collections.defaultdict(list)
        for p in pts:
            self.g[(int(p[0] // cell), int(p[1] // cell))].append(p)

    def within(self, x, z, r):
        cx, cz, k, r2 = int(x // self.c), int(z // self.c), int(r // self.c) + 1, r * r
        for i in range(cx - k, cx + k + 1):
            for j in range(cz - k, cz + k + 1):
                for p in self.g.get((i, j), ()):
                    if (p[0] - x) ** 2 + (p[1] - z) ** 2 <= r2:
                        yield p


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("log")
    ap.add_argument("--result", required=True)
    ap.add_argument("--team", type=int, default=None)
    ap.add_argument("--from", dest="m0", type=float, default=0)
    ap.add_argument("--to", dest="m1", type=float, default=99)
    ap.add_argument("--top", type=int, default=20)
    ap.add_argument("--units", action="store_true")
    ap.add_argument("--par-scale", type=float, default=1.0)
    ap.add_argument("--horizon", type=float, default=HORIZON)
    ap.add_argument("--par-from-spend", action="store_true",
                    help="par from the side's own spend return (tempo.spend_return) instead of the fixed PAR_K line (off: it read 6x in hum1)")
    ap.add_argument("--json")
    a = ap.parse_args()
    rep = run(a.log, a.result, a.par_scale, a.horizon, a.par_from_spend)
    print_report(rep, a)
    if a.json:
        json.dump(rep["out"], open(a.json, "w", encoding="utf-8"), indent=1, default=str)


def run(log, result_path, par_scale=1.0, horizon=HORIZON, par_from_spend=False):
    R = OR.parse(log)
    r = json.load(open(result_path, encoding="utf-8"))
    inits = {int(t["team"]): t for t in r.get("tracker_timeline") or [] if t.get("kind") == "init"}
    start = {t: (float(inits[t]["start_x"]), float(inits[t]["start_z"])) for t in (0, 1)}
    axis = (start[1][0] - start[0][0], start[1][1] - start[0][1])
    L2 = axis[0] ** 2 + axis[1] ** 2 or 1.0

    def along(team, x, z):                     # 0 at `team`'s start, 1 at the other's
        a0 = ((x - start[0][0]) * axis[0] + (z - start[0][1]) * axis[1]) / L2
        return a0 if team == 0 else 1 - a0

    defs = {}
    for t in ("0", "1"):
        defs.update((r.get("state_dump") or {}).get(t, {}).get("defs") or {})

    def los(name):
        d = defs.get(name) or {}
        return float(d.get("losRadius") or d.get("sightDistance") or 400)

    def rng(name):
        d = defs.get(name) or {}
        return float(d.get("maxWeaponRange") or 0)

    prod = {t: TP.production_rate(r, t) for t in (0, 1)}
    pf = {t: sorted(prod[t]) for t in (0, 1)}

    def P(team, f):
        fs = pf[team]
        i = bisect.bisect_right(fs, f) - 1
        return prod[team][fs[i]][0] if i >= 0 else TP.P_FLOOR

    ret_rate = {t: (TP.spend_return(r, t, "m") if par_from_spend else None) for t in (0, 1)}

    # ── units ─────────────────────────────────────────────────────────────
    U = {}
    unarmed = set()
    for p in R["B"]:
        f, team, uid, name = int(p[0]), int(p[1]), p[2], p[3]
        U[uid] = {"uid": uid, "team": team, "name": name, "built": f, "died": None, "cost": value(name), "scout": False,
                  "kill": 0.0, "spot": 0.0, "att_traded": 0.0, "att_held": 0.0, "pull": 0.0, "protect": 0.0,
                  "kill_by": collections.Counter(), "n": 0, "own_half": 0, "enemy_half": 0, "near1000": False, "near1500": False,
                  "path": 0.0, "last": None, "first": None, "death": None}
        if len(p) > 4 and p[4] == "u":
            unarmed.add(uid)
    for uid in unarmed:
        U[uid]["scout"] = True
    for uid, u in U.items():                    # armed scouts: fast and cheap (as the tracker's isScout)
        d = defs.get(u["name"]) or {}
        if not u["scout"] and d and float(d.get("metalCost") or 999) <= 60 and float(d.get("speed") or 0) >= 110:
            u["scout"] = True
    snaps = collections.defaultdict(list)
    for p in R["S"]:
        f, team, uid, name, x, z = int(p[0]), int(p[1]), p[2], p[3], float(p[4]), float(p[5])
        if uid not in U:                        # finished before the log started
            U[uid] = {"uid": uid, "team": team, "name": name, "built": f, "died": None, "cost": value(name), "scout": False,
                      "kill": 0.0, "spot": 0.0, "att_traded": 0.0, "att_held": 0.0, "pull": 0.0, "protect": 0.0,
                      "kill_by": collections.Counter(), "n": 0, "own_half": 0, "enemy_half": 0, "near1000": False, "near1500": False,
                      "path": 0.0, "last": None, "first": None, "death": None}
        snaps[f].append((x, z, uid))
    for uid, u in U.items():
        u["cost_s"] = u["cost"] / P(u["team"], u["built"])

    # enemy (and own) immobile buildings per minute, from the state dump: contact with "an enemy" includes buildings
    blds = {}
    for t in (0, 1):
        for sn in ((r.get("state_dump") or {}).get(str(t)) or {}).get("snapshots") or []:
            pts = [(float(q[1]), float(q[2])) for q in sn["units"] if (defs.get(q[0]) or {}).get("isBuilding") or
                   (defs.get(q[0]) or {}).get("isImmobile")]
            blds[(t, int(sn["frame"]) // 1800)] = OR.Grid(pts, cell=500)

    def near_building(team, x, z, f, rr):       # a building of the OTHER team within rr
        g = blds.get((1 - team, f // 1800)) or blds.get((1 - team, f // 1800 - 1))
        return g.near(x, z, rr) if g else False

    # deaths by 30-s bucket, for "traded" attention
    deaths = collections.defaultdict(list)
    for p in R["K"]:
        f, x, z = int(p[0]), float(p[4]), float(p[5])
        if x >= 0:
            deaths[f // 900].append((x, z, None))
    dgrid = {k: PGrid(v, 1000) for k, v in deaths.items()}

    def fought(x, z, f):
        for k in (f // 900, (f + 450) // 900, (f - 450) // 900):
            g = dgrid.get(k)
            if g and next(g.within(x, z, NEAR_R), None) is not None:
                return True
        return False

    # ── snapshots: positions, attention, protect, pull ──────────────────────
    frames = sorted(snaps)
    pos = {}                                    # frame -> uid -> (x, z)
    prev_pos = {}
    for f in frames:
        cur = {uid: (x, z) for x, z, uid in snaps[f]}
        pos[f] = cur
        by_team = {0: [], 1: []}
        for x, z, uid in snaps[f]:
            u = U[uid]
            by_team[u["team"]].append((x, z, uid))
            u["n"] += 1
            if u["first"] is None:
                u["first"] = f
            if u["last"] is not None:
                u["path"] += math.hypot(x - u["last"][0], z - u["last"][1])
            u["last"] = (x, z)
            if along(u["team"], x, z) > 0.5:
                u["enemy_half"] += 1
            else:
                u["own_half"] += 1
        grid = {t: PGrid(by_team[t], 1000) for t in (0, 1)}
        for t in (0, 1):
            o = 1 - t
            po = P(o, f)
            # contact flags
            for x, z, uid in by_team[t]:
                u = U[uid]
                if not u["near1500"]:
                    if next(grid[o].within(x, z, IDLE_R), None) is not None or near_building(t, x, z, f, IDLE_R):
                        u["near1500"] = True
                if not u["near1000"]:
                    if next(grid[o].within(x, z, NEAR_R), None) is not None or near_building(t, x, z, f, NEAR_R):
                        u["near1000"] = True
            # attention (t forward units near enemy armed units) and protect (t units between intruders and t's start)
            for ex, ez, euid in by_team[o]:
                ev = U[euid]["cost"]
                if ev <= 0:
                    continue
                near = list(grid[t].within(ex, ez, NEAR_R))
                if not near:
                    continue
                credit = ev * DT / po / HOLD_REF
                e_in_t_half = along(t, ex, ez) < 0.5
                fwd = [q for q in near if along(t, q[0], q[1]) > 0.5]
                if fwd:
                    key = "att_traded" if fought(ex, ez, f) else "att_held"
                    for q in fwd:
                        U[q[2]][key] += credit / len(fwd)
                if e_in_t_half:
                    de = math.hypot(ex - start[t][0], ez - start[t][1])
                    guards = [q for q in near if along(t, q[0], q[1]) <= 0.5 and math.hypot(q[0] - start[t][0], q[1] - start[t][1]) < de]
                    for q in guards:
                        U[q[2]]["protect"] += credit / len(guards)
            # pull: o's units in their own half that ran >= PULL_D toward their nearest t unit (further than NEAR_R, within PULL_R)
            pp = prev_pos.get(f - SNAP)
            if pp:
                for ex, ez, euid in by_team[o]:
                    if euid not in pp or along(o, ex, ez) >= 0.5:
                        continue
                    px, pz = pp[euid]
                    best, bd = None, PULL_R
                    for q in grid[t].within(ex, ez, PULL_R):
                        d = math.hypot(q[0] - ex, q[1] - ez)
                        if d < bd:
                            best, bd = q, d
                    if best is None or bd <= NEAR_R:
                        continue
                    if math.hypot(best[0] - px, best[1] - pz) - bd >= PULL_D:
                        U[best[2]]["pull"] += U[euid]["cost"] * DT / po / HOLD_REF
        prev_pos[f] = cur

    def snap_at(f):
        i = bisect.bisect_right(frames, f) - 1
        return frames[i] if i >= 0 else None

    # ── kills ─────────────────────────────────────────────────────────────
    untracked = collections.Counter()
    for p in R["K"]:
        f, vteam, vuid, vname, x, z = int(p[0]), int(p[1]), p[2], p[3], float(p[4]), float(p[5])
        ateam, auid, aname = p[6], p[7], p[8]
        if vuid in U:
            U[vuid]["died"] = f
            U[vuid]["death"] = (x, z, aname, vclass(aname) if aname != "-" else "-")
        if ateam in ("-", "nil") or not ateam.lstrip("-").isdigit() or int(ateam) == vteam or x < 0:
            continue
        kt = int(ateam)
        V = value(vname)
        if V <= 0:
            continue
        ts = V / P(vteam, f)
        vc = vclass(vname)
        sf = snap_at(f)
        here = pos.get(sf, {})
        killer = U.get(auid) if auid in U and U[auid]["team"] == kt else None
        kpos = here.get(auid) if killer else None
        mates, spotters = [], []
        for uid, (ux, uz) in here.items():
            u = U[uid]
            if u["team"] != kt or uid == auid:
                continue
            d = math.hypot(ux - x, uz - z)
            if d <= max(700.0, rng(u["name"])):
                mates.append(uid)
            if d <= los(u["name"]):
                spotters.append(uid)
        far = kpos is None or math.hypot(kpos[0] - x, kpos[1] - z) > los(killer["name"] if killer else "")
        spot_pool = SPOT_SHARE * 0.5 * ts if (far and spotters) else 0.0
        share_pool = 0.5 * ts - spot_pool
        if killer:
            killer["kill"] += 0.5 * ts
            killer["kill_by"][vc] += 0.5 * ts
        else:
            untracked[aname] += 0.5 * ts
        if mates:
            for uid in mates:
                U[uid]["kill"] += share_pool / len(mates)
                U[uid]["kill_by"][vc] += share_pool / len(mates)
        elif killer:
            killer["kill"] += share_pool
            killer["kill_by"][vc] += share_pool
        else:
            untracked[aname] += share_pool
        for uid in spotters if spot_pool else ():
            U[uid]["spot"] += spot_pool / len(spotters)

    # deaths: alone?
    for uid, u in U.items():
        if u["died"] is not None and u["death"]:
            sf = snap_at(u["died"])
            x, z = u["death"][0], u["death"][1]
            mates = [o for o, (ox, oz) in pos.get(sf, {}).items() if o != uid and U[o]["team"] == u["team"] and
                     math.hypot(ox - x, oz - z) <= ALONE_R]
            u["alone"] = not mates
            u["died_fwd"] = along(u["team"], x, z) > 0.5

    # ── groups: the order batch that launched each unit ────────────────────
    batches = collections.defaultdict(list)
    for p in R["C"]:
        f, team, uid, cmd = int(p[0]), int(p[1]), p[2], p[4]
        if uid not in U or p[5] == "-" or f < U[uid]["built"]:
            continue
        batches[(team, cmd, f // 15)].append((float(p[5]), float(p[6]), uid))
    cands = collections.defaultdict(list)          # uid -> [(frame, size, group id)] of the order batches it was in
    for key, pts in batches.items():
        g = PGrid(pts, 300)
        seen = {}
        gid = 0
        for pt in pts:
            if pt[2] in seen:
                continue
            gid += 1
            stack = [pt]
            seen[pt[2]] = gid
            while stack:
                q = stack.pop()
                for n in g.within(q[0], q[1], 300):
                    if n[2] not in seen:
                        seen[n[2]] = gid
                        stack.append(n)
        size = collections.Counter(seen.values())
        for uid, k in seen.items():
            cands[uid].append((key[2] * 15, size[k], f"{key[0]}:{key[2] * 15}:{key[1]}:{k}"))
    group = {}
    for uid, cs in cands.items():                  # the first batch of >= 3 units it was in (a launch), else its biggest
        cs.sort()
        big = [c for c in cs if c[1] >= 3]
        group[uid] = big[0][2] if big else max(cs, key=lambda c: c[1])[2]

    # ── return, par, fate ──────────────────────────────────────────────────
    ck = [x for x in (TP._event(r, 0, "commander_lost"), TP._event(r, 1, "commander_lost")) if x is not None]
    decided = min(ck) if ck else None
    out_units = []
    for uid, u in U.items():
        t = u["team"]
        u["attention"] = u["att_traded"] + u["att_held"]
        u["credit"] = u["kill"] + u["spot"] + u["attention"] + u["pull"] + u["protect"]
        u["ret"] = u["credit"] / u["cost_s"] if u["cost_s"] > 0 else 0.0
        rr = ret_rate[t]
        u["par"] = (rr * horizon if (rr is not None and rr > 0) else PAR_K * horizon / PAYBACK) * par_scale
        u["par_s"] = u["par"] * u["cost_s"]
        life = ((u["died"] if u["died"] is not None else (frames[-1] if frames else u["built"])) - u["built"]) / 30.0
        u["life"] = life
        u["new"] = u["died"] is None and life < 60
        u["under"] = u["ret"] < u["par"] and not u["new"]
        fate = "new" if u["new"] else None
        if u["under"]:
            if decided is not None and u["built"] >= decided:
                fate = "late"
            elif u["n"] and u["own_half"] / u["n"] > 0.7 and not u["near1500"] and u["protect"] <= 0:
                fate = "idle_home"
            elif u["path"] > 3000 and not u["near1000"]:
                fate = "no_contact"
            elif u["died"] is not None and u.get("died_fwd") and u["death"] and u["death"][3] == "static" and u["credit"] < 0.05 * u["cost_s"]:
                fate = "walked_into_static"
            elif u["died"] is not None and u.get("alone"):
                fate = "caught_alone"
            elif u["near1000"]:
                fate = "traded_down"
            elif u["died"] is None:
                fate = "alive_unused"
            else:
                fate = "other"
        u["fate"] = fate
        u["group"] = group.get(uid)
        out_units.append({k: (dict(v) if isinstance(v, collections.Counter) else v) for k, v in u.items() if k not in ("last",)})
    return {"U": U, "out": {"units": out_units, "spend_return": ret_rate, "untracked_kill_s": dict(untracked), "decided": decided},
            "r": r, "frames": frames, "P": P, "pos": pos, "along": along, "par_scale": par_scale, "horizon": horizon}


def _src(us):
    tot = {k: sum(u[k] for u in us) for k in ("kill", "spot", "attention", "pull", "protect")}
    s = sum(tot.values()) or 1.0
    return " ".join(f"{k} {100 * v / s:.0f}%" for k, v in tot.items())


def _clock(f):
    return "-" if f is None else f"{int(f) // 1800}:{(int(f) // 30) % 60:02d}"


def print_report(rep, a):
    U, r = rep["U"], rep["r"]
    names = {0: r.get("bot0_name") or "team0", 1: r.get("bot1_name") or "team1"}
    teams = [a.team] if a.team is not None else [0, 1]
    f0, f1 = a.m0 * 1800, a.m1 * 1800
    sr = rep["out"]["spend_return"]
    f4 = lambda v: "None" if v is None else f"{v:.4f}"
    print(f"par: spend return per metal team0 {f4(sr[0])} team1 {f4(sr[1])} (m/s of income per metal of army not built; None = never "
          f"spent -> PAR_K fallback {PAR_K * rep['horizon'] / PAYBACK:.2f}), horizon {rep['horizon']:.0f} s, par scale {rep['par_scale']}")
    for t in teams:
        us = [u for u in U.values() if u["team"] == t and f0 <= u["built"] < f1 and u["cost_s"] > 0 and not u["new"]]
        if not us:
            continue
        cost = sum(u["cost_s"] for u in us)
        cred = sum(u["credit"] for u in us)
        under = [u for u in us if u["under"]]
        deficit = sum(max(0.0, u["par_s"] - u["credit"]) for u in us)
        rets = [u["ret"] for u in us]
        rp = [u["ret"] / u["par"] for u in us if u["par"] > 0]
        print(f"\n== {names[t]} (team {t}): {len(us)} armed units, {sum(u['cost'] for u in us):,.0f} value built, cost {cost:,.0f} tempo-s")
        kb0 = collections.Counter()
        for u in us:
            kb0.update(u["kill_by"])
        ksum = sum(kb0.values()) or 1.0
        hit = (kb0["eco"] + kb0["bp"] + kb0["cmdr"]) / ksum
        attn = sum(u["attention"] for u in us) / max(1e-9, cred if (cred := sum(u["credit"] for u in us)) else 1e-9)
        print(f"   WHAT IT ACHIEVED: kills on eco / build power / commander {hit:.0%} of kill credit (army {kb0['army'] / ksum:.0%}, static "
              f"{kb0['static'] / ksum:.0%}) | attention drawn {attn:.0%} of all credit | credit per tempo-second built "
              f"{cred / cost:.2f}")
        print(f"   return on build {cred / cost:.2f} (median unit {statistics.median(rets):.2f}) | par {statistics.median([u['par'] for u in us]):.2f} | "
              f"under par {len(under) / len(us):.0%} of units, {sum(u['cost'] for u in under) / max(1, sum(u['cost'] for u in us)):.0%} of value | "
              f"tempo deficit {deficit:,.0f} s")
        print(f"   credit by source: {_src(us)} | median return / par {statistics.median(rp) if rp else 0:.2f} "
              f"(the --par-scale that puts this side's median unit at par)")
        kb = collections.Counter()
        for u in us:
            kb.update(u["kill_by"])
        print("   kill credit by victim class: " + " ".join(f"{k} {v:,.0f}" for k, v in kb.most_common()))
        sc = [u for u in us if u["scout"]]
        if sc:
            sc_cost = sum(u["cost_s"] for u in sc)
            print(f"   scouts: {len(sc)}, return {sum(u['credit'] for u in sc) / sc_cost:.2f}, spot credit {sum(u['spot'] for u in sc):,.0f}, "
                  f"under par {sum(1 for u in sc if u['under']) / len(sc):.0%}")
        # par sweep
        sweep = []
        for h in (60, 120, 240):
            k = h / rep["horizon"]
            sweep.append(f"{h}s {sum(1 for u in us if u['ret'] < u['par'] * k) / len(us):.0%}")
        print("   under-par share by horizon: " + ", ".join(sweep))
        # types
        by = collections.defaultdict(list)
        for u in us:
            by[u["name"]].append(u)
        print("   by type (value built, return, under par, credit split):")
        for nm, g in sorted(by.items(), key=lambda kv: -sum(u["cost"] for u in kv[1]))[:10]:
            gc = sum(u["cost_s"] for u in g)
            print(f"     {nm:12s} n {len(g):4d} value {sum(u['cost'] for u in g):8,.0f} return {sum(u['credit'] for u in g) / gc:5.2f} "
                  f"under {sum(1 for u in g if u['under']) / len(g):4.0%} | {_src(g)}")
        fates = collections.Counter(u["fate"] for u in under)
        fv = collections.Counter()
        for u in under:
            fv[u["fate"]] += u["cost"]
        print("   fates of under-par units (count / value): " + ", ".join(f"{k} {n} / {fv[k]:,.0f}" for k, n in fates.most_common()))
        # groups
        gs = collections.defaultdict(list)
        for u in us:
            if u["group"]:
                gs[u["group"]].append(u)
        sizes = [len(g) for g in gs.values()]
        if sizes:
            print(f"   launch groups: {len(gs)}, size mean {sum(sizes) / len(sizes):.1f} median {statistics.median(sizes)} max {max(sizes)}; biggest 8:")
            for k, g in sorted(gs.items(), key=lambda kv: -len(kv[1]))[:8]:
                gc = sum(u["cost_s"] for u in g)
                fc = collections.Counter(u["fate"] for u in g if u["fate"])
                print(f"     {_clock(int(k.split(':')[1])):>6} n {len(g):3d} cost {gc:6.0f} return {sum(u['credit'] for u in g) / gc:5.2f} | {_src(g)} | "
                      f"fates {dict(fc.most_common(3))}")
        # top / bottom
        rk = sorted(us, key=lambda u: -u["ret"])
        n = a.top
        def line(u):
            d = u["death"]
            return (f"     {u['name']:10s} uid {u['uid']:>6} built {_clock(u['built'])} died {_clock(u['died'])} "
                    f"{('at %.0f,%.0f by %s' % (d[0], d[1], d[2])) if d else 'alive':34s} return {u['ret']:6.2f} "
                    f"(kill {u['kill']:.0f} spot {u['spot']:.0f} att {u['attention']:.0f} pull {u['pull']:.0f} prot {u['protect']:.0f}) "
                    f"fate {u['fate'] or '-'}")
        print(f"   top {min(n, len(rk))}:")
        for u in rk[:n]:
            print(line(u))
        print(f"   bottom {min(n, len(rk))} (by cost-weighted deficit):")
        for u in sorted(us, key=lambda u: -(u["par_s"] - u["credit"]))[:n]:
            print(line(u))
        if a.units:
            for u in sorted(us, key=lambda u: u["built"]):
                print(line(u))
    cross_check(rep, teams)


def cross_check(rep, teams):
    """Layer 2 credit per minute against Layer 0's earned slack, and fronts against launch groups in the enemy half."""
    U, r = rep["U"], rep["r"]
    print("\n== cross-layer checks")
    for t in teams:
        sl = TP.slack(r, t)
        if not sl:
            continue
        fs = sorted(sl)
        earned = collections.Counter()
        for a_, b_ in zip(fs, fs[1:]):
            d = sl[b_]["slack"] - sl[a_]["slack"]
            if d > 0:
                earned[b_ // 1800] += d
        # credit per minute: kills by death minute, attention etc. spread over life
        cred = collections.Counter()
        for u in U.values():
            if u["team"] != t:
                continue
            m0, m1 = u["built"] // 1800, (u["died"] if u["died"] is not None else rep["frames"][-1]) // 1800
            span = max(1, m1 - m0 + 1)
            for m in range(m0, m1 + 1):
                cred[m] += (u["credit"]) / span
        ms = [m for m in range(4, 19) if m in earned or m in cred]
        xs, ys = [cred[m] for m in ms], [earned[m] for m in ms]
        rcorr = _pearson(xs, ys)
        print(f"   team {t}: L2 credit / min vs L0 earned slack / min, 4-18: r = {rcorr if rcorr is None else round(rcorr, 2)}  "
              f"(credit {sum(xs):,.0f} vs earned {sum(ys):,.0f})")
        # fronts: O's intruder_groups vs our launch groups with units in the enemy half
        oi = {int(x["frame"]): TP._f(x, "intruder_groups", 0) for x in TP._rows(r, "intel", 1 - t) if "intruder_groups" in x}
        gcount = []
        for f in rep["frames"]:
            if f % 900 or not (TP.C0 <= f < TP.C1):
                continue
            here = rep["pos"].get(f, {})
            gset = {U[uid]["group"] for uid, (x, z) in here.items() if U[uid]["team"] == t and rep["along"](t, x, z) > 0.5 and U[uid]["group"]}
            gcount.append((len(gset), oi.get(f)))
        pairs = [(g, o) for g, o in gcount if o is not None]
        if pairs:
            print(f"   team {t}: fronts the foe saw (mean) {sum(o for _, o in pairs) / len(pairs):.2f} vs our launch groups in its half "
                  f"{sum(g for g, _ in pairs) / len(pairs):.2f}")


def _pearson(xs, ys):
    n = len(xs)
    if n < 3:
        return None
    mx, my = sum(xs) / n, sum(ys) / n
    sx = math.sqrt(sum((x - mx) ** 2 for x in xs))
    sy = math.sqrt(sum((y - my) ** 2 for y in ys))
    if sx == 0 or sy == 0:
        return None
    return sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / (sx * sy)


if __name__ == "__main__":
    main()
