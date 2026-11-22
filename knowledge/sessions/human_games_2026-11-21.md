# CORE_v4 vs people, 5 games on Full Metal Plate (2026-11-21): review + change list

Replays: BAR `data/demos/2026-11-21_20-52 .. 22-05` (the five Full Metal Plate games). Bot logs were rebuilt with
`replay_logs.py --bot-team N` (deployed widgets from 11/20 = the code that played). G1/G3 rebuilds kept only tracker / ledger rows
(the decision rows did not come back; cause not chased). Metal SPENT comes from the replay's team stats (`metalUsed`).
Status: the list below is the plan; nothing is implemented yet.

## The games (replays in BAR data/demos, logs rebuilt with replay_logs.py into the scratchpad)
| # | Opponent (skill) | Result | Notes so far |
|---|---|---|---|
| G1 20-52 | varunda (34) | won 26:51 | income 2x by 5:00, 10x+ by 16:00 (1231 vs 166). 78k of our eco+BP died vs 45k of theirs -- per the user that was **bombers**, little to do about it beyond AA (items 9, 13) |
| G2 21-15 | _Opal_ (39) | won 9:03 | from 3:27 enemy **Rovers (armfav)** killed ~30 eco buildings and 6 cons (1.3k; tracker killers `armfav:21/7`) with no answer -- scouts ignored by home defence (item 6). The tracker's `first_enemy_near_base def=corcom` at 3:27 is a mislabel (no commander came; user). Enemy commander died 7:49 |
| G3 21-25 | slimegirl3 (28) | won 17:24 | **the "300% army lead and still eco damage" game (user).** Metal spent ahead from 5:00, 2x by 15:00 (261k vs 117k). Our army ~2x theirs 11:00-14:00 (10-11k vs 4.5-6.4k), yet eco losses jumped twice: 11:00-11:30 2.2k -> 12.1k (Flash kills 89 -> 170, their commander 24 kills, Rovers/Fleas) and 13:30-14:00 13.9k -> 25.9k (almost all Flash). Fast Flash raids get past a bigger army: the army is out raiding and area defence answers late / piecemeal (items 2, 6) |
| G4 21-43 | slimegirl3 (34, Cortex) | lost 22:57 | ("the archon game": the commander-kill note, item 11, is from this game)  metal SPENT: -7% at 4:00, ahead 5:00-7:30, even at 10:00 (60.4k vs 62.2k), then -12% at 13:00, -15% at 15:00 (180k vs 212k). Produced-metal numbers overstate her lead (she banked 22-26% of it 7:30-10:00). Forced proxy at 8:00 borrowed 3 spine cons for 6 min, 3 died in the convoy at 12:19, landed 14:09 -- the spend gap opens exactly then; eco losses 17k -> 94k from 15:00 to 19:00, metal-stalled from 17:00 |
| G5 22-05 | BM_akumar6 (57) | lost 17:01 | see below |

**Measure on metal spent** (`metalUsed` in the replay's team stats; `replay_analysis.py` reports only produced -- add it). People
over-build mexes and bank, so produced metal overstates their eco.

Opener (user question, slimegirl games), metal spent: 3:00 3125 vs 3121 (G4) / 3090 vs 3193 (G3); 4:00 5922 vs 6358 / 5676 vs 5831
-> about even (3-7% behind at 4:00), not a 1k gap; the gap in produced metal was mostly her bank. Their first army came 1:05-2:39,
ours 3:47+ (army share 0 until 4:00, `open` node). Small item, not a priority.

**G5 (akumar), confirmed from logs:** we out-spent him all game (65.4k vs 51.6k at 10:00, 158k vs 130k at 15:00) and army value
roughly even to 14:00 (28.8k vs 31.3k), then lost 18k army + 48k eco in 14:00-15:00 and the game. Causes:
- Forced proxy at 8:00 (7040,640). From 8:35 area_defence declared it an area and fed borrowed army to cover each 1-10-Flash
  enemy group near it (`[DEF] ... -> proxy ... UNCOVERED`); new units went in as proxy reinforcements (`PROXY: 3 new units -> proxy
  group #4`). = the stream the user saw.
- Raid groups traded terribly: groups #2/#3/#5 killed 420 metal for ~8.7k lost (`[CK] end (group spent)` rows); group #1 evaded
  for 2 min then died with 0 kills. Almost every loss was to armflash (Flash spam beats Gators/Incisors).
- The share machine went to `attack` (1.0 share, no eco) 5 times (6:27, 8:12, 10:21, 12:30, 14:22) -- the threats were real; the
  stance never reacted (still raid_brutes_wall at 15:00). 14:22: 14.4k enemy near base, army already spent.

## Verified against code (user notes)
- **Scouts / small raids ignored** -- true: `defence/threats.lua:18-19,89,128` (`SCOUT_WEIGHT 0.1`, `MIN_VALUE 120`, air skipped);
  first 3 units are free raiders (`MECH.HOME_GROUND_AFTER = 3`, `unit_runtime.lua:2390`), `HOME_DEFENCE.EARLY_MAX = 0`;
  raid-group units can't be borrowed (`defence/army.lua:176`). 1-2 early T1 bots or scouts get no army answer.
- **Lashers don't go to bombers** -- `support/aa.lua` follows the group + SET_TARGET in range; base screen FIGHTs on fixed posts;
  only an AIRDEF "rush" (>= 8 bombers / 1200 value) sends ground AA to the raid (`unit_runtime.lua:1252-1260`).
- **Rez floor ignores reclaim** -- `lab_rules.lua:1047-1055` floor `REZ_BASE + army/15` from 5:00 even with 0 wrecks.
- **Scouts and enemy radar** -- `EI.RadarCovers` exists (`enemy_intel.lua:459`), nothing calls it.
- **Winds chain** -- nano-col wind block is 6x4 at 48 pitch = touching (`nano_cols/layout.lua:29`); line winds have 16 gaps.
  windboom: AoE 180 (r 90), 89 dmg, edge 0.75; wind hp 196 (arm) / 220 (cor) -> 2-3 neighbour deaths kill a wind.
- **Nano cols BP:eco** -- fixed geometry, not income: 18 nanos (36 after T2 fill) per block row vs 4 blocks of 15 mex / 24 wind
  (`layout.lua`, `NC_NANO_PATTERN "1010"`, `NC_NANO_COLS 3`); only parking (`nanos.lua:146-172`, min 30% active) follows share.
- **Line expands one way** -- lanes b+x only, rows stack b-z (`line_crew.lua:49-54,294-326`).
- **Commander** -- `CMDR_TO_SPINE` parks it behind the spine and switches safety off (`macro_runtime.lua:657-694,1067`);
  `CMDR_CLOAK false`; retire path (jammer + 2 AA, `commander_guard.lua:9-16`) never fires.
- **Proxy** -- on via `PROXY` (macro_controller:49), `PROXY_ARMY`, `LRPC` (unit_controller:37,40).
- **T1 bombers** -- none in normal play; `bomb_run.lua` exists, needs a stance `plan.bomb_run`; one T1 air lab max in nano cols (`NC_T1_AIR_LAB`).
- **Big attack** -- click_army is built for several attacks at once; batch reinforcement only in the T1 wall stances; T2/T3 trickle
  into `WeakestAttacker()`; no "mass up" mode.
- **Strategy layer** -- `v4_demons`: start -> start_brutes (income 250) -> t2_raid (min 8 & income 500) -> late (T3), no edges
  back, no enemy signal moves the stance. Share machine reacts only to home threats. ~60 unused signals exist (enemy tech,
  air labs, eco_ratio, trade, av rates).
- **Possible live bugs (seen in the replay rebuild, unconfirmed live):** `unit_runtime.lua:972` (scouts subsystem, table index
  nil, from 0:00, 321x) and `air_lift.lua:154` (291x from 5:50): both a nil `GetUnitDefID`. Cheap nil-guards; check a live log.

## Can the systems talk to each other? (user question)
**The pipe that exists:** unit widget -> `WG.MetalBot` (~40 fields, once a second: army value/count, threats, raid, intel
(`EI.Summary`), defence/cover, trade, airRaid, raidAir, rez, support, scoutWing ...) -> `game_state.Collect` (macro widget,
`macro_runtime.lua:1075`) -> ~80 named signals (`signals.lua`) -> the FSM -> outputs **only stance + army share** (`WG.Strategy`),
which the labs and unit_runtime read. Plus point channels (`WG.LabOrders`, `WG.AirLift`, `WG.ScoutNet`, `WG.ProxyBase`, ...).
Documented in `bar_framework/WG_CHANNELS.md` (only `WG.CapMode` is undocumented).

**Gaps a central planner would hit:**
1. **The eco side publishes almost nothing.** game_state reads raw resources; nano parking, active/parked BP, fronts and what is
   being built next, con allocation, lab queues, eco forecast are module-local (only `blobs`, `airAlarm`, `supportHold` come from the macro side).
2. **Who owns which unit is private.** army_broker (`Claim/Duty/RoleOf/Roster`) lives in the unit widget and is not published;
   the planner can't see "raids 12k, defence borrowed 3k, proxy 5k, support 2k".
3. **Per-group army state is private.** click_army has `Groups()/State()/TradeSummary()` but only `trade` and totals reach mb --
   not each group's target, mode (evade/dive/orbit), value, losses, kill rate.
4. **Logging-only knowledge:** death_ledger ([DTH] role trade per minute) and combat_strength (army strength vs enemy) are never published.
5. **Enemy model is counts.** `EI.Summary` + av_rates; enemy income is a lower bound from seen mexes; no composition/tech/intent estimate.
6. **No command channel downward.** The plan can't say "mass up", "hold here", "defend home only", "kill the commander", "build AA",
   "move the commander". The levers exist as module APIs (`CA.SetMode/SetSurvive/Retask`, `AD.Declare`, `ScoutNet.RequestScout`,
   `LabOrders.Request`) but are wired at config time in unit_runtime, not by a goal.
7. **Each system decides alone** (area_defence borrowing, proxy retask, raid launch, eco bursts) -- G5's stream is the result.

**Fix (before a goal layer):** a blackboard both ways.
- Up: `mb.eco` (macro side: income, forecast 60 s, active/parked BP, nanos parked, fronts, labs busy/idle, cap), `mb.owners`
  (army_broker value per duty), `mb.groups` (per click_army group: value, mode, target, losses, kills, age), `mb.trade`
  from death_ledger by role, `mb.strength` (combat_strength own vs enemy).
- Down: `WG.MetalBot.plan` = `{ goal, posture = split|mass|hold|home, area = {x,z,r}, ecoPriority, comTarget }` written by the goal
  layer; each module reads its part as an opt-in option (default = today's behaviour). Schema in `wg_channels.lua`, doc in WG_CHANNELS.md.

## Change list (ranked by impact seen in the games; each = config/opt-in on CORE_v4, per the house rules)
**Status 2026-11-22.** Done: 1 (proxy off), 3b (3-way line), 7 (wind spacing), 8 (nano-col BP: leapfrog crews), 20 (scoped only),
plus the tracking measure (knowledge/tracking_log.md #1). 12: decided not now. Everything open, and the new leads found while fixing,
is in the running checklist **`knowledge/plans/known_problems_and_features.md`**.

**Tier 1 -- caused the losses**
1. **DONE 2026-11-21: proxy off by default in CORE_v4** (`PROXY` / `PROXY_ARMY` / `LRPC` = false; the old settings are kept as `-- was:`
   comments). **Proxy off** (G4 cons, G5 stream). `PROXY` -> false (`candidates/CORE_v4/macro_controller.lua:49`), drop
   `PROXY_ARMY` and `LRPC` (`unit_controller.lua:37,40`). `CORE_v4_proxy` stays frozen for later.
2. **One big army, not a stream.** click_army "mass" posture: batch reinforcement at every tier (`plan.batch` in t2_raid/t3_demons),
   a merge rule (when the enemy army near our groups > our biggest group, pull groups to one rally point and launch together),
   and a cap on groups out vs enemy army value. Area defence: never feed a threat piecemeal (send >= need or nothing).
3. **Eco floor of 15% in the share machine.** The `attack` node (share 1.0) was probably needed (user); it just leaves no eco.
   Cap the army share at 0.85 in every node (`ARMY_SHARE_MAX` 0.8 is already there; make `attack` respect a 15% eco floor).
3b. **DONE 2026-11-21 (`ROW_FAN`, on in CORE_v4; eco_sim 4 seeds: income 8:00 202 -> 285, 12:00 658 -> 884, 16:00 1768 -> 2962, 20:00 4132 -> 5042; army spend up too; but the metal bank floats from 16:00, 108k at 18:00 / 301k at 20:00 -- the late spend capacity is now the limit).** The line grows in 3 directions (user: Tier 1). Today lanes run b+x only and rows stack b-z (`line_crew.lua:49-54,294-326`,
   `ROW_BOTH = false`); grow lanes both ways along the line and rows on both sides away from the enemy lane, checked in eco_sim.
4. **Raids that trade badly keep going.** G5 groups killed 420 for 8.7k. Use the death-ledger trade per role + `bad_trade` to switch
   stance (hold / mass / T1 bombers) instead of relaunching the same raid.
5. **Reactive plan (the user's "overarching goal").** A small goal layer next to the FSM: goals `grow`, `raid`, `contain`,
   `defend`, `mass_attack`, `kill_com`, `air` picked from existing signals (enemy_vs_army, eco_ratio, trade, enemy_air_labs,
   enemy_t2_labs, def_margin, av rates) + value windows (knowledge/plans/support_and_windows_2026-11-02.md). It writes
   `WG.MetalBot.plan`; stances become what each goal builds. Needs the blackboard above first. Start as machine edges back from
   T2/late + 2-3 new stances (hold/mass, bomber, anti-air), then the goal layer.

**Tier 2 -- lost value / leads**
6. **Early defence:** count scouts and 1-2 unit raids (`threats.lua` `MIN_VALUE` -> scaled by game time/income, `SCOUT_WEIGHT`
   up early), `HOME_DEFENCE.EARLY_MAX` > 0 so the first Grunts stay and move to intruders (G2: Rovers killed ~30 eco + 6 cons from 3:27 unanswered; G3: Rovers/Fleas in the 11:00 raid).
7. **DONE 2026-11-21: `NC_WIND_ROWGAP`** (on in CORE_v4): 6 winds across touching x 3 rows with a 16-elmo gap between rows = 18 winds a
   block (was 24; blueprints/general/nc_wind_block_rowgap16.lua). eco_sim: no measurable eco cost. The chain resilience is still unmeasured
   (combat arena test open). **Wind spacing in nano cols** (`nano_cols/layout.lua:29`): 1-cell (16) gaps at least, or a checkerboard so each wind has <= 2
   neighbours within the 90 blast radius; check in the combat arena (`/give` a block, kill one). Re-tune the block's count in eco_sim.
8. **DONE 2026-11-22: the user's design, leapfrog crews (`NC_LEAP`, nano_cols/crews.lua, on in CORE_v4).**
   - **Crews:** 3 flown nanos + 1 air con per front. Crews are filled by pulling line / spine nanos (rebuilt there) up to 8.
   - **Transports:** ordered when the block opens.
   - **Fronts:** one more opens once most crews work.
   - **Fill:** the columns fill at 300 m/s.
   - **Also:** one T2 air lab first (`NC_LAB_ONE_FIRST`), and crew nanos GUARD their front's con (in the engine a set-down nano sits idle).
   - **eco_sim:** at both shares, metal spent is ahead to 10:00 and about even after.
   - **Real games vs CORE_v4_base:** won 2 of 2 (both cut short by the wall clock). 5-8 min BP:eco 1.20 vs 1.96.
   Original item: **Nano-col BP:eco** -- user will design the new method; until then expose the ratio as an option (`NC_NANO_PATTERN`, a
   per-row nano cap tied to income x (1 - army share)) so the new method is config.
9. **Lashers to air:** aa element and base screen MOVE toward bombers / air-to-ground units within ~1500 (not only the 8-bomber rush).
10. **Commander:** after the opening move it into the nano cols, build a jammer next to it, cloak when enemy is near
    (`CMDR_CLOAK`, `commander_guard` retire path: jammer + 2 AA, `CMDR_RETIRE_FRAME`), keep evasion on at the spine.
11. **Commander kill:** when `CommanderTarget` fires, all groups in range commit, spread on a ring (flanking bonus), approach from
    the side with least static (HOLE_FIND), and stay out of tower range until the dive; don't need survive-mode 0.15 guard.
12. **DECIDED 2026-11-21: not now.**
    - **Sweep** (`ecosim/sweeps/opener1.json`, `STARTER_BP` option): the current 2 mex + 2 wind + lab spends the most by 6:00. 1 mex + 1 wind
      + lab is ~2% behind (noise); lab first loses 13%.
    - **User:** a 1-wind-then-lab opener might be better, but it needs a whole build-order change. Not worth it right now.
    Original item: **Opener:** on metal spent we are about even to 4:00 (3-7% behind). Low priority; maybe an earlier first army (they had units
    at 1:05-2:39, we have share 0 until 4:00) -- ties into item 6.

**Tier 3 -- smaller wins**
13. **Scouts be annoying:** a few Fleas/Rovers raid cons and winds; scout routes avoid known enemy radar (`EI.RadarCovers`, 2100 r)
    until a dive; 2-3 air cons placing radar towers in dark map areas (replaced when lost) so unseen areas aren't low threat.
14. **T1 bombers instead of the proxy:** T1 air labs in the nano cols (`NC_T1_AIR_LAB` allow > 1), `bomb_run` plan in a stance,
    bomb armies on the way.
15. **T2 openers:** spy bots / Roach (Vader) / Skuttles as the first T2 units instead of Tzars + Tigers; Tzar lift micro revisit;
    Pounder "oga bunga" labs (a Pounder-only lab that dumps a blob -- user to describe).
16. **Rez bots only when reclaim pays:** floor only when `mb.rez.reclaim` >= e.g. 2 x rez bot cost (`lab_rules.lua:1047`).
17. **replay_analysis.py: report metal used** (spent) next to produced, and judge eco on spent from now on.
18. **Simple enemy model:** income estimate from seen mexes + production rate (av_rates), comp shares, tech, last-seen army
    position/heading -> `mb.enemy`.
20. **Scoped, not done.** **Spread orders over frames (QoL, user saw more lag than normal).** 20 modules tick on `frame % 30 == 0` and the %60/%300/%900/%1800
    ones land on the same frames, so most planning + orders hit one frame a second. 46 files call `GiveOrderToUnit` directly; only
    army_broker skips repeats (`ORDER_MIN_INTERVAL` 90). Fix: give each module a phase offset (`frame % 30 == phase`), spread a module's
    units over its period (uid % period), skip an order identical to the unit's current command (same cmd + target within ~32),
    and batch identical orders with `GiveOrderToUnitArray`. Measure with `--profile` `[PROF]` rows / order counts before and after.
19. **Bug guard:** nil `GetUnitDefID` in `unit_runtime.lua:972` and `air_lift.lua:154` (check a live infolog first).

"The archon game" = G4.


## Corrections from the user (same day)
- The "300% army lead and still eco damage" game is **G3**, not G1. G1's eco/BP losses were bombers.
- G2 had no enemy commander walk-in: the damage was Rover scouts. The tracker's `first_enemy_near_base def=corcom dist=377` at 3:27
  is a mislabel -- a `corcom` 377 from our own start is almost certainly our own commander slipping into the enemy list
  (`metalbot_stats_tracker.lua:684-714`, seen in a replay_logs rebuild; check whether live games do it too).
- "The archon game" = G4.
