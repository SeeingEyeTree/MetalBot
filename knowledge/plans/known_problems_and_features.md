# Known problems and features (KPF): running checklist

Started 2026-11-22 from the review of 5 games vs people (`knowledge/sessions/human_games_2026-11-21.md`) and the fixes after it.

**How the numbers work.** Every item has one ID, `KPF n`, and keeps it for good, so "fix KPF 16" always means the same thing. KPF 1-20 are
the review's change-list numbers (`#n` in the session note; its "3b" is KPF 21). Anything found later gets the next free number, whatever
its section. When an item is done it moves to **Done** with its number. Code comments name the ID (`-- 2026-11-22 (KPF 6)`).

When a real problem is fixed, end the session with `/track-fix` (`knowledge/tracking_log.md`).

## Open

### Problems: caused losses or lost value
- [ ] **KPF 2. One big army, not a stream.** Batch reinforcement at every tier. When the enemy army is bigger than our biggest group, merge
  the groups into one push. Area defence never feeds a threat piecemeal. (G5: the army streamed in and lost 18k in a minute.)
- [ ] **KPF 3. A 15% eco floor in the share machine.** The `attack` node (share 1.0) leaves no eco.
- [ ] **KPF 4. Raids that trade badly keep relaunching.** G5: 420 metal killed for 8.7k lost vs Flash spam. Use the death ledger's trade
  per role and `bad_trade` to switch plan.
- [ ] **KPF 11. Commander kill doesn't commit** (G4, the "archon" game). All groups in range commit, spread on a ring, come from the
  weakest side, and stay out of tower range until the dive.
- [ ] **KPF 25. Fast raids get past a bigger army** (G3: 2x army, 26k eco lost to Flash). Partly KPF 2 / KPF 6.
- [ ] **KPF 26. The nano-column fill after the crews over-builds** (2026-11-22). BP:eco at 8-11 min was 1.80 in the real game (sim 1.65-1.76,
  1.42 without crews). The crews end at 300 m/s and the columns fill from nothing; T2 starts in the same window.

- [ ] **KPF 27. Too many T2 labs** (13.2k metal into labs at 8-11 min in the real game). *Part done 2026-11-22.* `knowledge/tracking_log.md`
  #2 has the root cause, the measure and the numbers. In CORE_v4:
  - **Line T2 bot lab off:** the legacy T2 bot lab on the line is off (`T2BOT_LAB` false); the spine makes its cons from its own labs.
    The module `line_transition/t2bot_lab.lua` stays, because about 20 other candidates (the frozen opponents too) still turn it on.
  - **Utilization gate** (`NC_T2_LAB_NEED`, user: "it should be based on utilization ... remove the max"): the first T2 air lab at
    `NC_T2_LAB_INCOME`. After that, one more only when every block lab is >= 50% utilized: lab + assisting BP vs the unit's build time
    / 2.5 s (`bar_framework/lab_util.lua`). One lab at a time, no cap. More air need = more fighters from the labs we have.
  - **Tracking:** tracker `lab_util` / `lab_util_t2air` / `t2air_labs`, and the `find_weakness` rule `lab_underused`. In one game the old
    rule ran 4 labs at 0.12-0.20 (flagged) and the new rule 1 lab (not flagged).
  - **Feed the lab, not more labs** (`NC_LAB_FEED` { R 400, UTIL 0.9 }, user: "add nanos around the lab ... increase the fill in the N cols
    around the air lab blocks"):
    - **Fill:** the nano fronts beside a planned or under-fed lab block fill the rows the `1010` pattern skipped within 400 of it first,
      also in T1. When those rows are full, the space is used up.
    - **No parking:** nanos within 400 of a busy lab are never parked.
    - **Guard:** they guard the lab at the spine-guard priority (eco hand-offs and the block's focus still come first).
    - **Log:** `[NC] T2 air lab utilization` now shows busy (share of time building) and fed (utilization while building).
    - **eco_sim:** the fill starts ~9:20 (was 11:10-12:17), peak utilization 0.38-0.45 (was 0.25-0.38), metal spent +2%.
    - **Real game 4** (before the planned-block fill): busy 0.8-0.95, fed only 0.08-0.16 (600-1400 BP of help; a T2 fighter needs ~4200).
  - **Real-engine sweep** (`knowledge/combat/lab_sweep.md`, `python lab_sweep.py`): a T2 air lab keeps scaling to ~40 nanos, and only ~37
    fit in its reach. A second lab helps only once the first is at its floor. Lab utilization now uses the measured floors (air 1.5 s,
    ground 2.0 s per unit, was a flat 2.5 s), so "50% utilized" for a T2 air lab is ~15 nanos.
  - **Scaling check** (2026-11-22, user: "force a signal where it would build more figs ... as long as the eco does not regress"):
    `ecosim/stress/air_demand.lua` forces 8000 of enemy air from 12:00.
    - **Two rule fixes it showed:** the block's only lab was the T2 con lab (`NC_CON_LAB`), so it made no fighter for 6 min. Now the con lab
      doesn't count for the utilization gate, and with no free lab a fighter lab comes while the labs are short of fighters
      (`mb.fighters`, published by lab_rules).
    - **Fighter cap:** `FIGHTER_MAX` 40 -> 1000 in CORE_v4 (no cap).
    - **Feed only on demand:** feeding the labs (`NC_LAB_FEED`) runs only while fighters are short and enemy air is known. Always-on it cost
      ~10% income at 16-20 min.
    - **Labs queue 3 deep:** the spine's army labs keep 3 units queued (`ARMY_QUEUE_MIN` 3, was 2).
    - **Results** (4 seeds, `--no-vacuum` so fighters add up): fighters at 14:00 94-143 with demand vs 64-90 without; the block gets its
      second (fighter) lab at ~13:00.
    - **Normal eco** (vacuum, 4 seeds): income 20:00 5238 vs 4966 for the session-start code, metal spent 1.30M either way.
  - **Open:** even the single lab runs at ~0.1-0.25 utilization (few nanos assist it, or its queue is empty). The 2.5 s per unit is a
    guess and should depend on the unit. It needs a game with early enemy air.

- [ ] **KPF 44. Spine labs: short of orders, not nanos** (2026-11-22, the tracker's `labs` row, game 4 vs CORE_v4_base).
  - **T1 labs** (`corvp` / `corap` / `corlab`) get 1.4-5.8k BP of help but sit at 0.16-0.5 utilization. A T1 unit is saturated well under
    1k BP, so they are idle about half the time: empty queues or the army budget. Their nanos are wasted while they wait.
  - **T2 vehicle labs** (`coravp`) are at 0.23-0.44 with 3-6k BP of help. Heavy units (Tzar) need ~20k BP at 2.5 s per unit, so the
    fixed target is probably too strict for them; it should depend on the unit.
  - **Sweep:** T1 ground labs saturate at ~10-15 nanos (2-3k BP), so spine T1 labs with 3-6k BP of help waste most of it
    (`knowledge/combat/lab_sweep.md`).
  - **Next:** a busy share per lab in the tracker row; then cap spine nanos per T1 lab at ~15, or keep the queues full.

### Features to build
- [ ] **KPF 5. Reactive plan / goal layer.** *Part done 2026-11-22: the tool system (`tools/`, `tool_editor.html`, arena `--set tools / counters`)
  and a logging-only goal stub (`goal_system.lua`, `[GOAL]` rows); see `knowledge/bots/goal_system_2026-11-22.md`.* Goals (`grow`, `raid`, `contain`, `defend`, `mass_attack`, `kill_com`, `air`) picked from
  existing signals + value windows; machine edges back from T2 / late; 2-3 new stances (hold / mass, bomber, anti-air). Needs KPF 28 first.
- [ ] **KPF 13. Scouts be annoying.** Flea / Rover raids on cons and winds; scout routes avoid known enemy radar (`EI.RadarCovers`); 2-3 air
  cons placing radar towers in dark areas.
  - **Noted 2026-11-24 (to do, user: "write it down"):**
    - **Scout by start box.** In `scout_lanes.lua` FIND, if the enemy ally team has a start box (`Spring.GetAllyTeamStartBox`; a box over 60% of the map
      counts as none), each scout first goes to its half of the box (split along the longer side), then the corner / lane sweep. `map_model` uses the
      box centre as the foe guess (`start_box`) before the mirror guess.
    - **Start boxes in the harness.** `bot_testing.start_boxes()` writes `StartRect*` on each `[ALLYTEAM]`: the map's real boxes from the 2026-11-21 22:05
      replay's script (team 0 x 0-0.25, team 1 x 0.75-1, full height; both default spawns are inside). `METALBOT_STARTBOX=off`, `square` (3000 round
      each spawn) or a half-size in elmos; none with `METALBOT_STARTPOS=map`); `single_client.render_script` uses it too.
    - **Dropped:** making `behaviors/shadow.lua` avoid enemy radar cover (user, 2026-11-24).
    - **Open:** not yet seen in a game (check the `[MM] enemy start box` row and `start_box` as the foe source).
- [ ] **KPF 14. T1 bombers instead of the proxy.** More T1 air labs in the nano cols, a `bomb_run` stance plan, bomb armies on the way.
- [ ] **KPF 15. T2 openers.** Spy bots / Roach (Vader) / Skuttles instead of Tzars + Tigers; Tzar lift micro; Pounder "oga bunga" labs
  (user to describe).
- [ ] **KPF 18. Simple enemy model.** Income estimate, composition, tech, last-seen army position / heading -> `mb.enemy`.
  - **Improve it (2026-11-24, user):** make this a better model, not just a first one. Add: what the enemy knows of us (KPF 45: have our raid
    groups and bombers been seen), their start box and spawn guess (KPF 13: `start_box` foe source), radar / jammer cover, AA and static
    defence, army value and heading with how old each sighting is, and a confidence per field. Today the pieces sit apart in `enemy_intel`,
    `threat_map`, the tracker and `game_state`; they should end up in one `mb.enemy` that the machine, defence and the goal layer all read.
- [ ] **KPF 20. Spread orders over frames** (QoL lag). *Part done 2026-11-22:* the macro tick runs 3 frames and the lab tick 41 frames
  after the unit controller's planning frames (`TICK_PHASE`, on in CORE_v4). Still open: spread a module's units over its period, skip an
  order identical to the unit's current command (only army_broker does), batch with `GiveOrderToUnitArray`; measure with `--profile`.
  *More done 2026-11-25 (speed pass, user: "making it faster is more important"):*
  - click_army `SPREAD_STRIDE` 4 (default on): each attack group's update runs 4 frames after the previous one, not all in the planning
    frame (`M.Step`, every frame). The behaviour host ticks at frame % 15 == 8 (was every 10 frames, on the planning frame).
  - click_army skips a claim repeating the unit's last one (same command / target, < 100 elmos, < 45 frames: `CLAIM_SKIP_*`).
  - Garbage: BPNear's per-unit `RaidTargets` rebuild cached per frame (`EI.Version`), focus fire pools its tables, one claim spec per unit,
    idle_value numeric grid keys.
  - eco_sim CORE_v5 20 min: unit controller 88 s -> ~55-60 s, garbage 6.8 -> 3.4 GB, worst frame ~100 -> ~75 ms (click_army 53-99 -> 33 ms).
    `METALBOT_LUAPROF=1` (eco_sim only) logs `[UPROF]` time / worst call / MB per subsystem.
  - Left: the other 1 Hz subsystems still share the planning frame (push, raid_response, area_defence, muster); the behaviour host rebuilds
    a record per unit per tick (stun_target keeps them, so they cannot be pooled as is).
  *Speed refactor 2026-11-25 (later; plan + diagnosis: tracking_log #7):*
  - Stage 1 (identical orders): min 13-18 of the benchmark replay 55.9 → 32.3 s. Measured with `python speed_bench.py run <demo> --out
    runs_speed/<tag> --digest` / `speed_bench.py report`.
  - Log channels (`bar_framework/log.lua`): team log 8.6 → 2.0 MB.
  - Stage 3 started: unit_runtime `FAST_REPLAN = false` (CORE_v5) drops the extra 10 / 20-frame planner passes (re-plan at 2 Hz).
  - Left:
    - area_defence threats / walls;
    - click_army's per-group UpdateAttack;
    - publish, threat_echo, push (idle_value), UnitDamaged's per-hit contact tables;
    - the world model / scheduler stages of the plan.
- [ ] **KPF 28. Systems blackboard, so a goal layer can see everything** (session note, "Can the systems talk to each other?").
  - Up: `mb.eco` (eco side state), `mb.owners` (army_broker value per duty), `mb.groups` (per click_army group), the death ledger's trade,
    combat strength.
  - Down: `WG.MetalBot.plan` (goal, posture, area, eco priority, commander target).
- [ ] **KPF 29. Crew tuning** (2026-11-22). The crew phase is short (sim ~1:20, real ~2:40), and the crews start only when the air lab
  stands (6:48 in the real game). They could start sooner.
- [ ] **KPF 42. A jammer beside the hidden commander** (2026-11-22, left over from KPF 10). The Cortex commander has no jammer in its build
  list (the sim logs "no jammer"), so a con has to build it next to the hide spot.
- [ ] **KPF 43. Move the transport users onto the broker's jobs** (2026-11-22, after KPF 30). The ferry, the crews and the sink lift
  still fly their own jobs on transports the broker gives them; their code can move onto one shared job queue.
- [ ] **KPF 46. Threats on our side of the map become PROBLEMS, and the goal system works on problems** (2026-11-24, user's note, pasted text
  cut off at "You need to consider distance and ..."; the rest is still to come from the user).
  - **The idea:** mostly a rename of the existing threats system (`defence/threats.lua`, cover_defence's model, the checklist), but each problem
    carries the type of enemy unit and our tools (KPF 5, `tools/`), so the best response can be chosen: distance and (the user's list continues).
    The goal system (`goal_system.lua`, `[GOAL]` rows) takes problems as its input, next to the enemy ROIs it ranks now.
  - **Evidence, the 2026-11-21 22:05 replay (Full Metal Plate 1.7, vs a person):** our scout reached the enemy's blitz at 5:07 and just died. It
    should have shadowed the group, not gone in.
  - **Shadow the group:** one scout is enough (scout a few and the rest follow from the count). It orbits the group at the edge of its sight and
    keeps at least one enemy unit in vision. Keeping the scout alive is the most important thing: it is one of the fastest ground units, so it
    should never die to light tanks.
  - **Why it matters:** a shadowed group's heading shows early that it is walking toward our base, so an attack is likely before it is a "threat"
    by value. area_defence already pulls units for a threat, but it forgets the group once it is out of sight; a shadow that follows it fixes that.
  - **Do:** turn the existing `shadow` behaviour (`behaviors/shadow.lua`) on for the scouts, check it in a game, and rework it: orbit instead of
    stand / patrol, never within the range of light tanks, hand its sightings to the problem list. (Earlier today's radar-avoidance idea for
    shadow was dropped, the orbit rework is the open item.) Links: KPF 13 (scouts), KPF 18 (enemy model), KPF 45 (has it seen us).
- [ ] **KPF 45. Track whether the enemy has seen our raid groups and bombers** (2026-11-24, user). Per raid group (click_army), and for bombers
  as a type: has the enemy ever had vision of it, in particular of it crossing the map? A group that was never seen can hit with surprise; a
  seen one has probably been answered. Same for bombers: has the enemy ever seen one (first sighting, where, how many)?
  - **What to record:** per group `seen_by_enemy` (first frame, where, by what: a unit in LOS, a radar dot, a structure) and a count of exposed
    frames; per bomber type `first_seen`. A group's `seen` resets when it is rebuilt or merged.
  - **How, in a real game** (we cannot read the enemy's LOS): estimate from what we know of the enemy, a group member within the sight of an
    enemy unit or structure in `enemy_intel` records (fresh ones), or inside a known radar's 2100 circle (`EI.RadarCovers`). Radar alone sees a
    dot, not the type, so keep `radar` and `los` apart. Our own losses to the enemy (a hit by something we never saw) also count as seen.
  - **How, in the test harness** (single client, godmode): the engine can say it exactly, `Spring.GetUnitLosState(uid, enemyAllyTeam)` (los /
    radar bits). Log the estimate and the truth side by side to check the estimate.
  - **Use:** a `[SEEN]` row per group / per bomber type, tracker fields, and later signals (`raid_unseen`, `bomber_unseen`) for the machine and
    the goal layer: a raid that was seen goes for a different target or waits; a bomber never seen is worth saving for the first strike.

- [ ] **KPF 47. Heavy group (Pounder push) control: good enough, could be better** (2026-11-25, user: "heavy group control could use some
  refinement ... it is clearly good enough but it could be better").
  - **What exists:**
    - `bar_framework/heavy_push.lua` (unit_runtime `HEAVY_PUSH`, on in CORE_T1G): Pounder squads of 3-5 gather 400 in front of the spine's
      lab nearest the enemy;
    - they attack-move all the way to the best target that is not behind them, then the enemy start, in an arc (footprint + 32 apart, ends
      150 forward), with `range_kite` as the stance behaviour;
    - lab_rules `PUSH` keeps them at 6% -> 25% of the army as the spine's front lab nears the enemy, front labs first (`NEAR_K`);
    - wall `HANDOFF`: lighter walls, the surplus goes to the push.
  - **Result:** the 22-min game vs CORE_T1G_BLITZ (2026-11-25) was won by commander kill at 22:01; the squads killed 270k for 21k lost.
  - **To refine:**
    - squads get going late (first at ~11:30, the share follows the spine's distance);
    - no coordination with the raid groups (pull the defenders apart, hit the same area);
    - target choice is value / distance only (no defence-in-time, no turning away from a lost fight: they never retreat by design);
    - no answer to air;
    - a 1-unit squad merges only within 1.5k;
    - the arc is re-planned from the centre every second (units can swap ends when the heading turns sharply).
- [ ] **KPF 49. Enemy scouts that attack are ignored** (2026-11-25, user, playing vs CORE_v5 / CORE_T1G: "the bot does not respond to scouts
  attacking it at all. I was able to kill many cons with just some scouts"). Part of a larger look at the early game the user wants to do.
  Leads, not checked yet:
  - area_defence's "worth answering" floor (`THREATS.MIN_VALUE_INC_S` 3 s of income, `MIN_VALUE_FLOOR` 25) grows with income, so a few
    armed scouts (Rascals, Fleas) fall under it.
  - Scouts are discounted unless within `SCOUT_RAID_R` (900 in CORE_v4 / T1G) of an area member. Cons out on the line, the nano-column
    fronts or a spine block may be outside every area.
  - Nothing makes a con under fire flee or ask for help; there is no measure of cons lost to scouts. The tracker has `lost_to_scouts_mv`
    (2026-11-24 tempo fields): start from it.
- [ ] **KPF 50. The nano-column block stalls when the T1 air plants answer raids** (2026-11-26, CORE_T1G_AIR game 9 vs CORE_T1G).
  - **What happened:** the block's mexes stayed at 103 from 7:30 to 10:00 with no losses (CORE_T1G: 103 -> 208), and income at 10:30 was 279 vs 528.
    Only T1 air cons build the block. They come from the one or two T1 air plants, which spent 7:00-9:00 on Shurikens / Valiants for raid answers.
    `CON HOLD` also skips air-con orders while the air labs answer a raid, and the block had 0-10 air cons vs CORE_T1G's 3-27.
    In game 8 the cons came first (31 vs 20 at 10:00) and the game stayed even. This is the main source of game-to-game spread: an early raid at
    the wrong moment costs half the income 3 minutes later.
  - **User: "Air cons are really just a convenience. Bot cons can do the same thing and are less vulnerable.** T2 eco you kind of need air cons
    since you are building buildings that are blocked off from all ground paths."
  - **To do:** let T1 bot cons (from the spine's bot labs) build the block's T1 rows; keep air cons for T2 cells with no ground path. Add a measure:
    air / bot cons on the block vs wanted, and the mex count flat for 60 s with no losses.
- [ ] **KPF 51. The spine needs work** (2026-11-26, user, watching CORE_T1G_AIR: "This was more of a spine problem than anything else ... The spine
  could use some work").
  - Seen in CORE_T1G_AIR games 7-10: the labs ran at 14-30% (`lab_util`) while metal floated (165k banked at 20:00 in game 8, income 1.2k -> 3.3k m/s
    from 17:00); the spine's labs and nanos grew far slower than the income.
  - The spine's reclaim of labs the plan drops waited RECLAIM_DELAY (30 s) and a free con (now `FAST_CLEAR`, `RECLAIM_ON_STALL`, `[SLOT] ... reclaimed
    N s after it became surplus` rows).
  - `GRID.PULL = "home"` (grow round the base) is new and only seen in a few games.
  - Game 13 (CORE_T1G_AIR vs CORE_T1G_CLOAK): from 19:06 the spine "wants 31 more coraap" (free slots 21, wide) and built none in 6 minutes; the T2
    air came only from the nano columns' reserved lab spots (9 labs).  A spine T2 air plant needs a T2 air con; check who places it.
  - Same game: 11 labs stood surplus for up to 347 s after the burst -- clearing needed a spine con in range even with `FAST_CLEAR`.  Fixed
    (nanos in reach are enough; a clear whose lab is gone is done).

### To verify (not seen yet)
- [ ] **KPF 31. Spine nanos pulled by the crews:** every pull so far came from the line; check that the spine rebuilds them.
- [ ] **KPF 32. Reclaim from `GetUnitResources`:** it worked in a replay rebuild (rez bots 85.7 m/s at 10:30); confirm in a live game.
- [ ] **KPF 33. Wind chain resilience of the row gap:** a combat-arena test (give a block, kill one wind, count the deaths).
- [ ] **KPF 34. The 1.4 BP:eco flag threshold for real games:** re-check over a few more results (they now carry `[LED] spend` rows).

### Tooling / harness
- [ ] **KPF 39. Replay rebuilds:** G1 / G3 kept no bot decision rows and no attributed spend (`explained=0`); the cause was not chased.
- [ ] **KPF 41. Single-client mode doesn't keep the per-team logs.** Only `bot_echo` tags survive; `[NC]` rows need a replay rebuild.

## Done
- [x] **KPF 1. Proxy off by default in CORE_v4.** It was useless or lost the game in every game vs people. `CORE_v4_proxy` keeps it.
- [x] **KPF 6. Early defence answers scouts and small raids** (2026-11-22). G2: Rovers killed ~30 eco + 6 cons unanswered, because a scout
  counted 0.1 of its cost against a 120 floor. Now (`defence/threats.lua`, on in CORE_v4): a scout within 900 of the eco counts its full cost
  (`SCOUT_RAID_R`), and the floor is 3 s of income, between 25 and 120 (`MIN_VALUE_INC_S`, `MIN_VALUE_FLOOR`). The answer is still the home
  garrison (the first 3 units leave on the opening raid). Not yet seen in a real game.
- [x] **KPF 7. Wind spacing** (`NC_WIND_ROWGAP`): a 16-elmo gap between wind rows, 18 winds a block. No measurable eco cost in the sim.
- [x] **KPF 8. Nano columns start lighter: leapfrog crews** (`NC_LEAP`, `nano_cols/crews.lua`): 3 flown nanos + 1 air con per front.
  - The crews are filled by pulling line / spine nanos (rebuilt there), and the transports are ordered up front.
  - One more front opens once most crews work, and the columns fill at 300 m/s.
- [x] **KPF 9. Ground AA moves toward bombers** (2026-11-22). Before, only the 8-bomber "rush" sent ground AA at a raid. Now (on in CORE_v4):
  the base AA screen MOVEs up to 900 toward enemy bombers / gunships seen within 1500 of its post (unit_runtime `AA_CHASE`), and a raid
  group's aa element leans its post up to 700 toward them (`support/aa.lua` `CHASE_R` 900). New: `EI.AirGroundNearest`.
- [x] **KPF 10. The commander hides** (2026-11-22; `CMDR_HIDE`, on in CORE_v4). Once its lane is done and the nano-column block is placed,
  it retires to the long side of the block farthest from the enemy (in nano reach), builds 2 AA there, cloaks only while an enemy is within
  1400 (100 E/s standing; `commander_guard` `CLOAK_NEAR_R`), and still evades. eco_sim: retires at ~6:05. The jammer is KPF 42.
- [x] **KPF 12. Opener checked.** Keep the current 2 mex + 2 wind + lab. A 1-wind-then-lab opener might be better but needs a whole
  build-order change: not worth it right now (sweep `ecosim/sweeps/opener1.json`; option `STARTER_BP`).
- [x] **KPF 16. Rez bots only when reclaim pays** (2026-11-22). The floor made `REZ_BASE` + army / 15 rez bots from the start frame with no
  wrecks at all. Now each floor bot needs 2x a rez bot's cost of wreck metal in the rez broker's zone (lab_rules `REZ_FLOOR_PAYS` 2, CORE_v4).
  The broker's own demand (wrecks + repair) is unchanged.
- [x] **KPF 17. `replay_analysis.py` reports metal used** (spent) next to produced, at the end and at each checkpoint (2026-11-22).
- [x] **KPF 21. The line grows in 3 directions** (`ROW_FAN`): side rows + rows running back past the starter, nearest the lab first, no
  enemy-side penalty. eco_sim income 8:00 202 -> 285, 20:00 4132 -> 5042.
- [x] **KPF 22. One T2 air lab first** (`NC_LAB_ONE_FIRST`). The second comes when wanted (see KPF 27).
- [x] **KPF 23. Tracking for build power vs eco** (`knowledge/tracking_log.md` #1):
  - the measures are eco payback and BP:eco;
  - the ledger's build power is a whitelist (nanos / cons / labs / decoys; not rez bots, minelayers or spies), with reclaim logged apart;
  - the `find_weakness` rule `bp_overbuilt`;
  - the `/track-fix` end-of-session habit.
- [x] **KPF 24. `game_mechanics.md` updated:** commander cloak costs, radar 2100, jammers, wind blast and spacing, spy / rolling bomb /
  Skuttle stats, measuring eco on metal SPENT.
- [x] **KPF 30. Transport broker** (2026-11-22, user: "one system that handles it"). `bar_framework/transport_broker.lua` (`WG.TransportBroker`,
  shared by the macro and unit widgets) is the one owner of every air transport: Claim / Release / Sync / Take / Free, and `Carry(uid, x, z)`,
  the front door to the air lift's job queue. The nano-col ferry and crews (prio 50), the sink lift (40) and the air lift (10) claim through
  it. `[TB]` rows log who holds how many. Their own job code is KPF 43.
- [x] **KPF 35. 20-min games got cut short by the wall clock** (17:55 and 19:58). The default `--duration` now counts the first 10 game-min
  at 80 frames/s and the rest at 30 (20 min -> ~1125 s, was 750 s).
- [x] **KPF 37. The 7 test suites broken by the stance move** (`test_raid_bot`, `test_fsm`, `test_stance_export`, `test_defence_bot`,
  `test_dragon_eco_bot`, `test_line_bomb`, `test_raid_plan`) were deleted (user 2026-11-22: they did not test anything meaningful).
- [x] **KPF 38. `deploy.ps1` no longer lists stances that no longer exist** (the whole `stances\` folder is copied anyway).
- [x] **KPF 19. The nil `GetUnitDefID` errors were replay-rebuild only** (2026-11-27). None of the 46 harness results from 11-13 .. 11-27 and none
  of BAR's live infologs (`data/log`, 347 files; other bar_framework errors do show there) has an error from `unit_runtime.lua` or `air_lift.lua`.
  The air lift's one (a transport with no def, `UnitDefs[nil].name`) is now skipped; the old `unit_runtime.lua:972` line no longer exists as such.
- [x] **KPF 36. eco_sim same seed, different game** (2026-11-27). Only with live armies: CORE_v5 `--no-vacuum` seed 1 split at 9:20 (574k vs 625k
  metal produced by 20:00); vacuum runs matched exactly (3 of 3). Cause: LuaJIT's `pairs` order changes per process. `eco_sim.py run
  --deterministic` (sweep base `"deterministic": true`) turns on the fixed `pairs` order `order_check` uses: 2 of 2 identical, ~2.5x slower.
  The fixed order also gives a different game from normal mode (865k vs ~600k no-vacuum, 905k vs 573k vacuum), so compare runs made in the
  same mode only.
- [x] **KPF 48. Rez bots never walk past a wreck** (2026-11-27; user: "it is just wrong for a rez bot to walk past a wreck ... walking further
  into the fight to try and get a better wreck might just lead to getting nothing"; "if it ain't broke don't fix it").
  - **What changed:** `rez_broker` `NEAR_R` / `DETOUR` (opt-in; CORE_v5 400 / 300). A wreck within NEAR_R of the bot, or at most DETOUR off its way
    to the best-scored wreck, comes first (nearest first) and the best one is queued behind it. A bot still walking switches to such a wreck when
    one appears, so its target only gets nearer (no flip-flop).
  - **Unchanged:** the metal / distance score when nothing is on the way. `SHARE_METAL` still caps the bots per wreck: they share a big wreck
    and spread over small ones instead of piling onto the nearest.
  - **Check:** one 15-min game vs CORE_T1G: no errors, `[RB] onway=118` by 14:38 (CORE_T1G, off: 0). `[RB]` is now kept in `bot_echo`.
  - **Repair** was not changed: it exists (prio 50, under wreck 60) and fired (`repair=1` at 12:38). It takes the friend missing the most
    value (mobile x3) within `REPAIR_RADIUS` of the bot (`RC.DamagedFriend`): local already, not strictly nearest.
- [x] **KPF 40. Stats tracker mislabel:** in a replay rebuild our own commander was counted as an enemy (`first_enemy_near_base def=corcom`
  at 3:27 in G2). The tracker now takes the ally team of the team it logs, not of the local player.
