"""order_report.py -- how a team controls its army, from order_log.lua's [OL] rows (replay_logs.py --extra order_log.lua).

    python order_report.py <infolog.txt> [--from MIN] [--to MIN] [--json out.json]

Per team (both teams of the same game, so a person and the bot are compared under the same conditions), armed mobile units only:
  ORDERS   orders per unit-minute, by kind (MOVE / FIGHT / ATTACK / PATROL / other), queued share, distance of the order point ahead of the unit
  GROUPS   units moved by one order batch (same frame, same kind, points within 300 of each other): mean / median / p90
  VALUE    seconds from finish to first damage, share of units that ever hit anything, damage per unit-minute to eco / army / static / commander
  MAP      share of unit-time in the enemy half / deep (> 70% of the way), idle share (moved < 60 in 5 s and dealt no damage),
           the share of units standing in a cluster of >= 10 (r 500), damage dealt and units lost per map zone
(2026-11-24, user: "quantify the difference between how the bot is controlling its units and how the humans are doing it".)
"""
import argparse, collections, json, math, re, statistics, sys
from pathlib import Path

# unit value (metal + E/70) and class (eco / army / static / cmdr) by name, from a state dump's UnitDefs
UV = json.load(open(Path(__file__).parent / "knowledge" / "combat" / "unit_value_class.json", encoding="utf-8"))

ROW = re.compile(r"\[OL\] (\w) (.*)$")
CMD = {10: "MOVE", 16: "FIGHT", 20: "ATTACK", 15: "PATROL", 0: "STOP", 25: "GUARD", 5: "WAIT", 90: "RECLAIM", 34923: "SET_TARGET"}


def parse(path):
    rows = collections.defaultdict(list)
    for line in open(path, encoding="utf-8", errors="replace"):
        m = ROW.search(line)
        if m:
            rows[m.group(1)].append(m.group(2).split())
    # unarmed air scouts (B rows flagged "u", 2026-11-24) are tracked for unit_value_report.py's tempo ledger; this report is about the army
    skip = {p[2] for p in rows.get("B", ()) if len(p) > 4 and p[4] == "u"}
    if skip:
        for k in ("B", "C", "S"):
            rows[k] = [p for p in rows[k] if p[2] not in skip]
    return rows


def pct(xs, q):
    if not xs: return 0
    xs = sorted(xs); return xs[min(len(xs) - 1, int(q * len(xs)))]


class Grid:
    def __init__(self, pts, cell=400):
        self.c, self.g = cell, collections.defaultdict(list)
        for x, z in pts: self.g[(int(x // cell), int(z // cell))].append((x, z))
    def near(self, x, z, r):
        cx, cz, k = int(x // self.c), int(z // self.c), int(r // self.c) + 1
        r2 = r * r
        for i in range(cx - k, cx + k + 1):
            for j in range(cz - k, cz + k + 1):
                for (px, pz) in self.g.get((i, j), ()):
                    if (px - x) ** 2 + (pz - z) ** 2 <= r2: return True
        return False


def AimAndEco(snap_path, R, snaps, frames, teams, out, F0, F1):
    """Where the orders point (enemy eco / enemy army / neither), contact at order time, and unit-time on the enemy eco."""
    sd = json.load(open(snap_path, encoding="utf-8"))["state_dump"]
    eco = {}                                          # (team, minute) -> Grid of its immobile eco buildings
    for t in teams:
        for snp in sd[str(t)]["snapshots"]:
            pts = [(u[1], u[2]) for u in snp["units"] if UV.get(u[0], {}).get("c") == "eco" and u[0] in UV and not UV[u[0]].get("air")
                   and not u[0].endswith(("ck", "cv", "ca", "aca", "acv", "ack", "necro", "rectr"))]
            eco[(t, snp["frame"] // 1800)] = Grid(pts)
    army = {}                                         # (team, frame) -> Grid of its armed mobile units (5 s snapshots)
    for f in frames:
        for t in teams:
            army[(t, f)] = Grid([(v[2], v[3]) for v in snaps[f].values() if v[0] == t])
    def ecoG(t, f):
        m = f // 1800
        while m >= 0 and (t, m) not in eco: m -= 1
        return eco.get((t, m))
    import bisect
    for t in teams:
        o = [u for u in teams if u != t][0]
        n = aimE = aimA = contact = 0
        for p in R["C"]:
            if int(p[1]) != t or p[5] == "-" or not (F0 <= int(p[0]) < F1): continue
            f = int(p[0]); x, z = float(p[5]), float(p[6])
            i = bisect.bisect_right(frames, f) - 1
            if i < 0: continue
            fs = frames[i]
            eg, ag = ecoG(o, f), army[(o, fs)]
            n += 1
            if eg and eg.near(x, z, 400): aimE += 1
            elif ag.near(x, z, 400): aimA += 1
            me = snaps[fs].get(int(p[2]))
            if me and ag.near(me[2], me[3], 600): contact += 1
        on = tot = 0
        for f in frames:
            if not (F0 <= f < F1): continue
            eg = ecoG(o, f)
            for v in snaps[f].values():
                if v[0] == t:
                    tot += 1
                    if eg and eg.near(v[2], v[3], 600): on += 1
        out[t]["orders_aimed_at_enemy_eco"] = round(aimE / max(n, 1), 3)
        out[t]["orders_aimed_at_enemy_army"] = round(aimA / max(n, 1), 3)
        out[t]["orders_given_in_contact"] = round(contact / max(n, 1), 3)
        out[t]["unit_time_on_enemy_eco"] = round(on / max(tot, 1), 3)
        # RAID EPISODES: a unit's unbroken run of snapshots within 600 of enemy eco
        runs = {}                                    # uid -> [start, last, peers]
        eps = []
        kill_by = collections.defaultdict(list)
        for p in R["K"]:
            if p[6] != "-" and p[7] != "-" and int(p[6]) == t and UV.get(p[3], {}).get("c") == "eco":
                kill_by[int(p[7])].append(int(p[0]))
        death_f = {int(p[2]): int(p[0]) for p in R["K"]}
        for f in frames:
            if not (F0 <= f < F1): continue
            eg = ecoG(o, f)
            mineG = army[(t, f)]
            here = set()
            for uid, v in snaps[f].items():
                if v[0] == t and eg and eg.near(v[2], v[3], 600):
                    here.add(uid)
                    if uid not in runs:
                        peers = sum(1 for w in snaps[f].values() if w[0] == t and (w[2] - v[2]) ** 2 + (w[3] - v[3]) ** 2 <= 600 * 600)
                        runs[uid] = [f, f, peers]
                    else:
                        runs[uid][1] = f
            for uid in list(runs):
                if uid not in here:
                    st, la, peers = runs.pop(uid)
                    died = uid in death_f and death_f[uid] - la <= 300
                    ek = sum(1 for kf in kill_by.get(uid, []) if st <= kf <= la + 150)
                    eps.append(((la - st) / 30 + 5, peers, died, ek))
        if eps:
            out[t]["raid_episodes"] = len(eps)
            out[t]["episode_s_median"] = statistics.median(e[0] for e in eps)
            out[t]["episode_peers_median"] = statistics.median(e[1] for e in eps)
            out[t]["episode_ends_in_death"] = round(sum(1 for e in eps if e[2]) / len(eps), 3)
            out[t]["eco_kills_per_episode"] = round(sum(e[3] for e in eps) / len(eps), 2)
        # DEFENCE: enemy units on OUR eco -> seconds until one of our armed units is within 600 of them, and how many of ours come
        Rsp, cnt = [], []
        pending = {}
        for f in frames:
            if not (F0 <= f < F1): continue
            eg = ecoG(t, f)
            ours = [(v[2], v[3]) for v in snaps[f].values() if v[0] == t]
            for uid, v in snaps[f].items():
                if v[0] == o and eg and eg.near(v[2], v[3], 600):
                    pending.setdefault(uid, f)
                    near = sum(1 for q in ours if (q[0] - v[2]) ** 2 + (q[1] - v[3]) ** 2 <= 600 * 600)
                    if near > 0 and pending[uid] is not None:
                        Rsp.append((f - pending[uid]) / 30); cnt.append(near); pending[uid] = None
        unanswered = sum(1 for v in pending.values() if v is not None)
        out[t]["def_response_s_median"] = statistics.median(Rsp) if Rsp else None
        out[t]["def_defenders_median"] = statistics.median(cnt) if cnt else None
        out[t]["def_intruders_unanswered"] = round(unanswered / max(len(pending), 1), 3)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("log")
    ap.add_argument("--from", dest="f0", type=float, default=4)
    ap.add_argument("--to", dest="f1", type=float, default=99)
    ap.add_argument("--json")
    ap.add_argument("--snap", help="a result.json with state_dump snapshots (replay_logs.py with --log-teams): enemy eco positions per minute")
    a = ap.parse_args()
    F0, F1 = int(a.f0 * 1800), int(a.f1 * 1800)
    R = parse(a.log)
    snaps = collections.defaultdict(dict)            # frame -> uid -> (team, def, x, z, hp)
    for p in R["S"]:
        f, team, uid, d, x, z, hp = int(p[0]), int(p[1]), int(p[2]), p[3], float(p[4]), float(p[5]), float(p[6])
        snaps[f][uid] = (team, d, x, z, hp)
    frames = sorted(snaps)
    teams = sorted({v[0] for s in snaps.values() for v in s.values()})
    # home of each team = centroid of its army's first positions (where its labs put them out); the axis home -> enemy
    home = {}
    for t in teams:
        pts = []
        for f in frames:
            pts += [(v[2], v[3]) for v in snaps[f].values() if v[0] == t]
            if len(pts) >= 20: break
        home[t] = (sum(p[0] for p in pts) / len(pts), sum(p[1] for p in pts) / len(pts))

    def frac(t, x, z):                                # 0 at our home, 1 at the enemy's
        o = [u for u in teams if u != t][0]
        hx, hz = home[t]; ex, ez = home[o]
        dx, dz = ex - hx, ez - hz
        L2 = dx * dx + dz * dz
        return ((x - hx) * dx + (z - hz) * dz) / L2 if L2 > 0 else 0

    out = {}
    finished = {int(p[2]): (int(p[1]), p[3], int(p[0])) for p in R["B"]}
    dmg = collections.defaultdict(lambda: collections.Counter())      # uid -> {eco, army, static, cmdr}
    dmg_win = collections.defaultdict(float)                          # (frame, uid) -> damage
    first_hit = {}
    for p in R["D"]:
        f, team, uid = int(p[0]), int(p[1]), int(p[2])
        e, ar, st, cm = map(float, p[4:8])
        if uid not in finished and team not in teams: continue
        dmg[uid].update({"eco": e, "army": ar, "static": st, "cmdr": cm})
        dmg_win[(f, uid)] += e + ar + st + cm
        if e + ar + st + cm > 0 and uid not in first_hit: first_hit[uid] = f
    deaths = {}
    kills = collections.defaultdict(list)            # killer uid -> [(frame, victim value, victim class, x, z)]
    first_kill = {}
    for p in R["K"]:
        f, vt, vuid, vname, x, z, at, auid = int(p[0]), int(p[1]), int(p[2]), p[3], float(p[4]), float(p[5]), p[6], p[7]
        deaths[vuid] = (f, vt, x, z, vname)
        if at != "-" and auid != "-" and int(at) != vt:
            u = UV.get(vname, {"v": 0, "c": "eco"})
            kills[int(auid)].append((f, u["v"], u["c"], x, z))
            first_kill.setdefault(int(auid), f)
    for t in teams:
        res = {}
        # ORDERS
        orders = [p for p in R["C"] if int(p[1]) == t and F0 <= int(p[0]) < F1]
        unit_min = 0.0
        for i in range(1, len(frames)):
            f = frames[i]
            if F0 <= f < F1:
                unit_min += sum(1 for v in snaps[f].values() if v[0] == t) * (frames[i] - frames[i - 1]) / 1800
        kinds = collections.Counter(CMD.get(int(p[4]), "other") for p in orders)
        queued = sum(1 for p in orders if "s" in p[8])
        res["orders_per_unit_min"] = round(len(orders) / max(unit_min, 1), 2)
        res["order_kinds"] = {k: round(v / max(len(orders), 1), 3) for k, v in kinds.most_common()}
        res["queued_share"] = round(queued / max(len(orders), 1), 3)
        # how far ahead the order point is from the unit (nearest snapshot)
        ahead = []
        for p in orders[::7]:
            if p[5] == "-": continue
            f, uid = int(p[0]), int(p[2])
            fs = max((x for x in frames if x <= f), default=None)
            if fs and uid in snaps[fs]:
                _, _, ux, uz, _ = snaps[fs][uid]
                ahead.append(math.hypot(float(p[5]) - ux, float(p[6]) - uz))
        res["order_dist_median"] = round(statistics.median(ahead)) if ahead else 0
        # GROUPS: one batch = same frame, same cmd, points within 300
        batches = collections.defaultdict(list)
        for p in orders:
            if p[5] == "-": continue
            batches[(p[0], p[4])].append((float(p[5]), float(p[6])))
        sizes = []
        for pts in batches.values():
            left = list(pts)
            while left:
                x0, z0 = left[0]
                g = [q for q in left if math.hypot(q[0] - x0, q[1] - z0) <= 300]
                sizes.append(len(g))
                left = [q for q in left if q not in g]
        res["batch_units_mean"] = round(statistics.mean(sizes), 2) if sizes else 0
        res["batch_units_median"] = statistics.median(sizes) if sizes else 0
        res["batch_units_p90"] = pct(sizes, 0.9)
        res["batches_per_min"] = round(len(sizes) / max((min(F1, frames[-1]) - F0) / 1800, 1), 1)
        # VALUE
        units = [u for u, (tm, d, f) in finished.items() if tm == t and F0 <= f < F1]
        tt = [(first_kill[u] - finished[u][2]) / 30 for u in units if u in first_kill and first_kill[u] >= finished[u][2]]
        res["units_finished"] = len(units)
        built_v = sum(UV.get(finished[u][1], {"v": 0})["v"] for u in units)
        res["value_built"] = round(built_v)
        res["share_ever_killed"] = round(len(tt) / max(len(units), 1), 3)
        res["s_to_first_kill_median"] = round(statistics.median(tt)) if tt else None
        tot = collections.Counter()
        zone_k = collections.Counter()
        for u in units:
            for (f, v, c, x, z) in kills.get(u, []):
                tot[c] += v
                zone_k["enemy_half" if frac(t, x, z) > 0.5 else "own_half"] += v
        res["kill_value_per_unit_min"] = {k: round(v / max(unit_min, 1), 1) for k, v in tot.items()}
        res["kill_value_per_metal_built"] = {k: round(v / max(built_v, 1), 3) for k, v in tot.items()}
        res["kills_in_enemy_half"] = round(zone_k["enemy_half"] / max(sum(zone_k.values()), 1), 3)
        # MAP
        enemy_half = deep = idle = clustered = n = 0
        zone_dmg = collections.Counter()
        prev = {}
        for i, f in enumerate(frames):
            if not (F0 <= f < F1): continue
            mine = [(u, v) for u, v in snaps[f].items() if v[0] == t]
            pos = [(v[2], v[3]) for _, v in mine]
            for u, v in mine:
                fr = frac(t, v[2], v[3])
                n += 1
                enemy_half += fr > 0.5
                deep += fr > 0.7
                moved = math.hypot(v[2] - prev[u][0], v[3] - prev[u][1]) if u in prev else 999
                if moved < 60: idle += 1
                near = sum(1 for q in pos if (q[0] - v[2]) ** 2 + (q[1] - v[3]) ** 2 <= 500 * 500)
                clustered += near >= 10
            prev = {u: (v[2], v[3]) for u, v in mine}
        res["unit_time_enemy_half"] = round(enemy_half / max(n, 1), 3)
        res["unit_time_deep"] = round(deep / max(n, 1), 3)
        res["idle_share"] = round(idle / max(n, 1), 3)
        res["in_cluster_10"] = round(clustered / max(n, 1), 3)
        lost = [deaths[u] for u in units if u in deaths]
        res["units_lost"] = len(lost)
        res["lost_in_enemy_half"] = round(sum(1 for d in lost if frac(t, d[2], d[3]) > 0.5) / max(len(lost), 1), 3)
        life = [(deaths[u][0] - finished[u][2]) / 30 for u in units if u in deaths]
        res["lifetime_s_median"] = round(statistics.median(life)) if life else None
        lost_v = sum(UV.get(deaths[u][4], {"v": 0})["v"] for u in units if u in deaths)
        res["trade_kill_over_lost"] = round(sum(tot.values()) / max(lost_v, 1), 2)
        comp = collections.Counter(finished[u][1] for u in units)
        res["built"] = dict(comp.most_common(6))
        out[t] = res
    if a.snap:
        AimAndEco(a.snap, R, snaps, frames, teams, out, F0, F1)
    keys = list(next(iter(out.values())).keys())
    print(f"window {a.f0:g}-{min(a.f1, frames[-1] / 1800):.1f} min   teams {teams}   homes " + "  ".join(f"T{t}=({home[t][0]:.0f},{home[t][1]:.0f})" for t in teams))
    for k in keys:
        print(f"{k:28s} " + " | ".join(f"T{t}: {out[t][k]}" for t in teams))
    if a.json:
        json.dump(out, open(a.json, "w"), indent=1)


if __name__ == "__main__":
    main()
