"""Combat arena: measure unit / army strength by letting units fight in the real engine.

One single-client game (single_client.py: one spring-headless, cheat + godmode) runs many fights at once.  The map is
split into square cells (CELL elmos, GAP elmos apart -- wider than any T1-T3 weapon reaches); each cell runs one
scenario after another: spawn both sides with /give, fight, log, remove everything (units AND wrecks), next.

The referee (combat_arena/referee.lua) is NOT a bot: it is loaded unshimmed, so it has the spectator host's full
view and (godmode) orders every team's units.  Both teams' "bot" is combat_arena/bot/noop.lua.  The game never ends
by itself (METALBOT_DEATHMODE=neverend); the commanders start in the gap between the cells and the referee destroys
them on frame 10.  The referee quits the game when every scenario has run.

    python combat_arena.py run --set duels --budgets 5000,10000,15000 --parallel 3
    python combat_arena.py run --set smoke                     # 4 cells, a few rounds: checks the arena itself
    python combat_arena.py list --set duels                    # print the scenarios without running them

Results: one JSON object per fight appended to knowledge/combat/arena_results.jsonl (combat_fit.py reads it), plus
the per-unit stats rows ([ARD]) in knowledge/combat/unit_stats.json.  Row formats: the header of referee.lua.
"""
import argparse
import itertools
import json
import os
import random
import re
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))

import bot_testing as bt      # noqa: E402
import single_client as sc    # noqa: E402

# ---- settings (one place; every one is also a command-line option) ------------------------------------------------
CELL = 5000            # cell side, elmos
GAP = 2000             # gap between cells (> Vanguard's 1450 range: no fire crosses between cells)
BUDGETS = [5000, 10000, 15000]   # duel budgets, metal-equivalent (metal + energy / 70) per side
LEVELS = [1, 2]        # 1 = plain FIGHT, 2 = the bot's behaviours (range_kite / demon_press) + focus fire
FIGHT_S = 180          # a fight ends after this many game-seconds if neither side is beaten
MAX_UNITS = 2600       # the referee starts a round only while the game's unit count stays under this (cap 3000)
MAP_SIZE = 12288       # Full Metal Plate

BOT = ROOT / "combat_arena" / "bot"
REFEREE = ROOT / "combat_arena" / "referee.lua"
OUT_DIR = ROOT / "knowledge" / "combat"
RESULTS = OUT_DIR / "arena_results.jsonl"

# Cortex mobile armed land + air units for duels (no ships, hovers, suicide bots, scavenger / T4 units).
UNITS = {
    "t1": ["corak", "corstorm", "corthud", "corcrash", "corgator", "corraid", "corlevlr", "corwolv", "cormist",
           "corgarp", "corfav"],
    "t2": ["corcan", "corhrk", "cormort", "corpyro", "correap", "corgol", "corban", "cormart", "corsent", "coraak",
           "corsumo", "cortermite", "cortrem", "corvroc", "corftiger", "corgatreap"],
    "t3": ["cordemon", "corkarg", "corshiva", "corcat", "corsok"],
    "air": ["corshad", "corveng", "corbw", "corape", "corhurc", "corvamp", "corcrwh"],
}
# Static defences for the position scenarios, and eco for the eco-defence scenarios.
STATICS = ["corllt", "corhllt", "corhlt", "corvipe", "corpun", "corrl", "cormadsam", "corerad"]
ECO = {"cormex": 6, "corwin": 12, "corvp": 1, "cornanotc": 4}


def cells(cell=CELL, gap=GAP, size=MAP_SIZE):
    """[(x0, z0, x1, z1)] of every cell that fits on the map, centred."""
    n = max(1, int((size + gap) // (cell + gap)))
    span = n * cell + (n - 1) * gap
    o = (size - span) / 2
    return [(o + i * (cell + gap), o + j * (cell + gap), o + i * (cell + gap) + cell, o + j * (cell + gap) + cell)
            for j in range(n) for i in range(n)]


def gap_centre(cell=CELL, gap=GAP, size=MAP_SIZE):
    """A point in the gap between cells (the commanders' start)."""
    cs = cells(cell, gap, size)
    if len(cs) == 1:
        return 100, 100
    return (cs[0][2] + cs[1][0]) / 2, (cs[0][2] + cs[1][0]) / 2


_COST = None


def cost(name):
    """metal + energy / 70 from the engine-dumped defs (ecosim/unitdefs.lua), else knowledge/unit_catalog.json; 1e9 = no such
    unit in this game version (the referee logs the engine's own value in [ARD])."""
    global _COST
    if _COST is None:
        _COST = {}
        cat = json.loads((ROOT / "knowledge" / "unit_catalog.json").read_text(encoding="utf-8"))
        defs = (ROOT / "ecosim" / "unitdefs.lua").read_text(encoding="utf-8", errors="replace")
        have = set()
        for line in defs.splitlines():
            n = re.search(r'[{,]name="([^"]+)"', line)
            m, e = re.search(r'[{,]metalCost=([\d.]+)', line), re.search(r'[{,]energyCost=([\d.]+)', line)
            if n and m and e:
                _COST[n.group(1)] = float(m.group(1)) + float(e.group(1)) / 70
                have.add(n.group(1))
        for u in cat:
            if u["name"] not in _COST and not u["name"].startswith("cor"):   # Cortex defs are all in unitdefs.lua
                _COST[u["name"]] = u["metal"] + u["energy"] / 70
    return _COST.get(name, 1e9)


def check_names():
    """Drop names this game version does not have (printed)."""
    for tier, names in UNITS.items():
        bad = [n for n in names if cost(n) >= 1e8]
        if bad:
            print(f"  not in this game version, skipped: {', '.join(bad)}")
            UNITS[tier] = [n for n in names if n not in bad]
    for n in [n for n in STATICS if cost(n) >= 1e8]:
        print(f"  not in this game version, skipped: {n}")
        STATICS.remove(n)


def pick(rng, pool, k, share):
    """k distinct names from pool that each cost at most `share` (fewer if not enough do)."""
    ok = [u for u in pool if cost(u) <= share]
    return rng.sample(ok, min(k, len(ok)))


# ---- scenarios ---------------------------------------------------------------------------------------------------
def scenarios(kind, budgets, levels, seed=1, sample=None, units=None):
    """Scenario dicts.  side = {"units": {name: count} or {"budget": n, "of": [names]}, "statics": ..., "eco": ...}."""
    check_names()
    rng = random.Random(seed)
    pool = units or [u for tier in ("t1", "t2", "t3", "air") for u in UNITS[tier]]
    out = []

    def add(sc_, lv):
        sc_ = dict(sc_, level=lv, west=rng.random() < 0.5)
        out.append(sc_)

    if kind == "smoke":
        for lv in levels:
            for i, (a, b) in enumerate([("corthud", "corak"), ("corgator", "corraid"), ("cormist", "corstorm"),
                                        ("corlevlr", "corwolv")] * 3):
                add({"kind": "duel", "a": {"budget": 3000, "of": [a]}, "b": {"budget": 3000, "of": [b]}}, lv)
    if kind in ("duels", "all"):
        pairs = list(itertools.combinations_with_replacement(pool, 2))
        if sample:
            pairs = rng.sample(pairs, min(sample, len(pairs)))
        for (a, b), bud, lv in itertools.product(pairs, budgets, levels):
            if cost(a) <= bud and cost(b) <= bud:
                add({"kind": "duel", "a": {"budget": bud, "of": [a]}, "b": {"budget": bud, "of": [b]}}, lv)
    if kind in ("mixed", "all"):
        for i in range(sample or 200):
            bud = rng.choice(budgets)
            ratio = rng.choice([1.0, 1.0, 0.8, 0.65, 0.5])
            sides = []
            for s_ in range(2):
                b_ = bud * (ratio if s_ == 1 else 1.0)
                k = rng.randint(1, 4)
                sides.append({"budget": b_, "of": pick(rng, pool, k, b_ / k)})
            if all(sd["of"] for sd in sides):
                for lv in levels:
                    add({"kind": "mixed", "a": sides[0], "b": sides[1]}, lv)
    if kind in ("eco", "all"):
        ground = [u for u in pool if u not in UNITS["air"]]
        for i in range(sample or 60):
            bud = rng.choice(budgets)
            k = rng.randint(1, 3)
            att = {"budget": bud, "of": pick(rng, pool, k, bud / k)}
            db = bud * rng.choice([0.0, 0.25, 0.5, 1.0])
            k = rng.randint(1, 2)
            dfn = {"budget": db, "of": pick(rng, ground, k, db / k) if db > 0 else [], "eco": ECO}
            for lv in levels:
                add({"kind": "eco", "a": att, "b": dfn, "fight_s": FIGHT_S * 1.5}, lv)
    if kind in ("static", "all"):
        for i in range(sample or 60):
            bud = rng.choice(budgets)
            k = rng.randint(1, 3)
            att = {"budget": bud, "of": pick(rng, pool, k, bud / k)}
            sb = bud * rng.choice([0.25, 0.5, 1.0])
            k = rng.randint(1, 3)
            dfn = {"budget": 0, "of": [], "statics": {"budget": sb, "of": pick(rng, STATICS, k, sb / k)}}
            for lv in levels:
                add({"kind": "static", "a": att, "b": dfn, "fight_s": FIGHT_S * 1.5}, lv)
    if kind in ("tools", "counters"):
        out += tool_scenarios(kind, budgets, levels, sample=sample, rng=rng)
    for i, s in enumerate(out):
        s["id"] = f"{kind}-{seed}-{i}"
    return out


# ---- tools (tools/*.lua, tool_index.py): tool vs tool, and each tool vs its own good_vs / bad_vs refs ---------------
TOOL_BUDGETS = [2000, 6000, 12000]   # default --budgets for --set tools / counters
TOOL_LEVELS = [3]                    # 3 = each unit runs its tool's behaviours (+ focus fire); --levels 1,3 adds plain FIGHT
TOOL_RESULTS = OUT_DIR / "tool_results.jsonl"
TOOL_FILTER = None                   # --tools a,b: only these tools (as side a; a tool ref still fights any tool)
TOOL_REPEAT = 1                      # --repeat n: every tool scenario n times (x 2 sides)


def tool_side(t, budget):
    """A tool as an arena side: budget split by the tool's shares, with each unit's behaviours."""
    shares, beh = {}, {}
    for u in t["units"]:
        n = u.get("n")
        if not n or (u.get("share") or 0) <= 0:
            continue
        shares[n] = shares.get(n, 0) + u["share"]
        if u.get("behaviors"):
            beh[n] = {"behaviors": list(u["behaviors"]), "cfg": u.get("cfg") or {}}
    return {"budget": budget, "shares": shares, "beh": beh, "tool": t["name"]}


def fit_budgets(budgets, ranges):
    """The budgets inside every (min, max) range; else the middle of the overlap; else the largest minimum."""
    lo = max(r[0] for r in ranges)
    hi = min(r[1] for r in ranges)
    ok = [b for b in budgets if lo <= b <= hi]
    if ok:
        return ok
    return [(lo + hi) / 2] if lo <= hi else [lo]


def tool_range(t):
    b = t.get("budget") or {}
    return (float(b.get("min") or 0), float(b.get("max") or 1e9))


def tag_side(tag, budget):
    """A tags.lua `arena` set-up as side b -> (scenario kind, side) or None."""
    ar = tag.get("arena")
    if not ar:
        return None
    total = budget * float(ar.get("ratio", 1.0))
    layout = ar.get("layout", "duel")
    units, statics = ar.get("units") or {}, ar.get("statics") or {}
    sr = float(ar.get("static_ratio", 1.0 if not units else 0.5)) if statics else 0.0
    side = {"budget": total * (1 - sr) if units else 0, "shares": units} if units else {"budget": 0, "of": []}
    if statics:
        side["statics"] = {"budget": total * sr, "shares": statics}
    if layout == "eco":
        side["eco"] = ECO
    kind = {"eco": "eco", "static": "static"}.get(layout, "duel")
    return kind, side


def tool_scenarios(kind, budgets, levels, sample=None, rng=None):
    import tool_index as TI     # noqa: E402  (lupa; only needed for the tool sets)
    tools = [t for t in TI.load_tools() if not t.get("error") and t.get("units")]
    by = {t["name"]: t for t in tools}
    tags = TI.load_tags()
    units = TI.load_units()
    mine = [t for t in tools if not TOOL_FILTER or t["name"] in TOOL_FILTER]
    out = []

    def add(sc_, lv):
        for west in [True, False] * TOOL_REPEAT:   # both ways round: cancels any side bias of the map / spawn order
            out.append(dict(sc_, level=lv, west=west, fight_s=FIGHT_S * (1.5 if sc_["kind"] in ("eco", "static") else 1)))

    if kind == "tools":
        pairs = [(a, b) for i, a in enumerate(tools) for b in tools[i:]
                 if not TOOL_FILTER or a["name"] in TOOL_FILTER or b["name"] in TOOL_FILTER]
        if sample and rng:
            pairs = rng.sample(pairs, min(sample, len(pairs)))
        for a, b in pairs:
            for bud, lv in itertools.product(fit_budgets(budgets, [tool_range(a), tool_range(b)]), levels):
                add({"kind": "duel", "set": "tools", "tool_a": a["name"], "tool_b": b["name"], "ref": "tool:" + b["name"],
                     "a": tool_side(a, bud), "b": tool_side(b, bud)}, lv)
    if kind == "counters":
        for t in mine:
            for side in ("good_vs", "bad_vs"):
                for r in t.get(side) or []:
                    p = TI.ref_parse(r)
                    if not p:
                        continue
                    ref = f"{p['kind']}:{p['name']}"
                    base = {"set": "counters", "tool_a": t["name"], "ref": ref, "claim": side}
                    if p["kind"] == "tool":
                        o = by.get(p["name"])
                        if not o:
                            print(f"  skip {t['name']} {side} {ref}: no such tool")
                            continue
                        for bud, lv in itertools.product(fit_budgets(budgets, [tool_range(t), tool_range(o)]), levels):
                            add(dict(base, kind="duel", tool_b=o["name"], a=tool_side(t, bud), b=tool_side(o, bud)), lv)
                    elif p["kind"] == "tag":
                        tg = tags.get(p["name"])
                        for bud, lv in itertools.product(fit_budgets(budgets, [tool_range(t)]), levels):
                            ks = tag_side(tg or {}, bud)
                            if not ks:
                                print(f"  skip {t['name']} {side} {ref}: the tag has no `arena` set-up in tools/tags.lua")
                                break
                            add(dict(base, kind=ks[0], a=tool_side(t, bud), b=ks[1]), lv)
                    elif p["kind"] == "unit":
                        u = units.get(p["name"])
                        if not u or cost(p["name"]) >= 1e8:
                            print(f"  skip {t['name']} {side} {ref}: unit not in this game version")
                            continue
                        for bud, lv in itertools.product(fit_budgets(budgets, [tool_range(t)]), levels):
                            if u.get("mobile", True):
                                add(dict(base, kind="duel", a=tool_side(t, bud), b={"budget": bud, "of": [p["name"]]}), lv)
                            else:
                                add(dict(base, kind="static", a=tool_side(t, bud),
                                         b={"budget": 0, "of": [], "statics": {"budget": bud, "of": [p["name"]]}}), lv)
    return out


def lua(v, ind=""):
    """A Python value as a Lua literal."""
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return json.dumps(v)
    if isinstance(v, dict):
        return "{" + ", ".join(f"[{json.dumps(k)}] = {lua(x)}" for k, x in v.items()) + "}"
    if isinstance(v, (list, tuple)):
        return "{" + ", ".join(lua(x) for x in v) + "}"
    if v is None:
        return "nil"
    raise TypeError(v)


def referee_source(scen, cell, gap, fight_s, max_units):
    src = REFEREE.read_text(encoding="utf-8")
    cfg = {"cells": [list(c) for c in cells(cell, gap)], "fight_s": fight_s, "max_units": max_units,
           "power": list(gap_centre(cell, gap)),
           "scenarios": scen}
    return src.replace("--[[__ARENA_CONFIG__]]", "local ARENA = " + lua(cfg))


# ---- running -----------------------------------------------------------------------------------------------------
_setup_lock = threading.Lock()


def run_arena(referee_src, duration, max_speed=100, verbose=True, write_dirs=None):
    """One game with `referee_src` injected (unshimmed).  Returns the engine log text."""
    os.environ["METALBOT_DEATHMODE"] = "neverend"
    gx, gz = gap_centre()
    os.environ["METALBOT_STARTPOS"] = f"{gx:.0f},{gz - 400:.0f};{gx:.0f},{gz + 400:.0f}"
    holder = {}
    orig = sc.setup

    def patched(write_dir, *a, **k):
        active = orig(write_dir, *a, **k)
        wd = write_dir / "LuaUI" / "Widgets"
        (wd / "combat_arena_referee.lua").write_text(referee_src, encoding="utf-8")
        active = active + ["Combat Arena"]
        sc.write_byar_config(write_dir / "LuaUI" / "Config", active,
                             [n for n in sc.ui_widget_names() if n not in active])
        holder["dir"] = write_dir
        return active

    # setup() is patched module-wide: hold the lock only while this game writes its files
    with _setup_lock:
        sc.setup = patched
        try:
            # run_match_single calls setup early, then runs the engine; release the patch once the files exist
            t = threading.Thread(target=lambda: holder.setdefault(
                "res", sc.run_match_single(BOT, BOT, duration=duration, map_name=bt.MAP_NAME, save_replay=False,
                                           verbose=verbose, end_frame=10 ** 8, eco_weight=60,
                                           max_speed=max_speed, target_lag=60)))
            t.start()
            while "dir" not in holder and t.is_alive():
                time.sleep(0.2)
        finally:
            sc.setup = orig
    t.join()
    if write_dirs is not None and "dir" in holder:
        write_dirs.append(holder["dir"])
    log = holder.get("dir") and holder["dir"] / "infolog.txt"
    return log.read_text(encoding="utf-8", errors="replace") if log and log.exists() else ""


ROW_RE = re.compile(r"\[ARENA\] (\{.*\})\s*$")
ARD_RE = re.compile(r"\[ARD\] (\{.*\})\s*$")


def parse(text):
    fights, stats, other = [], {}, []
    for line in text.splitlines():
        m = ROW_RE.search(line)
        if m:
            try:
                fights.append(json.loads(m.group(1)))
            except json.JSONDecodeError:
                other.append("bad row: " + line[:200])
            continue
        m = ARD_RE.search(line)
        if m:
            try:
                d = json.loads(m.group(1))
                stats[d["name"]] = d
            except json.JSONDecodeError:
                pass
            continue
        if "[ARS]" in line or "[BH]" in line or ("Combat Arena" in line and ("rror" in line or "Removed" in line)):
            other.append(line.strip())
    return fights, stats, other


def est_seconds(scen, fight_s):
    """Wall-clock backstop for a batch: each cell runs len/cells fights of up to fight_s + ~60 s clearing, at >= 2x."""
    per_cell = len(scen) / max(1, len(cells())) + 1
    return int(per_cell * (fight_s + 75) / 2 + 300)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", choices=["run", "list", "spike"])
    ap.add_argument("--set", default="smoke", help="smoke | duels | mixed | eco | static | all | tools | counters")
    ap.add_argument("--budgets", default=None, help=f"default {BUDGETS} ({TOOL_BUDGETS} for tools / counters)")
    ap.add_argument("--levels", default=None, help=f"default {LEVELS} ({TOOL_LEVELS} for tools / counters: 3 = the tools' behaviours)")
    ap.add_argument("--repeat", type=int, default=1, help="tools / counters: run every scenario this many times (x 2 sides)")
    ap.add_argument("--tools", default="", help="tools / counters: comma list of tool names to test (default every tool in tools/)")
    ap.add_argument("--units", default="", help="comma list of unit names or tiers (t1,t2,t3,air); default all")
    ap.add_argument("--sample", type=int, default=None, help="random subset size (duel pairs / mixed / eco / static)")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--cell", type=int, default=CELL)
    ap.add_argument("--gap", type=int, default=GAP)
    ap.add_argument("--fight-s", type=int, default=FIGHT_S)
    ap.add_argument("--max-units", type=int, default=MAX_UNITS)
    ap.add_argument("--batch", type=int, default=160, help="scenarios per engine game")
    ap.add_argument("--parallel", type=int, default=1, help="engine games at once (one core + ~4 GB each)")
    ap.add_argument("--max-speed", type=float, default=100)
    ap.add_argument("--out", default=None, help=f"default {RESULTS} ({TOOL_RESULTS} for tools / counters)")
    ap.add_argument("--referee", default=None, help="spike: a referee .lua to run as is")
    a = ap.parse_args()

    if a.cmd == "spike":
        text = run_arena(Path(a.referee).read_text(encoding="utf-8"), duration=900, max_speed=a.max_speed)
        for line in text.splitlines():
            if "[ARS]" in line or "rror" in line and "Combat Arena" in line:
                print(line)
        return 0

    toolset = a.set in ("tools", "counters")
    a.budgets = a.budgets or ",".join(map(str, TOOL_BUDGETS if toolset else BUDGETS))
    a.levels = a.levels or ",".join(map(str, TOOL_LEVELS if toolset else LEVELS))
    a.out = a.out or str(TOOL_RESULTS if toolset else RESULTS)
    global TOOL_REPEAT
    TOOL_REPEAT = max(1, a.repeat)
    if a.tools:
        global TOOL_FILTER
        TOOL_FILTER = set(a.tools.split(","))
    units = None
    if a.units:
        units = []
        for t in a.units.split(","):
            units += UNITS.get(t, [t])
    scen = scenarios(a.set, [float(b) for b in a.budgets.split(",")], [int(x) for x in a.levels.split(",")],
                     a.seed, a.sample, units)
    if a.cmd == "list":
        for s in scen:
            print(json.dumps(s))
        print(f"{len(scen)} scenarios, {len(cells(a.cell, a.gap))} cells")
        return 0

    batches = [scen[i:i + a.batch] for i in range(0, len(scen), a.batch)]
    out = Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    lock = threading.Lock()
    done = {"fights": 0, "dirty": 0}
    stats_all = {}

    def work(bi, batch):
        src = referee_source(batch, a.cell, a.gap, a.fight_s, a.max_units)
        text = run_arena(src, duration=est_seconds(batch, a.fight_s), max_speed=a.max_speed,
                         verbose=(a.parallel == 1))
        fights, stats, other = parse(text)
        with lock:
            stats_all.update(stats)
            with open(out, "a", encoding="utf-8") as fh:
                for f in fights:
                    f["batch_seed"] = a.seed
                    fh.write(json.dumps(f) + "\n")
            done["fights"] += sum(1 for f in fights if f.get("kind") != "dirty")
            done["dirty"] += sum(1 for f in fights if f.get("kind") == "dirty")
            print(f"batch {bi + 1}/{len(batches)}: {len(fights)} rows of {len(batch)} scenarios")
            for line in other[-15:]:
                print("   ", line[:220])

    pending = list(enumerate(batches))
    threads = []
    while pending or threads:
        threads = [t for t in threads if t.is_alive()]
        while pending and len(threads) < a.parallel:
            bi, b = pending.pop(0)
            t = threading.Thread(target=work, args=(bi, b))
            t.start()
            threads.append(t)
            time.sleep(5)
        time.sleep(1)
    if stats_all:
        OUT_DIR.mkdir(parents=True, exist_ok=True)
        sp = OUT_DIR / "unit_stats.json"
        old = json.loads(sp.read_text()) if sp.exists() else {}
        old.update(stats_all)
        sp.write_text(json.dumps(old, indent=1, sort_keys=True))
    print(f"{done['fights']} fights written to {out} ({done['dirty']} dirty-cell rows)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
