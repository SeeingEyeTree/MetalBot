"""Nano-column block measures from eco_sim runs (package B, 2026-11-29; knowledge/bots/nanocols_chain_ground_2026-11-29.md).

    python nc_measure.py ecosim/runs/<tag> [ecosim/runs/<tag2> ...]

Needs the bot to run with LT_CFG NC_MEASURE (the [NCM] rows carry the block's frame: origin, axes, width).  Per run dir (median over seeds):
  blk_slow / blk_slow_nano   builds inside the block strip that took over 20 s (eco_sim build_times' rule), all / nanos only
  blk_nano_med               median nano build time in the block, s
  chain                      nano rows whose first nano had a standing nano in reach / nano rows started
  air_t1 / ground_t1         block T1 sessions (nano rows, blocks, crew nanos) started by air / ground cons before T2
  pool_idle_s                line cons' idle seconds in the free pool (LINE_DONE "pool": [LAL] pool rows), at the last row
  past_ext / near_spine      block rows outside the predicted extent / block centres within 200 of a spine block, at the last [NCM] row
"""
import json
import re
import statistics
import sys
from pathlib import Path

SLOW_S = 20
NCM = re.compile(r"\[NCM\] (\S+) nano rows (\d+) \(first nano in reach (\d+)\) \| T1 sessions air (\d+) ground (\d+), T2 air (\d+), lifts (\d+) \| "
                 r"blocks (\d+) past extent (\d+) near spine (\d+) \| t2 (\w+) \| origin (-?\d+) (-?\d+) u (-?\d+) (-?\d+) v (-?\d+) (-?\d+) w (\d+)")
POOL = re.compile(r"\[LAL\] \S+ pool: (\d+) line cons, (\d+) idle now, (\d+) idle s in all")


def log_rows(res):
    for row in res.get("log") or []:
        if isinstance(row, list) and len(row) > 1:
            yield str(row[1])
        elif isinstance(row, str):
            yield row


def one(run_json, until=None):
    res = json.loads(Path(run_json).read_text())
    ncm, pool = None, None
    for line in log_rows(res):
        m = NCM.search(line)
        if m:
            ncm = m
        p = POOL.search(line)
        if p:
            pool = p
    out = {}
    if not ncm:
        return out
    g = [int(x) if x.lstrip("-").isdigit() else x for x in ncm.groups()]
    (_, rows, chained, air, ground, airt2, lifts, blocks, past, near, t2, ox, oz, ux, uz, vx, vz, w) = g
    out.update(chain=f"{chained}/{rows}", air_t1=air, ground_t1=ground, past_ext=past, near_spine=near, lifts=lifts)
    out["pool_idle_s"] = int(pool.group(3)) if pool else 0
    nano_t, slow, slow_nano = [], 0, 0
    for e in res.get("events") or []:
        if e.get("kind") != "finished" or "born" not in e or e.get("cat") == "com" or e.get("team", 0) != 0:
            continue
        if until and e["frame"] > until:
            continue
        c = (e["x"] - ox) * vx + (e["z"] - oz) * vz
        if c < -48 or c > w + 48:
            continue
        a = (e["x"] - ox) * ux + (e["z"] - oz) * uz
        if a < -6000 or a > 6000:
            continue
        d = (e["frame"] - e["born"]) / 30
        if e.get("cat") == "nano":
            nano_t.append(d)
        if d > SLOW_S:
            slow += 1
            if e.get("cat") == "nano":
                slow_nano += 1
    out.update(blk_slow=slow, blk_slow_nano=slow_nano, blk_nano_med=round(statistics.median(nano_t), 1) if nano_t else None, blk_nanos=len(nano_t))
    return out


def main(argv):
    for d in argv:
        runs = sorted(Path(d).glob("s*/run.json")) or [Path(d) / "run.json"]
        per = [one(r) for r in runs if r.exists()]
        per = [p for p in per if p]
        if not per:
            print(f"{d}: no [NCM] rows (NC_MEASURE off?)")
            continue
        keys = ["blk_slow", "blk_slow_nano", "blk_nano_med", "blk_nanos", "air_t1", "ground_t1", "lifts", "pool_idle_s", "past_ext", "near_spine"]
        med = {k: statistics.median([p[k] for p in per if p.get(k) is not None]) for k in keys if any(p.get(k) is not None for p in per)}
        print(f"{d} (n={len(per)}): " + "  ".join(f"{k} {v:g}" for k, v in med.items()) + "  chain " + " ".join(p["chain"] for p in per))


if __name__ == "__main__":
    main(sys.argv[1:])
