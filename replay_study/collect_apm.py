#!/usr/bin/env python3
"""collect_apm.py -- list APM (apm.bar) tournaments and their uploaded replays.

Writes <out>/apm_tournaments.json: [{slug, matches:[{round, p1, p2, score, files:[{file, gex_id}]}]}].
Gex ids are the BAR replay ids (gex.honu.pw/match/<id>, api.bar-rts.com/replays/<id>).
Usage: python replay_study/collect_apm.py <out_dir> [slug ...]
"""
import html, json, re, sys, time, urllib.request
from pathlib import Path

UA = {"User-Agent": "replay-study/0.1"}

def get(url, tries=3):
    for i in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=60) as r:
                return r.read().decode("utf8", "replace")
        except Exception as e:
            if i == tries - 1:
                print("FAIL", url, e, file=sys.stderr); return ""
            time.sleep(2 + 3 * i)

def text_of(s):
    s = re.sub(r"<script.*?</script>", "", s, flags=re.S)
    return s

def parse_replays(page):
    page = html.unescape(page)
    out = []
    # split on match headers "Round N - Match M"
    parts = re.split(r"(Round \d+ - Match \d+|Grand Final[^<]*|Final[^<]{0,20}|Semi[^<]{0,30})", page)
    # simpler: walk the stream of interesting tokens in order
    toks = re.finditer(r"(Round \d+ - Match \d+)|gex\.honu\.pw/match/([0-9a-f]{32})|>([^<>]{1,80}\.sdfz)<|>\s*(\d+ - \d+)\s*<", page)
    cur = None
    for m in toks:
        if m.group(1):
            cur = {"round": m.group(1), "files": [], "score": None}
            out.append(cur)
        elif cur is None:
            continue
        elif m.group(4) and cur["score"] is None:
            cur["score"] = m.group(4)
        elif m.group(3):
            cur["files"].append({"file": m.group(3).strip(), "gex_id": None})
        elif m.group(2):
            for f in cur["files"]:
                if f["gex_id"] is None:
                    f["gex_id"] = m.group(2); break
            else:
                cur["files"].append({"file": None, "gex_id": m.group(2)})
    # player names: text between round header and score
    txt = re.sub(r"<[^>]+>", "|", page); txt = re.sub(r"\s+", " ", txt); txt = re.sub(r"(\| ?)+", "|", txt)
    names = re.findall(r"(Round \d+ - Match \d+) \|([^|]+) \|vs\|([^|]+) \|", txt)
    for o, (rd, a, b) in zip(out, names):
        o["p1"], o["p2"] = a.strip(), b.strip()
    return [o for o in out if o["files"]]

def main():
    out = Path(sys.argv[1]); out.mkdir(parents=True, exist_ok=True)
    slugs = sys.argv[2:]
    if not slugs:
        s = get("https://apm.bar/tournaments") + get("https://apm.bar/results")
        for p in range(2, 13):
            s += get(f"https://apm.bar/results?page={p}")
        slugs = sorted(set(html.unescape(x) for x in re.findall(r"https://apm\.bar/tournament/([^\"/?#]+)\"", s)))
        slugs = [x for x in slugs if x != "create"]
    res = []
    for sl in slugs:
        pg = get(f"https://apm.bar/tournament/{urllib.request.quote(urllib.request.unquote(sl))}/replays")
        ms = parse_replays(pg)
        print(sl, len(ms), sum(len(m["files"]) for m in ms), file=sys.stderr)
        res.append({"slug": urllib.request.unquote(sl), "matches": ms})
        time.sleep(0.5)
    (out / "apm_tournaments.json").write_text(json.dumps(res, indent=1))

if __name__ == "__main__":
    main()
