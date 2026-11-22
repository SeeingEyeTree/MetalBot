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

## 2. T2 air labs built before the standing ones are used (2026-11-22, KPF 27)
- **Problem.** User, after a CORE_v4 game vs CORE_v4_base: "~3 t2 air labs going up at ~11 min in the nano col ... each one only built a
  few units and it stalled on metal while making them." In the earlier real game, 13.2k metal went into labs at 8-11 min.
- **Root cause.** The nano-column block planned T2 air labs from income and air signals, never from how much the standing labs produced
  (`nano_cols/fronts.lua` `LabsWanted`):
  - one more lab per `NC_T2_LAB_STEP` 400 m/s of income;
  - +`NC_T2_LAB_AIR_EXTRA` 2 for ANY enemy air near a raid, with the first lab's bar lowered to 0.6x;
  - +1 while the bank floats, up to `NC_T2_LABS_MAX` 10.
  In that game, 459 metal of enemy air at 7:57 put 3 labs up at 9:01-10:33 on ~600 m/s. A lab rolls out one unit at a time, so more
  labs only add output once the standing ones are busy and fed (user: "you would want to put the metal into figs if you actually need more
  air, not a t2 lab").
- **Why nothing flagged it:**
  - BP:eco (#1) leaves labs out on purpose (production, not build power);
  - `fac_bp_useful` counts build power IN REACH of a lab, not what the lab uses;
  - `production_idle` fires only with half the labs empty AND >30% metal banked (here the bank was empty: labs half-fed, not idle).
- **Fix.** `NC_T2_LAB_NEED` (on in CORE_v4): the first T2 air lab at `NC_T2_LAB_INCOME`, then one more only when every finished block lab
  is >= 50% utilized (60 s average, `NC_T2_LAB_UTIL`), one at a time, no cap. The air / float / step rules and the max are ignored under it.
  An earlier same-day version (scaled air, bank and 2-min gates, a cap) was replaced by the utilization rule at the user's request.
- **Measure (where it lives):**
  - **lab utilization** = min(1, (lab BP + BP assisting its build) / (build time of the unit it builds / 2.5 s)), 0 while idle.
    2.5 s per unit is a guess (roll-off time; unit-dependent).
  - Tracker (`metalbot_stats_tracker.lua` `probeLabs`, once a second, averaged per eco row): `lab_util` (all labs), `lab_util_t2air`,
    `t2air_labs` (most finished T2 air labs at once). The bot's copy of the formula: `bar_framework/lab_util.lua`.
  - `find_weakness.py` rule `lab_underused`: 2+ T2 air labs at < 0.5 utilization in at least 2 eco rows (`LAB_UTIL_MIN`).
  - The bot logs `[NC] T2 air lab utilization <id>:<util>` every minute.
- **Before -> after** (one real game, CORE_v4 vs CORE_v4_base, 15 min, `--server single`, 2026-11-22; the base runs the old rule on the
  same framework; the tracker logs both teams):
  - old rule (CORE_v4_base): 2 T2 air labs at 11:00, 4 from 12:00, at 0.12-0.20 utilization. `lab_underused` flags it: 9 rows, worst
    14:00 (4 labs at 0.12), ~3.2 labs' worth unused on average.
  - new rule (CORE_v4): 1 T2 air lab from ~11:00, 0.07-0.24 utilization; not flagged. CORE_v4 won on phi.
  - eco_sim (4 seeds, no enemy air): 1 lab at ~9:15 in all seeds, peak utilization 0.31-0.47, so no second lab. Metal spent 1.28M vs 1.28M.
  - Still open: even the single lab runs at ~0.1-0.25. It is fed few nanos or has an empty queue (KPF 27 notes).
- **Follow-up, same day:**
  - `NC_LAB_FEED` feeds the lab with nanos instead of adding labs (KPF 27).
  - The tracker's `labs` row (`name#id=util/helpBP` per lab, every eco row) found the spine's T1 labs idle half the time with 1.4-5.8k BP
    of help (KPF 44).

