"""Fit a combat-strength model to arena fights (combat_arena.py) and check it against flat metal value.

    python combat_fit.py fit        # fit on duels, test on held-out duels + mixed + static; writes the coefficients
    python combat_fit.py report     # the same report from the saved coefficients, no refit
    python combat_fit.py units      # per-unit strength table (knowledge/combat/unit_strength.json)

The model (Lanchester square law over effective stats; bar_framework/combat_strength.lua is the same formula in Lua):
  d(u, e)   = (dps of u vs e's domain + k_para * paralyse dps) * hit * aoe       (0 if u cannot hit e's domain)
     hit    = 1 / (1 + k_hit * disp / (radius_e + aoe_u / 2 + 8)),  disp = speed_e * time of flight (range / projectile speed)
     aoe    = 1 + k_aoe * min(1, aoe_u / (4 * radius_e))
  DPS_X     = sum over X's units of d(u, .) averaged over Y by Y's hp share;  HP_X = sum of hp
  range     : the longer-ranged side L gets free shots while the other side S closes the gap:
              t = min(T_CAP, (R_L - R_S) / (V_S + c_close[level] * V_L)),  HP_S -= k_range[level] * DPS_L * t
  S_X       = sqrt(DPS_X * HP_X)            (linear in army size: twice the army = twice S)
  outcome   : r = S_lo / S_hi, the winner keeps (1 - r^p)^(1/p) of its value (p = 2 is the square law)
Fitted on y = (winner-side value fraction left) signed, i.e. y = surv_a - surv_b, by least squares.
Baselines with the same outcome law: S = metal value (cost), and S = sqrt(dps * hp) with no hit / aoe / range terms.
"""
import argparse
import json
import math
import random
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent
DATA = ROOT / "knowledge" / "combat"
RESULTS = DATA / "arena_results.jsonl"
STATS = DATA / "unit_stats.json"
COEF_JSON = DATA / "coef.json"
COEF_LUA = ROOT / "bar_framework" / "combat_strength_coef.lua"
T_CAP = 30.0

PARAMS = ["k_hit", "k_aoe", "k_para", "k_range1", "k_range2", "c_close1", "c_close2", "p"]
START = {"k_hit": 0.5, "k_aoe": 0.5, "k_para": 0.3, "k_range1": 0.5, "k_range2": 0.8, "c_close1": 1.0,
         "c_close2": 0.3, "p": 2.0}
BOUNDS = {"k_hit": (0, 20), "k_aoe": (0, 20), "k_para": (0, 5), "k_range1": (0, 60), "k_range2": (0, 60),
          "c_close1": (0, 5), "c_close2": (0, 5), "p": (0.2, 4)}


# ---- model ----------------------------------------------------------------------------------------------------------------
def pair_d(u, e, k):
    """Damage per second of one u against one e (effective)."""
    air = e.get("air")
    base = (u["dps_a"] if air else u["dps_g"]) + k["k_para"] * u.get("para", 0)
    if base <= 0:
        return 0.0, 0.0
    rng = (u.get("range_a") if air else u.get("range_g")) or u.get("range", 0)
    vel = (u.get("vel") or 0) * 30
    tof = rng / vel if vel > 1 and u.get("wtype") not in ("BeamLaser", "LightningCannon") else 0.0
    disp = (e.get("speed") or 0) * tof
    size = (e.get("radius") or 10) + (u.get("aoe") or 0) / 2 + 8
    hit = 1.0 / (1.0 + k["k_hit"] * disp / size)
    aoe = 1.0 + k["k_aoe"] * min(1.0, (u.get("aoe") or 0) / (4 * max(4.0, e.get("radius") or 10)))
    return base * hit * aoe, rng


def side_vs(X, Y, k):
    """X, Y: [(stats, count)].  Returns DPS of X vs Y, HP of X, dps-weighted range of X vs Y, hp-weighted speed of X."""
    hpY = sum(s["hp"] * n for s, n in Y) or 1.0
    dps = rw = 0.0
    for u, nu in X:
        for e, ne in Y:
            w = s_hp = e["hp"] * ne / hpY
            d, r = pair_d(u, e, k)
            dps += nu * w * d
            rw += nu * w * d * r
    hp = sum(s["hp"] * n for s, n in X)
    spd = sum(s["hp"] * n * (0 if s.get("static") else (s.get("speed") or 0)) for s, n in X) / (hp or 1)
    return dps, hp, (rw / dps if dps > 0 else 0.0), spd


def strengths(A, B, k, level=1):
    da, ha, ra, va = side_vs(A, B, k)
    db, hb, rb, vb = side_vs(B, A, k)
    kr = k["k_range2"] if level == 2 else k["k_range1"]
    cc = k["c_close2"] if level == 2 else k["c_close1"]
    if ra > rb and da > 0:
        close = vb + cc * va
        t = T_CAP if close <= 1 else min(T_CAP, (ra - rb) / close)
        hb = max(hb * 0.02, hb - kr * da * t)
    elif rb > ra and db > 0:
        close = va + cc * vb
        t = T_CAP if close <= 1 else min(T_CAP, (rb - ra) / close)
        ha = max(ha * 0.02, ha - kr * db * t)
    return math.sqrt(max(0.0, da * ha)), math.sqrt(max(0.0, db * hb))


def outcome(sa, sb, p):
    """Predicted y = surv_a - surv_b."""
    if sa <= 0 and sb <= 0:
        return 0.0
    hi, lo = max(sa, sb), min(sa, sb)
    r = lo / hi
    s = (1 - r ** p) ** (1 / p) if r < 1 else 0.0
    return s if sa >= sb else -s


# ---- data -----------------------------------------------------------------------------------------------------------------
def load(stats):
    rows = []
    for line in RESULTS.read_text(encoding="utf-8").splitlines():
        try:
            r = json.loads(line)
        except json.JSONDecodeError:
            continue
        if r.get("kind") in ("skip", "dirty") or "a" not in r:
            continue
        sides = []
        ok = True
        for key in ("a", "b"):
            s = r[key]
            comp = []
            for name, n in list((s.get("units") or {}).items()) + list((s.get("statics") or {}).items()):
                if name not in stats:
                    ok = False
                comp.append((name, n))
            sides.append(comp)
        if not ok or (r["kind"] == "static" and not r["b"].get("statics")):
            continue
        a, b = r["a"], r["b"]
        val_a = a["cost0"] + a.get("static0", 0)
        val_b = b["cost0"] + b.get("static0", 0)
        if val_a <= 0 or val_b <= 0:
            continue
        surv_a = (a["hpcost1"] + a.get("static1", 0)) / val_a
        surv_b = (b["hpcost1"] + b.get("static1", 0)) / val_b
        r["_A"], r["_B"] = sides
        r["_y"] = surv_a - surv_b
        r["_val"] = (val_a, val_b)
        rows.append(r)
    return rows


def comp(r, stats, side):
    return [(stats[n], c) for n, c in r["_A" if side == "a" else "_B"]]


def predict(r, stats, k, model):
    A, B = comp(r, stats, "a"), comp(r, stats, "b")
    if model == "value":
        sa, sb = r["_val"]
    elif model == "raw":
        z = dict(k, k_hit=0, k_aoe=0, k_para=0, k_range1=0, k_range2=0)
        sa, sb = strengths(A, B, z, r.get("level", 1))
    else:
        sa, sb = strengths(A, B, k, r.get("level", 1))
    return outcome(sa, sb, k["p"])


def loss(rows, stats, k, model):
    return sum((predict(r, stats, k, model) - r["_y"]) ** 2 for r in rows) / max(1, len(rows))


# ---- fitting (Nelder-Mead, bounded by clamping) ---------------------------------------------------------------------------
def nelder_mead(f, x0, step, iters=600):
    n = len(x0)
    pts = [list(x0)] + [[x0[j] + (step[j] if i == j else 0) for j in range(n)] for i in range(n)]
    vals = [f(p) for p in pts]
    for _ in range(iters):
        order = sorted(range(n + 1), key=lambda i: vals[i])
        pts, vals = [pts[i] for i in order], [vals[i] for i in order]
        if abs(vals[-1] - vals[0]) < 1e-7:
            break
        c = [sum(p[j] for p in pts[:-1]) / n for j in range(n)]
        xr = [c[j] + (c[j] - pts[-1][j]) for j in range(n)]
        fr = f(xr)
        if fr < vals[0]:
            xe = [c[j] + 2 * (c[j] - pts[-1][j]) for j in range(n)]
            fe = f(xe)
            pts[-1], vals[-1] = (xe, fe) if fe < fr else (xr, fr)
        elif fr < vals[-2]:
            pts[-1], vals[-1] = xr, fr
        else:
            xc = [c[j] + 0.5 * (pts[-1][j] - c[j]) for j in range(n)]
            fc = f(xc)
            if fc < vals[-1]:
                pts[-1], vals[-1] = xc, fc
            else:
                for i in range(1, n + 1):
                    pts[i] = [pts[0][j] + 0.5 * (pts[i][j] - pts[0][j]) for j in range(n)]
                    vals[i] = f(pts[i])
    i = min(range(n + 1), key=lambda i: vals[i])
    return pts[i], vals[i]


def clampk(x, names):
    return {n: min(BOUNDS[n][1], max(BOUNDS[n][0], v)) for n, v in zip(names, x)}


def fit(rows, stats, names, base, model):
    def f(x):
        return loss(rows, stats, dict(base, **clampk(x, names)), model)
    x, v = nelder_mead(f, [base[n] for n in names], [max(0.1, abs(base[n]) * 0.5) for n in names])
    return dict(base, **clampk(x, names)), v


# ---- report ---------------------------------------------------------------------------------------------------------------
def split(rows, seed=7, frac=0.2):
    """Train = 80% of duels (by matchup); test = the other duels + every mixed / static / eco fight."""
    rng = random.Random(seed)
    keys = sorted({(tuple(sorted(n for n, _ in r["_A"])), tuple(sorted(n for n, _ in r["_B"])))
                   for r in rows if r["kind"] == "duel"})
    test_keys = set(rng.sample(keys, int(len(keys) * frac)))
    train, test = [], []
    for r in rows:
        key = (tuple(sorted(n for n, _ in r["_A"])), tuple(sorted(n for n, _ in r["_B"])))
        if r["kind"] == "duel" and key not in test_keys:
            train.append(r)
        else:
            test.append(r)
    return train, test


def score(rows, stats, k, model):
    if not rows:
        return None
    err = [(predict(r, stats, k, model) - r["_y"]) for r in rows]
    dec = [(r, e) for r, e in zip(rows, err) if abs(r["_y"]) >= 0.1]
    hits = sum(1 for r, e in dec if (e + r["_y"]) * r["_y"] > 0)
    return {"n": len(rows), "mse": sum(e * e for e in err) / len(err), "mae": sum(abs(e) for e in err) / len(err),
            "winner_acc": hits / len(dec) if dec else None, "decisive": len(dec)}


def report(rows, stats, k, kv, kr):
    train, test = split(rows)
    groups = {"train duels": train}
    for r in test:
        groups.setdefault(f"test {r['kind']} L{r.get('level', 1)}", []).append(r)
    print(f"{'set':<20} {'n':>5} {'dec':>5} | {'value acc':>9} {'mse':>6} | {'raw acc':>8} {'mse':>6} | {'model acc':>9} {'mse':>6}")
    out = {}
    for name in sorted(groups, key=lambda s: (not s.startswith("train"), s)):
        g = groups[name]
        sv, sr, sm = score(g, stats, kv, "value"), score(g, stats, kr, "raw"), score(g, stats, k, "model")
        out[name] = {"value": sv, "raw": sr, "model": sm}

        def fa(s):
            return f"{s['winner_acc']:.3f}" if s and s["winner_acc"] is not None else "  -  "
        print(f"{name:<20} {sm['n']:>5} {sm['decisive']:>5} | {fa(sv):>9} {sv['mse']:>6.3f} | {fa(sr):>8} {sr['mse']:>6.3f} | "
              f"{fa(sm):>9} {sm['mse']:>6.3f}")
    return out


def behaviour_effect(rows, stats):
    """Per unit type: mean change of its side's net survival from level 1 to level 2 in the same duel."""
    by = defaultdict(dict)
    for r in rows:
        if r["kind"] != "duel":
            continue
        a = tuple(n for n, _ in r["_A"])
        b = tuple(n for n, _ in r["_B"])
        bud = round(r["_val"][0], -3)
        by[(a, b, bud, r.get("west"))][r.get("level", 1)] = r["_y"]
    eff = defaultdict(list)
    for (a, b, _, _), lv in by.items():
        if 1 in lv and 2 in lv and a != b:
            d = lv[2] - lv[1]
            eff[a[0]].append(d)
            eff[b[0]].append(-d)
    return {u: (sum(v) / len(v), len(v)) for u, v in eff.items() if v}


def ref_enemy(stats, air):
    """The reference enemy for the per-unit index: the hp-weighted average mobile ground (or air) unit of the pool."""
    lst = [v for v in stats.values() if v.get("hp", 0) > 0 and not v.get("static") and bool(v.get("air")) == air
           and (v.get("dps_g", 0) + v.get("dps_a", 0)) > 0]
    hp = sum(v["hp"] for v in lst) or 1
    return {"air": air, "speed": sum(v["hp"] * (v.get("speed") or 0) for v in lst) / hp,
            "radius": sum(v["hp"] * (v.get("radius") or 10) for v in lst) / hp,
            "range": sum(v["hp"] * (v.get("range") or 0) for v in lst) / hp, "hp": 1.0}


def raw_index(s, ref, k):
    """sqrt(effective dps vs the reference enemy * hp) per metal: an army of n of these has strength n * sqrt(d * hp)."""
    d, _ = pair_d(s, ref, k)
    return math.sqrt(max(0.0, d * s["hp"])) / max(1.0, s["cost"])


def unit_table(stats, k):
    """Per unit: strength per metal vs the reference ground / air enemy, normalised so the median armed mobile unit's ground
    index is 1.0 (NORM).  worth = cost x index is a metal-like number (a median unit's worth = its cost).  The same formula is
    CS.Index in bar_framework/combat_strength.lua (no range term: range depends on the opponent; CS.Predict has it)."""
    rg, ra = ref_enemy(stats, False), ref_enemy(stats, True)
    raw = {n: (raw_index(s, rg, k), raw_index(s, ra, k)) for n, s in stats.items() if s.get("hp", 0) > 0}
    med = sorted(g for n, (g, a) in raw.items() if g > 0 and not stats[n].get("static"))
    norm = med[len(med) // 2] if med else 1.0
    out = {}
    for n, (g, a) in raw.items():
        s = stats[n]
        out[n] = {"cost": round(s["cost"], 1), "ground_index": round(g / norm, 3), "air_index": round(a / norm, 3),
                  "worth": round(s["cost"] * max(g, a) / norm, 1), "hp": s["hp"], "dps_g": round(s["dps_g"], 1),
                  "dps_a": round(s["dps_a"], 1), "range": s.get("range"), "speed": s.get("speed")}
    return out, rg, ra, norm


def write_lua(k, rg, ra, norm):
    lines = ["-- bar_framework/combat_strength_coef.lua -- written by combat_fit.py (do not edit by hand; refit instead).",
             "-- Coefficients of the arena-fitted combat model; bar_framework/combat_strength.lua reads them.",
             "return {", f"    T_CAP = {T_CAP},", f"    NORM = {norm:.6g},"]
    for n in PARAMS:
        lines.append(f"    {n} = {k[n]:.5f},")
    for nm, r in (("REF_GROUND", rg), ("REF_AIR", ra)):
        lines.append(f"    {nm} = {{ air = {'true' if r['air'] else 'false'}, speed = {r['speed']:.2f}, "
                     f"radius = {r['radius']:.2f}, range = {r['range']:.1f} }},")
    lines.append("}")
    COEF_LUA.write_text(chr(10).join(lines) + chr(10), encoding="utf-8")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", choices=["fit", "report", "units"])
    a = ap.parse_args()
    stats = json.loads(STATS.read_text(encoding="utf-8"))
    rows = load(stats)
    print(f"{len(rows)} fights ({sum(1 for r in rows if r['kind'] == 'duel')} duels), {len(stats)} unit types")
    if a.cmd == "fit":
        train, _ = split(rows)
        kv, lv = fit(train, stats, ["p"], dict(START), "value")
        print(f"value baseline: p={kv['p']:.3f} train mse {lv:.4f}")
        kr, lr = fit(train, stats, ["p"], dict(START), "raw")
        print(f"raw-stats baseline: p={kr['p']:.3f} train mse {lr:.4f}")
        # Nelder-Mead finds local optima here: start from START and a few random points, polish the best twice
        rng = random.Random(11)
        starts = [dict(START)] + [{n: rng.uniform(*BOUNDS[n]) * (0.3 if n != "p" else 1) for n in PARAMS} for _ in range(4)]
        best = None
        for st0 in starts:
            kk, ll = fit(train, stats, PARAMS, dict(st0), "model")
            print(f"  start -> train mse {ll:.4f}")
            if best is None or ll < best[1]:
                best = (kk, ll)
        k, lm = best
        for _ in range(2):
            k, lm = fit(train, stats, PARAMS, k, "model")
        print("model: " + ", ".join(f"{n}={k[n]:.3f}" for n in PARAMS) + f"  train mse {lm:.4f}")
        COEF_JSON.write_text(json.dumps({"model": k, "value": kv, "raw": kr}, indent=1))
    else:
        c = json.loads(COEF_JSON.read_text())
        k, kv, kr = c["model"], c["value"], c["raw"]
    if a.cmd in ("fit", "report"):
        rep = report(rows, stats, k, kv, kr)
        eff = behaviour_effect(rows, stats)
        if eff:
            print("\nlevel 2 (behaviours + focus fire) minus level 1, mean change in the unit's net survival (duels):")
            for u, (d, n) in sorted(eff.items(), key=lambda kv_: -kv_[1][0]):
                print(f"  {u:<12} {d:+.3f}  ({n} duels)")
        c = json.loads(COEF_JSON.read_text())
        c["report"], c["behaviour"] = rep, {u: d for u, (d, n) in eff.items()}
        COEF_JSON.write_text(json.dumps(c, indent=1))
    table, rg, ra, norm = unit_table(stats, k)
    (DATA / "unit_strength.json").write_text(json.dumps(table, indent=1, sort_keys=True))
    write_lua(k, rg, ra, norm)
    if a.cmd == "units":
        print(f"{'unit':<12} {'cost':>7} {'ground idx':>10} {'air idx':>8} {'worth':>8}")
        for n, v in sorted(table.items(), key=lambda kv_: -max(kv_[1]["ground_index"], kv_[1]["air_index"])):
            print(f"{n:<12} {v['cost']:>7.0f} {v['ground_index']:>10.2f} {v['air_index']:>8.2f} {v['worth']:>8.0f}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
