"""tempo.py -- how much TEMPO a side plays with: the tempo BANK (Layer 0: slack held, earned, spent) and the tempo CARD (Layer 1: how it
was made).  Both read the stats tracker rows every game has (result.json tracker_timeline: both teams' own rows), so it works on harness
games and on replays rebuilt with replay_logs.py.  Layer 2 (what each unit was worth) is unit_value_report.py; it imports the shared
definitions from here.

    python tempo.py result.json[:TEAM[:LABEL]] [more ...] [--json out.json] [--curve]
        no TEAM: both teams.  Several games: a side-by-side table of every measure (for checking which measures separate).
    match_summary.py prints text() per team.

(2026-11-24, user: "try and capture the value of 'tempo' ... forcing the enemy to respond to you and creating problems for them ...
fighting as much as it realistically can"; "part of tempo is how you 'spend' it".  knowledge/tracking_log.md #5, the plan's notes in
knowledge/sessions/tempo_2026-11-24.md.)

ONE CURRENCY: tempo-seconds.  A value V on side X's books is V / P_X seconds: how long X's army production takes to make it.

Shared definitions (per team T, opponent O; tracker rows every 30 s):
  along        0 at T's start, 1 at O's start.  O's half = along > 0.5 (from T's start)
  P_X(f)       army production rate: d(army mv + lost_army_mv)/dt over 2 min, x the army's cs_g / mv (strength per second); never less
               than MIN_ARMY_SHARE (0.3) of the side's whole metal spend rate (a turtle could switch to army), floor P_FLOOR
  S_X(f)       army strength: cs_g (mv if cs_g is missing); the defender also gets 0.5 x defense_mv (its static) on its own side
  intrusion    T's armed units (scouts included) visible to O in O's half (O's intel row intruder_mv > 0).  An episode ends after
               60 s with none.  Fronts = O's intruder_groups (intruders linked within 800).  Response = O's defending_mv.

Layer 0, the bank (slack_T = the seconds before O could threaten T's eco if T stopped making army now = O's stall time):
  catchup = max(0, (S_T + 0.5 def_T - S_O) / P_O)      travel = (1 - O fwd_frac) x (D x 0.75 - O dist_base) / O army_speed
  pinned  = O defending_mv (in strength) / P_O, capped PIN_CAP          slack = catchup + travel + pinned (each term capped TERM_CAP)
  spend window  T's army production over 30 s under 50% of its 2-min mean while slack_T > SPEND_SLACK.
                spent_s = the army value T did not build / P_O (tempo-seconds).  bought = T's income 2 min after the window - at its start,
                less T's normal income growth over the same time (its mean growth outside spend windows);
                spend return = bought (m/s) per spent_s.  in_free = the share of the window in T's own free time (no O intrusion
                into T's half: card F seen from T's side) -- spending happens where the enemy gives you room.
  overspent     slack_T < OVER_SLACK; T's eco lost in the next 2 min is reported.
  earned        the sum of slack_T's rises outside spend windows, split by term.

Layer 1, the card (4-14 min unless noted):
  A initiative   threat_share (share of O's samples with an intrusion; and the reverse, T under threat), intr_mv (mean value when present),
                 first_threat, first_hit, first_kill, fronts (mean fronts at once / share of samples with >= 2)
  B response     resp_share (O defending / O army), resp_lag (median s until O's response matches the intruders), hit_run (share of
                 raids T left before that) -- per FRONT (raids(): the tracker's `fronts` list followed over time; a front within 1500 of one
                 seen in the last 60 s is the same raid), raid_len (median s), raids_per_min, split (O's response share at its biggest front, with >= 2 fronts), o_fwd (O's fwd_frac),
                 cmdr_threat (share of O's cmdr rows with enemy_near > 0)
  C fighting     fwd_contact (of T's army in O's half, the share within 1000 of a visible enemy; fwd_contact_all: of the whole army), fwd_trade (value destroyed in O's half / min / T army),
                 fwd_trade_net (O's losses in its half / T's losses there), war_share (share of all destroyed value that died in O's half)
  D problems     press_10 / press_12 (O eco lost / O spend), cons_10 / cons_12 (O lost_cons), surprise (O lost_unseen / lost_enemy),
                 scout_kill (O value lost to scouts per T scout-minute), scout_draw (O defending_mv when only scouts intrude),
                 growth_hit (O income growth per min under intrusion - without, both less the window's straight-line trend), bp_hit (O idle build power share under - without)
  E decided      commander kill frame, else the last row
  F continuity   free_long / free_total (O's stretches with no intrusion: longest, total s), gap_med (median s between NEW raids)
  The window stops at the first commander kill (game_end) when that is before 14:00.
  Intruders are ARMED mobile units: unarmed air scouts are not (user 2026-11-25); armed ground scouts are.
  kept from the first version: fwd / deep (6-12 min), deployed, front / fight_front / pinned (positions)
"""
import json
import math
import statistics
import sys

F0, F1 = 6 * 1800, 12 * 1800          # the first version's window (fwd / deep / front)
C0, C1 = 4 * 1800, 14 * 1800          # the card's window
STEP = 900                            # tracker rows every 30 s
P_FLOOR = 1.0                         # strength / s: production never reads 0 (slack would be infinite)
MIN_ARMY_SHARE = 0.3                  # P never reads under this share of the side's whole metal spend: a turtle could switch to army
TERM_CAP = 300.0                      # s: each slack term is capped
PIN_CAP = 120.0
ECO_REACH = 0.25                      # T's eco reaches this far from its start toward O (travel is to its edge)
SPEND_SLACK = 60.0                    # s of slack a spend window needs
OVER_SLACK = 20.0                     # s: below this the side has overspent
ECO_PAYBACK = 20.0                    # s: raw eco pays its cost back in ~20 s (user); a spend return per metal is capped at 1 / this


# ── rows ─────────────────────────────────────────────────────────────────────

def _rows(r, kind, team):
    return sorted((t for t in r.get("tracker_timeline") or [] if t.get("kind") == kind and int(t.get("team", -1)) == team),
                  key=lambda x: int(x["frame"]))


def _by_frame(r, kind, team):
    return {int(t["frame"]): t for t in _rows(r, kind, team)}


def _f(row, key, default=None):
    if row is None or key not in row or row[key] in (None, ""):
        return default
    try:
        return float(row[key])
    except (TypeError, ValueError):
        return default


def _at(rows, frame, key):
    best = None
    for t in rows:
        if int(t["frame"]) <= frame and key in t and (best is None or int(t["frame"]) > int(best["frame"])):
            best = t
    return float(best[key]) if best is not None and int(best["frame"]) >= frame - 900 else None


def _event(r, team, name):
    for t in r.get("tracker_timeline") or []:
        if t.get("kind") == "event" and int(t.get("team", -1)) == team and t.get("name") == name:
            return int(t["frame"])
    return None


def _clock(f):
    return "-" if f is None else f"{int(f) // 1800}:{(int(f) // 30) % 60:02d}"


def geometry(r):
    inits = {int(t["team"]): t for t in r.get("tracker_timeline") or [] if t.get("kind") == "init"}
    if 0 not in inits or 1 not in inits:
        return None
    a, b = inits[0], inits[1]
    return math.hypot(float(a["start_x"]) - float(b["start_x"]), float(a["start_z"]) - float(b["start_z"])) or 1.0


def frames(r):
    fs = sorted({int(t["frame"]) for t in r.get("tracker_timeline") or [] if t.get("kind") == "army"})
    return fs


# ── shared definitions ───────────────────────────────────────────────────────

def production_rate(r, team):
    """{frame: (P in strength/s, P in metal/s, built metal in the last 30 s)}.  Army value made = standing army mv + army lost."""
    army, comb, eco = _by_frame(r, "army", team), _by_frame(r, "combat", team), _by_frame(r, "eco", team)
    total = {}
    for f, a in army.items():
        total[f] = _f(a, "mv", 0) + _f(comb.get(f), "lost_army_mv", 0)
    out = {}
    for f in sorted(total):
        t0 = total.get(f - 3600, 0.0 if f - 3600 <= 0 else None)
        if t0 is None:
            t0 = min((total[g] for g in total if g <= f - 3600), default=0.0) if any(g <= f - 3600 for g in total) else 0.0
        dt = min(120.0, f / 30.0) or 1.0
        pm = max(0.0, (total[f] - t0) / dt)
        u1, u0 = _f(eco.get(f), "metal_used"), _f(eco.get(f - 3600), "metal_used", 0.0)
        spend = max(0.0, (u1 - u0) / dt) if u1 is not None else 0.0
        mv, cs = _f(army[f], "mv", 0), _f(army[f], "cs_g", 0)
        k = cs / mv if (mv > 0 and cs > 0) else 1.0
        b30 = max(0.0, total[f] - total.get(f - STEP, total[f]))
        out[f] = (max(P_FLOOR, max(pm, MIN_ARMY_SHARE * spend) * k), pm, b30)
    return out


def strength(r, team):
    """{frame: (army strength, static defence value)}"""
    army, units = _by_frame(r, "army", team), _by_frame(r, "units", team)
    out = {}
    for f, a in army.items():
        cs = _f(a, "cs_g", 0)
        out[f] = (cs if cs > 0 else _f(a, "mv", 0), _f(units.get(f), "defense_mv", 0))
    return out


def intrusions(r, team, f0=0, f1=10 ** 9):
    """T's intrusions into O's half, from O's intel rows: a list of episodes {start, end, peak_mv, lag (s or None), fronts_max}.
    An episode ends after 60 s (2 rows) with no intruders."""
    foe = 1 - team
    rows = [x for x in _rows(r, "intel", foe) if "intruder_mv" in x and f0 <= int(x["frame"]) < f1]
    eps, cur, quiet = [], None, 0
    for x in rows:
        f, iv, dv = int(x["frame"]), _f(x, "intruder_mv", 0), _f(x, "defending_mv", 0)
        if iv > 0:
            if cur is None:
                cur = {"start": f, "end": f, "peak_mv": iv, "lag": None, "fronts_max": 0}
            cur["end"], quiet = f, 0
            cur["peak_mv"] = max(cur["peak_mv"], iv)
            cur["fronts_max"] = max(cur["fronts_max"], int(_f(x, "intruder_groups", 0)))
            if cur["lag"] is None and dv >= iv:
                cur["lag"] = (f - cur["start"]) / 30.0
        elif cur is not None:
            quiet += 1
            if quiet >= 2:
                eps.append(cur)
                cur, quiet = None, 0
    if cur is not None:
        eps.append(cur)
    return eps


FRONT_MATCH = 1500                    # elmos: a front this close to one 30 s earlier is the same raid


def _fronts(x):
    """O's intel row -> [(x, z, intruder value, defending value)] (tracker field `fronts`, from 2026-11-25)"""
    v = x.get("fronts")
    if not isinstance(v, str) or v in ("", "-"):
        return []
    out = []
    for part in v.split(";"):
        q = part.split("/")
        if len(q) == 4:
            try:
                out.append(tuple(float(t) for t in q))
            except ValueError:
                pass
    return out


def raids(r, team, f0=0, f1=10 ** 9):
    """T's raids into O's half, followed PER FRONT through O's intel rows (`fronts`: x/z/value/defending per front).  A front matches the
    nearest raid seen within FRONT_MATCH in the last 60 s (biggest fronts first); an unmatched front starts a new raid; a raid not seen for
    60 s has ended.  Each raid: {start, end, peak_mv, lag (s until O's answer >= the intruders' value, None = never: T left first)}.
    None if the rows have no `fronts` field (older tracker) -- then intrusions() (one episode while ANY intruder is present) is the fallback."""
    foe = 1 - team
    rows = [x for x in _rows(r, "intel", foe) if "intruder_mv" in x and f0 <= int(x["frame"]) < f1]
    if not any("fronts" in x for x in rows):
        return None
    done, live = [], []
    for x in rows:
        f = int(x["frame"])
        fr = sorted(_fronts(x), key=lambda q: -q[2])
        used = set()
        for fx, fz, mv, dv in fr:
            best, bd = None, FRONT_MATCH
            for i, e in enumerate(live):
                if i in used:
                    continue
                d = math.hypot(e["x"] - fx, e["z"] - fz)
                if d <= bd:
                    best, bd = i, d
            if best is None:
                live.append({"start": f, "end": f, "x": fx, "z": fz, "peak_mv": mv, "lag": None})
                best = len(live) - 1
            e = live[best]
            used.add(best)
            e["end"], e["x"], e["z"] = f, fx, fz
            e["peak_mv"] = max(e["peak_mv"], mv)
            if e["lag"] is None and dv >= mv:
                e["lag"] = (f - e["start"]) / 30.0
        keep = []
        for e in live:
            (keep if f - e["end"] < 2 * STEP else done).append(e)
        live = keep
    return sorted(done + live, key=lambda e: e["start"])


def slack(r, team):
    """{frame: {"slack", "catchup", "travel", "pinned"}} for side T (O's stall time)."""
    D = geometry(r)
    if D is None:
        return {}
    foe = 1 - team
    Po, St, So = production_rate(r, foe), strength(r, team), strength(r, foe)
    oarmy, ointel = _by_frame(r, "army", foe), _by_frame(r, "intel", foe)
    out = {}
    for f in sorted(St):
        if f not in Po or f not in So:
            continue
        p = Po[f][0]
        st, dt_ = St[f]
        so = So[f][0]
        catch = min(TERM_CAP, max(0.0, (st + 0.5 * dt_ - so) / p))
        a = oarmy.get(f)
        spd = _f(a, "army_speed", 0) or 80.0
        dist = max(0.0, D * (1 - ECO_REACH) - _f(a, "dist_base", 0))
        travel = min(TERM_CAP, (1 - _f(a, "fwd_frac", 0)) * dist / spd)
        mv, cs = _f(a, "mv", 0), _f(a, "cs_g", 0)
        k = cs / mv if (mv > 0 and cs > 0) else 1.0
        pinned = min(PIN_CAP, _f(ointel.get(f), "defending_mv", 0) * k / p)
        out[f] = {"slack": catch + travel + pinned, "catchup": catch, "travel": travel, "pinned": pinned}
    return out


def spend_windows(r, team, sl=None):
    """T's spend windows: [{start, end, dur, spent_s, slack_drop, bought, ret, tech, in_free}]"""
    sl = sl if sl is not None else slack(r, team)
    Pt, Po = production_rate(r, team), production_rate(r, 1 - team)
    eco = _rows(r, "eco", team)
    t2 = _event(r, team, "first_t2_factory")
    under = _free_samples(r, team)          # frames where O has no intruders in T's half (T's free time)
    fs = sorted(f for f in Pt if f in sl)
    wins, cur = [], None
    for i, f in enumerate(fs):
        prev = [Pt[g][2] for g in fs[max(0, i - 4):i]]
        mean2 = sum(prev) / len(prev) if prev else 0.0
        low = len(prev) >= 2 and mean2 > 0 and Pt[f][2] < 0.5 * mean2 and sl[f]["slack"] > SPEND_SLACK
        if low:
            if cur is None:
                cur = {"start": f, "end": f, "missing": 0.0, "missing_m": 0.0, "s0": sl[f]["slack"], "smin": sl[f]["slack"], "free": 0, "n": 0}
            cur["end"] = f
            p = Po.get(f, (P_FLOOR,))[0]
            mv, cs = _f(_by_frame(r, "army", team).get(f), "mv", 0), _f(_by_frame(r, "army", team).get(f), "cs_g", 0)
            k = cs / mv if (mv > 0 and cs > 0) else 1.0
            cur["missing"] += max(0.0, mean2 - Pt[f][2]) * k / p
            cur["missing_m"] += max(0.0, mean2 - Pt[f][2])
            cur["smin"] = min(cur["smin"], sl[f]["slack"])
            cur["n"] += 1
            cur["free"] += 1 if f in under else 0
        elif cur is not None:
            wins.append(cur)
            cur = None
    if cur is not None:
        wins.append(cur)
    # the side's normal income growth per 30 s outside its spend windows: "bought" is the growth ABOVE that trend
    spans = [(w["start"], w["end"] + 3600) for w in wins]
    gr = []
    for a, b in zip(eco, eco[1:]):
        fb = int(b["frame"])
        if fb >= C0 and not any(s0 <= fb <= s1 for s0, s1 in spans) and "metal_inc_avg" in a and "metal_inc_avg" in b:
            gr.append(_f(b, "metal_inc_avg") - _f(a, "metal_inc_avg"))
    trend = sum(gr) / len(gr) if gr else 0.0
    out = []
    for w in wins:
        i0 = _at(eco, w["start"], "metal_inc_avg")
        i1 = _at(eco, w["end"] + 3600, "metal_inc_avg")
        steps = (w["end"] + 3600 - w["start"]) / STEP
        bought = (i1 - i0 - trend * steps) if (i0 is not None and i1 is not None) else None
        spent = w["missing"]
        out.append({"start": w["start"], "end": w["end"], "dur": (w["end"] - w["start"]) / 30.0 + 30, "spent_s": spent,
                    "spent_m": w["missing_m"], "ret_m": (bought / w["missing_m"]) if (bought is not None and w["missing_m"] > 0) else None,
                    "slack_drop": max(0.0, w["s0"] - w["smin"]), "bought": bought,
                    "ret": (bought / spent) if (bought is not None and spent > 0) else None,
                    "tech": bool(t2 and w["start"] <= t2 <= w["end"] + STEP), "in_free": w["free"] / max(1, w["n"])})
    return out


def spend_return(r, team, per="s"):
    """the side's tempo -> eco exchange rate over all its spend windows (None if it never spent):
    per="s": income gained (m/s) per tempo-second spent;  per="m": income gained (m/s) per metal of army not built (Layer 2's par)"""
    key = "spent_s" if per == "s" else "spent_m"
    ws = [w for w in spend_windows(r, team) if w["bought"] is not None and w[key] > 0]
    sp = sum(w[key] for w in ws)
    if sp <= 0:
        return None
    v = max(0.0, sum(w["bought"] for w in ws) / sp)
    # per metal it can never beat raw eco: the side's whole income growth is not all bought by the army it skipped
    return min(v, 1.0 / ECO_PAYBACK) if per == "m" else v


def _free_samples(r, team):
    """frames where T has NO enemy intruders in its own half (T's own intel rows)"""
    return {int(x["frame"]) for x in _rows(r, "intel", team) if "intruder_mv" in x and _f(x, "intruder_mv", 0) <= 0}


# ── Layer 0: the bank ────────────────────────────────────────────────────────

def bank(r, team, f0=C0, f1=C1):
    sl, so = slack(r, team), slack(r, 1 - team)
    if not sl:
        return None
    end = game_end(r)
    if end is not None and end < f1:
        f1 = max(f0 + STEP, end - end % STEP)
    win = [f for f in sorted(sl) if f0 <= f < f1]
    mean = lambda d: (sum(d[f]["slack"] for f in win if f in d) / max(1, sum(1 for f in win if f in d))) if win else None
    wins = spend_windows(r, team, sl)
    spans = [(w["start"], w["end"]) for w in wins]
    in_spend = lambda f: any(a <= f <= b for a, b in spans)
    earned = {"catchup": 0.0, "travel": 0.0, "pinned": 0.0}
    fs = sorted(sl)
    for a, b in zip(fs, fs[1:]):
        if f0 <= b < f1 and not in_spend(b):
            for k in earned:
                d = sl[b][k] - sl[a][k]
                if d > 0:
                    earned[k] += d
    over = [f for f in fs if f0 <= f < f1 and sl[f]["slack"] < OVER_SLACK]
    comb = _rows(r, "combat", team)
    over_loss = None
    if over:
        l0, l1 = _at(comb, over[0], "lost_enemy_eco_mv"), _at(comb, over[0] + 3600, "lost_enemy_eco_mv")
        over_loss = (l1 - l0) if (l0 is not None and l1 is not None) else None
    sp = [w for w in wins if f0 <= w["start"] < f1]
    tot_sp = sum(w["spent_s"] for w in sp)
    bought = [w["bought"] for w in sp if w["bought"] is not None]
    return {"slack_mean": mean(sl), "slack_foe_mean": mean(so), "earned": sum(earned.values()), "earned_by": earned,
            "spent_s": tot_sp, "spend_n": len(sp), "bought": sum(bought) if bought else None,
            "spend_ret": spend_return(r, team), "spend_ret_m": spend_return(r, team, "m"), "spend_in_free": (sum(w["in_free"] * w["dur"] for w in sp) / sum(w["dur"] for w in sp)) if sp else None,
            "tech_in_spend": any(w["tech"] for w in sp), "over_first": over[0] if over else None, "over_n": len(over),
            "over_eco_lost": over_loss, "windows": wins, "curve": sl, "curve_foe": so}


# ── Layer 1: the card ────────────────────────────────────────────────────────

def _win(rows, f0, f1):
    return [x for x in rows if f0 <= int(x["frame"]) < f1]


def _mean(xs):
    xs = [x for x in xs if x is not None]
    return sum(xs) / len(xs) if xs else None


def game_end(r):
    """the first commander kill, else the last army row"""
    ck = [x for x in (_event(r, 0, "commander_lost"), _event(r, 1, "commander_lost")) if x is not None]
    fs = frames(r)
    return min(ck) if ck else (fs[-1] if fs else None)


def card(r, team, f0=C0, f1=C1):
    foe = 1 - team
    out = {}
    end = game_end(r)
    if end is not None and end < f1:          # a game decided early: the window stops at the end (rows after it are a dead side's)
        f1 = max(f0 + STEP, end - end % STEP)
    out["window"] = (f0, f1)
    oi = [x for x in _win(_rows(r, "intel", foe), f0, f1) if "intruder_mv" in x]
    ti = [x for x in _win(_rows(r, "intel", team), f0, f1) if "intruder_mv" in x]
    oa = _by_frame(r, "army", foe)
    ta = _win(_rows(r, "army", team), f0, f1)
    # A. initiative
    if oi:
        on = [x for x in oi if _f(x, "intruder_mv", 0) > 0]
        out["threat_share"] = len(on) / len(oi)
        out["intr_mv"] = _mean([_f(x, "intruder_mv") for x in on])
        out["fronts"] = _mean([_f(x, "intruder_groups", 0) for x in oi])
        out["fronts2"] = sum(1 for x in oi if _f(x, "intruder_groups", 0) >= 2) / len(oi)
    if ti:
        out["threatened"] = sum(1 for x in ti if _f(x, "intruder_mv", 0) > 0) / len(ti)
    if "threat_share" in out and "threatened" in out:
        out["initiative"] = out["threat_share"] - out["threatened"]
    first = [int(x["frame"]) for x in _rows(r, "intel", foe) if _f(x, "intruder_mv", 0) > 0]
    out["first_threat"] = first[0] if first else None
    out["first_hit"], out["first_kill"] = _event(r, foe, "first_damage_taken"), _event(r, foe, "first_loss")
    # B. response
    if oi:
        rs = [(_f(x, "defending_mv", 0) / _f(oa.get(int(x["frame"])), "mv", 0)) for x in oi
              if _f(x, "intruder_mv", 0) > 0 and _f(oa.get(int(x["frame"])), "mv", 0) > 0]
        out["resp_share"] = _mean(rs)
        sp = [_f(x, "defending_big_frac") for x in oi if _f(x, "intruder_groups", 0) >= 2 and _f(x, "defending_mv", 0) > 0]
        out["split"] = _mean(sp)
    eps = raids(r, team, f0, f1)
    per_front = eps is not None
    if eps is None:
        eps = intrusions(r, team, f0, f1)
    if eps:
        lags = [e["lag"] for e in eps if e["lag"] is not None]
        out["resp_lag"] = statistics.median(lags) if lags else None
        out["hit_run"] = sum(1 for e in eps if e["lag"] is None) / len(eps)
        out["episodes"] = len(eps)
        out["raid_len"] = statistics.median([(e["end"] - e["start"]) / 30.0 + STEP / 30.0 for e in eps])
        starts = sorted(e["start"] for e in eps)
        if per_front:     # how often a NEW raid starts (any front); the whole-window gap when per-front rows are missing
            gaps = [(b - a) / 30.0 for a, b in zip(starts, starts[1:])]
        else:
            gaps = [(b["start"] - a["end"]) / 30.0 for a, b in zip(eps, eps[1:])]
        out["gap_med"] = statistics.median(gaps) if gaps else None
        out["raids_per_min"] = len(eps) / max(1.0, (f1 - f0) / 1800.0)
    oaw = _win(_rows(r, "army", foe), f0, f1)
    out["o_fwd"] = _mean([_f(x, "fwd_frac") for x in oaw if "fwd_frac" in x])
    oc = _win(_rows(r, "cmdr", foe), f0, f1)
    out["cmdr_threat"] = (sum(1 for x in oc if _f(x, "enemy_near", 0) > 0) / len(oc)) if oc else None
    # C. fighting
    # of the army that is FORWARD, the share within 1000 of a visible enemy (value-weighted over the window).  The tracker field is a share
    # of the whole army; dividing by fwd_frac separates "is it forward" from "is the forward part fighting" (2026-11-25: the whole-army
    # share mixed the two).  fwd_contact_all keeps the whole-army share.
    cw = [(_f(x, "fwd_contact_frac", 0) * _f(x, "mv", 0), _f(x, "fwd_frac", 0) * _f(x, "mv", 0)) for x in ta if "fwd_contact_frac" in x]
    den = sum(b for _, b in cw)
    out["fwd_contact"] = (sum(a for a, _ in cw) / den) if den > 0 else None
    out["fwd_contact_all"] = _mean([_f(x, "fwd_contact_frac") for x in ta if "fwd_contact_frac" in x])
    tc, occ = _rows(r, "combat", team), _rows(r, "combat", foe)
    d = lambda rows, key: ((_at(rows, f1, key) or 0) - (_at(rows, f0, key) or 0)) if _at(rows, f1, key) is not None else None
    t_lost_fwd, t_lost_home = d(tc, "lost_fwd_mv"), d(tc, "lost_home_mv")
    o_lost_home, o_lost_fwd = d(occ, "lost_home_mv"), d(occ, "lost_fwd_mv")
    amv = _mean([_f(x, "mv") for x in ta])
    if t_lost_fwd is not None and o_lost_home is not None:
        mins = (f1 - f0) / 1800.0
        out["fwd_trade"] = (t_lost_fwd + o_lost_home) / mins / amv if amv else None
        out["fwd_trade_net"] = (o_lost_home / t_lost_fwd) if t_lost_fwd > 0 else None
        if t_lost_home is not None and o_lost_fwd is not None:
            tot = t_lost_fwd + o_lost_home + t_lost_home + o_lost_fwd
            out["war_share"] = (t_lost_fwd + o_lost_home) / tot if tot > 0 else None
    # D. problems
    for m in (10, 12):
        lost = _at(occ, m * 1800, "lost_eco_mv")
        spent = _at(_rows(r, "eco", foe), m * 1800, "metal_used")
        out[f"press_{m}"] = (lost / spent) if (lost is not None and spent) else None
        out[f"cons_{m}"] = _at(occ, m * 1800, "lost_cons")
    ue, le = _at(occ, f1, "lost_unseen_mv"), _at(occ, f1, "lost_enemy_mv")
    out["surprise"] = (ue / le) if (ue is not None and le) else None
    sc_min = sum(_f(x, "scout_n", 0) for x in ta if "scout_n" in x) * STEP / 1800.0
    ls = d(occ, "lost_to_scouts_mv")
    out["scout_kill"] = (ls / sc_min) if (ls is not None and sc_min > 0) else None
    only = [_f(x, "defending_mv", 0) for x in oi if _f(x, "intruder_mv", 0) > 0 and _f(x, "intruder_scout_mv", 0) >= _f(x, "intruder_mv", 0)]
    out["scout_draw"] = _mean(only)
    under = {int(x["frame"]) for x in oi if _f(x, "intruder_mv", 0) > 0}
    oe = _rows(r, "eco", foe)
    # O's income growth per minute, less its straight-line trend over the window (growth itself rises with game time, and so does the
    # chance of a raid: comparing raw growth read every side as GROWING faster under raids), then under intrusion vs not
    gs = []
    for a, b in zip(oe, oe[1:]):
        fb = int(b["frame"])
        if f0 <= fb < f1 and "metal_inc_avg" in a and "metal_inc_avg" in b:
            gs.append((fb / 1800.0, (_f(b, "metal_inc_avg") - _f(a, "metal_inc_avg")) * 2, fb in under))   # per minute
    out["growth_hit"] = None
    if len(gs) >= 4 and any(g[2] for g in gs) and not all(g[2] for g in gs):
        n = len(gs)
        mt, mg = sum(g[0] for g in gs) / n, sum(g[1] for g in gs) / n
        vt = sum((g[0] - mt) ** 2 for g in gs)
        slope = (sum((g[0] - mt) * (g[1] - mg) for g in gs) / vt) if vt > 0 else 0.0
        res = [(g[1] - (mg + slope * (g[0] - mt)), g[2]) for g in gs]
        out["growth_hit"] = _mean([e for e, u in res if u]) - _mean([e for e, u in res if not u])
    ou = _win(_rows(r, "units", foe), f0, f1)
    idle = lambda x: (_f(x, "bp_idle", 0) / _f(x, "bp", 0)) if _f(x, "bp", 0) > 0 else None
    b_on, b_off = [idle(x) for x in ou if int(x["frame"]) in under], [idle(x) for x in ou if int(x["frame"]) not in under]
    out["bp_hit"] = (_mean(b_on) - _mean(b_off)) if (_mean(b_on) is not None and _mean(b_off) is not None) else None
    # E. decided
    ck = [x for x in (_event(r, 0, "commander_lost"), _event(r, 1, "commander_lost")) if x is not None]
    fs = frames(r)
    out["decided"] = min(ck) if ck else (fs[-1] if fs else None)
    # F. continuity: O's free time (no intruders) inside the window
    if oi:
        runs, cur = [], 0
        for x in oi:
            if _f(x, "intruder_mv", 0) <= 0:
                cur += STEP / 30.0
            else:
                if cur:
                    runs.append(cur)
                cur = 0
        if cur:
            runs.append(cur)
        out["free_long"] = max(runs) if runs else 0.0
        out["free_total"] = sum(runs)
    return out


def legacy(r, team, f0=F0, f1=F1):
    """the first version's position measures (kept: fwd, deep, deployed, front, fight_front, pinned)"""
    foe = 1 - team
    D = geometry(r)
    if D is None:
        return None
    out = {}

    def front(t):
        xs = [float(x["dist_base"]) / D for x in _rows(r, "army", t) if f0 <= int(x["frame"]) < f1 and float(x.get("n", 0) or 0) > 0]
        return sum(xs) / len(xs) if xs else None

    def fight(t):
        rows = _rows(r, "combat", t)
        num = den = prev = 0.0
        for x in rows:
            lost = float(x.get("lost_army_mv", 0) or 0) + float(x.get("lost_eco_mv", 0) or 0)
            dd = lost - prev
            prev = lost
            if f0 <= int(x["frame"]) < f1 and dd > 0 and x.get("lost_dist_base") is not None:
                num += dd * float(x["lost_dist_base"]) / D
                den += dd
        return num / den if den > 0 else None

    out["front"], out["pinned"] = front(team), front(foe)
    arm = [x for x in _rows(r, "army", team) if "fwd_frac" in x]
    win = [x for x in arm if f0 <= int(x["frame"]) < f1]
    out["fwd"] = sum(float(x["fwd_frac"]) for x in win) / len(win) if win else None
    out["deep"] = sum(float(x["deep_frac"]) for x in win) / len(win) if win else None
    dep = [int(x["frame"]) for x in arm if float(x["fwd_frac"]) >= 0.25]
    out["deployed"] = min(dep) if dep else None
    out["fight_front"] = fight(team)
    return out


def tempo(r, team):
    """everything for one side: {"bank": ..., "card": ..., "legacy": ...}"""
    if geometry(r) is None:
        return None
    return {"bank": bank(r, team), "card": card(r, team), "legacy": legacy(r, team)}


# ── text ─────────────────────────────────────────────────────────────────────

def _v(v, p=2):
    if v is None:
        return "-"
    if isinstance(v, bool):
        return "y" if v else "n"
    return f"{v:.{p}f}" if isinstance(v, float) else str(v)


def text(r, team, name=None):
    t = tempo(r, team)
    nm = name or f"team {team}"
    if not t:
        return f"{nm}: no tracker rows"
    b, c, lg = t["bank"] or {}, t["card"], t["legacy"] or {}
    if "threat_share" not in c:
        return (f"{nm}: TEMPO (old rows: no intruder fields) | first hit {_clock(c['first_hit'])} first kill {_clock(c['first_kill'])} | "
                f"army in enemy half {_v(lg.get('fwd'))} deep {_v(lg.get('deep'))} | enemy eco lost / spend 10:00 {_v(c['press_10'], 3)} "
                f"12:00 {_v(c['press_12'], 3)}")
    L = [f"{nm}: TEMPO bank (4-14 min, tempo-seconds) slack {_v(b.get('slack_mean'), 0)} vs foe {_v(b.get('slack_foe_mean'), 0)} | "
         f"earned {_v(b.get('earned'), 0)} | spent {_v(b.get('spent_s'), 0)} in {b.get('spend_n', 0)} windows, bought {_v(b.get('bought'), 0)} m/s "
         f"(return {_v(b.get('spend_ret'), 3)} per tempo-s, {_v(b.get('spend_ret_m'), 4)} per metal; in own free time {_v(b.get('spend_in_free'))}) | overspent {_clock(b.get('over_first'))} "
         f"({b.get('over_n', 0)} samples, eco lost {_v(b.get('over_eco_lost'), 0)})",
         f"   A initiative: threat {_v(c.get('threat_share'))} vs threatened {_v(c.get('threatened'))} (value {_v(c.get('intr_mv'), 0)}) | "
         f"first threat {_clock(c.get('first_threat'))} hit {_clock(c.get('first_hit'))} kill {_clock(c.get('first_kill'))} | "
         f"fronts {_v(c.get('fronts'))} (>=2: {_v(c.get('fronts2'))})",
         f"   B response: share {_v(c.get('resp_share'))} lag {_v(c.get('resp_lag'), 0)} s hit&run {_v(c.get('hit_run'))} "
         f"({c.get('episodes', 0)} raids, {_v(c.get('raids_per_min'), 1)}/min, median {_v(c.get('raid_len'), 0)} s) split {_v(c.get('split'))} | foe fwd {_v(c.get('o_fwd'))} cmdr threat {_v(c.get('cmdr_threat'))}",
         f"   C fighting: contact (forward army) {_v(c.get('fwd_contact'))} (whole army {_v(c.get('fwd_contact_all'))}) trade {_v(c.get('fwd_trade'))} net {_v(c.get('fwd_trade_net'))} "
         f"war share {_v(c.get('war_share'))}",
         f"   D problems: eco lost/spend 10:00 {_v(c.get('press_10'), 3)} 12:00 {_v(c.get('press_12'), 3)} | cons {_v(c.get('cons_10'), 0)} / "
         f"{_v(c.get('cons_12'), 0)} | surprise {_v(c.get('surprise'))} | scouts: kill/min {_v(c.get('scout_kill'), 0)} draw {_v(c.get('scout_draw'), 0)} | "
         f"growth hit {_v(c.get('growth_hit'), 1)} m/s/min, idle BP hit {_v(c.get('bp_hit'))}",
         f"   E/F decided {_clock(c.get('decided'))} | foe free time longest {_v(c.get('free_long'), 0)} s total {_v(c.get('free_total'), 0)} s | "
         f"raid gap median {_v(c.get('gap_med'), 0)} s | (v1: fwd {_v(lg.get('fwd'))} deep {_v(lg.get('deep'))} deployed {_clock(lg.get('deployed'))})"]
    return "\n".join(L)


def curve_text(r, team):
    b = bank(r, team)
    if not b:
        return ""
    sl, so = b["curve"], b["curve_foe"]
    spans = [(w["start"], w["end"]) for w in b["windows"]]
    out = []
    for m in range(4, 19):
        f = m * 1800
        if f in sl:
            s = sl[f]
            mark = " SPEND" if any(a <= f <= e for a, e in spans) else ""
            mark += " OVER" if s["slack"] < OVER_SLACK else ""
            out.append(f"     {m:2d}:00 slack {s['slack']:5.0f} (catchup {s['catchup']:4.0f} travel {s['travel']:4.0f} pinned {s['pinned']:4.0f}) "
                       f"foe {so.get(f, {}).get('slack', float('nan')):5.0f}{mark}")
    return "\n".join(out)


FLAT = ["slack_mean", "slack_foe_mean", "earned", "spent_s", "spend_ret", "spend_ret_m", "spend_in_free", "over_n",
        "threat_share", "threatened", "initiative", "intr_mv", "fronts", "fronts2", "first_threat",
        "resp_share", "resp_lag", "hit_run", "raids_per_min", "raid_len", "split", "o_fwd", "cmdr_threat",
        "fwd_contact", "fwd_contact_all", "fwd_trade", "fwd_trade_net", "war_share",
        "press_10", "press_12", "cons_10", "cons_12", "surprise", "scout_kill", "scout_draw", "growth_hit", "bp_hit",
        "decided", "free_long", "free_total", "gap_med", "fwd", "deep"]


def flat(r, team):
    t = tempo(r, team)
    if not t:
        return {}
    d = {}
    for part in ("bank", "card", "legacy"):
        for k, v in (t[part] or {}).items():
            if k in FLAT:
                d[k] = v
    return d


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    jpath = sys.argv[sys.argv.index("--json") + 1] if "--json" in sys.argv else None
    if jpath in args:
        args.remove(jpath)
    curve = "--curve" in sys.argv
    sides = []
    for a in args:
        # windows paths start "C:\..." -- split from the right only on our own ":TEAM[:LABEL]" suffix
        path, team, label = a, None, None
        bits = a.split(":")
        if len(bits) >= 2 and bits[-1] and not bits[-1].startswith(("\\", "/")):
            if bits[-1].isdigit():
                path, team = ":".join(bits[:-1]), int(bits[-1])
            elif len(bits) >= 3 and bits[-2].isdigit():
                path, team, label = ":".join(bits[:-2]), int(bits[-2]), bits[-1]
        r = json.load(open(path, encoding="utf-8"))
        names = {0: r.get("bot0_name") or "team0", 1: r.get("bot1_name") or "team1"}
        for t in ([team] if team is not None else [0, 1]):
            sides.append((label or f"{path.replace(chr(92), '/').split('/')[-2] if '/' in path.replace(chr(92), '/') else path}:{names[t]}", r, t))
    if len(sides) <= 2 or not args[1:]:
        for lab, r, t in sides:
            print(text(r, t, lab))
            if curve:
                print(curve_text(r, t))
    if len(args) > 1:
        cols = [(lab, flat(r, t)) for lab, r, t in sides]
        w = max(10, *(len(l) for l, _ in cols)) if cols else 10
        w = min(w, 18)
        print("\n" + "measure".ljust(16) + "".join(l[:w].rjust(w + 1) for l, _ in cols))
        for k in FLAT:
            row = k.ljust(16)
            for _, d in cols:
                v = d.get(k)
                row += (_clock(v) if k in ("first_threat", "decided") and v is not None else _v(v)).rjust(w + 1)
            print(row)
    if jpath:
        json.dump({lab: {"flat": flat(r, t), "windows": (tempo(r, t) or {}).get("bank", {}) and tempo(r, t)["bank"]["windows"]}
                   for lab, r, t in sides}, open(jpath, "w", encoding="utf-8"), indent=1, default=str)


if __name__ == "__main__":
    main()
