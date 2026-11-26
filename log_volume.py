"""log_volume.py -- lines and bytes per [TAG] in a bot log (what fills the infolog; bar_framework/log.lua switches channels off).

    python log_volume.py <team1.log | infolog.txt | ecosim/runs/<tag>/log.txt> [more logs ...] [--top 30]
"""
import argparse, re
from collections import Counter

ECO = re.compile(r"\d+:\d\d f\d+ ")
TAG = re.compile(r"\[([A-Za-z][A-Za-z0-9_/ -]{0,23})\]")


def volume(path):
    lines, nbytes = Counter(), Counter()
    total_l = total_b = 0
    seen = set()
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            total_l += 1
            total_b += len(line)
            body = line
            if body.startswith("[t="):                       # infolog prefix [t=...][f=...]
                j = body.find("] ", body.find("[f="))
                body = body[j + 2:] if j > 0 else body
            em = ECO.match(body)                             # eco_sim prefix "m:ss f<frame> "
            if em:
                body = body[em.end():]
            if body.startswith("<T"):                        # single-client team prefix
                body = body[body.find(">") + 2:]
            m = TAG.match(body)
            tag = m.group(1).split("/")[0] + ("/" if "/" in m.group(1) else "") if m else "(untagged)"
            lines[tag] += 1
            nbytes[tag] += len(line)
    return total_l, total_b, lines, nbytes


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("logs", nargs="+")
    ap.add_argument("--top", type=int, default=30)
    a = ap.parse_args()
    for p in a.logs:
        tl, tb, lines, nbytes = volume(p)
        print(f"{p}: {tl} lines, {tb / 1e6:.2f} MB")
        for tag, b in nbytes.most_common(a.top):
            print(f"  {b / 1e3:9.1f} KB {lines[tag]:7d} lines  [{tag}]")


if __name__ == "__main__":
    main()
