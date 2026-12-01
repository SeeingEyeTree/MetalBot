"""speed_bench.py -- what the unit controller costs in real BAR (Lua 5.1), on a fixed game.

    python speed_bench.py run <demo.sdfz> --out runs_speed/<tag> [--bot candidates/CORE_v5] [--bot-team 1] [--end 34200]
    python speed_bench.py report runs_speed/<tag> [runs_speed/<other> ...]

`run` plays a replay with the repo's CURRENT code (bar_framework, stances, machines, tools, blueprints/general + the bot's three
controllers, copied into a snapshot folder) and the unit_runtime profiler on (the metalbot_luaprof.flag file), through
replay_logs.py: the bot's orders are no-ops, the units follow the recorded game, so every run does the same game and only our
Lua changes.  `report` prints the [UPROF] rows per game-minute: unit controller seconds per game-minute (and ms per sim frame),
the biggest subsystems, MB allocated per minute, and frames over 16 / 33 / 50 ms; several folders side by side.

The benchmark game (2026-11-25, Full Metal Plate, ~3,400 units, bot = team 1):
  C:\\Users\\malco\\AppData\\Local\\Programs\\Beyond-All-Reason\\data\\demos\\2026-11-25_20-42-41-695_Full Metal Plate 1.7_2026.09.03.sdfz
Baseline before the 2026-11-25 speed refactor: runs_speed/tiger_prof (19.8 s per game-minute at 15:00).

Digests (--digest): the replay is NOT perfectly deterministic for the bot.  On this game it takes one of TWO branches from
minute 14 (the same code gave both: bench_s05a / s05b; later code reproduced each exactly -- s1f = s05a, s1e = s05b).  The digest
is cumulative, so a run that equals ANY baseline run at a minute decided identically up to it; a difference only means "run it
again" before blaming the change.  Branch digests here: m14 3537502208 / 664305664, m15 431226880 / 1650327552.
Cause (likely): pairs() over tables keyed by tables iterates in memory-address order, so a change in what the Lua allocates
(even a profiler sub-tag) can move a digest.  Treat digests as evidence; the eco_sim order dump (ECOSIM_ORDER_DUMP) is the strict test.
"""
import argparse, os, re, shutil, sys, tempfile
from pathlib import Path

import replay_logs as rl

REPO = Path(__file__).resolve().parent
DIRS = ("bar_framework", "stances", "machines", "tools", "blueprints/general")
ROOT_FILES = ("blueprint_placer.lua", "blueprints_data.lua")


def snapshot(bot: Path, fn: bool = False) -> Path:
    snap = Path(tempfile.mkdtemp(prefix="speedbench_widgets_"))
    for d in DIRS:
        src = REPO / d
        if src.exists():
            shutil.copytree(src, snap / d, ignore=shutil.ignore_patterns(".git", "*.md"), dirs_exist_ok=True)
    for f in ROOT_FILES:
        if (REPO / f).exists():
            shutil.copy2(REPO / f, snap / f)
    for f in rl.BOT_FILES:
        shutil.copy2(bot / f, snap / f)
    (snap / "bar_framework" / "metalbot_luaprof.flag").write_text("fn\n" if fn else "1\n", encoding="utf-8")   # fn: per-function timers too
    if os.environ.get("METALBOT_LOG"):                  # debug log channels (bar_framework/log.lua), as bot_testing.py does
        (snap / "bar_framework" / "metalbot_log.flag").write_text(os.environ["METALBOT_LOG"] + "\n", encoding="utf-8")
    return snap


ROW = re.compile(r"\[UPROF\] (\d+) cumulative s: (.*)")
MEM = re.compile(r"\[UPROF\] (\d+) cumulative MB allocated: (.*)")
HIST = re.compile(r"\[UPROF\] (\d+) unit-controller frames over 16 / 33 / 50 ms \(cumulative\): (\d+) / (\d+) / (\d+)")
ITEM = re.compile(r"(\S+?)=([0-9.]+)\(")


def parse(log: Path):
    """{minute: {"s": {tag: cum s}, "mb": {tag: cum MB}, "hist": (a, b, c)}} (lines are de-duplicated: logs repeat rows)."""
    out = {}
    seen = set()
    for line in log.read_text(encoding="utf-8", errors="replace").splitlines():
        i = line.find("[UPROF]")
        if i < 0 or line[i:] in seen:
            continue
        seen.add(line[i:])
        body = line[i:]
        m = ROW.search(body)
        if m:
            out.setdefault(int(m.group(1)), {"s": {}, "mb": {}, "hist": None})["s"].update(
                {k: float(v) for k, v in ITEM.findall(m.group(2))})
            continue
        m = MEM.search(body)
        if m:
            out.setdefault(int(m.group(1)), {"s": {}, "mb": {}, "hist": None})["mb"].update(
                {k: float(v) for k, v in re.findall(r"(\S+?)=([0-9.]+)", m.group(2))})
            continue
        m = HIST.search(body)
        if m:
            out.setdefault(int(m.group(1)), {"s": {}, "mb": {}, "hist": None})["hist"] = tuple(int(m.group(j)) for j in (2, 3, 4))
    return out


def team_log(folder: Path, team: int) -> Path:
    p = folder / f"team{team}.log"
    return p if p.exists() else folder


DIG = re.compile(r"\[ODIG\] (\S+) m=(\d+) n=(\d+) h=(\d+)")


def digests(log: Path):
    """{(widget, minute): (n, h)} from the [ODIG] rows (speed_bench run --digest)."""
    out = {}
    for line in log.read_text(encoding="utf-8", errors="replace").splitlines():
        m = DIG.search(line)
        if m:
            out[(m.group(1), int(m.group(2)))] = (int(m.group(3)), int(m.group(4)))
    return out


def compare_digests(folders, team):
    digs = [(Path(f).name, digests(team_log(Path(f), team))) for f in folders]
    digs = [(n, d) for n, d in digs if d]
    if len(digs) < 2:
        return
    base_name, base = digs[0]
    print(f"\norder digests vs {base_name} (same = identical orders up to that game-minute):")
    for name, d in digs[1:]:
        first = None
        for key in sorted(base, key=lambda k: (k[1], k[0])):
            if key in d and d[key] != base[key]:
                first = key
                break
        common = [k for k in base if k in d]
        last = max((k[1] for k in common), default=-1)
        if first:
            print(f"  {name}: DIFFERENT from minute {first[1]} ({first[0]} controller: n {base[first][0]} vs {d[first][0]})")
        else:
            print(f"  {name}: same through minute {last} ({len(common)} widget-minutes)")


def report(folders, team, top):
    compare_digests(folders, team)
    runs = [(Path(f).name, parse(team_log(Path(f), team))) for f in folders]
    minutes = sorted(set().union(*[set(r) for _, r in runs]))
    print("unit controller: seconds per game-minute (ms per sim frame) | MB allocated per minute | frames >16/33/50 ms (cumulative)")
    print("min  " + "  ".join(f"{name[:34]:>34}" for name, _ in runs))
    for m in minutes:
        cells = []
        for _, r in runs:
            cur, prev = r.get(m), r.get(m - 1, {"s": {}, "mb": {}})
            if not cur:
                cells.append(f"{'-':>34}")
                continue
            g = cur["s"].get("callin/GameFrame", 0) - prev["s"].get("callin/GameFrame", 0)
            mb = cur["mb"].get("callin/GameFrame", 0) - prev["mb"].get("callin/GameFrame", 0)
            h = cur["hist"] or (0, 0, 0)
            cells.append(f"{g:6.2f}s ({1000 * g / 1800:5.2f}ms) {mb:6.0f}MB {h[0]:>4}/{h[1]:>3}/{h[2]:>3}")
        print(f"{m:>3}  " + "  ".join(cells))
    for name, r in runs:
        if not r:
            continue
        last = max(r)
        lo = max(0, last - 5)
        cur, prev = r[last]["s"], r.get(lo, {"s": {}})["s"]
        d = sorted(((k, v - prev.get(k, 0)) for k, v in cur.items() if k != "callin/GameFrame"), key=lambda kv: -kv[1])
        tot = cur.get("callin/GameFrame", 0) - prev.get("callin/GameFrame", 0)
        print(f"\n{name}: minutes {lo}-{last}, {tot:.1f} s in all; top subsystems:")
        print("  " + "  ".join(f"{k}={v:.2f}" for k, v in d[:top]))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("demo", type=Path)
    r.add_argument("--out", type=Path, required=True)
    r.add_argument("--bot", type=Path, default=REPO / "candidates" / "CORE_v5")
    r.add_argument("--bot-team", type=int, default=1)
    r.add_argument("--end", type=int, default=10 ** 7, help="stop at this frame (default: the game's end)")
    r.add_argument("--speed", type=float, default=40)
    r.add_argument("--timeout", type=int, default=5400)
    r.add_argument("--snapshot", type=Path, default=None, help="replay an existing widget snapshot folder (an older run's code) instead of the repo")
    r.add_argument("--fn", action="store_true", help="also time click_army's helpers (ca/fn/... tags; slower, for finding hot spots)")
    r.add_argument("--digest", action="store_true", help="print [ODIG] order digests per game-minute (compare decisions between code versions)")
    p = sub.add_parser("report")
    p.add_argument("folders", nargs="+")
    p.add_argument("--team", type=int, default=1)
    p.add_argument("--top", type=int, default=14)
    a = ap.parse_args()
    if a.cmd == "run":
        bot = a.bot if a.bot.is_absolute() else (REPO / a.bot)
        if a.digest:
            os.environ["METALBOT_ORDER_DIGEST"] = "1"
        snap = a.snapshot or snapshot(bot, a.fn)
        print(f"widget snapshot {snap} (bot {bot.name})")
        rl.run(a.demo.resolve(), a.out, snap, a.bot_team, [0, 1], a.speed, 1800, a.end, a.timeout, ["team0", "team1"])
        report([a.out], a.bot_team, 14)
    else:
        report(a.folders, a.team, a.top)


if __name__ == "__main__":
    sys.exit(main())
