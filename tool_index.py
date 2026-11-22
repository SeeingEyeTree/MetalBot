"""Tools index: read tools/*.lua + tools/tags.lua, check them, summarise the arena's tool fights, and write the data tool_editor.html reads.

    python tool_index.py            # write tool_editor/tool_index.js (+ .json); prints problems
    python tool_index.py --check    # problems only; exit code 1 if any
    python tool_index.py --report   # the tool-vs-tool matrix and every good_vs / bad_vs claim with its arena verdict

A tool = units + behaviours + notes (format: tools/README.md).  Arena fights come from
`python combat_arena.py run --set tools|counters` -> knowledge/combat/tool_results.jsonl.

Per fight, y = survival_a - survival_b, the measure combat_fit.py uses (survival = value left / value at start, hp-weighted for units,
statics and eco buildings included).  A claim's verdict over its fights (mean y, from the tool's side):
    confirmed      good_vs: mean y > +MARGIN     bad_vs: mean y < -MARGIN
    contradicted   the opposite sign past -MARGIN / +MARGIN
    unclear        anything else, or fewer than MIN_FIGHTS fights
"""
import argparse
import glob
import json
import os
import sys

import lupa.lua51 as L

import fsm_index as FI

ROOT = os.path.dirname(os.path.abspath(__file__))
TOOLS = os.path.join(ROOT, "tools")
RESULTS = os.path.join(ROOT, "knowledge", "combat", "tool_results.jsonl")
OUT = os.path.join(ROOT, "tool_editor")
TARGETS = ["commander", "labs", "eco", "reclaim", "army", "home"]
MARGIN = 0.15
MIN_FIGHTS = 4


def to_py(v):
    """fsm_index.to_py, but functions are dropped (tags carry a `when` function)."""
    t = L.lua_type(v)
    if t == "function":
        return None
    if t == "table":
        keys = list(v.keys())
        if keys and all(isinstance(k, int) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
            return [to_py(v[k]) for k in sorted(keys)]
        return {str(k): to_py(v[k]) for k in keys if L.lua_type(v[k]) != "function"}
    return v


def load_tags():
    p = os.path.join(TOOLS, "tags.lua")
    if not os.path.exists(p):
        return {}
    raw = FI.run_file(FI.lua(), p)
    out = {}
    for k in raw.keys():
        t = raw[k]
        out[str(k)] = {"desc": (t["desc"] or "") if L.lua_type(t) == "table" else "",
                       "when": L.lua_type(t) == "table" and L.lua_type(t["when"]) == "function",
                       "arena": to_py(t["arena"]) if L.lua_type(t) == "table" and t["arena"] is not None else None}
    return out


def ref_parse(r):
    s = r.get("ref") if isinstance(r, dict) else r
    if not isinstance(s, str):
        return None
    kind, _, name = s.partition(":")
    if not name:
        kind, name = "unit", s
    return {"kind": kind, "name": name, "note": (r.get("note") if isinstance(r, dict) else "") or ""}


def load_tools():
    out = []
    for p in sorted(glob.glob(os.path.join(TOOLS, "*.lua"))):
        base = os.path.splitext(os.path.basename(p))[0]
        if base == "tags":
            continue
        try:
            m = to_py(FI.run_file(FI.lua(), p))
        except Exception as e:  # noqa: BLE001
            out.append({"name": base, "file": base, "error": str(e)})
            continue
        if not isinstance(m, dict):
            out.append({"name": base, "file": base, "error": "does not return a table"})
            continue
        m["file"] = base
        m.setdefault("name", base)
        for k in ("targets", "pros", "cons", "good_vs", "bad_vs", "units"):
            if not isinstance(m.get(k), list):
                m[k] = [] if not m.get(k) else [m[k]]
        m["budget"] = m.get("budget") if isinstance(m.get("budget"), dict) else {}
        out.append(m)
    return out


def load_units():
    p = os.path.join(ROOT, "stance_editor", "units.json")
    if not os.path.exists(p):
        return {}
    with open(p, encoding="utf-8") as f:
        return {u["name"]: u for u in json.load(f)}


def check(tools, tags, units, behaviors):
    probs = []
    names = {t["name"] for t in tools}
    for t in tools:
        n = t["name"]
        if t.get("error"):
            probs.append(f"{t['file']}: {t['error']}")
            continue
        if t["name"] != t["file"]:
            probs.append(f"{t['file']}.lua: M.name is '{t['name']}' (the file name is what refs use)")
        if not t["units"]:
            probs.append(f"{n}: no units")
        tot = 0
        for u in t["units"]:
            if u.get("n") not in units:
                probs.append(f"{n}: unknown unit {u.get('n')}")
            elif not u["n"].startswith("cor"):
                probs.append(f"{n}: {u['n']} is not a Cortex unit (tools are Cortex only for now)")
            tot += u.get("share") or 0
            for b in u.get("behaviors") or []:
                if b not in behaviors:
                    probs.append(f"{n}: {u.get('n')} has unknown behaviour {b}")
        if t["units"] and tot <= 0:
            probs.append(f"{n}: shares sum to 0")
        b = t["budget"]
        if b.get("min") is not None and b.get("max") is not None and b["min"] > b["max"]:
            probs.append(f"{n}: budget min {b['min']} > max {b['max']}")
        for k in t["targets"]:
            if k not in TARGETS:
                probs.append(f"{n}: unknown target kind {k} (one of {', '.join(TARGETS)})")
        for side in ("good_vs", "bad_vs"):
            for r in t[side]:
                p = ref_parse(r)
                if not p:
                    probs.append(f"{n}: bad {side} entry {r}")
                elif p["kind"] == "tool" and p["name"] not in names:
                    probs.append(f"{n}: {side} names tool {p['name']}, which does not exist")
                elif p["kind"] == "tag" and p["name"] not in tags:
                    probs.append(f"{n}: {side} names tag {p['name']}, which is not in tools/tags.lua")
                elif p["kind"] == "unit" and p["name"] not in units:
                    probs.append(f"{n}: {side} names unit {p['name']}, which is not in units.json")
                elif p["kind"] not in ("tool", "tag", "unit"):
                    probs.append(f"{n}: {side} ref kind '{p['kind']}' (tool: / tag: / unit:)")
    return probs


# ---- arena results ----------------------------------------------------------------------------------------------------
def fight_y(r):
    """(y, traded) from the tool's (side a's) view, or None."""
    a, b = r.get("a") or {}, r.get("b") or {}
    va0 = a.get("cost0", 0) + a.get("static0", 0) + a.get("eco0", 0)
    vb0 = b.get("cost0", 0) + b.get("static0", 0) + b.get("eco0", 0)
    if va0 <= 0 or vb0 <= 0:
        return None
    va1 = a.get("hpcost1", 0) + a.get("static1", 0) + a.get("eco1", 0)
    vb1 = b.get("hpcost1", 0) + b.get("static1", 0) + b.get("eco1", 0)
    lost, killed = max(0.0, va0 - va1), max(0.0, vb0 - vb1)
    return va1 / va0 - vb1 / vb0, killed / max(1.0, lost)


def load_results(path=RESULTS):
    """{(tool, ref): {n, y, traded, secs, claims}} with ref "tool:x" / "unit:x" / "tag:x"; a tool-vs-tool fight counts for both."""
    agg = {}
    if not os.path.exists(path):
        return agg

    def add(key, y, tr, secs, claims):
        e = agg.setdefault(key, {"n": 0, "ys": [], "traded": [], "secs": [], "claims": {}})
        e["n"] += 1
        e["ys"].append(y)
        e["traded"].append(tr)
        e["secs"].append(secs)
        for k, v in (claims or {}).items():
            e["claims"][k] = e["claims"].get(k, 0) + v

    with open(path, encoding="utf-8") as f:
        for line in f:
            try:
                r = json.loads(line)
            except json.JSONDecodeError:
                continue
            ta = r.get("tool_a")
            if not ta or r.get("kind") in ("skip", "dirty"):
                continue
            yt = fight_y(r)
            if not yt:
                continue
            y, tr = yt
            ref = r.get("ref") or ""
            add((ta, ref), y, tr, r.get("secs", 0), (r.get("a") or {}).get("beh_claims"))
            if ref.startswith("tool:") and ref[5:] != ta:
                add((ref[5:], "tool:" + ta), -y, 1 / max(1e-3, tr), r.get("secs", 0), (r.get("b") or {}).get("beh_claims"))
    out = {}
    for k, e in agg.items():
        ys = sorted(e["ys"])
        out[k] = {"n": e["n"], "y": round(sum(ys) / len(ys), 3), "y_med": round(ys[len(ys) // 2], 3),
                  "traded": round(sorted(e["traded"])[len(e["traded"]) // 2], 2),
                  "secs": round(sum(e["secs"]) / len(e["secs"]), 1), "claims": e["claims"]}
    return out


def noise_level(path=RESULTS):
    """(mean |y|, fights) over mirror fights (a tool against itself, not a stalemate): how far y swings with nothing to tell apart."""
    ys = []
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            for line in f:
                try:
                    r = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if r.get("tool_a") and r.get("tool_a") == r.get("tool_b") and r.get("reason") != "stalemate":
                    yt = fight_y(r)
                    if yt:
                        ys.append(abs(yt[0]))
    return (sum(ys) / len(ys), len(ys)) if ys else None


def verdict(side, m):
    if not m or m["n"] < MIN_FIGHTS:
        return "unclear"
    y = m["y"]
    good = y > MARGIN
    bad = y < -MARGIN
    if side == "good_vs":
        return "confirmed" if good else "contradicted" if bad else "unclear"
    return "confirmed" if bad else "contradicted" if good else "unclear"


def build(write=True):
    tags, units, beh = load_tags(), load_units(), FI.behavior_catalog()
    tools = load_tools()
    probs = check(tools, tags, units, beh)
    res = load_results()
    measured = {f"{t}|{r}": v for (t, r), v in res.items()}
    for t in tools:
        for side in ("good_vs", "bad_vs"):
            for r in t.get(side) or []:
                p = ref_parse(r)
                if p:
                    m = res.get((t["name"], f"{p['kind']}:{p['name']}"))
                    r["verdict"] = verdict(side, m)
    nz = noise_level()
    idx = {"tools": tools, "tags": tags, "behaviors": beh, "targets": TARGETS, "measured": measured,
           "margin": MARGIN, "min_fights": MIN_FIGHTS, "noise": {"y_abs": round(nz[0], 3), "n": nz[1]} if nz else None}
    if write:
        os.makedirs(OUT, exist_ok=True)
        with open(os.path.join(OUT, "tool_index.json"), "w", encoding="utf-8") as f:
            json.dump(idx, f, indent=1)
        with open(os.path.join(OUT, "tool_index.js"), "w", encoding="utf-8") as f:
            f.write("window.TOOL_INDEX = " + json.dumps(idx) + ";\n")     # a <script> works from file://, fetch() does not
    return idx, probs, res


def report(idx, res):
    names = [t["name"] for t in idx["tools"] if not t.get("error")]
    if not res:
        print(f"no tool fights in {RESULTS} yet (python combat_arena.py run --set tools)")
    w = max([len(n) for n in names] + [8])
    print("\nTool vs tool: mean y (row tool's survival - column tool's), fights in brackets")
    print(" " * (w + 2) + "".join(f"{n[:10]:>13}" for n in names))
    for a in names:
        cells = []
        for b in names:
            m = res.get((a, "tool:" + b))
            cells.append(f"{m['y']:+.2f} ({m['n']:>2})" if m else "         -")
        print(f"{a:<{w}}  " + "".join(f"{c:>13}" for c in cells))
    noise = noise_level()
    if noise:
        print(f"\nNoise: mirror fights (a tool against itself) give mean |y| {noise[0]:.2f} over {noise[1]} fights -- "
              f"a pair's y inside that band says little")
    print("\nClaims")
    for t in idx["tools"]:
        if t.get("error"):
            continue
        for side in ("good_vs", "bad_vs"):
            for r in t.get(side) or []:
                p = ref_parse(r)
                if not p:
                    continue
                key = f"{p['kind']}:{p['name']}"
                m = res.get((t["name"], key))
                num = f"y {m['y']:+.2f} traded x{m['traded']:.2f} n={m['n']}" if m else "no fights"
                print(f"  {t['name']:<{w}} {side:<7} {key:<24} {r.get('verdict', 'unclear'):<13} {num}")
    claims = {}
    for (t, _), m in res.items():
        for k, v in m["claims"].items():
            claims.setdefault(t, {}).setdefault(k, 0)
            claims[t][k] += v
    if claims:
        print("\nBehaviour claims in the arena (units a behaviour took over, summed over fights; 0 = it never acted)")
        for t in idx["tools"]:
            used = {b for u in t.get("units") or [] for b in (u.get("behaviors") or [])}
            if used:
                c = claims.get(t["name"], {})
                print(f"  {t['name']:<{w}} " + ", ".join(f"{b} {c.get(b, 0)}" for b in sorted(used)))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--report", action="store_true")
    a = ap.parse_args()
    idx, probs, res = build(write=not a.check)
    for p in probs:
        print("  PROBLEM:", p)
    if a.check:
        print(f"{len(idx['tools'])} tools, {len(idx['tags'])} tags: {len(probs)} problem(s)")
        return 1 if probs else 0
    print(f"wrote {os.path.join(OUT, 'tool_index.js')}: {len(idx['tools'])} tools, {len(idx['tags'])} tags, "
          f"{len(idx['measured'])} measured pairs, {len(probs)} problem(s)")
    if a.report:
        report(idx, res)
    return 0


if __name__ == "__main__":
    sys.exit(main())
