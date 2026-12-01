"""Freeze a bot: its controllers AND the code they run, so later framework changes never touch it.

    python freeze_bot.py candidates/CORE_NEEDS              # -> frozen/CORE_NEEDS/
    python freeze_bot.py candidates/CORE_v5 --name CORE_v5_1130

frozen/<NAME>/ holds the three controllers (nothing else at its top level: the harness loads those as widgets) plus a snapshot of
bar_framework/, stances/, machines/, tools/, blueprints/ and shared/blueprint_placer.lua (Lua files only), with every "LuaUI/Widgets/<that>" path rewritten to "LuaUI/Widgets/frozen/<NAME>/<that>".
Run it like any bot (--bot1 frozen/<NAME>, eco_sim.py run --bot frozen/<NAME>): bot_testing.py / single_client.py copy the folder to
LuaUI/Widgets/frozen/<NAME>/ in the match (copy_frozen), and eco_sim resolves the paths against the repo root as it is.

Why (2026-11-29): a frozen bot that pinned only its config ran on the CURRENT framework, so every option it set had to keep working
forever -- the main reason the framework could not shed old code.  A frozen bot never changes; to change it, freeze a new one.
(Debug log channels / the profiler flag are not set for frozen copies: their log.lua reads its own flag path.)
"""
import argparse
import re
import shutil
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent
DATA = ("bar_framework", "stances", "machines", "tools", "blueprints")
FILES = ("blueprint_placer.lua",)
PATH_RE = re.compile(r"(LuaUI/Widgets/)(bar_framework|stances|machines|tools|blueprints|blueprint_placer\.lua)\b", re.I)


def rewrite(text: str, name: str) -> str:
    # the frozen folder's top level holds only the controllers (the harness loads every top-level .lua as a widget): single files go in shared/
    return PATH_RE.sub(lambda m: f"{m.group(1)}frozen/{name}/" + ("shared/" if m.group(2).endswith(".lua") else "") + m.group(2), text)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("bot", help="bot folder with the three controllers, e.g. candidates/CORE_NEEDS")
    ap.add_argument("--name", help="frozen name (default: the folder's name)")
    ap.add_argument("--force", action="store_true", help="replace an existing frozen/<NAME>")
    a = ap.parse_args()
    src = (REPO / a.bot).resolve()
    controllers = sorted(src.glob("*.lua"))
    if not controllers:
        sys.exit(f"{src}: no controller .lua files")
    name = a.name or src.name
    if not re.fullmatch(r"[A-Za-z0-9_]+", name):
        sys.exit("--name: letters, digits and _ only")
    dst = REPO / "frozen" / name
    if dst.exists():
        if not a.force:
            sys.exit(f"{dst} exists (--force to replace)")
        shutil.rmtree(dst)
    dst.mkdir(parents=True)
    n = 0
    for f in controllers:
        (dst / f.name).write_text(rewrite(f.read_text(encoding="utf-8"), name), encoding="utf-8")
        n += 1
    for d in DATA:
        for f in (REPO / d).rglob("*.lua"):
            out = dst / f.relative_to(REPO)
            out.parent.mkdir(parents=True, exist_ok=True)
            out.write_text(rewrite(f.read_text(encoding="utf-8", errors="replace"), name), encoding="utf-8")
            n += 1
    for fn in FILES:
        if (REPO / fn).exists():
            (dst / "shared").mkdir(exist_ok=True)
            (dst / "shared" / fn).write_text(rewrite((REPO / fn).read_text(encoding="utf-8"), name), encoding="utf-8")
            n += 1
    left = [str(p.relative_to(dst)) for p in dst.rglob("*.lua")
            if re.search(r"LuaUI/Widgets/(bar_framework|stances|machines|tools|blueprints)/", p.read_text(encoding="utf-8", errors="replace"), re.I)]
    print(f"frozen/{name}: {n} files from {src.relative_to(REPO)}" + (f"; WARNING, unrewritten paths in {left[:5]}" if left else ""))


if __name__ == "__main__":
    main()
