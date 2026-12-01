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


## 3. A state machine silently rejected: the bot played its fallback share (2026-11-24, CORE_T1G)
- **Problem.** From game 6 on, CORE_T1G banked 16-66k metal at 14-18 min (318k at 20:00) with its labs ~35% busy, and built only ~12% more
  army than CORE_1121 while spending 1.6x the metal.
- **Root cause.** `machines/t1_goals.lua`: the eco / defended-burst EDGES were commented out but their NODES were left in.
  `fsm.lua` rejects a machine with an unreachable node (`[FSM] ERROR share_machine: node 'eco_burst' is unreachable` ->
  `machine 't1_goals' rejected; using the CFG switch options`), so the bot ran macro_runtime's fallback: the `match_enemy` share hook
  (0.05-0.24 instead of the machine's 0.7) and the `PLAN` stances (no goal posture -> stance mapping).
- **Why nothing flagged it:** something did -- `match_summary.py` prints `** ... state machine NOT loaded -- playing the fallback stance
  options **` (games 6 and 10; game 5: `machine 't1_goals' loaded`).  It was not run on those games: the session read results through a
  digest script that filtered the `[FSM]` rows.  Not acted on.
- **Fix.** The two dead nodes removed.  eco_sim (seed 1, 18 min): `[FSM] machine 't1_goals' loaded`, share 0.75-0.8 (was 0.05-0.24),
  bank 2-7k at 14-17 min (was 49-247k); army m/s vs the slimegirl baseline (`army_baseline.py`) 1.36-1.72x at 10-14 min, 0.98-0.99 at 16-18.
- **Measure.** The existing one: `match_summary.py` (FSM_OK_RE / FSM_BAD_RE).  Lesson: run `match_summary.py` on every game result
  after editing a machine, before reading anything else (games 6-11 of the T1G series are not results of the config they were meant to test).

## 2026-11-24: CORE_T1G's army got 20-25% of the spend at a 60-80% share -- the forward spine grew one block a minute
- **Problem:** vs CORE_1121 the bot out-earned it but only matched its army (the user: "it seems to just be matching when it could way out
  spend").
- **Root cause:** slot_spine GRID opens blocks fast only while metal floats (it never did: the nano columns spend everything), plus a 1-con cap
  to 10:00. At 17:40, 60 spine nanos stood against a need of 242. The share governor sat at ECO PAUSED with its boost at the maximum all game,
  and the nano columns do not honour the pause.
- **Measure (existing):** `python army_baseline.py ecosim/runs/<tag>` flags it (0.56x the baseline's army spend at 16:00); the governor's `[SG]`
  `realized=` row shows the slide in a real game.
- **Fix:** `GRID.SHORT_GROW` + more spine cons (CORE_T1G).
- **Before -> after:** eco_sim army spend 0.56x -> 0.93x at 16:00, 0.96x -> 1.37x at 18:00. Real games L1 / L2: spent 715-835k by 18:00, enemy
  eco lost 75-77k (was 10-36k).

## 5. The bot ran without tempo, and nothing measured tempo (2026-11-24/25, CORE_T1G)
- **Problem.** CORE_T1G got much stronger once it started fast, ran several squads at once and raided with MOVE only, with no better units.
  phi, army value and eco measures could not say why. The user calls it tempo: "forcing the enemy to respond to you and creating problems
  for them ... fighting as much as it realistically can".
- **Root cause (old bot).** It raided with one or two groups that kept returning to the same front, and left the enemy long quiet
  stretches to eco in. Its forward units mostly stood (contact 22-31% of the forward army against DRAGON_ECO), and against CORE_1121 its
  kills were half army.
- **Why nothing flagged it.** Every existing measure counts value (army, eco, trades). None counts initiative, simultaneous fronts, the
  enemy's free time, or whether forward units are fighting.
- **Measures (`tempo.py`, printed by `match_summary.py`; tracker fields `intruder_*`, `intruder_groups`, `fronts`, `defending_*`,
  `fwd_contact_frac`, `army_speed`, `scout_n`, `lost_fwd_mv` / `lost_home_mv`, `kills_fwd_mv` / `kills_home_mv`, `lost_to_scouts_mv`;
  `unit_value_report.py` for replays).**
  - **Kept** (separates old -> new in both pairs, humans at or past the new bot): **the foe's free time**, i.e. 30-s samples with no
    armed intruder **that the foe can see** in its half, 4-14 min.
    - The full-view audit: in full view every side is present in the enemy half almost all the time (free time 60 s in every game).
      So this measures how much of our presence is close enough to be SEEN: the same finding as the forward army's contact share.
    - The numbers:
    - total: DRAGON 270 -> 180 s, CORE_1121 120 -> 90 s; human 90 s; slimegirl 0 s;
    - longest: 180 -> 150 s, 90 -> 60 s; human 60 s; slimegirl 0 s.
  - **Human vs bot only** (reported, not used to judge old / new):
    - fronts at once (slimegirl 4.1 vs CORE_v4 1.7);
    - raids per minute;
    - initiative;
    - the forward army's contact;
    - fwd_trade;
    - growth_hit (the human's raids cut DRAGON_ECO's income growth by 59 m/s per minute against trend; the bot's did not);
    - Layer 2's kill-target split (eco / build power / commander: slimegirl 46% vs CORE_v4 5%).
  - **Do not separate:** slack (the bank), response lag (0 everywhere), credit per tempo-second built.
  - Details: `knowledge/sessions/tempo_2026-11-24.md`.

## 6. Replay rebuilds of lobby games read through the enemy's eyes (2026-11-25, `single_client.py`)
- **Problem.** The first tempo card said the user's army (hum1) was 78% forward and 77% in contact. The full view showed 56% forward,
  with 45% of the forward army fighting.
- **Root cause.** The single-client shim, which `replay_logs.py` uses to fog each team, used the team number as its allyteam. In hum1 the
  lobby numbered them the other way (team 0 = allyteam 1). So each team saw its own units only where the enemy saw them, and saw the
  enemy's base as its own.
- **Measure.** The cross-check that caught it: the tracker's own army count (`army` row `n`) against the order log's full-view `S` rows
  for the same team and minute (4-47 vs 14-240 units). It is worth repeating on any rebuilt lobby game:
  `[TRK] init` with `fullview=0` and an army count far below the order log's means fogging is wrong.
- **Fix.** The shim takes the allyteam from `Spring.GetTeamInfo`. hum1 after the fix: army 42% forward, contact 21% (of the whole army).
  Earlier rebuilds of lobby games with swapped numbering are suspect (tracker, ledger and state-dump rows); the order log is not.

## 7. The unit controller's cost grew with unit count, and nothing measured it on a real game (2026-11-25, speed refactor)
- **Problem.** In a real 3,400-unit game (Full Metal Plate, 2026-11-25) the unit controller averaged 11 ms per sim frame at 15:00,
  with frames up to 400 ms and ~1.1 GB of Lua garbage per game-minute.
- **Root cause.** Three patterns, each repeated across the modules:
  - Linear scans inside loops. `EI.ThreatAt` walked every remembered enemy record, buildings included, for each candidate / bomber / group;
    bomb_run's clustering compared every enemy building with every other one.
  - Derived lists rebuilt by each caller, for each group (RaidTargets, FlankTarget's scores, BPTargets).
  - Planners re-run 4 times a second in fights (click_army, area_defence, raid_response).
  - On top of that, the spy_bomb group pass ran with no spies at all.
- **Why nothing flagged it:**
  - `--profile` reports per-widget time but runs on live games, where both bots differ every run;
  - eco_sim's `[UPROF]` runs under LuaJIT with no enemy, so every enemy-scaled path was idle;
  - the `[UPROF]` rows printed only the top 14 tags, and area_defence had no tag (it turned out to be the biggest subsystem).
- **Measure added:** `speed_bench.py`.
  - What it does: plays a fixed real-game replay in BAR (Lua 5.1) with the current code, then reports unit-controller seconds per
    game-minute, MB allocated and frames over 16/33/50 ms.
  - `--digest`: compares order digests between code versions. The replay takes one of two reproducible branches from minute 14, so a
    run must match one of them.
  - The profiler prints every tag with its call count, and it has sub-tags (`ad/...`, `ca/...`, `--fn`).
- **Numbers** (minutes 13-18 of the benchmark game):
  - Before: 55.9 s; minute 15 at 6.4 ms per frame (11.0 in the first profile, before the earlier speed pass).
  - After stage 1, with identical orders: 32.3 s; minute 15 at 3.5 ms per frame.
  - Team log: 8.6 → 2.0 MB (log channels, `log_volume.py`).

## 8. Strategy switches lag: labs the plan dropped kept standing (2026-11-26, CORE_T1G_AIR)
- **Problem.** The user, watching CORE_T1G_AIR: "As soon as an air lab is not needed it should be eaten.  Every second it is a lab you are
  'losing' 30 m/s ... If you stall on m eat a lab ... you want the lag time between what you were doing and what you are doing now to be as low
  as possible."  After the bomber ramp ended, the T1 air plants stood on.  Surplus labs (more of a type than the plan needs) stood while metal
  stalled.
- **Root cause.** `slot_spine` reclaimed a lab the plan no longer has only with `RECLAIM_UNNEEDED` (off in the CORE line), after
  `RECLAIM_DELAY` (900 frames = 30 s), and only through a placer session that waits for a free spine con in range, inside the `MAX_JOBS` (3)
  build-or-clear slots.  Surplus labs of a type the plan still has (fewer wanted than stand) were never cleared.  The spine's nanos, all in reach
  of the lab, were never used for it.
- **Why nothing flagged it.** No measure looked at labs standing that the plan did not want.  The tracker's `lab_util` / `fac_idle` mix it
  in with labs short of orders, and the spend ledger counts a lab's metal only when it is built, never the metal sitting in an unneeded one.
- **Fix** (`bar_framework/slot_spine.lua`, on in CORE_T1G_AIR):
  - `FAST_CLEAR`: every spine nano in reach reclaims the lab at once (nano_broker, ahead of the spine's guards), and clears are not
    queued behind builds;
  - `RECLAIM_DELAY 0` with `RECLAIM_UNNEEDED`;
  - `RECLAIM_ON_STALL`: while metal stalls (bank < 3% of storage, pull >= income) surplus labs are eaten too.
- **Measure (where it lives).** `slot_spine` `[SLOT]` rows (always on):
  - **surplus lab-seconds**: labs standing that the plan does not need (surplus or being cleared) x seconds. Logged once a minute as
    "surplus labs: N standing now, X lab-seconds so far; reclaimed K (mean lag L s, worst W s)";
  - one row per reclaimed lab: "reclaimed N s after it became surplus (clear took M s)".
  Read them with `grep "surplus labs:"` on the team log.
- **Before -> after** (eco_sim, CORE_T1G_AIR, seeds 1-3, 20 min; before = `FAST_CLEAR` / `RECLAIM_ON_STALL` off, `RECLAIM_DELAY` 900):
  - surplus lab-seconds 962 / 0 / 2049 -> 243 / 0 / 340;
  - reclaimed 0 / 0 / 0 -> 29 / 0 / 88, mean lag 3-4 s (worst 20 s);
  - median income 16:00 691 -> 730, 18:00 935 -> 1012, 20:00 1131 -> 1397.
  - Real game 12 vs CORE_T1G_CLOAK (before the lag row was fixed): clears took 2-3 s (slot 6 "clearing" 10:03 -> "free" 10:05, 18 nanos).
- **Caveat / next.** The stall rule churns.  All 88 of seed 3's clears were stall eats and lab spend rose (16-18 min 28 -> 103 m/s): labs eaten
  on a stall were re-wanted soon after.  **Fixed the same day:** while metal stalls no new lab is planned, and no lab of a type eaten on a stall
  is planned again for `EAT_HOLD_S` (60 s).  Seeds 1-3 again:
  - reclaims 29 / 0 / 88 -> 9 / 3 / 11, surplus lab-seconds 243 / 0 / 340 -> 50 / 30 / 154, mean lag 3-5 s;
  - median lab spend 16:00 73 -> 5, 20:00 89 -> 15 m/s;
  - income 12:00 401 -> 472, 18:00 1012 -> 1091, 20:00 1397 -> 1360.
- **Real games, same day.**
  - Game 13 (vs CORE_T1G_CLOAK): 11 labs stood surplus for up to 347 s after the burst (3092 lab-seconds). Clearing still needed a spine con in
    range, and the plan still wanted 1-2 of the type, so they were "surplus", not "unneeded".
  - Game 14 (vs CORE_T1G): mean lag 78 s (1905 lab-seconds).
  - Fixed: nanos in reach suffice; a clear whose lab is gone ends; with `FAST_CLEAR` any lab over the plan's count goes; `EAT_HOLD_S` applies
    to every eat.
  - eco_sim seeds 1-3: 46 / 21 / 30 lab-seconds, every reclaim within 9 s; income 20:00 1360 -> 1271 (inside the seed spread).

## 9. The spine had no plan for getting a con to a lab, and nothing measured the wait (2026-11-27, CORE_NEEDS)

- **Problem.** Getting the right con to the right spot had been a problem for a while (user). The cases:
  - Lab jobs waited, or a lab was dropped from the plan.
  - A T2 bot lab's lane job ordered air cons, none of which can place it.
  - Cons walked across the map.
- **Root cause** (`slot_spine` `ServiceBuilders` / `HasConSource`):
  - a lab job could take only the spine's own cons, a broker air con, or a con made by a spine lab;
  - air cons were ordered for any T2 / T3 lane job;
  - a lab nothing of the spine's could serve was zeroed in the plan.
- **Measure.** None existed. `[CP]` rows (`bar_framework/con_plan.lua`) now give:
  - per lab job: the route chosen (which lab makes which con), the predicted ETA, and the real wait;
  - every minute: "con waits: N served (mean, worst), M waiting (oldest)".
- **Fix.** slot_spine `CON_PLAN` (CORE_NEEDS):
  - the producer with the lowest ETA among all our labs gets the order (a non-spine lab through `lab_orders`);
  - a con far from its site is flown in;
  - air cons are ordered only for labs they can place;
  - `HasConSource` counts all our cons and labs.
- **Numbers.** There is no before figure: nothing measured the wait before.
  - eco_sim: 3 waits, mean 5-7 s, against a predicted 15-24 s.
  - Real game 2 vs CORE_T1G: 18 served, mean 5 s, worst 13 s, 0 waiting at the end.

## 10. The spine could not place a T2 / T3 ground lab, so the army could not climb a tier (2026-11-27, CORE_NEEDS)

- **Problem.** In games 6-8 vs CORE_T1G:
  - the needs flow asked for Tigers, Sumos, Demons and the T2 bombing run, but none were built;
  - 200-324k metal floated;
  - game 8 at 24:00: 279 Incisors, 0 Tigers / Sumos / Demons;
  - games 6 and 8 never had a T2 vehicle plant / T2 bot lab / gantry; games 3-7 had one, late (15:30-18:30).
- **Root cause** (`bar_framework/slot_spine.lua`, `GridFreeSlot`): `GRID.SLOT_GROUND_TEST`, added 2026-11-26 to keep T2 labs off lanes the line
  had built on, tested a lane with `Spring.TestBuildOrder`. That also fails on the spine's OWN corner nanos touching the snapped 144-elmo
  footprint, so every lane rested 60 s at a time and no T2 lab could stand.
- **Why nothing flagged it:**
  - `max_tech` read 2 in every game: the nano columns' T2 AIR lab counts.
  - `find_weakness metal_float` fired in all games, before and after, without the cause.
- **Fix.** The lane test fails only on a building that is not the spine's own (`S.labs` / `S.nanos`), over the lab's footprint
  (`GetUnitsInRectangle`).
  - eco_sim after the fix: the T2 bot lab stands at 15:34 (its con routed by CON_PLAN), T2 vehicle plants from 16:00, a gantry by 18:29.
- **Measure.** `find_weakness.py` `no_higher_tier_ground_labs`: metal >= 30 s of income banked in >= 3 eco rows after 12:00 while no T2 / T3
  GROUND lab (`T2_GROUND_LABS`) stands, read from the tracker's `labs` row. Severity 40 + 3 per row.
  - The needs `[NEED]` row also prints the spine's lab plan, standing / planned per lab.
- **Before -> after** (CORE_NEEDS, team 0):
  - game 8 flagged (13 rows, peak 298k at 5.4k m/s, "never");
  - games 9 / 10 not flagged: T2 bot lab at 17:00 / 16:00, T2 vehicle plants from 19:30;
  - game 10: 54 Tigers, 17 Sumos, 20 Dragons at 24:00.
  - Game 6 (no T2 ground lab either) is NOT flagged: it froze at the unit cap instead of floating.
  - CORE_T1G is always flagged: a T1-only bot, by design.


## 11. The air lab went down on a site it never claimed, and the eco later froze (2026-11-27, opener study, CORE_NEEDS)

- **Problem.** eco_sim, CORE_NEEDS with cons on repeat: 1 seed in 6 (in two variants) froze at 542 m/s from ~11:30 to 20:00 (energy pull
  12k vs 7.2k income, wind / mex counts flat).  `[LN] ERROR in job-done handler (lab): line_transition.lua:1362: attempt to index field 'site'`
  at 5:14.
- **Root cause** (`bar_framework/line_transition.lua`, `UpdateWait`): the air lab is "ready" by `AIR_LAB_INCOME` (110 m/s) or `AIR_LAB_FLOAT`
  even when the bank test fails, but the site was claimed (`T.site`) only on the bank test, the latest frame or a nearly full lane.  A fast
  opener reaches 110 m/s at 5:00 with an empty bank: the lab was queued on the unclaimed candidate site, no nanos-first, its slots stayed
  open to the line, and the finish handler crashed, leaving the transition half done.
- **Why nothing flagged it:** the handler is pcall'd, so eco_sim's `errors` stayed 0; the frozen seed only showed as a low minimum.
- **Fix.** Claim the site whenever the lab is about to be queued.  order_check identical for all 7 bots (none hit the path).
- **Measure.** eco_sim summary `handler_errors` (printed as `herr` per run): rows the bot's own handlers caught (`] ERROR`).
- **Before -> after:** the two frozen seeds 1 / 1 -> 0 (6 seeds each); 20:00 worst-seed income 542 -> 2,372 m/s.

## 12. Nothing measured how long buildings and units take to go up (2026-11-29, CORE_NEEDS clean-up P0)

- **Problem.** User: "CORE_NEEDS does all the right things but slowly ... if it takes longer than 20 seconds for the building or unit to be
  built you are doing something wrong. A half built building is just a waste of metal." The spine's first nanos took 53-65 s and nothing
  reported it; the only timings were one-off `[LT] ... N s after it was queued` rows for a few labs.
- **Measure.**
  - eco_sim: every `finished` event (army too, with `team`, `by` = the starter's category, `m` = metal) -> `eco_sim.py build_times`:
    summary `slow20_n` / `slow20_m` / `slow20_<cat>` / `slow20_6min` (printed per run as `slow N (M by 6:00)`), `compare` rows
    `slow_*` / `bt_nano` / `bt_lab` per window, `report` table + `--slowest N --slow-until MIN`.
  - Real games: tracker `[TRK] build` every 30 s (`n_ / med_ / max_ / slow_<cat>`, `slow_m`, `cum_slow`, `cum_slow_m`);
    `find_weakness.py slow_builds`.
  - Build time = creation (frame placed / lab started) -> finished.  The walk or queue wait BEFORE a frame is placed is not in it.
- **Baseline** (CORE_NEEDS, eco_sim 6 seeds, `ecosim/runs/p0_base_20`): 450-523 slow builds per 20-min game, 11-13 by 6:00.
  Seed 1 by category: nano 180 (41k metal), mex 107, fusion 66 (238k metal half-built), army 58, wind 48, con 23, moho 18, lab 15.
  `army_baseline.py`: SHORT at 6:00 (0.45) and 16-20:00.

## 13. Three labs that only make scouts or rez bots (2026-11-29, CORE_NEEDS clean-up package C)

- **Problem.** CORE_NEEDS built a scout air lab, a scout vehicle lab (2 nanos each, past lane 4) and a rez lab on the line between 5:50 and
  7:20, while the spine's labs already make corfink, corfav and cornecro.
- **Root cause.** The scout wing could only claim scouts by builder id (`WG.ScoutLabs`). The rez floor had its own lab (`REZ_LAB`). Neither
  could ask the spine (lab_orders) for units.
- **Measure.** Metal in finished labs by 8:00, from eco_sim `finished` events with `cat == "lab"` (no new tool): labs that are not spine,
  line or nano-column labs should cost 0.
- **Before -> after** (6 seeds, `p0_base_10` -> `c_10`): 4,255 -> 2,870 metal in labs by 8:00; labs standing at 8:00 8 -> 5.
  The wing reaches the same strength by 9:00-9:30. Metal used at 10:00 580 -> 619 m/s.

## 14. The spine's first block opened late, out of the standing nanos' reach, and its first labs waited behind other labs (2026-11-29, CORE_NEEDS clean-up A)

- **Problem.** eco_sim CORE_NEEDS (`p0_base_10`, 6 seeds): the first spine block opened at 6:08 (mean), its first nano took 56 s (the con
  alone), the first two spine labs stood at 8:02 / 8:30, and 80 of 178 spine nanos + labs took over 20 s.
- **Root causes** (`bar_framework/slot_spine.lua`, `line_transition.lua`):
  - the block opened only after the line's SECOND vehicle lab + 20 s (`UpdateSpineOpen`, VP2), though its one con came from the first;
  - `GridAnchorToLine` tested block centres at 350 and `GridPickCell` then opened a different block (0:0, 650 from the vehicle lab's
    nanos) than the one that was in reach (0:1, 250 away); the nanos went up in blueprint order (front corner first);
  - `FIRST_VP` counted the adopted line labs, so it never forced anything; nothing kept other labs (the required air lab) out first;
  - the one con stayed on the block's next nano while a placed first lab had no builder; the next block waited for the grow gate.
- **Measure.** `python spine_start_report.py <run dirs>`: per seed, when block 1 opened, its nanos' finish and build times, the first two
  spine labs (type @ time), and spine nanos + labs over 20 s.  The P0 build-time stat (`slow20_nano` / `slow20_lab`) shows the same thing
  coarser.
- **Fix** (opt-in, on in CORE_NEEDS only): `GRID.CHAIN`, `GRID.FIRST_LABS`, `EARLY_BLOCKS 1`, line_transition `VP2 = false` +
  `SPINE_AT_VP`, lab_rules `SPINE_CON_PRIO` 143.  order_check identical for the other 7 bots.
- **Before -> after** (6 seeds, 10 min): block 1 open 6:08 -> 4:53; first nano 56 s -> 11-13 s (block-1 nanos max 56 -> 21-38 s);
  spine labs 8:02 / 8:30 -> 5:51 / 6:36, both vehicle labs 6/6; spine slow 80/178 (45%) -> 37/265 (14%); all slow builds by 10:00
  83.8 -> 67.5 per game.

## 15. Block nanos were built alone, and finished line cons guarded other lanes for ever (2026-11-29, CORE_NEEDS clean-up package B)

- **Problem.** Nano-column nanos took 40-100 s although standing nanos were often 48-192 away; every block session before T2 used an air
  con; a line con whose lane was done guarded another lane (HELP_LANES) for the rest of the game, at most 3 went to the spine; the block
  grew past its predicted length into the spine's offshoots.
- **Root causes.**
  - `blueprint_placer` hands a frame to nanos only at `NC_HANDOFF` (30% progress) and only with 3 nanos in range; the block's focus
    (`nano_cols/nanos.lua`) covered mex / wind / fusion / lab frames, never nano frames, and every in-reach nano was held at FOCUS by an eco
    frame.  So a lone air con (BP 55) built ~30% of each nano (~29 s) and often all of it (~96 s).
  - `CB.AddJob` without `kind` = air only (`con_broker` `Fits`).
  - `line_crew` HELP_LANES; `lane_air_lab` `LANE_CON_TO_SPINE` cap 3.
  - `MakeRowOK` cached a row's "yes" from before the spine's offshoots came; `nc.extent` assumed every column was built.
- **Measure** (`nc_measure.py <run dirs>`, needs `LT_CFG NC_MEASURE`: `[NCM]` rows + `[LAL] pool` rows): block-strip slow builds / slow
  nanos / nano median, nano rows whose first nano had a nano in reach, T1 sessions by air / ground, pool idle seconds, block rows past the
  extent and block centres within 200 of a spine block.  `eco_sim.py compare` `slow_*` (P0) for the whole base.
- **Before -> after** (6 seeds; before = CORE_NEEDS + NC_MEASURE only, `b_meas_10` / `b_meas_20`; after `nanocols_10` / `nanocols_20`):
  - block slow builds 10 min 51.5 -> 25.5, 20 min 382.5 -> 185; block slow nanos 18.5 -> 7.5 and 124.5 -> 38.
  - first nano in reach 125 of 158 rows -> every row.
  - past extent / near spine at 20:00: 10 / 8 -> 0 / 0.
  - whole-base slow builds (`compare` vs `p0_base_20`, `slow_all` per 2-min window): 8-10 68 -> 30, 10-12 90 -> 74, 12-14 96 -> 68, 14-16 95 -> 59.
  - T1 ground sessions 0 -> 2.5 (10 min) / 9.5 (20 min); air T1 sessions 49 -> 30 / 53.5 (the air fallback still does most: see the note).

## 16. The heavy push's rez bots never caught up with it (2026-11-30, CORE_v5)
- **Problem.** The Pounder wall with rez bots behind it was "unkillable" while the rez bots kept up, and stalled once they fell behind
  (user, game 8 vs CORE_T1G_NEEDS). Rez bots never waited: every one was always busy, ~1.1-1.5 per job, and the push lost 47 -> 19 Pounders
  and 26 -> 12 rez bots in 15:30-16:30 while it wanted 33.
- **Root cause** (three supply faults, all in the original CORE_v5):
  - only the stances' never-built 4% Thug share made the spine plan a T1 bot lab, so 2-3 stood all game; the line's rez lab and the starter lab
    are excluded from lab orders, so ONE bot lab served the push;
  - asked for more (heavy_push `LABS_PER` -> `slot_spine.SetLabMin`), the spine's slot-room trim ranks labs by comp share, and a requested lab
    has `REQUIRED_SHARE` 0.05: cut to 1-2 while the push asked for 4-6;
  - the push adopted only rez bots within `ADOPT_R` 2500, so the bots its own order built at labs further away fell into the reclaim pool
    (20-34 per game from 15:00 while the push was short).
- **Why nothing flagged it:** the tracker counts rez bots in total, not the push's; the push's want / have was only on the PUSH debug channel.
- **Fix** (heavy_push / slot_spine / lab_rules / stance_loader; CORE_v5 config):
  - `UNIT_SWAP = { corthud = false }` drops the Thug share;
  - `LABS_PER` 8 / `LABS_MAX` 6: forward bot labs, 1 per 8 rez bots wanted, placed nearest the push; SetLabMin labs sort first, past the trim, and
    the BLOCK_LAB_NANOS extra lab skips them (else built and eaten as surplus a second later);
  - a bot whose lab-order origin is `push:rez` belongs to the push wherever it was built; the push's rez order at tier "high";
  - escort `ESCORT_PER` 2 (sweep: 1 per 2 met the health targets; 1 per 1 and 2 per 1 shrank the push and lost, one game each).
- **Measure:** `[PUSH] health` row, every 30 s, always on (heavy_push `RezUpdate`): units of the pushing squads at >= 40% hp, total hp share,
  wrecks behind the front that went (median / p90 age), waiting and oldest, and the push's rez bots have / want.  Targets (user): most units
  above 40%, total >= 80%, wrecks raised in ~15 s.  Replay side: `push_watch.lua` (`replay_logs.py --extra push_watch.lua`): rez-bot deaths with
  killer and distance to the nearest Pounder, rez bots near / far from the Pounders every 10 s.
- **Before -> after** (vs CORE_T1G_NEEDS; before = sweep round 1, `runs_push/sweep_R2` / `sweep_R1`; after = round 2, `runs_push/sw2_R2`):
  - push rez have / want 13-15 min: 13-23 / 23-30 (R2), 20-22 / 27-60 (R1) -> 17-26 / 18-26 (R2);
  - T1 bot labs at 16:00: 3 -> 6;
  - health (after only, the row is new): units >= 40% 85-97%, total hp 79-93% -- met; wrecks: median 25-60 s, 30-60 waiting at 13-14 min,
    oldest 30-160 s -- NOT met (the open item: size the wreck want for 15 s, choose rez vs reclaim by wreck value);
  - still short late (17-19 min: have 16-29 / want 28-40, at the 6-lab cap).
