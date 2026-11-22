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
- [ ] **KPF 14. T1 bombers instead of the proxy.** More T1 air labs in the nano cols, a `bomb_run` stance plan, bomb armies on the way.
- [ ] **KPF 15. T2 openers.** Spy bots / Roach (Vader) / Skuttles instead of Tzars + Tigers; Tzar lift micro; Pounder "oga bunga" labs
  (user to describe).
- [ ] **KPF 18. Simple enemy model.** Income estimate, composition, tech, last-seen army position / heading -> `mb.enemy`.
- [ ] **KPF 20. Spread orders over frames** (QoL lag). *Part done 2026-11-22:* the macro tick runs 3 frames and the lab tick 41 frames
  after the unit controller's planning frames (`TICK_PHASE`, on in CORE_v4). Still open: spread a module's units over its period, skip an
  order identical to the unit's current command (only army_broker does), batch with `GiveOrderToUnitArray`; measure with `--profile`.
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

### To verify (not seen yet)
- [ ] **KPF 19. Possible live bugs:** a nil `GetUnitDefID` in `unit_runtime.lua:972` (scouts) and `air_lift.lua:154`, seen in replay
  rebuilds. Check a live infolog.
- [ ] **KPF 31. Spine nanos pulled by the crews:** every pull so far came from the line; check that the spine rebuilds them.
- [ ] **KPF 32. Reclaim from `GetUnitResources`:** it worked in a replay rebuild (rez bots 85.7 m/s at 10:30); confirm in a live game.
- [ ] **KPF 33. Wind chain resilience of the row gap:** a combat-arena test (give a block, kill one wind, count the deaths).
- [ ] **KPF 34. The 1.4 BP:eco flag threshold for real games:** re-check over a few more results (they now carry `[LED] spend` rows).

### Tooling / harness
- [ ] **KPF 36. eco_sim isn't deterministic in normal mode** (the same seed gave different results twice). `order_check` mode is.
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
- [x] **KPF 40. Stats tracker mislabel:** in a replay rebuild our own commander was counted as an enemy (`first_enemy_near_base def=corcom`
  at 3:27 in G2). The tracker now takes the ally team of the team it logs, not of the local player.
