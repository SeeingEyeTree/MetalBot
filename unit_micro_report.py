"""unit_micro_report.py -- read the [UM] rows of unit_micro_log.lua (+ order_log.lua's [OL] K rows) from a replay playback's infolog.

    python unit_micro_report.py knowledge/sessions/tigers_2026-11-25/g1/infolog.txt [--unit correap] [--team N] [--json out.json]

2026-11-25 (user: "Try and capture how I was controlling the tigers"): measures of how a group of heavy units was played --
group size in contact, engagement range vs weapon range, movement toward / away / sideways from the enemy, pull-backs of hurt units
and their repair, order cadence and types, trades (kills by the type vs its losses).
"""
import argparse
import json
import math
import re
from collections import Counter, defaultdict

CMD_NAMES = {0: "STOP", 1: "INSERT", 2: "REMOVE", 5: "WAIT", 10: "MOVE", 15: "PATROL", 16: "FIGHT", 20: "ATTACK", 21: "AREA_ATTACK",
             25: "GUARD", 40: "REPAIR", 45: "FIRE_STATE", 46: "MOVE_STATE", 90: "RECLAIM", 115: "SET_TARGET"}
FPS = 30


def pct(xs, q):
    if not xs:
        return None
    xs = sorted(xs)
    i = min(len(xs) - 1, max(0, int(round(q * (len(xs) - 1)))))
    return xs[i]


def parse(path, unit):
    P, C, R, H, K, OK, DEF = [], [], [], [], [], [], {}
    costs = {}
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            i = line.find("[UM] ")
            if i >= 0:
                t = line[i + 5:].strip()
                parts = t.split()
                k = parts[0]
                if k == "DEF":
                    m = re.match(r"DEF (\S+) range (\d+) hp (\d+) speed ([\d.]+) cost (\d+)", t)
                    if m:
                        DEF[m.group(1)] = dict(range=int(m.group(2)), hp=int(m.group(3)), speed=float(m.group(4)), cost=int(m.group(5)))
                elif k == "P":
                    segs = t.split(" | ")
                    a, b, c = segs[0].split(), segs[1].split(), segs[2].split()
                    if a[4] != unit:
                        continue
                    r = dict(f=int(a[1]), team=int(a[2]), uid=int(a[3]), x=float(a[5]), z=float(a[6]), hp=float(a[7]), vx=float(a[8]),
                             vz=float(a[9]), cmd=a[10], rl=int(a[11]), nE=int(b[0]), dE=float(b[1]), eDef=b[2], eV=float(b[3]),
                             fV=float(c[0]), nT=int(c[1]), nRez=int(c[2]))
                    if len(b) >= 8:
                        r.update(ex=float(b[4]), ez=float(b[5]), cx=float(b[6]), cz=float(b[7]))
                    if len(c) >= 5:
                        r.update(fx=float(c[3]), fz=float(c[4]))
                    P.append(r)
                elif k == "C" and parts[4] == unit:
                    C.append(dict(f=int(parts[1]), team=int(parts[2]), uid=int(parts[3]), cmd=int(parts[5]), x=parts[6], z=parts[7],
                                  tgt=parts[8], opts=parts[9]))
                elif k == "R":
                    R.append(dict(f=int(parts[1]), team=int(parts[2]), uid=int(parts[3]), def_=parts[4], tgt=int(parts[5]), cmd=int(parts[6])))
                elif k == "H" and parts[4] == unit:
                    H.append(dict(f=int(parts[1]), team=int(parts[2]), uid=int(parts[3]), dmg=int(parts[5]), adef=parts[6]))
                elif k == "K" and parts[4] == unit:
                    K.append(dict(f=int(parts[1]), team=int(parts[2]), uid=int(parts[3]), adef=parts[7] if len(parts) > 7 else "-"))
                continue
            j = line.find("[OL] K ")
            if j >= 0:
                p = line[j + 5:].split()
                # K f team uid def x z ateam auid adef
                if len(p) >= 10:
                    OK.append(dict(f=int(p[1]), team=int(p[2]), uid=int(p[3]), def_=p[4], ateam=p[7], auid=p[8], adef=p[9]))
    return P, C, R, H, K, OK, DEF


def unit_costs():
    """metal cost per unit name from ecosim/unitdefs.lua (for kill value)."""
    out = {}
    try:
        s = open("ecosim/unitdefs.lua", encoding="utf-8").read()
        for line in s.split("\n"):
            m = re.search(r'name="(\w+)",maxWeaponRange=', line)     # the unit's own name (weapons carry name= too)
            c = re.search(r"metalCost=([\d.]+)", line)
            if m and c:
                out[m.group(1)] = float(c.group(1))
    except OSError:
        pass
    return out


def fmt_t(f):
    return "%d:%02d" % (f // 1800, (f // 30) % 60)


def report(path, unit, team=None):
    P, C, R, H, K, OK, DEF = parse(path, unit)
    if not P:
        return {"error": "no [UM] P rows for " + unit}
    teams = Counter(r["team"] for r in P)
    team = team if team is not None else teams.most_common(1)[0][0]
    P = [r for r in P if r["team"] == team]
    C = [r for r in C if r["team"] == team]
    K = [r for r in K if r["team"] == team]
    d = DEF.get(unit, {})
    rng = d.get("range") or 1
    spd = (d.get("speed") or 60) / FPS        # elmos per frame at full speed
    out = {"unit": unit, "team": team, "def": d}

    byU = defaultdict(list)
    for r in P:
        byU[r["uid"]].append(r)
    for u in byU:
        byU[u].sort(key=lambda r: r["f"])
    first = min(r["f"] for r in P)
    out["first_seen"] = fmt_t(first)
    out["built"] = len(byU)
    out["lost"] = len(K)
    alive_by_min = Counter()
    for u, rs in byU.items():
        for m in sorted(set(r["f"] // 1800 for r in rs)):
            alive_by_min[m] += 1
    out["alive_by_min"] = {str(m): alive_by_min[m] for m in sorted(alive_by_min)}

    # contact: an enemy armed unit within 1.3 x range
    contact = [r for r in P if r["nE"] > 0 and 0 <= r["dE"] <= 1.3 * rng]
    out["contact_samples"] = len(contact)
    out["contact_frac"] = round(len(contact) / max(1, len(P)), 3)
    # shots: reloadFrame moved since the unit's previous sample
    shots = []
    for u, rs in byU.items():
        for a, b in zip(rs, rs[1:]):
            if b["rl"] != a["rl"] and b["rl"] > a["rl"] and b["f"] - a["f"] <= 30:
                shots.append(b)
    ratio_c = [r["dE"] / rng for r in contact]
    ratio_s = [r["dE"] / rng for r in shots if r["dE"] >= 0]
    out["range_ratio_contact"] = {q: round(pct(ratio_c, q), 2) for q in (0.1, 0.25, 0.5, 0.75, 0.9)} if ratio_c else None
    out["range_ratio_at_shot"] = {q: round(pct(ratio_s, q), 2) for q in (0.1, 0.25, 0.5, 0.75, 0.9)} if ratio_s else None
    if ratio_c:
        out["contact_bands"] = {
            "inside_0.6": round(sum(1 for x in ratio_c if x < 0.6) / len(ratio_c), 3),
            "0.6-0.85": round(sum(1 for x in ratio_c if 0.6 <= x < 0.85) / len(ratio_c), 3),
            "0.85-1.05 (edge)": round(sum(1 for x in ratio_c if 0.85 <= x < 1.05) / len(ratio_c), 3),
            "outside_1.05": round(sum(1 for x in ratio_c if x >= 1.05) / len(ratio_c), 3),
        }
    out["shots"] = len(shots)
    # group size in contact (nT = others within 600, + itself)
    gs = [r["nT"] + 1 for r in contact]
    out["group_in_contact"] = {q: pct(gs, q) for q in (0.1, 0.5, 0.9)} if gs else None
    gsa = [r["nT"] + 1 for r in P]
    out["group_all"] = {q: pct(gsa, q) for q in (0.1, 0.5, 0.9)}
    # T1 / other support around them in contact, vs their own value and the enemy's
    cost = d.get("cost") or 1
    sup = [r["fV"] / max(1, (r["nT"] + 1) * cost) for r in contact]
    out["support_over_own_value"] = {q: round(pct(sup, q), 2) for q in (0.1, 0.5, 0.9)} if sup else None
    odds = [(r["fV"] + (r["nT"] + 1) * cost) / max(1, r["eV"]) for r in contact]
    out["our_value_over_enemy_within_900"] = {q: round(pct(odds, q), 2) for q in (0.1, 0.5, 0.9)} if odds else None

    # movement relative to the enemy centre (new rows) or the nearest enemy (fallback: change of dE)
    mv = Counter()
    lat_speeds, rad = [], []
    for r in contact:
        v = math.hypot(r["vx"], r["vz"])
        tx, tz = (r.get("cx", -1), r.get("cz", -1))
        if tx is None or tx < 0:
            tx, tz = r.get("ex", -1), r.get("ez", -1)
        if tx is None or tx < 0:
            continue
        ux, uz = tx - r["x"], tz - r["z"]
        n = math.hypot(ux, uz) or 1
        ux, uz = ux / n, uz / n
        radial = r["vx"] * ux + r["vz"] * uz
        lateral = abs(-r["vx"] * uz + r["vz"] * ux)
        rad.append(radial / spd)
        if v < 0.15 * spd:
            mv["still"] += 1
        elif lateral >= abs(radial):
            mv["sideways"] += 1
            lat_speeds.append(lateral / spd)
        elif radial > 0:
            mv["toward"] += 1
        else:
            mv["away"] += 1
    tot = sum(mv.values())
    out["movement_in_contact"] = {k: round(v / tot, 3) for k, v in mv.items()} if tot else "no enemy positions in these rows (older log)"
    if rad:
        out["radial_speed_frac"] = {q: round(pct(rad, q), 2) for q in (0.1, 0.5, 0.9)}

    # step back / step forward rhythm: sign changes of the radial speed per unit while in contact
    flips, csec = 0, 0
    for u, rs in byU.items():
        prev = None
        for r in rs:
            if not (r["nE"] > 0 and 0 <= r["dE"] <= 1.3 * rng and r.get("cx", -1) >= 0):
                prev = None
                continue
            csec += 0.5
            ux, uz = r["cx"] - r["x"], r["cz"] - r["z"]
            n = math.hypot(ux, uz) or 1
            radial = (r["vx"] * ux + r["vz"] * uz) / n
            s = 1 if radial > 0.15 * spd else (-1 if radial < -0.15 * spd else 0)
            if s != 0:
                if prev is not None and s != prev:
                    flips += 1
                prev = s
    if csec:
        out["forward_back_flips_per_contact_min"] = round(flips / (csec / 60), 1)

    # pull-backs: a unit drops under 30% hp -> does it leave the group, get repaired, come back?
    rep_by_tgt = defaultdict(list)
    for r in R:
        rep_by_tgt[r["tgt"]].append(r["f"])
    pulls = []
    for u, rs in byU.items():
        i = 0
        while i < len(rs):
            r = rs[i]
            if r["hp"] < 0.30:
                f0 = r["f"]
                died = any(k["uid"] == u for k in K)
                # within the next 20 s: distance from the group / enemy grows?
                win = [x for x in rs[i:] if x["f"] - f0 <= 600]
                d0 = r["dE"] if r["dE"] >= 0 else None
                dmax = max((x["dE"] for x in win if x["dE"] >= 0), default=None)
                hp_max = max(x["hp"] for x in rs[i:])
                back = next((x for x in rs[i:] if x["hp"] >= 0.8), None)
                rejoin = None
                if back:
                    rejoin = next((x for x in rs if x["f"] >= back["f"] and x["nE"] > 0 and 0 <= x["dE"] <= 1.3 * rng), None)
                reps = [f for f in rep_by_tgt.get(u, []) if f0 - 300 <= f <= f0 + 1800]
                lastseen = rs[-1]["f"]
                pulls.append(dict(uid=u, t=fmt_t(f0), hp=round(r["hp"], 2), dE0=d0, dE_max_20s=dmax, nT0=r["nT"],
                                  nT_after_10s=next((x["nT"] for x in rs[i:] if x["f"] - f0 >= 300), None), repair_orders=len(reps),
                                  healed_to_80=fmt_t(back["f"]) if back else None, back_in_fight=fmt_t(rejoin["f"]) if rejoin else None,
                                  died=died and not back, hp_max_after=round(hp_max, 2), last_seen=fmt_t(lastseen)))
                # skip until it is healthy again or gone
                while i < len(rs) and rs[i]["hp"] < 0.6:
                    i += 1
            i += 1
    out["pullbacks"] = pulls
    out["pullback_summary"] = {
        "n": len(pulls),
        "healed_80": sum(1 for p in pulls if p["healed_to_80"]),
        "back_in_fight": sum(1 for p in pulls if p["back_in_fight"]),
        "died": sum(1 for p in pulls if p["died"]),
        "with_repair_orders": sum(1 for p in pulls if p["repair_orders"] > 0),
    }
    # healing: hp going back UP (repair by rez bots / cons, whoever ordered it) -- episodes where a unit regains >= 15% hp within 60 s
    heals = []
    for u, rs in byU.items():
        i = 0
        while i < len(rs):
            lo = rs[i]
            j = i + 1
            best = None
            while j < len(rs) and rs[j]["f"] - lo["f"] <= 1800:
                if rs[j]["hp"] - lo["hp"] >= 0.15 and (best is None or rs[j]["hp"] > best["hp"]):
                    best = rs[j]
                j += 1
            if best:
                seg = [x for x in rs if lo["f"] <= x["f"] <= best["f"]]
                heals.append(dict(uid=u, t=fmt_t(lo["f"]), hp_from=round(lo["hp"], 2), hp_to=round(best["hp"], 2), secs=(best["f"] - lo["f"]) // 30,
                                  rez_near=max(x["nRez"] for x in seg), in_contact_frac=round(sum(1 for x in seg if x["nE"] > 0 and 0 <= x["dE"] <= rng) / len(seg), 2),
                                  dE_min=min((x["dE"] for x in seg if x["dE"] >= 0), default=-1)))
                i = rs.index(best) + 1
            else:
                i += 1
    out["heals"] = heals
    out["heal_summary"] = {
        "n": len(heals),
        "hp_regained": round(sum(h["hp_to"] - h["hp_from"] for h in heals), 2),
        "start_hp": {q: pct([h["hp_from"] for h in heals], q) for q in (0.1, 0.5, 0.9)} if heals else None,
        "out_of_range_while_healing": round(sum(1 for h in heals if h["in_contact_frac"] < 0.3) / max(1, len(heals)), 2),
        "rez_near": round(sum(1 for h in heals if h["rez_near"] > 0) / max(1, len(heals)), 2),
    }
    out["repair_orders_total"] = len(R)
    out["repairers"] = dict(Counter(r["def_"] for r in R).most_common(6))

    # orders
    cmds = Counter(CMD_NAMES.get(c["cmd"], str(c["cmd"])) for c in C)
    out["orders"] = dict(cmds.most_common(10))
    out["orders_shift_frac"] = round(sum(1 for c in C if "s" in c["opts"]) / max(1, len(C)), 3)
    unit_min = len(P) * 15 / 1800
    contact_min = len(contact) * 15 / 1800
    out["orders_per_unit_min"] = round(len(C) / max(1e-9, unit_min), 2)
    cset = set((r["uid"], r["f"] // 15) for r in contact)
    cc = [c for c in C if (c["uid"], c["f"] // 15) in cset or (c["uid"], c["f"] // 15 - 1) in cset]
    out["orders_per_unit_min_in_contact"] = round(len(cc) / max(1e-9, contact_min), 2)
    # how many tigers get the same order in the same frame (group orders)
    same = Counter((c["f"], c["cmd"]) for c in C)
    out["order_batch_size"] = {q: pct(list(same.values()), q) for q in (0.5, 0.9)}

    # trades: what the type killed vs lost
    costs = unit_costs()
    kills = [k for k in OK if k["adef"] == unit and k["ateam"] == str(team)]
    out["kills"] = len(kills)
    out["kill_value"] = round(sum(costs.get(k["def_"], 0) for k in kills))
    out["kills_by_type"] = dict(Counter(k["def_"] for k in kills).most_common(8))
    out["lost_value"] = round(len(K) * cost)
    out["killed_by"] = dict(Counter(k["adef"] for k in K).most_common(6))
    dm = Counter()
    for h in H:
        if h["team"] == team:
            dm[h["adef"]] += h["dmg"]
    out["damage_taken_from"] = dict(dm.most_common(8))
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("infolog")
    ap.add_argument("--unit", default="correap")
    ap.add_argument("--team", type=int)
    ap.add_argument("--json")
    a = ap.parse_args()
    r = report(a.infolog, a.unit, a.team)
    if a.json:
        json.dump(r, open(a.json, "w"), indent=1)
    pulls = r.pop("pullbacks", [])
    heals = r.pop("heals", [])
    for k, v in r.items():
        print("%-34s %s" % (k, v))
    if heals:
        print("\nheals (hp +15% within 60 s):")
        for h in heals:
            print("  ", h)
    if pulls:
        print("\npull-backs (hp < 30%):")
        for p in pulls:
            print("  ", p)


if __name__ == "__main__":
    main()
