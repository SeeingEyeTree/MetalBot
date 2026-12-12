#!/usr/bin/env python3
"""fetch_gex.py -- cache Gex (gex.honu.pw) match metadata and game events.

  python replay_study/fetch_gex.py meta <data_dir> <id> [id ...]   -> <data_dir>/meta/<id>.json
  python replay_study/fetch_gex.py events <data_dir> <id> [id ...] -> <data_dir>/events/<id>.json.gz
  python replay_study/fetch_gex.py meta-apm <data_dir>              (all ids in apm_tournaments.json)
Gex runs each replay headless and records unit created/killed (type, position, killer), factory output,
sampled unit positions, per-team stats and extra stats (army/eco value, build power) every 15 s.
"""
import gzip, json, sys, time, urllib.request
from pathlib import Path

UA = {"User-Agent": "replay-study/0.1"}
EV = ("includeUnitDefs=true&includeUnitsCreated=true&includeUnitsKilled=true&includeTeamStats=true"
      "&includeFactoryUnitCreate=true&includeUnitPosition=true&includeCommanderPositionUpdates=true"
      "&includeExtraStats=true&includeUnitResources=true&includeUnitDamage=true&includeTransportLoads=true"
      "&includeTransportUnloads=true&includeTeamDiedEvents=true&includeUnitsGiven=true&includeUnitsTaken=true"
      "&includeWindUpdates=true")

def get(url, tries=4, timeout=300):
    for i in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=timeout) as r:
                return r.read()
        except Exception as e:
            if i == tries - 1:
                print("FAIL", url[:120], e, file=sys.stderr); return None
            time.sleep(3 + 5 * i)

def meta(d, gid):
    p = d / "meta" / f"{gid}.json"
    if p.exists(): return json.loads(p.read_text())
    b = get(f"https://gex.honu.pw/api/match/{gid}?includeTeams=true&includePlayers=true&includeAllyTeams=true")
    if not b: return None
    p.parent.mkdir(parents=True, exist_ok=True); p.write_bytes(b)
    return json.loads(b)

def events(d, gid):
    p = d / "events" / f"{gid}.json.gz"
    if p.exists(): return p
    b = get(f"https://gex.honu.pw/api/game-event/{gid}?{EV}", timeout=900)
    if not b: return None
    p.parent.mkdir(parents=True, exist_ok=True); p.write_bytes(gzip.compress(b))
    return p

def main():
    mode, d = sys.argv[1], Path(sys.argv[2]); ids = sys.argv[3:]
    if mode == "meta-apm":
        mode = "meta"
        t = json.loads((d / "apm_tournaments.json").read_text())
        ids = [f["gex_id"] for x in t for m in x["matches"] for f in m["files"] if f["gex_id"]]
    for i, gid in enumerate(ids):
        r = meta(d, gid) if mode == "meta" else events(d, gid)
        print(i, gid, "ok" if r else "FAIL", file=sys.stderr, flush=True)
        time.sleep(0.2)

if __name__ == "__main__":
    main()
