"""Clean up the replays the test harness saved into BAR's demos folder.

Every replay `bot_testing.py` / `single_client.py` saves (--save-replay) is logged in
`replays/manifest.jsonl` (git-ignored). Only replays in that manifest are touched, so your
own human games in the demos folder are never deleted.

  python replay_cleanup.py list                 # replays still in the demos folder
  python replay_cleanup.py clean                # delete all of them (end of session)
  python replay_cleanup.py keep <substring>...  # move matching ones to replays/ (git-ignored), delete the rest
  python replay_cleanup.py clean --dry-run
"""
import argparse, json, shutil, sys, time
from pathlib import Path

REPO = Path(__file__).resolve().parent
KEEP_DIR = REPO / "replays"
MANIFEST = KEEP_DIR / "manifest.jsonl"


def register(path):
    """Called by the harness after it copies a replay into the demos folder."""
    KEEP_DIR.mkdir(exist_ok=True)
    with open(MANIFEST, "a", encoding="utf-8") as f:
        f.write(json.dumps({"path": str(path), "time": time.time()}) + "\n")


def pending():
    if not MANIFEST.exists():
        return []
    seen, out = set(), []
    for line in MANIFEST.read_text(encoding="utf-8").splitlines():
        try:
            p = Path(json.loads(line)["path"])
        except Exception:
            continue
        if str(p) not in seen and p.exists():
            seen.add(str(p))
            out.append(p)
    return out


def _forget(gone):
    """Rewrite the manifest without paths that no longer exist."""
    if not MANIFEST.exists():
        return
    keep = [l for l in MANIFEST.read_text(encoding="utf-8").splitlines()
            if l.strip() and Path(json.loads(l)["path"]).exists()]
    MANIFEST.write_text("".join(l + "\n" for l in keep), encoding="utf-8")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", choices=["list", "clean", "keep"])
    ap.add_argument("names", nargs="*", help="keep: substrings of replay file names to save")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()
    files = pending()
    if a.cmd == "list":
        for p in files:
            print(f"{p.stat().st_size / 1e6:6.1f} MB  {p.name}")
        print(f"{len(files)} replay(s) from the harness in the demos folder")
        return
    if a.cmd == "keep" and not a.names:
        sys.exit("keep needs at least one name substring (see `list`)")
    kept = deleted = 0
    for p in files:
        save = a.cmd == "keep" and any(n in p.name for n in a.names)
        if save:
            print(f"keep   {p.name} -> replays/")
            if not a.dry_run:
                KEEP_DIR.mkdir(exist_ok=True)
                shutil.move(str(p), str(KEEP_DIR / p.name))
            kept += 1
        else:
            print(f"delete {p.name}")
            if not a.dry_run:
                p.unlink()
            deleted += 1
    if not a.dry_run:
        _forget(files)
    print(f"{deleted} deleted, {kept} kept{' (dry run)' if a.dry_run else ''}")


if __name__ == "__main__":
    main()
