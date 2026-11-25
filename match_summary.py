"""match_summary.py -- one screen per saved match result (bot_testing.py --save-result).

    python match_summary.py result.json [more.json ...]

Per match: winner and how it was decided, the frame each commander died (a real kill, or the end-of-match
self-destruct), END_SCORE of both sides, and per team at fixed checkpoints: army value, metal income, and what
it has LOST to the enemy (all / eco: the tracker's `combat` rows lost_enemy_*, i.e. losses the enemy caused --
so team 1's lost_eco is the eco team 0 destroyed).  The last block is the user's preferred judgement (knowledge/game_mechanics.md 10): enemy eco destroyed, metal wasted, stall.
"""
import json
import re
import sys

CHECKS = (9000, 14400, 18000, 27000, 36000, 54000)


def at(rows, team, frame, key):
    best = None
    for r in rows:
        if r.get("team") == team and r.get("frame", 0) <= frame and key in r:
            if best is None or r["frame"] > best["frame"]:
                best = r
    return best[key] if best and best["frame"] >= frame - 900 else None


def fmt(v, w=8):
    if v is None:
        return f"{'-':>{w}}"
    if isinstance(v, float) and v < 100:
        return f"{v:>{w}.1f}"
    return f"{v:>{w},.0f}"


LUAERR_RE = re.compile(r"\[LUAERR\] (\d+:\d+) (\S+) \(#(\d+)\): (.*)")
FSM_OK_RE = re.compile(r"\[FSM\] machine '([^']+)' loaded")
FSM_BAD_RE = re.compile(r"\[FSM\] (?:machine '([^']+)' (?:rejected|did not load)|ERROR )")


def health(r, names):
    """Did both bots play the whole game as configured?  Flags a widget the engine removed / a Lua out-of-memory
    (result["lua_failure"]), subsystem errors the runtimes contained ([LUAERR] rows: that subsystem skipped those
    ticks), and a state machine that did not load (the bot then plays its fallback stance options, a different bot)."""
    lf = r.get("lua_failure")
    if lf:
        print(f"   ** LUA FAILURE at frame {lf.get('frame')} ({(lf.get('frame') or 0) / 1800:.1f} min): {lf.get('what')}"
              f" -- that side played on without it; do not count this game **")
    echo = r.get("bot_echo") or {}
    for t in (0, 1):
        rows = echo.get(str(t)) or echo.get(t) or []
        errs = {}                                   # tag -> [first clock, first message, highest count]
        for line in rows:
            m = LUAERR_RE.search(line)
            if m:
                e = errs.setdefault(m.group(2), [m.group(1), m.group(4), 0])
                e[2] = max(e[2], int(m.group(3)))
        if errs:
            print(f"   ** {names[t]} (team {t}): {len(errs)} subsystem(s) raised Lua errors (contained) **")
            for tag, (clock, msg, n) in sorted(errs.items(), key=lambda kv: kv[1][0]):
                print(f"      {tag}: {n}x, first at {clock}: {msg[:160]}")
        ok = [m.group(1) for m in map(FSM_OK_RE.search, rows) if m]
        bad = [line for line in rows if FSM_BAD_RE.search(line)]
        if bad:
            print(f"   ** {names[t]} (team {t}): state machine NOT loaded -- playing the fallback stance options **")
            for line in bad[:3]:
                print(f"      {line[:200]}")
        elif ok:
            print(f"   {names[t]} (team {t}): machine '{ok[0]}' loaded")
    if not lf and r.get("lua_errors"):
        # the engine's own error lines (BAR's stock gui_pip / CreateShader failures are normal in headless runs)
        ours = [e for e in r["lua_errors"] if "gui_pip" not in e and "CreateShader" not in e]
        if ours:
            print(f"   {len(ours)} other Lua error line(s) in the logs; first: {ours[0].splitlines()[0][:160]}")


def summary(path):
    r = json.load(open(path, encoding="utf-8"))
    tl = r.get("tracker_timeline") or []
    names = {0: r.get("bot0_name", "?"), 1: r.get("bot1_name", "?")}
    last = max((x["frame"] for x in tl), default=0)
    print(f"== {path}")
    ds = r.get("draw_score") or {}
    print(f"   winner: team {r.get('winner')} ({names.get(r.get('winner'), '-')}) by {r.get('winner_method')}"
          f"  | end_reason={r.get('end_reason')} last tracker frame={last} ({last / 1800:.1f} min)"
          f"  | wall {r.get('duration_secs', 0):.0f}s")
    if r.get("desync"):
        print(f"   ** DESYNC: {r['desync']['player']} out of sync from frame {r['desync']['frame']}"
              f" ({r['desync']['frame'] / 1800:.1f} min) -- later numbers come from diverged games **")
    health(r, names)
    if ds:
        print(f"   END_SCORE {names[0]}={ds.get('score0', 0):,.0f}  {names[1]}={ds.get('score1', 0):,.0f}"
              f"  (army {ds.get('mv0', 0):,.0f} / {ds.get('mv1', 0):,.0f}, income {ds.get('metal_inc0', 0):.0f}"
              f" / {ds.get('metal_inc1', 0):.0f})")
    for x in tl:
        if x["kind"] == "event" and x.get("name") == "commander_lost":
            print(f"   commander of team {x['team']} ({names[x['team']]}) died at frame {x['frame']}"
                  f" ({x['frame'] / 1800:.1f} min), killer={x.get('killer')}")
    eco = [x for x in tl if x["kind"] == "eco"]
    army = [x for x in tl if x["kind"] == "army"]
    combat = [x for x in tl if x["kind"] == "combat"]
    print(f"   {'frame':>7} {'min':>5} | " + " | ".join(
        f"{names[t][:12]:>12}: {'army':>8} {'m/s':>6} {'lost_mv':>8} {'lost_eco':>8}" for t in (0, 1)))
    for f in CHECKS:
        if f > last + 900:
            break
        parts = []
        for t in (0, 1):
            parts.append(f"{'':>12}  {fmt(at(army, t, f, 'mv'))} {fmt(at(eco, t, f, 'metal_inc'), 6)}"
                         f" {fmt(at(combat, t, f, 'lost_enemy_mv'))} {fmt(at(combat, t, f, 'lost_enemy_eco_mv'))}")
        print(f"   {f:>7} {f / 1800:>5.1f} | " + " | ".join(parts))
    for t in (0, 1):
        e = [x for x in eco if x["team"] == t]
        if e:
            x = e[-1]
            print(f"   {names[t]}: metal wasted (excess) {x.get('metal_excess', 0):,.0f}, "
                  f"stall_m {x.get('stall_m', '-')}, stall_e {x.get('stall_e', '-')}, float_m {x.get('float_m', '-')}")
    try:                                    # eco payback / BP:eco from the [LED] spend rows (knowledge/tracking_log.md #1)
        import ledger_report as LR
        for t in (0, 1):
            al = LR.alloc_windows(LR.parse_lines((r.get("bot_echo") or {}).get(str(t)) or [])["spend"])
            if al:
                print(f"   {names[t]}: eco payback {LR.alloc_text(al)}")
    except Exception as ex:
        print(f"   (eco payback: {ex!r})")
    try:                                    # tempo: how early / how far forward a side plays (tempo.py, knowledge/tracking_log.md #5)
        import tempo as TP
        for t in (0, 1):
            print("   " + TP.text(r, t, names[t]))
    except Exception as ex:
        print(f"   (tempo: {ex!r})")


if __name__ == "__main__":
    for p in sys.argv[1:]:
        summary(p)
