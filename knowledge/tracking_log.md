# Tracking log: problems found, their root cause, and the measure that now catches them

When a session finds and fixes a real problem, it ends with a capture (user 2026-11-21: "you found a problem, fix it and update tracking"):
1. **Root cause.** Name the root cause in the original bot, not the symptom.
2. **Check what exists.** Check whether an existing measure already flags it:
   - tracker rows (`metalbot_stats_tracker.lua`);
   - `find_weakness.py`;
   - phi (`bot_score.py`);
   - the ledgers (`ledger_report.py`);
   - `eco_sim.py compare` / `report`;
   - `match_summary.py`.
3. **Add a measure if nothing flags it.** Add the smallest measure that separates before from after, in the tool where it belongs, and
   check it on before / after runs (sim and / or real games).
4. **Log it** here: one entry per real root cause, not per tweak. If an existing measure already caught it, say which one, and note
   that it was not acted on.

Keep it light: a measure that does not separate before from after on real runs is not worth adding.

---

## 1. Build power over-built for the eco it builds (2026-11-21)
- **Problem.** The nano-column block started slowly in games vs people. The user's estimate: "3k metal in BP for ~1k metal in eco
  buildings", at the 60-80% army share the bot needs. In the 11-21 game it watched, the first block took until 8:17.
- **Root cause.** Each block row got 18 nano turrets (36 after the T2 fill) for 4 blocks of mex / wind, and the nano fronts ran ahead of
  the build fronts. Much of the eco side's metal and build-power time went into building more build power: the nanos spent more BP
  building nanos than building eco (eco_sim ledger: `build:nano` 127.6k BP-s vs `build:mex` + `build:wind` 91.3k by 6:50).
- **Why nothing flagged it:**
  - eco_sim's `bp_idle%` counts only idle builders, so BP busy building BP looked healthy;
  - the spend ledger splits `eco` and `bp`, but nothing compared them;
  - `find_weakness.py` had no rule about it;
  - phi only names the scarcest of metal / energy / BP.
- **Fix.** Leapfrog crews (`NC_LEAP`, `bar_framework/line_transition/nano_cols/crews.lua`): 3 flown nanos + 1 air con per front, filled by
  pulling line / spine nanos, and the columns fill later.
- **Measure (where it lives):**
  - **eco payback** = (metal into eco + build power) / income gained over a window, seconds;
  - **BP:eco** = metal into build power / metal into eco.
  - eco_sim: `alloc_window()` in `eco_sim.py`. `compare` rows: `payback_s`, `bp_eco`, `bpt_eco%`, `bpt_bp%`, `bpt_army%`, `bpt_off%` (share of
    builder BP-time). Run summary: `pay_<a>_<b>` / `bpeco_<a>_<b>` for 5-8, 8-11 and 11-14 min.
  - Real games: `alloc_windows()` in `ledger_report.py`, from the `[LED] spend` rows (`to_eco`, `to_bp`, `m_inc`). Printed in SPEND,
    in GAPS when flagged, in `match_summary.py`, and as the `find_weakness.py` rule `bp_overbuilt`. The harness keeps the
    `[LED] spend` rows in `result["bot_echo"]` from 2026-11-22.
  - Flag: BP:eco > 1.4 in the 5-8 or 8-11 min window (`ALLOC_BP_ECO_MAX`). Payback is evidence only: a low income gain can also mean eco
    was lost in a fight.
  - **Definition (fixed 2026-11-22, user):**
    - **Build power is a whitelist** (`ledger_logger.lua` `BpKind`). The spend row splits it into `to_bp_nano`, `to_bp_con`, `to_bp_lab`
      and `to_bp_decoy`.
    - **Not build power:** rez bots, minelayers, spy bots and the assist-only Fark have build power but can't build with it, so their
      spend goes to `other`.
    - **BP:eco uses nanos + constructors only.** Labs and decoy commanders (the sink's) are production and are shown apart.
    - **Reclaim** = the `m_reclaim` / `m_reclaim_rez` columns (builders' `GetUnitResources` metalMake, commanders excluded). Payback uses
      *extraction* gain (`m_inc - m_reclaim`), since reclaim is a temporary boost.
    - Logs from before the split show `(all bp)` and read higher.
    - The sim's `alloc_window` already used nanos + cons only.
- **Before -> after:**
  - **eco_sim** (CORE_v4, `ecosim/runs/pull_fill`, 4 seeds, 5-8 min): payback per seed is 108-138 s before and 84-106 s after (no overlap).
    BP:eco 1.56-1.62 -> 1.16-1.25. Builder time on eco 19-20% -> 25%; not building 37-38% -> 32%. At 8-11 min the new start reads worse
    (payback 114-182 s, BP:eco 1.65): that is when the crews end and the columns fill. **Open lead:** the column fill over-builds again.
  - **Real games vs people, 11-21, old start (rebuilt logs):**
    - G4 (slimegirl, lost): 5-8 min BP:eco 2.66, payback 156 s; 8-11 min 1.76, 361 s.
    - G5 (BM_akumar6, lost): 5-8 min BP:eco 3.18, payback 282 s; 8-11 min 3.12.
    - The human akumar in the same game: 5-8 min BP:eco 1.17, payback 86 s.
    - G1-G3 rebuilds have no attributed spend (`explained=0`): skipped.
  - **Real game, CORE_v4 (crews) vs CORE_v4_base (old start), 11-22, with the fixed definition** (`replay_logs.py` rebuild with the new ledger):
    - **5-8 min:** BP:eco 1.20 (CORE_v4) vs 1.96 (old start, flagged); payback 135 vs 125 s.
    - **8-11 min:** 1.80 (flagged) vs 1.55. CORE_v4's T2 started at 10:13 and the crews ended at 9:25 (column fill), and 13.2k went into
      labs in that window (several T2 labs: too many, user -- a separate problem).
    - **Reclaim:** rez bots 85.7 m/s at 10:30, which explains much of that row's income spike (350 -> 569 -> 407).
  - **The same game, old definition (all bp):** Replay `2026-11-22_06-12-30-884`; logs rebuilt with `replay_logs.py`.
    - BP:eco: 5-8 min 1.64 vs 2.55; 8-11 min 3.48 vs 3.33.
    - Payback: 5-8 min 161 vs 150 s; 8-11 min 181 vs 145 s.
    - The crews only started at 6:48 here (the air lab came later than in the sim) and ended at 9:25, so 5-8 min is mostly pre-crew.
      8-11 min is the column fill.
    - Old-definition `to_bp` included labs, rez bots and decoys, so both bots read above the threshold; that is fixed now (above).
      Re-check the 1.4 threshold once results carry the spend rows (`result["bot_echo"]`) for more games.
