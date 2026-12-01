# MetalBot — Beyond All Reason Bot Development

## What this project is

MetalBot is an AI bot for the RTS game Beyond All Reason (BAR), implemented as Spring engine Lua widgets. The bot runs headlessly (no display) in a dedicated test harness (`bot_testing.py`) so it can be developed and benchmarked automatically.

## Main bot and test settings

**2026-11-26: `candidates/CORE_v5` is the main bot** (user: "This can be promoted as CORE v5 it is pretty good"). It is CORE_T1G_AIR: CORE_T1G's
raid opener, a T1 bomber timing attack, an eco burst, then T2 air (entry below; `knowledge/bots/core_t1g_air_2026-11-26.md`).
- It won 7 games in a row: vs CORE_T1G, vs CORE_T1G_CLOAK, and vs the previous CORE_v5 (now frozen as `candidates/CORE_v5_1125`).
- `deploy.ps1` and `eco_sim.py` default to it; `CORE_v5_HUMAN` is regenerated from it.
- The entries below for CORE_v4 / CORE_T1G are history.

**2026-11-30: `candidates/CORE_v5_NEEDS` -- CORE_v5 ordering its units through the needs system (set-up only; work continues in a new session).**
- User: "all this is doing is changing the API that you use to order units from the spine."  CORE_v5's config with `NEEDS` + machine
  `needs_share` instead of the `t1_air` stances; everything else is v5's (opener, heavy push, anchors, fighter screen, sink ...).
- One part at a time: **no bombing** (`NEEDS.PORTFOLIO.BOMB = false`, unit `BOMB_RUN = false`); **no unit restrictions** (no `UNIT_ALLOW`);
  **Pounders from v5's lab `PUSH` want only**, owned by heavy_push (`PORTFOLIO.HEAVY = false`); the guard as v5's `GUARDS` ran it
  (`NEEDS.GUARD = { ECO = false, AIR = false }`).  New opt-in options: portfolio `HEAVY` / `BOMB`, needs `GUARD` as a table.
- eco_sim seed 1 (20 min, no vacuum): 0 Lua errors; mass Incisors -> Brutes (met ~13:30) -> Reapers by 18:00; 30 Pounders; no
  Whirlwinds from the needs (the endgame's `hunt-bomber` still makes a few when nothing is found, as in v5).  Not yet in a real game.
- Open for that session: the opener (user: change it a little), the Dragons (v5's `SINK` and the needs ladder's dragon class can both
  build them late), the bombing back in as its own part.

**2026-11-30: the simplification pass -- live bots, frozen bots, dead code out.** Notes: `knowledge/sessions/simplify_2026-11-30.md`.
- **Live bots (`candidates/`):** CORE_T1G and its variants (BLITZ, HUMAN, CLOAK, NEEDS), CORE_v5 (= CORE_T1G_AIR) and CORE_v5_HUMAN. The
  framework only has to serve these; 50 older bots went to `archive/candidates/` (user: "I don't care too much about old bots").
- **Frozen bots (`frozen/<NAME>/`, `python freeze_bot.py <bot> [--name N]`):** the controllers plus their OWN copy of bar_framework, stances,
  machines, tools and blueprints (paths rewritten to `LuaUI/Widgets/frozen/<NAME>/...`), so framework changes never touch them. Run them
  like any bot (`--bot2 frozen/CORE_v5_1125`, `eco_sim.py run --bot frozen/...`, `deploy.ps1 -Bot frozen\...`). Frozen: CORE_NEEDS (kept as
  a reference), CORE_1121, CORE_v5_1125. To change a frozen bot, freeze a new one. `.ignore` keeps `frozen/` out of searches.
- **Removed from the framework** (no live bot used them; ~9.2k lines, 63.3k -> 55.4k): the proxy base, LRPC fire and its sink-lift convoys,
  the maneuver / perimeter army (with the raid squad / sections and RAID_CARRY, which only acted inside it), cover_defence, the second spine, the
  old cell spine (`spine_geom.lua` keeps its 3 geometry helpers), slow_front, line_fight, raid_group, scout_plan, recon_plan, scout_rings,
  eco_planner, resource_utils. Each batch: identical eco_sim order streams for the live bots (5 games) and the test suites.
- **`order_check.py` is gone** (user: "a waste of time"); the eco_sim order dump it wrapped is still there (`ECOSIM_ORDER_DUMP=<file>`).

**2026-11-30: the heavy push (CORE_v5).** heavy_push.lua options, all on in CORE_v5 (`HEAVY_PUSH`):
- **One group** that new Pounders widen (`ONE_GROUP`), launched with its support ready (`LAUNCH`: 3 Pounders + 6 rez bots + Lashers, or 75 s).
- **Orders:** MOVE through empty ground, FIGHT near threat or the target (`MOVE_CLEAR`).
- **Targets:** the nearest group of enemy buildings, biased to labs and the commander (`TARGET = "cluster"`, `CMD_BIAS`).
- **Support:** Lashers 1 per 3 (`AA`); rez bots as focused jobs, 72 clear of the Pounders, escort 1 per 2 Pounders (`REZ`).
- **Supply:** forward bot labs from the spine (`LABS_PER` -> `slot_spine.SetLabMin`); no Thug share (`UNIT_SWAP = { corthud = false }`).
- **Elsewhere:** raids avoid the push (click_army `PUSH_AVOID`); anchors in CORE_v5 (macro `GUARDS`).
- **Measure:** `[PUSH] health` rows (tracking_log #16).
- **Harness:** real games default to close spawns (both at the front of their boxes).
- **Notes:** `knowledge/bots/heavy_push_2026-11-30.md`.

**2026-10-31: `candidates/CORE_v4` is the main bot and beats CORE_ROWS_ECO** (2 of 2 at default spawns, 4 of 4 at close spawns; commits 7ddbf57, 7f31a42). It is CORE_ROWS_ECO's ARMY (machine `rows_eco_legacy`, `legacy/` stances, ROWS's unit settings; no support elements, no spam lab) on CORE_v4's economy (nano-column block), plus: **cover defence** (`bar_framework/cover_defence.lua`, raid_response `COVER`: every enemy ground group on our side, radar dots included, gets defenders worth 1.2x it on a line in front of the eco it can reach, pushed out / cutting it off / chasing it; **MOVE orders only** -- FIGHT and ATTACK let raiders walk past; no raid launches while a threat is uncovered), the **radar ring** (`line_transition/radar_ring.lua`, `RADAR_RING`: 2 bot cons at ~5:50 build 6 radar towers round the base) and the **scout wing** (`scout_wing.lua`; ground posts past radar cover). Measure eco loss as FINISHED buildings lost (state_dump snapshot diffs; the tracker's `lost_*eco*` was fixed 2026-10-31); `[IDLE]` is not "standing still". Notes: `knowledge/bots/cover_defence_2026-10-31.md`, `knowledge/bots/scout_wing_2026-10-30.md`.

**2026-10-31 (air, same day): CORE_v4 answers enemy air.** `click_army` `AIR_PRESSURE` (`mb.raidAir`, signal `raid_air`) = enemy air-to-ground units (`EI.AirGroundNear`) near a raid group; while it is on, the `aa` support element (unit_controller `SUPPORT`, `when_air`) builds 12 Lashers / 6 flak trucks per raid group, the next raid group waits for half of them (`launchGate`, 150 s at most), `AIR_PRESSURE_FIGHTERS` and `NC_T2_LAB_AIR_EXTRA` add fighters and T2 air labs. The labs are forced to build what a held group waits on (`support-rush`, `mb.supportHold`; the stall fixes are not yet seen in a real game). Fighters wait forward (`FIGHTER_IDLE_FRAC` 0.5, `FIGHTER_POST_BACK` 1500, `FIGHTER_RESPOND`). A nano-col lab block now holds TWO T2 air labs (`NC_T2_LABS_MAX` counts labs, `NC_T2_LAB_FLOAT_S`). Notes: `knowledge/bots/air_support_2026-10-31.md`.

**2026-11-01/02: CORE_v4 support groups, lab-order API, air lift.**
- **Machine.** `machines/v4_rows_raid.lua` is raid stances only, plus eco bursts (share 0.25 for 90 s while `home_quiet_s` >= 45: no raid on our side worth 20% x income x 20 s that our defence has not matched).
- **Support elements.**
  - `stop`: 2 Tzars per raid group from 300 m/s. Density SET_TARGET (low hp bias, sticky, focus fire). Pool Tzars go to the groups with the most enemies near them.
  - `arty`: the Quaker version, kept.
  - `t1stop`: up to 3 home groups of 12 Pounders on base sectors, from raid pressure, paid for from 5% of income.
- **Control.** click_army `ESCORT` / `RESERVE` / `AA_PACE`: the slow units set the pace; fast units chase a goal that leads them (army_broker `spec.eps`, since the engine's ctrl-move speed cap is not open to widgets). A group makes one advance / step-back decision for the screen, the support and the AA.
- **Lab orders.** `bar_framework/lab_orders.lua` (`WG.LabOrders`, lab_rules `SUPPORT_ORDERS`): request tiers high 147 / normal 60; `Wanted()` → `slot_spine.SetRequired` plans the T2 plant early.
- **Air lift.** `bar_framework/air_lift.lua`: light + heavy transports; the whole route is checked against remembered fighters; transports in flight re-route.
- **Results.** Beats CORE_ROWS_ECO (4 of 4 on phi); DEFENCE_BOT is 0 won, 1 drawn, the rest lost.
- **Notes.** `knowledge/bots/arty_support_2026-11-01.md`; the user's notes for next steps (value windows, the DEFENCE_BOT plan, conditions from game state): `knowledge/plans/support_and_windows_2026-11-02.md`.

**2026-11-08: area defence (CORE_v4).** unit_runtime `AREA_DEFENCE` (`bar_framework/area_defence.lua` + `bar_framework/defence/`) is one owner for defending declared areas. Main area = labs, eco and nanos within 4k of the spawn; `AD.Declare` adds proxy bases later.
- **Threats** come from cover_defence's model. A **checklist** tracks ground raids, heavy ground, air-to-ground, nukes and long range.
- **Squads:**
  - **Wall:** small walls of 3 Pounders spread over the front and flanks, in front of the eco, at most 2 per threat, no Tzars, MOVE only.
  - **Borrowed army:** handed back after.
  - **Air** (all Shurikens and Wasps): a last resort, only for raids within 1.5k of the eco, closest to the base first.
  - **Construction:** a stub that logs what it would build.
- **Replaces** `RAID_RESPONSE.COVER` and army_groups' home records in CORE_v4. raid_response `GROUND_EXTERNAL` answers air raids only.
- **Pounders** come from the stance: `legacy/raid_start_wall` / `raid_brutes_wall`, 1 per 12 Incisors / 10 Brutes. Over the walls' want they are reclaimed by nanos (`WG.DefenceReclaim` → `home_defence`).
- **Signals** `def_margin` / `def_need_units` / `def_covered` / `def_cover_s` measure built cover, with no new production counted. `machines/v4_defence.lua` uses them for **defended eco bursts** (share 0 for 20 s while the units we have cover the raid).
- **Proxy base** (proof of concept, macro_runtime `PROXY`, `bar_framework/proxy_base.lua`): when the raids trade badly, an air con builds a vehicle plant 4k from the enemy's build power near a map edge; the sink's lift flies 4 nanos in; area_defence declares it an area. CORE_v4 forces it at 8:00 for the test (`FORCE_FRAME`).
- `v4_rows_raid` and the old stances are unchanged for `CORE_v4_022f31f`. Notes: `knowledge/bots/area_defence_2026-11-08.md`.

**2026-11-08 (later): proxy base, second version (CORE_v4).** `proxy_base.lua` states: **beachhead** (unit_runtime `PROXY_ARMY`: click_army `M.Retask` takes 2 raid groups to clear and hold the spot, new units reinforce them to 6k) -> **con** (the air con waits at the convoy rally point; sink_lift `CONVOY` flies 8 nanos in one wave, air_wing `ESCORT`) -> **hold** (`proxy/crew.lua`: the air con + 4 T1 cons build nanos, Twin Guards, Thistles, a T2 lab, then T2 cons build Scorpions / Persecutors and a Basilisk block with 15 nanos; lab_rules `proxy-lab` makes Pounders / Tzars, never the stance's units; the proxy has first call on metal). `lrpc_fire.lua` + `kill_confirm.lua` (unit_runtime `LRPC`): Basilisks shoot shields > build power > fusions > labs; kills out of sight are confirmed by the wreck (features are always visible) or the radar dot vanishing without `UnitLeftRadar` -- there is no direct engine call. **BAR's `unit_auto_repair_idle_builders` gives idle builders orders in real games** (not in eco_sim): never detect an idle con by an empty queue. Game 2 vs CORE_v4_022f31f: win on phi, the proxy held 11:08-20:11. Round 3 (same day): Castro -> lab -> radar, Shroud / T2 radar; the convoy flies round the map's edge (`edge_route.lua`) and carries a **ground con from the spine** that builds the lab (`GROUND_CON`; the air con is only the fallback); main walls never make Tzars; proxy builders at HIGH priority; a bot lab of home-leashed rez bots (rez_broker `home` job); more raid groups whenever the proxy is short; one Basilisk at a time, the other T2 cons build a static grid toward the enemy. Game 4 (30 min): won by commander kill at 27:50, the proxy stood 11:53 to the end, 6 Basilisks, no kill confirmed by wreck yet (targets marked "probably dead"). Notes: `knowledge/bots/proxy_base_2026-11-08.md`.

**2026-11-09: proxy ramp, synced landing, cap mode (CORE_v4).**
- **Proxy crew roles:**
  - static build groups (3 T2 + 8 T1 cons on one item at a time; Scorpions -> Persecutor / Bulwark, AA, radar cover, grid nanos);
  - Basilisks round the T3 blocks' nanos;
  - Calamity blocks (2 nano squares + 2 Calamity squares) after 15 Basilisks and 20:00;
  - up to 3 T3 labs (`blueprints/general/t3_lab.lua`) making Behemoths that move on the enemy;
  - a T1 air lab whose scouts fly to where the guns fire.
- **Ground cons only.** Half the proxy nanos are HIGH priority.
- **Landing:** groups wait at a stage on the edge, GO when the convoy is at its rally point, then everything lands at once.
- **`cap_mode.lua`:** at 90% of the cap, T1 eco is reclaimed, fighters / Wasps / Shurikens / T1 army are self-destructed, labs build only Dragons / scouts / Demons / Behemoths / cons, and everything attacks.
- **Spine:** T3 labs are placed by T2 air cons (no T2 bot lab).
- **Games:** all won; game 11's enemy commander was killed by a proxy Behemoth.
- **Notes:** `knowledge/bots/proxy_base_2026-11-08.md` (round 4).

**2026-11-09 (later): the proxy base made stable; `candidates/CORE_v4_proxy` = CORE_v4 frozen here** (the 3 controller files, like `CORE_v4_022f31f`: the config is pinned, the shared `bar_framework` is not).
- **Labs:**
  - **Proxy labs** come from the user's blueprint `blueprints/general/proxy_labs.lua`: a column of T2 vehicle, air and bot labs with 14 nanos round it, turned to the T1 lab's facing and snapped to the 16-elmo grid.
  - **Keeping the spots clear:** every placement path skips the blueprint's spots. A yard sweep moves our units off them, and the proxy line, flak trucks and lifted nanos stay out (`WG.ProxyBase.keepOut`).
  - **Fallback:** a lab spot that can't be built on falls back to a row beside the T1 lab.
- **Static:**
  - **Slots:** the static is a grid of slots filled one row at a time.
  - **Hot spots:** static lost twice in one place means pull back and build a Persecutor there; no Scorpions while a spot is hot.
  - **Mix:** 5 Scorpions, then Persecutor / Bulwark. AA is 1 per 3 ground defences, rising to 1 per ground defence while air kills the crew.
  - **Perimeter group:** a ring round everything the proxy has or plans (T3 blocks and Calamity blocks planned ahead within 2400).
- **T3 labs:** their exit lanes are 3000 long.
- **Landing:** 3 ground cons ride in the convoy; the labs make them if the spine has none.
- **Air at the proxy:**
  - **Fighter guard:** all the escort's fighters stay at the proxy on fixed posts round a 700 ring (at least 20). The guard asks the labs for replacements.
  - **Flak:** the proxy T2 lab makes flak trucks while air is killing its cons.
- **Games:** vs CORE_v4_022f31f, 5 spawn layouts (standard, close, swapped corners, left / right, top / bottom), all won; the proxy always went on a map edge about 4k from the enemy's build power. **Vs DEFENCE_BOT: 4 of 4 won** (games 18-21; before this it was never beaten).
- **Notes:** `knowledge/bots/proxy_base_2026-11-08.md` (rounds 5-8).

**2026-11-09 (later): safe routes, screen dives, Demon-only T3 (CORE_v4; all opt-in, the frozen opponent `candidates/CORE_v4_proxy` keeps `v4_defence`).** `bar_framework/safe_route.lua` (unit_runtime `SAFE_ROUTE`): A* over a threat grid (remembered enemies, fading mobile sightings, radar dots, our deaths) relative to the mover's strength; click_army marches and the broker's far MOVE / FIGHT orders (`ARMY.SetRouter`) head for the next corner. click_army `ESCORT_DIVE`: a light front splits half the screen off as a MOVE-only raid group and lets the Tzars MOVE through (`arty.lua PUSH`); `SCREEN_SKIP` keeps Demons out of screens. Machine `v4_demons` -> stance `legacy/t3_demons` (Demons only, AA when air is near, no Tzars; `plan.line` marches them abreast) with behaviour `demon_press` (ground range -- the Demon's `maxWeaponRange` 700 is its AA weapon, which made range_kite hesitant -- predicted enemy spot, every 4 frames via behaviour host `cfg.period`). Game vs CORE_v4_proxy: won on phi (1.34M vs 0.81M), Demons 318 killed : 89 lost; the dive never fired (no escort formed). Notes: `knowledge/bots/routes_demons_2026-11-09.md`.

**2026-11-19/20: unit-control loop (CORE_v4, uncommitted).** `bar_framework/death_ledger.lua` (always on, logging only): `[DTH]` value lost / killed per army_broker role each minute, `[DTHL]` per army loss (role, unit, value, x, z, killer); bot_testing keeps `[DTH]` in `bot_echo`. Kept on in CORE_v4 (opt-in elsewhere): `CLICK_ARMY.HURT_STAY_DEEP` + `RETREAT_DEEP` (hurt units deep on the enemy side fight on), `AREA_DEFENCE.THREATS.FORT_R` (a threat next to enemy armed static is held off out of its reach -- the borrowed army had lost 30-60k charging the enemy proxy), `CLICK_ARMY.SLOW_MEMORY` (slow enemy units stay in the threat picture 60 s, also round targets), `FOCUS_FIRE`, `STATIC_W` 2, `SCOUT_WING.FLEE_R` / `AA_MEMORY`. Tried and off: `ARMY.GROUP_NEAR_R`, `EVADE_ALLY`, `RETREAT_AWAY`. Vs `candidates/CORE_v4_base` (CORE_v4's controllers at the start): 25W 14L 9D in 48 games. **A 4-game set is ~2x noisy** (a renamed copy of the baseline scored 0.63 vs DEFENCE_BOT where the baseline had scored 1.17): judge on the ledger's role trade and 8+ pooled games. Notes: `knowledge/bots/unit_control_2026-11-19.md`.

**2026-11-20: combat arena + combat strength (report only; uncommitted).**
- **The arena.** `combat_arena.py` + `combat_arena/referee.lua` run thousands of fights in one single-client game:
  - 5000-elmo cells with 2000-elmo gaps;
  - units given with `/give`, removed with select + `/remove` (no wreck);
  - wrecks reclaimed by spawned air cons until each cell is clean;
  - neverend, commanders removed at frame 10, power plants in the gap;
  - L1 = plain FIGHT, L2 = range_kite / demon_press + focus fire;
  - duels, mixed, eco-defence and static scenarios.
- **The model.** `combat_fit.py` fits a Lanchester model (effective dps x hp, hit / aoe / range terms). `bar_framework/combat_strength.lua` is the same model in Lua.
- **Where it is logged.** `[DTHS]` rows, the tracker's `cs_g` / `cs_a`, bot_score `army_strength` (not in phi).
- **First run** (4,547 fights): stats beat flat metal value at picking winners everywhere (e.g. mixed 0.74 vs 0.58). The fitted extra terms do not yet beat a raw sqrt(dps x hp).
- **Behaviour effect:** L2 helps ranged units (Sokolov, Banisher, Mortar, Lasher) and hurts Thud / Wolverine / Leveler / Can.
- **Notes + next steps:** `knowledge/bots/combat_strength_2026-11-20.md`.

**2026-11-21: review of 5 games vs people (3 won, 2 lost) -> ranked change list, nothing implemented yet.** `knowledge/sessions/human_games_2026-11-21.md`. Tier 1: proxy off, one big army instead of a stream, a 15% eco floor in the share machine, the line growing in 3 directions, raids that trade badly switching plan, and a reactive goal layer. The goal layer needs the systems to share more state first: the eco side, unit ownership and per-group state are private today, and the state machine can only set stance and share. **Judge eco vs people on metal SPENT (`metalUsed`), not produced.** `knowledge/game_mechanics.md` updated (commander cloak costs, radar 2100, wind chain explosions, spy / rolling-bomb stats).

**2026-11-22: tools + a goal-system stub (the goal system will largely replace the stances; uncommitted).**
- **Tools.** A tool (`tools/<name>.lua`, format in `tools/README.md`) is units + behaviours + notes:
  - targets: commander / labs / eco / reclaim / army / home;
  - a budget min / max;
  - unit shares of the tool's spend;
  - pros / cons;
  - good_vs / bad_vs links (`tool:` / `unit:` / `tag:`, each with a note).
- **Tags** (`tools/tags.lua`) are enemy situations (no_aa, fighters, ...), each with a test `when(F, me)` that scales with our income
  and an arena set-up. Cortex only for now. 6 seed tools, made from the stances, are first guesses.
- **Editing:** `tool_editor.html` (the stance editor's unit picker); `python tool_index.py` refreshes its data and checks the tools.
- **Arena:** `python combat_arena.py run --set tools` (every tool vs every tool) and `--set counters` (each tool vs its own good / bad
  vs links). Level 3 runs each tool's behaviours. Results go to `knowledge/combat/tool_results.jsonl`, and
  `python tool_index.py --report` prints the matrix, the claim verdicts and which behaviours acted.
- **Goal stub:** `bar_framework/goal_system.lua` (unit_runtime `GOALS`, on in CORE_v4) LOGS ONLY. It ranks enemy ROIs (commander,
  labs, eco, reclaim fields >= 10 s of income) by value over defence, scores the tools against them, and writes `[GOAL]` rows and
  `WG.MetalBot.goal`.
- **Notes + next steps:** `knowledge/bots/goal_system_2026-11-22.md`.

**2026-11-23: KIDNAP_BOT, spy bots, crush, unit value (CORE_v4 gets crush + kidnap, no spies).**
- **`candidates/KIDNAP_BOT`** = CORE_v4 + `bar_framework/kidnap.lua` (transport pool that lifts stunned enemies to a jail 600 out; rez bots reclaim
  them in the transport; Shuriken strikes built but OFF) + `bar_framework/spy_bomb.lua` (cloaked corspy EMP bombs: radius 180 / stun 20 s from an
  engine test, `tests/engine/spy_radius_test.py`; dive in when our army is near, blow walking in, army PUSH). 8 games vs CORE_v4, all lost on phi:
  the spies win their fights but cost too much (a spy = 2.5 Pounders); user: "probably just not worth it".
- **CORE_v4 keeps:** `SPY_BOMB = { SPIES = false }` = **CRUSH** only (every stunned enemy with our army near gets 2-6 units MOVEd in round it:
  flanking, full laser damage, no escape) and `KIDNAP = { STRIKES = false, TRANS_N = 4 }` (picks up stunned enemies near home), both from 300 m/s.
- **Eco lesson:** kidnap asking for 8 transports from minute 1 took the air lab from the nano block's air cons (income 357 vs 456 at 10:00 in
  eco_sim); now gated at 300 m/s. Lane air labs (`LANE_AIR_LAB`) are off.
- **Unit value (`bar_framework/unit_value.lua`, user's model):** a unit's worth = what it takes to make one per second (mexes for its metal,
  winds for its energy, nanos for its build time), with the mex / wind / nano prices solved together (eigenvector; the base rebuilds itself in
  LAMBDA ~75 s): 1 metal = 13.6 energy = 20.7 build time. Pounder 560, spy 1389, nano 721 (old metal + E/70: 257, 279, 276). Used by spy_bomb,
  kidnap and the death ledger's `[DTH]` (not comparable with older `[DTH]` numbers); other decisions still use E/70.

**2026-11-23: the FORWARD SPINE + defence interrupts (CORE_v4, uncommitted).**
- **The spine** (`slot_spine` GRID, `bar_framework/spine_grid.lua`): small blocks (a T1 lab + 4 nanos, `blueprints/general/ForwardBlock.lua`) on a 336 lattice. It grows toward the fight / the enemy's build power, fast while metal floats, with idle line cons helping. T2 labs swap into the 144 lanes (their T1 neighbours are reclaimed and filled with nanos), gantries into the crossings. A BFS keeps every ground lab's door open: the engine test `python combat_arena/path_out.py` passes. `PARK_FRONT` parks the nanos furthest from where units are needed.
- **Interrupts:** `bar_framework/defence_interrupts.lua` (macro `DEFENCE_INTERRUPTS`): standby cons drop Twin Guards / Viper pop-ups / AA at the spine and the nano columns only when the units cannot hold a raid (area_defence publishes `mb.defence.list`). At most 2 per builder, and cleared once the threat is gone.
- **Areas:** the spine and the nano columns are area_defence areas (`SPINE_AREA` / `NC_AREA`). `FAR_AIR` swaps 2 spine labs to air labs for a raid on the nano columns that the ground cannot reach in time.
- **Sink:** beside the nano columns, off the lattice.
- **Army spend vs the baseline:** `python army_baseline.py ecosim/runs/<tag>` compares with the slimegirl3 baseline (user 2026-11-23: the bot must spend that much on army all game). It is short at 6-8 and 14-16 min (the T3 stance switch).
- **Facing:** `blueprint_editor.html`'s facings are fixed (0 = south).
- **Notes:** `knowledge/bots/forward_spine_2026-11-23.md`.

**2026-11-23/25: CORE_T1G, the T1-only goal bot (the T1 phase is done; user 2026-11-25: "did the challenge and made the bot much better").**
- **The challenge:** beat `candidates/CORE_1121` (the CORE that played the 2026-11-21 human games) with T1 units only. Won every game since the
  fast start; also won vs DRAGON_ECO (commander 9:56), CORE_ROWS_ECO (commander 12:28), LINE_CLICK_v16, RAID_BOT and the Blitz mirror.
- **The bot.**
  - `candidates/CORE_T1G` is CORE_v4's eco with a T1 army run by the goal system (`goal_system.lua` ACT, `machines/t1_goals.lua`, stances
    `t1g_*`).
  - Derivatives come from `python candidates/derive_t1g.py [--stances]` (edit CORE_T1G, not them):
    - `CORE_T1G_BLITZ`: Blitz (needs `METALBOT_TWEAKDEFS=tweakdefs/corvp_blitz.lua`);
    - `CORE_T1G_HUMAN`: `human_takeover.lua`, a person takes over any army unit by ordering it.
- **What made it win: TEMPO** (from the user's own game).
  - A fast start: the first group goes at 300 value, about 5:00.
  - No staging: `JOIN_SAFE` safe joins, and push-through when blocked.
  - Several squads at once: `MIN_GROUPS` 2, `MAX_GROUP_AV` 1500.
  - A scout ahead of each group (`GROUP_SCOUT`).
  - MOVE only: `NO_FIGHT` / `NO_ATTACK` / `SET_TARGET`.
  - Targets by defence in time (`TIME_DEF`) on the flanks (`FLANK_DIVE`, `NEAR_SCALE`).
  - A spine that keeps up (`GRID.SHORT_GROW`).
  - A Pounder push (`heavy_push.lua`, lab_rules `PUSH` front labs first, wall `HANDOFF`; KPF 47).
- **Air.**
  - Bombers: one-shot commander waves only (`BOMB_CMD_READY`, 33) and opportunistic drops (`OPPORTUNE`, not yet seen).
  - Shurikens: split over threats with keepers (`AIR_SPLIT`, `KEEP_R`).
- **Tools.**
  - `order_log.lua` + `order_report.py` (`replay_logs.py --extra order_log.lua`): order-level replay analysis, human vs bot.
  - `bot_testing.py` `METALBOT_TWEAKDEFS`.
  - `ecosim/spring_api.lua` now defines `Spring.*_UNITS`. CORE_v4's sim runs had 162 Lua errors from this; the `order_check` baseline for
    CORE_v4 is stale (needs `save`).
- **Open:** KPF 47 (heavy group control), KPF 48 (rez bots nearest-first + repair).
- **Notes:** `knowledge/sessions/t1_goals_2026-11-23.md`.

**2026-11-25: unit-controller speed refactor + log channels (CORE_v5).**
- **Measure:** `python speed_bench.py run <demo> --out runs_speed/<tag> [--digest] [--fn]` plays a fixed real-game replay in BAR (Lua 5.1)
  with the repo's code and the profiler on; `speed_bench.py report <dirs...>` gives unit-controller s per game-minute, MB allocated,
  frames over 16/33/50 ms, and `[ODIG]` order digests.
  - The digests have two reproducible branches from minute 14: a run that matches either one decided identically.
  - The benchmark demo is named in the script's docstring.
- **Profiler:** `[UPROF]` lists every tag with call counts; `ad/...` and `ca/...` are sub-tags. `METALBOT_LUAPROF=1` turns it on in eco_sim
  and in `bot_testing.py` games.
- **Stage 1** (identical orders: order_check plus the digests): min 13-18 55.9 → 32.3 s, minute 15 at 3.5 ms per frame.
  - enemy_intel: armed / factory / eco record subsets per version.
  - Grid clustering in bomb_run and click_army.
  - FlankTarget / BPTargets cached per EI version.
  - spy_bomb skips the spy pass when there are no spies.
  - area_defence's EdgeAt cache.
- **Stage 3:** unit_runtime `FAST_REPLAN = false` (on in CORE_v5) re-plans at 2 Hz in fights, not 4. One game vs CORE_T1G: won on phi.
- **Logs:** `bar_framework/log.lua` channels.
  - Off by default: TML, DEF, NC, AW, LIFT, SINK, LO, PUSH, AV, SPY, BEH, RKITE.
  - Turn them on with `bot_testing.py --log TML,DEF` or `METALBOT_LOG` (`threat_map_viz` needs TML).
  - `[CK]` folds its repeating rows. A real team log: 8.6 → 2.0 MB. `log_volume.py <log>` shows the volume per tag.
- **Notes:** `knowledge/tracking_log.md` #7, KPF 20; the plan (world model, scheduler) is in the user's plans folder (`the-unit-controller-is-jiggly-rossum.md`).

**2026-11-25: human takeover for any bot.** `python candidates/derive_human.py <bot folder> [--name N]` makes `<bot>_HUMAN` (three controllers wrapped with `bar_framework/human_takeover.lua`; refuses monolithic controllers such as DEFENCE_BOT's). In game: ordering a unit takes it, `/mine` `/mineall` take, `/bot` `/botall` give back, `/htauto on|off`, `/htstatus`; `human_panel.lua` (deployed) has the buttons and rings your units. A hand-over makes army_broker forget the unit's duty so a unit handed back is ordered afresh. Formation-drag orders (Lua) bypass auto-take: take first. `/mine` and TAKE SELECTED take any mobile unit (cons, rez bots too; con_broker lets go of a taken con), `/minecons` takes every con and rez bot; auto-take and `/mineall` stay army-only. **Always mine:** `/always` (selected types), `/always tiger`, `/always off tiger`, `/always clear`, `/always list`; or `derive_human.py --always tiger,corkarg` -- a flagged type is yours from the moment it is built. Not yet tried in a real game.

**2026-11-26/27: CORE_NEEDS -- production by NEED instead of stances (uncommitted).**
- **The bot.** `candidates/CORE_NEEDS` is CORE_v5's config with:
  - `NEEDS = { PLAN = ... }`;
  - machine `needs_share` (t1_air's share half only);
  - every lab in `LAB_CANDIDATES` and no `UNIT_ALLOW` (user: "remove any restrictions").
- **Needs.** `bar_framework/needs.lua` is strategy's pick source (`strategy:SetSource`); one doctrine stance carries the behaviours and
  plan fields. Units are added in `needs/categories.lua`.
  - **Mass** (`needs/mass.lua`): 500 raiders, COUNT first; quality is added one level at a time as the 120 s budget allows (Incisor ->
    Brute -> Tiger -> Demon). A missing lab's cost is paid once.
  - **Air:** fighters, then the goal's bomb wave.
  - **Guard** (`needs/guard.lua`): a threatened spine block gets anchors (Pounder / Sumo) from its labs at lab_orders' "urgent" tier.
    `defence/anchor.lua` (unit_runtime `ANCHORS`) holds them on MOVE posts.
  - **Eco:** build near if in time, else Shurikens.
  - **Overdraw** (`needs/urgent.lua`, user: high builder priority on the builders doing the job).
- **Spine** (slot_spine):
  - `GRID.REAL_OBSTACLES` / `SLOT_GROUND_TEST`: the door check sees the real buildings, after the spine grew into the starter line.
  - `KEEP_UNTIL_BUILT`: make before break.
  - `CON_PLAN` (`con_plan.lua`): the right con to any lab, from any of our labs, flown if far; `[CP]` rows.
- **defence_interrupts `AA_NAMES`:** an Eradicator when air flies at a spine grid.
- **Round 3 (2026-11-27):**
  - `LAB_UTIL_GATE`: nanos round the T2 / T3 labs before new labs (45% utilization).
  - Anchors MOVE at the threat and go to heavy_push the moment it is gone (no post).
  - Offshoots with `AIR_DROP` 4 nanos flown in.
  - Tracker `stuck_top`; stuck units fell 30-40 -> 5-7.
  - Game 3 vs CORE_T1G lost on eco (2.6k vs 4.6k).
- **Round 4 (2026-11-27): the flow of army spending** (`needs/portfolio.lua`).
  - Mass first (to Brutes); then the extra over the bombing run (escort, then >= 60 Whirlwinds by income), the heavy push (100 at the top
    tier, Pounder / Sumo / Shiva) and Dragons. The spine now does the sink's job (`SINK` off).
  - A ladder moves the caps; tags and results bias the split.
  - Game 5 vs CORE_T1G: won on phi (499k vs 242k); the heavy push killed 526k for 228k. Fixes after it: own-wave attribution, the pause
    hold, smoothed sizing, the float opens the lab gate.
- **Results.**
  - Game vs CORE_T1G: won on phi.
  - Game vs CORE_v5: lost to its bomber waves. User: test against pre-11-26 bots until the bombing response is worked on.
  - Options off: `order_check` identical for all 7 bots.
- **Notes:** `knowledge/bots/needs_2026-11-26.md`; tracking_log #9.

**2026-11-29: CORE_NEEDS macro clean-up, split into packages on branches** (base `needs-cleanup`; plan and briefs in
`knowledge/plans/needs_cleanup_2026-11-29.md`). P0 (done): the BUILD-TIME stat -- creation -> finished per category, over 20 s = slow
(user: "nothing should take more than 20 seconds to go up"): eco_sim `slow` per run, `compare` `slow_*` / `bt_*`, `report --slowest`;
tracker `[TRK] build`; find_weakness `slow_builds` (tracking_log #12). Baselines: `ecosim/runs/p0_base_10` / `p0_base_20`.
Package B (branch `needs-nanocols`): CORE_NEEDS LT_CFG `NC_CHAIN` (block nanos chained and helped from the first second at `PRIO.CHAIN`, a
park gate on new rows), `NC_GROUND` (ground cons first, step-back order, far ones flown), `LINE_DONE = "pool"` (lane-done line cons -> free
ground cons for the spine and the block), `NC_KEEP_OFF_SPINE`, `NC_MEASURE` + `nc_measure.py`. Block slow builds at 20 min 382 -> 185; spend
-3% at 10:00, +7% at 14:00 (`knowledge/bots/nanocols_chain_ground_2026-11-29.md`, tracking_log #13).

**2026-11-29: package C (branch `needs-labs`): no scout or rez labs in CORE_NEEDS.** Scouts and rez bots come from any lab through lab orders:
`SCOUT_WING.ORDERS` (`wing:air` / `wing:gnd`, claimed by `LO.Origin`) and lab_rules `REZ_ORDERS` (`rez:floor`). The radar ring takes its cons from any
lab (`RADAR_RING_ANY_LAB`). A request plans a lab only after `LO.FirstLabsReady()`, i.e. `WG.Spine.FirstLabsDone()` from package A. eco_sim: lab metal by
8:00 4.3k -> 2.9k, income at 20:00 2.7k -> 3.0k. Notes: `knowledge/bots/needs_labs_2026-11-29.md`.

**2026-11-29: package A, the spine starts on time (CORE_NEEDS, branch `needs-spine`).** slot_spine `GRID.CHAIN` (block nanos nearest-first to the standing nanos, the block in reach opens, 2 flown in if none reach) + `GRID.FIRST_LABS` (the first 2 spine labs are vehicle labs, counted from the spine's own labs, nothing else first) + `EARLY_BLOCKS 1`; line_transition `VP2 = false` + `SPINE_AT_VP`; lab_rules `SPINE_CON_PRIO`. eco_sim: block 1 6:08 -> 4:53, spine labs 8:02 / 8:30 -> 5:51 / 6:36, spine builds over 20 s 45% -> 14%; spend -2% at 10:00, -7% at 15:00 (12 seeds: the army gets lab capacity sooner). Measure: `spine_start_report.py`. Notes: `knowledge/bots/spine_start_2026-11-29.md`, tracking_log #13.

**2026-11-29: package D (opener), nothing adopted.** Cons back to back stay. The army baseline's 4-6 min SHORT (18 vs 40 m/s) is
the first vehicle lab finishing at 4:54 with ~500 BP behind it. Every con gap / hold that clears it costs 13-24% of the metal spent by 10:00. The
vehicle-lab opener (`line_com_vp` + `EARLY_SCOUTS`) lost the 8:00 window. New opt-in macro_runtime options: `CON_HOLD_VP`, `CON_GAP_SPAN`,
`EARLY_SCOUTS`. Notes: `knowledge/sessions/opener_pacing_2026-11-29.md`.

**2026-11-27: opener study -> CORE_NEEDS cons on repeat + tandem mex / wind (uncommitted).** From G4's replay (slimegirl3) and a standalone sim
of "1 wind, lab, cons on repeat"; checked in eco_sim on the real bot. CORE_NEEDS now queues starter-lab cons back to back (`CON_GAP` 0, no gates)
and the line picks mex / wind by supply over pull (`LINE_WIND_RULE = "tandem"`, line_crew `WIND_RULE`): metal spent 6:00 +10%, 10:00 +35%,
income at 20:00 2.75k vs 1.9k (6 seeds). The 1-wind-lab starter (`line_com_w1`), lab first and commander assist (`CMDR_ASSIST_LAB`) all LOST
in eco_sim (energy binds the first 1:30); kept as opt-in options. Fixed: the air lab was queued on an unclaimed site (tracking_log #11);
eco_sim prints `herr` (errors the bot's handlers caught). Notes: `knowledge/sessions/opener_2026-11-27.md`.

**2026-11-26: CORE_T1G_AIR, promoted to CORE_v5 -- raid opener, T1 bomber timing attack, eco burst, T2 air (won games 10-16).**
- **The bot:** now `candidates/CORE_v5` (built as `candidates/CORE_T1G_AIR`), machine `t1_air` v3, stances `t1ga_*`. Every step fires on game state:
  - Incisors -> Brutes;
  - a ramp moves the eco's share into Whirlwinds -- fighters first, until the air is open;
  - the first big wave ends -> eco burst: the T1 air plants are eaten;
  - caught up -> T2 air: Hailstorms / Wasps / Nighthawks from reserved nano-col lab spots.
- **Bombing:** the bank lands behind the base for at most 75 s; it goes at once when scouted; every fighter escorts; no turning back.
  Energy targets are weighted x3, and bombers drop on ground clumps on the way. Each wave logs a `wave N result` row.
- **Lab reclaim:** labs the plan drops are eaten in 3-6 s by the nanos (`FAST_CLEAR`); tracking_log #8 measures it as surplus lab-seconds.
- **Test opponent:** `candidates/CORE_T1G_CLOAK` (commander always cloaked).
- **New KPFs:** 50 (the nano block's builders are the raid-answering air plants: the main source of game-to-game spread) and 51 (the spine).
- **Notes:** `knowledge/bots/core_t1g_air_2026-11-26.md`. The SEAD arena test it grew from: `knowledge/combat/sead_2026-11-26.md`.

**2026-11-24/25: tempo measures (report only; no bot change).**
- **Card and bank:** `tempo.py` (printed by `match_summary.py`). Compare games side by side with
  `python tempo.py a.json:TEAM:LABEL ...`.
- **Unit ledger:** `unit_value_report.py <order_log infolog> --result <tracker result.json>`, for replays.
- **New tracker fields:**
  - `army` row: `fwd_contact_frac`, `army_speed`, `scout_n`;
  - `intel` row: `intruder_*`, `intruder_groups`, `fronts`, `defending_*`;
  - `combat` row: `lost_fwd_mv` / `lost_home_mv`, `kills_fwd_mv` / `kills_home_mv`, `lost_to_scouts_mv`.
- **Intruders** are armed mobile units only (no air scouts).
- **What separates:**
  - **the foe's free time** (no armed intruder it can SEE in its half) separates old -> new and the humans. The full-view audit:
    every side is present in the enemy half almost all the time; what differs is how close it gets (the same finding as contact);
  - fronts at once, the forward army's contact, and the kill split onto eco / build power separate humans from bots.
- **Notes:** `knowledge/sessions/tempo_2026-11-24.md`, tracking_log #5 / #6.
- **Fog fix:** `single_client.py`'s shim now takes each team's allyteam from `Spring.GetTeamInfo`. A lobby replay with swapped numbering
  (hum1) had every rebuilt tracker reading through the ENEMY's eyes.

**2026-10-30 (superseded 10-31 for the army: machine, stances, support): `candidates/CORE_v4` is the main CORE** (`deploy.ps1` and `eco_sim.py` default to it): CORE_ROWS_ECO + support elements + the nano-column block (`NANO_COLS`, instead of the mex grids; second spine off), run by the raid-only machine `machines/v4_raid.lua` (T1_raid -> T1_5_raid -> t2_raid -> t3_late; raid_response still answers raids at home; T1_5_raid / t2_raid / t3_late give every group spam + scout support elements). `candidates/CORE_v4_ECO` = CORE_v4 at 0% army (pure-eco tests). **Default spawns are now `2816,1904;9472,10384`** (~400 elmos further in, so the block's 3 columns fit; `ecosim/physics.lua` START matches). **A game vs INACTIVE_BOT defaults to** `--server single`, 20 min, a replay and `METALBOT_DEATHMODE=neverend` (the army killed the idle commander at 11:50 otherwise; the match now quits cleanly after the score). `candidates/CORE_ROWS_ECO` is the OLD eco-rows baseline restored from commit d4f046a (grids, second spine, no support), with its machine `machines/rows_eco_legacy.lua`; it and RAID_BOT use stances from `stances/legacy/` (the user dropped them from the main list). The harness now copies `machines/` and `stances/` (recursively) into each match. Notes: `knowledge/bots/nano_cols_2026-10-30.md`.

**2026-10-28: `candidates/CORE_ROWS_ECO` is the main CORE** (user, after a game where it beat him: it out-spent him 1.2x at 10:00 and 2.1x at 20:00); `deploy.ps1` and `eco_sim.py` default to it. New strategies are variants of it (config only, as for CORE). `candidates/CORE` stays as the older baseline (`order_check.py` still runs it). What it adds over CORE: rows that scale with cons (`SCALE_ROWS`), the air lab gated on income (`AIR_LAB_INCOME` 110 m/s from 5:00) or a float, a second spine behind the line started by line cons that finish a lane (`SECOND_SPINE`, `line_transition/spine2.lua`, `spine_set.lua`), `BLOCK_LAB_NANOS` 4 (a lab in a block per 4 nanos), `GUARD_NANOS` false (spine nanos never guard a lab, only park), and the `rows_default` machine (its `t1_push` node uses `raid_start`). `METALBOT_STARTPOS=close` = close positions. 2026-10-26: `candidates/CORE` was the baseline (README.md explains it and how to swap strategies). The v16 notes below are history.

**`candidates/LINE_CLICK_v16/` is the main bot** (user, 2026-10-12: v16 is the best version; future work builds off it).
It is LINE_CLICK + the v12-v16 changes: forward-core/flanking army, grid expansion fixes, energy push, resource-pressure grids,
energy cells, capstone silos + anti-nuke, rez bots, depth scouts. Its design notes are in `knowledge/bots/v16_2026-10-09.md`
(economy bench: `knowledge/eco_scaling_2026-10-09.md`). **Every flag v16 turned on is now the framework default**, so the
controllers pass no overrides; `candidates/LINE_CLICK` (the older main bot, a regression opponent), `LINE_HUMAN`, `ECO_BENCH`
and `ARMY_BENCH` pin their old behaviour explicitly (a "pre-v16 ... pinned" comment next to the override).
`candidates/LINE_CLICK_v17` (paintkid-game fixes) and `candidates/LINE_BOMB` (stance system + T1 bomber rush) derive from v16
and are untested/in progress; `candidates/RUSH_SPAM` is a deliberately dumb eco-spam opponent. Open ideas: `experiment_ideas.md`.
**Retired 2026-10-12 (moved, not deleted -- see `archive/README.md`):** LINE_BOT, TILE_BOT, SPINE_BOT, MECH_BOT, DRAGON_BOT and every
older LINE_CLICK_vN / TILE_V2 candidate now live under `archive/bots/` and `archive/candidates/`. Earlier history (v12, v13d, v14):
`knowledge/sessions/overnight_2026-10-08.md`. Remaining top-level bots: `OK_BOT` (reference), `INACTIVE_BOT` (pure-eco opponent),
`RAIDER_BOT` / `GROUND_RAIDER_BOT` (exploiter fixtures for `find_bot_weakness`).
**Git:** work after v12 is on branch `bot-testing-v2` (`main` stops at v12).

**Measurement rules learned 2026-10-08:** grep a run for `Sync error` (`result["desync"]`) before trusting anything past
~10 game-min (the stats tracker's `RequestPath` desynced nearly every match until it was switched off); run 20-minute
mirror A/Bs on **TreeServer** (the main PC gives slot 0 a ~1.4-1.5x edge there, TreeServer ~1.0-1.1x) and always pair
slot orders; never `Stop-Process` spring-headless by name (other sessions run matches on this PC). Tools:
`series.py` (batch of matches), `match_summary.py`, `h2h_report.py`; `--bot2 AI:BARb` plays BAR's native AI (weak vs
LINE_CLICK: a regression check, not a strength measure); `ab_test.py --end-minutes/--keep`.

**Defaults changed 2026-10-12:** (1) **phi (bot_score.py v4) decides the end-of-match winner** (`winner_method` "phi"); it counts a side's economy only to the
extent it can be protected/spent (a side with <5% of the enemy's army keeps none). The legacy `army_mv + 60 x income` is still printed ("Legacy end score")
and kept in `draw_score`. `ab_test.py --metric` defaults to phi. See `knowledge/scoring.md` (v4). (2) **Start positions default to `2400,1904;9888,10384`** (2026-10-30: now `2816,1904;9472,10384`, see the top; **2026-11-30: real games default to `close` = `3058,6431;9230,5857`, both at the front of their start boxes (team 0 was 1932,6082, 1.1k short); the corner spawns are `far`; eco_sim keeps the corner spawns**)
(corner starts moved ~2.2 mex grids in); `METALBOT_STARTPOS="x0,z0;x1,z1"` overrides, `close` = close positions, the paintkid replay's spawns (~7.3k apart; the old name `paintkid` still works), `map` = the
map's own starts. (3) **Line rotation defaults to rot 3 (west half) / rot 1 (east half)** (`LC.FORCE_ROT` in line_crew.lua; the global `LC_FORCE_ROT = false`
before loading restores the old rule; tests for the old geometry set it).

**All testing uses a 3000 unit cap** (`maxunits=3000` in the harness's modoptions; BAR's default is
2000; changed from 5000 on 2026-10-09 because 5k made the late game too slow, per the user). The larger
cap makes a bigger economy worth building. Results from before this change were measured under the 2k
or 5k cap and are not directly comparable.

## bar_framework is a submodule (2026-11-22)

`bar_framework/` is the **bar-framework** repo (`https://github.com/SeeingEyeTree/bar-framework.git`; a standalone checkout sits at
`..\bar-framework`), mounted as a git submodule so other bots (a 1v1 bot for normal maps, an 8v8 bot for Supreme) can share it. Its
history came along (`git subtree split`). The split changed no order: `order_check.py` gave identical streams in all 6 games, and
53 of 53 test suites pass.
- **After a clone or a pull:** run `git submodule update --init`. Without it `bar_framework\` is empty; `deploy.ps1` and
  `bot_testing.py` then stop with that message. This applies on TreeServer too.
- **Changing the framework:**
  1. `cd bar_framework`, then `git checkout main`. A submodule update leaves it on a detached HEAD.
  2. Edit, commit and push there.
  3. In MetalBot, `git add bar_framework` and commit: that moves MetalBot's pointer to the new framework commit.
- **Pinning:** each bot repo pins one framework commit. Frozen opponents (`frozen/`, 2026-11-30) carry their own framework copy instead.
- **What stays in MetalBot:** stances, machines, tools, blueprints and all the Python tooling (harness, eco_sim, arena, tests).

## Bot structure

**Performance rules (user 2026-11-25): read `bar_framework/PERFORMANCE.md` before adding a module or feature.**
- Use the shared data, not a private loop: `UQ.snapshot`, `EI.ArmedRecords` / `FactoryRecords` / `EcoRecords`, caches keyed on `EI.Version()`.
- Nothing O(n²) over units, records or buildings: use a grid, a field, a subset or top-K, or push back on the feature.
- Planners at 1-2 Hz; per-event callins O(1).
- New debug rows on a `log.lua` channel, off by default.
- Measure with `speed_bench.py`.

A bot is a **folder** containing three Lua widget files:

| File | Responsibility |
|---|---|
| `macro_controller.lua` | Economy: commander build order, the line, mex/wind grids, vehicle lab + spine, commander safety |
| `lab_controller.lua` | Factory queues: what units each lab builds and in what ratio |
| `unit_controller.lua` | Combat/scouts: where units move and how they fight |

The controllers are thin; the logic is in `bar_framework/` (see `bar_framework/README.md` for what each module does and
who uses it). LINE_CLICK_v16's economy is a line of mex/wind slots (`line_crew.lua`), an air lab, then mex grids
(`line_transition.lua`); the army is a vehicle lab on the line seeding the spine (`spine.lua`), played by `click_army.lua`
(up to 3 attack groups hitting enemy build power / eco / commander), `slow_front.lua` (Lashers/Pounders/rez bots) and
`scout_lanes.lua`. Doctrine: win by killing enemy build power/eco/commander, not by trade efficiency. Judge it on enemy
BP/eco destroyed (`[CK]`, `[SF]` log rows), then A/B on army value. Deploy with `.\deploy.ps1` (default bot is
`candidates\LINE_CLICK_v16`; `-Bot <folder>` for another). Tests (lupa Lua 5.1, see `tests/LUA_TESTING.md`):
`test_slow_front`, `test_scout_lanes`, `test_line_crew`, `test_click_forward`.

**`candidates/LINE_HUMAN/` + `human_control_logger.lua`** record how a person controls units (the line economy, empty unit
controller, the person queues and commands the army). Deploy with `.\deploy.ps1 -Bot candidates\LINE_HUMAN`;
`python human_control_report.py` and `python human_kite_report.py` read the `[HCL]` logs.

**Stances, strategy framework, STANCE_BOT, RAID_BOT (2026-10-11 .. 14).** The session-by-session notes that used to sit here (stance editor,
behaviour host, slot spine, the STANCE_BOT eco sessions and vacuum test, the game-vs-people mode, RAID_BOT's game-review fixes, the unit clock)
are in `knowledge/sessions/claude_md_history_2026-10-14.md`, word for word; the per-topic notes are `knowledge/bots/session_2026-10-12_stance_framework.md`,
`knowledge/sessions/session_2026-10-12_energy_eco.md`, `knowledge/bots/session_2026-10-13_raid_bot.md`, `knowledge/sessions/variance_notes_2026-10-12.md`. Short version:
- **Stances** (`stances/*.lua`, edited in `stance_editor.html`) are unit comps plus a `plan`; `bar_framework/strategy.lua`
  holds the current one and runs three hooks (`army_share`, `weights`, `switch`; ready-made ones in `strategy_hooks.lua`). Units carry behaviours
  (`behavior_host.lua`, `behaviors/`: `kite`, `range_kite`, `stun_target`, `intercept`).
- **`candidates/STANCE_BOT/`** = v16 + stances + the slot spine (`slot_spine.lua`, `NanoBlock`) + the energy-economy systems (line_transition options
  `EP_*` / `ECELL_*` / `RETROFIT_*` ..., see the presets below) + the lab army budget. ~even vs v16 (2-2 at 30 min). Vacuum eco test and its
  recipe: the history file. Compare runs on `*_avg` tracker fields, never the minute-mark `metal_inc`. `CFG.MATCH = true` is for games vs people
  (army share follows the scouted enemy); set it `false` for bot-vs-bot tests.
- **`candidates/RAID_BOT/`** = STANCE_BOT + the fixes from a review of its game against a person: stances `raid_open` -> `hold` (after bad trades
  while behind) -> `raid_late`; click_army early small groups, COMMIT / ESCAPE, hole finding; `range_kite`; raid response that releases extras
  (`raid_response.lua`, preset `RAID`); mex grid recovery; a second air lab; Shuriken force; ground AA; `unit_clock.lua` (per-unit command rate,
  RAID_BOT only; `tests/test_unit_clock.lua`). Its lab controller runs on the lab broker (below).

**How a bot is put together (2026-10-14).** A controller is a thin list of framework modules plus configuration; the rules live in the framework.
- **A strategy = army share + unit comp (user, 2026-10-14).** A new bot is made by copying a working bot (STANCE_ECO2 / RAID_BOT /
  DRAGON_ECO) and changing only its strategy: the stances (`stances/*.lua`: what the spine's labs build and in what ratio, which
  also decides which labs stand in the spine), the strategy hooks (`army_share`, `switch`, `weights`), and config/presets.  Everything
  else is **background every strategy keeps**: economy (line, grids, retrofits, energy, grid/line recovery), spine nano parking
  (the share hook sizes it), scouting (scouts, radar plane, ring radars, depth scouts), raid response (Shuriken floor, Shuriken/Wasp
  answers, home-guard air), AA, the air-lab hold (`WG.TileLabHold`), anti-nuke cover, commander safety, and `mb.armyValue` /
  `WG.MetalBot` publishing.  **Do not rewrite the lab or unit controller for a new strategy, and never drop a background system
  because the strategy does not mention it.**  New behaviour goes in as an opt-in framework option or a stance `plan` field
  (default off), next to what is there.  DRAGON_ECO's first version broke this (a from-scratch lab controller and a unit-controller
  mode that switched planners off).  It lost scouting, raid response and nano parking, and the army overspent until they were put
  back (`knowledge/bots/dragon_eco_2026-10-14.md`).
- **Check a new strategy in eco_sim first** (`python eco_sim.py run --bot <folder> --seeds 1-4 --no-vacuum`; compare with
  `eco_sim.py compare` against the bot it was copied from).  An early income gap there usually means the army share is wrong
  (`[SHARE]` rows: `own=` must count the whole army).
- **Config:** a module's defaults live in its `CFG` table; a bot overrides them with `cfg = BC.Preset("<module>", "GROUP", ..., { own = tweaks })`
  (`bar_framework/bot_config.lua`; the groups are `bar_framework/presets/<module>.lua`, each commented). `BC.Apply` logs one row per module,
  `[CFG] line_transition (RAID_BOT): 30 changed -- ...`, and warns about an option that is not in the module's defaults (a typo), so a game log
  says which flags it ran with. Options that default to nil on purpose are listed in the module's `NIL_OPTIONS`. `tests/test_bot_config.lua` checks
  every preset key is a real option.
- **One owner per kind of order:** `nano_broker` (nanos), `army_broker` (combat units), `con_broker` (air constructors: jobs ask for cons),
  `lab_broker` (factory queues: a bot registers *wants*, the broker does queue read / tail order / insert ahead / grace / pending / depth, and logs
  `[LB]` orders per want). RAID_BOT's `lab_controller.lua` is a list of wants (`RegisterWants`); adding a unit rule is one `add{...}`.
  `tests/test_lab_broker.lua`.
- **Raid response:** `bar_framework/raid_response.lua` (intruder groups, who answers, the stun / Wasp split, the raid record the labs read). RAID_BOT
  and STANCE_BOT both use it; they differ only by its cfg (`BC.Preset("raid_response", "RAID")`, or none).
- **Shared services (2026-10-16, C1-C5): ask these instead of re-deriving.** `bar_framework/build_tree.lua` (who can build what: labs for a unit, which cons place a
  lab, air-only labs, enabler chains), `roles.lua` (unit roles per faction: `Roles.Get("decoy")`; `tests/check_role_names.py` blocks new unit-name literals),
  `eco_ledger.lua` (spine saturation, energy target, unit cap, decoy demand; consumers register on `WG.EcoLedger`), `con_broker` pools (`CB.TakeAny` / `CB.GiveBack`:
  the spine's ground cons are the pool `spine-ground`; borrow through the broker, never through `slot_spine` tables), and the per-frame unit snapshot in `unit_query.lua`
  (`UQ.snapshot(team)`: one `GetTeamUnits` walk per frame, shared). A new feature that needs one of these answers adds to the service, not a new copy.
- **Cross-widget state:** `WG.*` channels and the `WG.MetalBot` fields are documented in `bar_framework/WG_CHANNELS.md`; read them through
  `game_state.lua` where you can.
- **Tests:** `python tests/run_tests.py` runs every suite in parallel (see `tests/LUA_TESTING.md`); run it before and after a refactor.
- **Checking a refactor:** run the live bots in eco_sim with `ECOSIM_ORDER_DUMP=<file>` before and after and diff the files (the sim uses a fixed
  `pairs` order in that mode, so identical code gives identical streams; `order_check.py`, which wrapped this for old bots, was removed 2026-11-30).
  eco_sim has no fights, so army-only code needs a real game too.  `tests/check_lua_unbound.py <dir>` finds a name a split-out module uses without binding.
  `line_transition.lua` was split into `bar_framework/line_transition/*.lua` this way (316k orders identical).
- **Checking a refactor (older method):** run the same stub scenario through the old and the new controller with `Spring.GiveOrderToUnit` wrapped to print every
  order, and diff the order streams (`tests/test_raid_bot.lua` was the scenario, removed 2026-11-22; seed `math.randomseed`; sort the lines if the scenario's `pairs`
  order is not stable). The lab broker, config and raid-response changes were verified this way (0 differences in 34k+ orders).

### Key Lua API calls used by bots

```lua
Spring.GetMyTeamID()           -- returns 0 or 1 (patched at test time)
Spring.GetTeamUnits(teamID)    -- list of unit IDs for a team
Spring.GetUnitDefID(uid)       -- unit definition index
Spring.GetUnitPosition(uid)    -- x, y, z world coords
Spring.GiveOrderToUnit(uid, CMD.MOVE, {x,y,z}, {})
Spring.GiveOrderToUnit(uid, CMD.FIGHT, {x,y,z}, {})
Spring.GetTeamResources(teamID, "metal")  -- returns current, storage, pull, income, expense
UnitDefs[defID].name           -- unit internal name (e.g. "cormex", "corcom")
UnitDefs[defID].customParams.iscommander  -- true for commanders
```

Widgets respond to Spring callbacks:
- `widget:GameStart()` — game clock begins
- `widget:GameFrame(n)` — called every frame (30 fps game-time)
- `widget:UnitCreated(uid, defID, teamID, builderID)`
- `widget:UnitDestroyed(uid, defID, teamID, attackerID, ...)`
- `widget:UnitFinished(uid, defID, teamID)`

**Economy simulator (2026-10-14): `eco_sim.py` + `ecosim/`** runs a bot's real Lua widgets against a simulated engine (positions,
footprints, builder reach/travel, BAR's builder-priority stall rule, extraction, stockpiles) under LuaJIT: a 20-min vacuum game in ~25 s,
~80 per 5 min with `sweep`.  Use it to rank eco ideas (`run`, `sweep`, `report`, `compare`, `calibrate`), then confirm the best in real
vacuum games.  Calibrated against real `[SNAP]` dumps (`metalbot_state_dump.lua`, installed by the harness); ~1.3x optimistic at 18-20 min
for tuned configs.  Docs, calibration and the tuning log: `knowledge/eco_sim.md`.  `candidates/STANCE_ECO` (no silo capstones, T2 lab
capstones on 15 grids, 10 fusion jobs) reached 5.7k m/s at 20:00 in a real vacuum game and `candidates/STANCE_ECO2` (capstones on
10 grids, 14 fusion jobs) **6.6-8.2k, mean 7.6k over 4 games** (sim 8.0k; STANCE_BOT 4.2-5.6k).
**`candidates/DRAGON_ECO`** (2026-10-14) = STANCE_ECO2's eco + a defend-then-Dragons army (Pounders -> Mammoths at
1.1k m/s, perimeter ring, Dragon lab + decoy commanders, waves of 50); first 2 games vs v16 lost to commander snipes, rounds 3-4 won
on phi; **2026-10-15 moved onto the normal pipeline**: the perimeter army is the stance plan `army = "perimeter"` (not a constant), the
Dragons carry the stance's `extras` behaviours `dragon_defend` (wait + help defend) / `dragon_raid` (waves of 50: commander, then build
power, AA, closest eco), the Dragon labs are the metal sink, `bar_framework/metal_sink.lua` (2026-10-16: any sink unit, spots 4 nanos apart, starts at 85% of the spine's spend capacity), and `slot_spine` `REBUILD_NANOS` rebuilds lost nanos.  See
`knowledge/bots/dragon_eco_2026-10-14.md`.

**T1 overhaul (2026-10-28).** `map_model` `MM.SetBase` / `BaseDist` / `Base` = the eco footprint (refreshed every 120 frames by `unit_runtime` `NetFootprint`; the spawn `MM.Home()` stays the axis). The threat map's `PosWeight`, raid_response's `HOME_R` (`OutsideHome`), the air alarm, home-guard posts and the AA ring measure from it, not from the commander's spawn; raid_response `OUR_HALF` (CORE_ROWS_ECO on) counts an enemy on our side of the map as an intruder, and `HOLD_HOME` is proportional (raid `need` / `committed`). T1 stances: `start` (`raid_start`, 2 groups) -> `start_brutes` (`raid_brutes`, 3 groups, income >= 250) / `t1_hold` (ring + `plan.raid_sections`: a quiet blob goes out as a raid group, never recalled) <-> `t1_push` (2 Brute groups + 1 slow Pounder group). New stance `plan` fields (default off): `raid_groups`, `slow_group`, `batch` + `prod_s`, `raid_sections`. Named behaviours `gator_raid` / `brute_raid` (name only, `[BEH]` rows); Lashers get `range_kite`; `click_army` `EVADE_FOE_PULL` steers an evade toward the enemy base. The machine editor shows each unit's behaviours and its "driven by" owner (`machines/README.md`). Real game vs CORE: batch reinforcement fixed 160 single-file gators behind two groups of 3; hold / push / sections not yet seen in a real game.

**Game reviews from replays (2026-10-29): `replay_logs.py <demo.sdfz> --bot-team N --bot-dir <LuaUI/Widgets snapshot> --out <dir>`** plays a replay back with the bot's widgets
(orders stubbed) plus the tracker / ledger / state dump for both teams, and writes per-team logs + a `result.json` the usual tools read (~11 min for a 30-min game). Snapshot
`LuaUI/Widgets` before a deploy replaces the code that played. First review: `knowledge/sessions/akumar_fmp_2026-10-28.md` (CORE_ROWS_ECO lost to a 56-skill player; ranked fix list).
Its low-risk fixes went into CORE_ROWS_ECO on 2026-10-29, all opt-in and listed in that note's "Implemented" table: `ARMY_SHARE_MAX` 0.8, raid_response `THREAT_HOME`, a linear `rows_default` v3 (raid first, hold last resort, no `t1_push`), `RAID_CARRY`, `idle_value.lua`, click_army `LEG_LEAD`, `PICKET` air scouts, lab_rules `AIR_AA_GATE`, `BLIP_SCOUT_SPEED`, the `eco_ratio` / `enemy_def` signals.
`bar_framework/air_transport.lua` moves a unit with an air transport (engine test `python tests/engine/transport_test.py`; a Valkyrie cannot lift an HLLT).

**Army groups + support elements (2026-10-30, branch `support-elements`).** Support units are not a stance share any more: `bar_framework/army_groups.lua` keeps a record per click_army attack group (`raid` / `slow`) plus the `stage` (the pool), and each kind opts into fixed-size support elements (`bar_framework/support/*.lua`: `aa`, `spam`, `rez`, `antinuke`, `jammer`, `scout`) through the unit_runtime option `SUPPORT = { raid = {...}, slow = {...} }` or a stance's `plan.group_support`. The labs build each element to its want and stop (lab_rules `group-support`, charged to the army budget); the spam element's Grunts come from a T1 bot lab + 4 nanos (`line_transition/spam_lab.lua`, `SPAM_LAB`). On in CORE_ROWS_ECO; first guesses, untuned. `[SUP]` rows. Notes, eco_sim numbers, gaps: `knowledge/bots/support_elements_2026-10-30.md`.

**Nano-column block (2026-10-30, merged into main with support elements; bot `candidates/CORE_v4`).** `LT_CFG.NANO_COLS` replaces the mex grids with a block B N B N B N B (nano columns with a building column each side) beyond the line, built by fronts growing up and down (T1 air cons: nano rows, mex / wind blocks; T2 cons: retrofits to moho / fusion), nano focus at high builder priority, parking to the army share, nano reclaim behind retrofits, an air-transport ferry of 2 line nanos to start it (`bar_framework/line_transition/nano_cols/`). Test bot `candidates/CORE_NANO_COLS`. eco_sim (8 seeds, spawns `2816,1904;9472,10384` so 3 columns fit): mean income doubling 200->3200 m/s 1.71 min vs 2.52 for the grids at 0%, 8.8k vs 6.3k at 20:00. Off by default (flag off = identical orders). Notes: `knowledge/bots/nano_cols_2026-10-30.md`. eco_sim now reports doubling times (`dbl_*`) and models builder priority and air transports; `METALBOT_DEATHMODE=neverend` quits cleanly after the end score.

**Scout wing (2026-10-30, branch `scout-wing`).** Constant map vision from ~9:30 (air lab at 7:00): `line_transition/scout_lab.lua` (`SCOUT_LAB`) puts an air lab + a vehicle lab (2 nanos each, HIGH builder priority, rebuilt when killed) past the end of lane 4; lab_rules `scout-lab` owns their queues; `bar_framework/scout_wing.lua` (unit_runtime `SCOUT_WING`) owns their units: 3 Finches orbit just outside the enemy's known buildings (the ring grows as they build out), 2 orbit our base, the rest sweep stale map cells and lost enemy groups; ground scouts hold posts; every loss is rebuilt. On in CORE_v4 (PICKET off). `[SW]` rows (kept in `result["bot_echo"]`). Notes + eco_sim cost: `knowledge/bots/scout_wing_2026-10-30.md`.

**AIR_TIMING + unit_runtime (2026-10-25).** CORE's unit controller is now `bar_framework/unit_runtime.lua` (`UNIT.Install`). CORE's
`unit_controller.lua` is a stub, so **a new CORE variant is three short config files, not a copy.** `candidates/AIR_TIMING` = CORE with
the stances `anvil_open` (10% share, the ground only holds) -> `anvil_burst` (a one-off T1 bomber burst, `BURST_SWITCH` /
`strategy_hooks.burst_switch`, stance `plan.share`) -> `anvil_hold`, plus smaller build-power-first Dragon waves. Notes:
`knowledge/bots/air_timing_2026-10-25.md`. Framework changes from it (every bot on unit_runtime / lab_rules / line_transition):
plan army `"defend"` (maneuver blobs + push when ahead; `"hold"`'s parked ring is gone), plan `bomb_run`; **air defence**
(`mb.airRaid`: an AA floor once a bomber is seen; a large raid clears every lab's queue for AA via lab_broker mode `"flush"`,
`AIR_RUSH_SHARE` 1.0, all ground AA + fighters to the raid); **T1 air con recovery** (`AIR_CON_LABS`: a deficit turns a grid capstone
into a T1 air lab; cons spread over all T1 air labs). Known bug left: `endgame.Strike` parks bombers so click_army's bomber runs never fly.

**CORE_HUMAN, ledgers, test tracker (2026-10-25).**
- **`candidates/CORE_HUMAN/`** = CORE's macro and lab rules with an EMPTY unit controller: a person micros the army, `human_control_logger.lua` records it.
  `stance_panel.lua` (right-edge buttons, `/stance <name|next|prev>`, `/share <0-100|auto>`) picks the stance and the army share (macro_runtime
  `MANUAL_STANCES`, `WG.StanceRequest`, `WG.ArmyShareRequest`). Deploy: `.\deploy.ps1 -Bot candidates\CORE_HUMAN`. The logger now attributes orders with
  `widget:CommandNotify` (UI only): `[HCL] cmd/queue` rows are the person's, the rest is `lua_orders` (older logs mix in the macro's orders: filter to army units).
  Notes + a read of a game + Dragon/sink math: `knowledge/bots/core_human_2026-10-25.md`.
- **CORE (and CORE_HUMAN) changes:** `REZ_LAB` (a reserved, urgent T1 bot lab on the line, `line_transition/rez_lab.lua`) + rez floor (`REZ_START_FRAME` 3:00, `REZ_BASE` 8,
  `REZ_MAX` 20); `SINK_MAX` 40 / `SINK_PARALLEL` 5 (10 sink labs absorbed ~4.3k m/s and the bank floated to 600k at 9.4k income); the minelayer (Trapper, `cormlv`)
  is no longer picked as a con (`BT.PlacesEconomy`); `SHURI_LIFT_ALWAYS` (CORE_HUMAN) keeps the Shuriken floor without a raid signal.
- **Ledgers:** `ledger_logger.lua` writes `[LED] spend / fight / value / scout` rows, `python ledger_report.py [log]` reports them and ranks the GAPS. A unit's worth
  (`bar_framework/value_weights.lua`): army = cost, eco = cost + 60 s of income, build power = 3 x cost + 60 s of throughput, commander 25k. `knowledge/ledgers.md`.
  `find_weakness.py` on CORE (runs_tide, 10/16): metal float first, then early warning, undefended eco, AA cover; the 10/25 games agree on float.
- **Rez broker + creep (2026-10-25).** `bar_framework/rez_broker.lua` (unit_runtime `REZ_BROKER`, on by default for every CORE variant: CORE, AIR_TIMING) is the one owner of rez-bot orders: registered jobs
  (`wreck` reclaims, and resurrects only while the metal bank is over 50% (`RESURRECT_BANK`), `repair`, `trail`; add logic with `RB.AddJob{name, prio, find, valid, claim}`), commitment (`MIN_HOLD` / `MAX_HOLD`), wreck / friend
  reservations; rez_crew only supplies the finders. The line's rez lab is published as `WG.RezLab`; lab_rules' `rez-lab` want owns its queue (`lab.only` in lab_broker) so no
  scout / floor / radar rule can fill it, and other labs stop making rez bots while it stands. `scout_net` `CREEP` (unit_runtime default on; `SCOUT_NET = { CREEP = false }` opts out): parked units for vision that GROW like zerg creep: a post grid, a new unit takes a post adjacent to the creep (held posts, our sight, the base, a radar's cover) toward the enemy; front points (enemy groups, the enemy base, where a unit died or met an enemy) forbid posts on or behind them; ground radar units grow a wider net as they are built; a creep unit with an enemy in its vision gets an urgent RETREAT claim even while walking; income-gated (`CREEP_*` options). lab_rules `scout-ahead` inserts scouts into busy queues (`SCOUT_AHEAD`) -- the old empty-queue scout rule never fired in a working lab. Tests: `test_rez_broker`, `test_scout_net`.
- **Test tracker:** `python tests/run_tests.py` logs every run (`tests/test_tracker.json`, `test_history.jsonl`, git-ignored); a suite with 20 passes in a row is
  skipped; `--touched` also runs stable suites covering a changed file, `--all` runs everything, `--status` shows streaks. Coverage = the repo paths a suite's source names
  plus `tests/covers.json`. `tests/LUA_TESTING.md`.

**State machines (2026-10-26).** *When* CORE changes stance and army share is data, not hook code: `machines/<name>.lua` (a stance machine + an army-share machine,
nodes = stances / share values, edges = boolean conditions over named signals, `bar_framework/signals.lua`), run by `bar_framework/fsm.lua`, loaded by `MACHINE = "core_default"`
in `candidates/CORE/macro_controller.lua` (`false` = the old CFG switch options, also the fallback). The two machines read each other through the `stance*` / `share*` signals.
Edit them graphically in `machine_editor.html` (run `python fsm_index.py` first; it also shows the always-on built-in rules from `machines/builtin_rules.lua`). Every transition logs
`[FSM] ...`. Format and workflow: `machines/README.md`. A new "when" rule = an edge or a signal, not a new hook.

## After a fix: capture it in tracking (user, 2026-11-21)

Like adding a test: when a session finds and fixes a real problem, end it with a capture (`/track-fix` walks through it).
1. Name the **root cause** in the original bot.
2. Check whether an **existing measure** flags it: tracker rows, `find_weakness.py`, phi, `ledger_report.py`, `eco_sim.py compare`, `match_summary.py`.
3. If none does, add the **smallest measure that separates before from after**, and check it on before / after runs.
4. **Log it** in `knowledge/tracking_log.md`: problem, root cause, measure and where it lives, before -> after numbers.

One entry per real root cause, not per tweak. Entry #1: build power over-built for the eco it builds (eco payback / BP:eco; `bp_overbuilt`).

## End of session: clean up replays (user, 2026-11-26)

Harness games save `.sdfz` replays into BAR's demos folder (handy during the session, clutter after). Before ending a session run
`/clean-replays` (`python replay_cleanup.py list | clean | keep <name>`): it deletes the replays the harness made (logged in
`replays/manifest.jsonl`; the user's own human-game replays are never touched). A notable game is moved into the git-ignored `replays/`
folder instead (`keep`); ask the user if unsure.

## Running a test

**Default testing policy (user, 2026-10-26) -- overrides the longer advice below when they conflict:**
1. **Eco sim first.** Anything that does not involve the army fighting -- economy, build orders, building an army, scouting patterns (the sim has no real enemy to see) --
   is tested in `eco_sim.py`, not a real game. Only fighting needs a real game.
2. **Otherwise run ONE real game** long enough to see the change. An early-game change = a 10-minute game (`--end-minutes 10`). No A/B, no repeats, no slot pairs, no baseline
   unless the user asks for one.
3. **Do not write new Lua unit tests** unless something broke in a real game (then a regression test for that break is fine). Do not run `tests/run_tests.py` as the test of a change;
   running the existing suites after a refactor is still fine.
4. **No one-off bots for a test.** Make the test a variant of CORE (stance + config, `candidates/CORE`-derived). If a variant cannot do the test, say why before building anything else.

### Locally (Windows)

```powershell
cd C:\Users\malco\OneDrive\Documents\GitHub\MetalBot
python bot_testing.py --bot1 OK_BOT --bot2 MY_BOT --duration 300 --save-replay
```

- `--bot1` / `--bot2` — folder names (relative to repo) or absolute paths
- `--duration` — real-wall-clock seconds to run (game runs at `--speed`, default 10x)
- `--server spectator|host` — default `spectator`: a third, bot-less headless process hosts so
  both bots get the same order latency. `host` is the old layout (team 0 hosts) and gives team 1
  several game-seconds of extra lag at high speed — see `knowledge/lessons_learned.md`
- `--speed auto|N` — default `auto`: the spectator host's Speed Governor moves the speed between
  `--min-speed` (2) and `--max-speed` (40) to hold the bots' order round trip near `--target-lag`
  (30 frames). In a DRAGON_BOT mirror that is ~11x early, ~7x by 8 min, ~2x by 10 min as the sim
  gets heavier. A number pins the speed (lag then grows with it: ~20 frames at 10x, ~40 at 20x,
  and the bots fall behind once the sim can't keep up). The result prints `Order latency` and
  `Game speed` blocks
- `--profile` — logs `[PROF]` lines: per-widget Lua milliseconds per game-minute on each bot process
- `--save-replay` — saves a `.sdfz` replay to BAR's demos folder

### Single-client mode (`--server single`, added 2026-10-08)

One `spring-headless` process runs **both** bots (`single_client.py`; `ab_test.py --server single`,
`$env:SERIES_EXTRA="--server single"` for `series.py`). The normal layout runs three processes that each simulate the
whole game; here a spectator host turns on `cheat` + `godmode 3`, NullAI leads both teams, and every bot widget is
wrapped in a per-team shim (own team id, fog via the team's LOS/radar, orders only to own units, per-team `WG`, log
lines tagged `<T0>`/`<T1>` and split back into per-team logs). A 20-minute LINE_CLICK mirror takes ~2.5-3.5 min wall
(normal: ~12 min, and it often hits the wall-clock backstop first) and ~4 GB of RAM instead of ~11 GB.
Things that bit while building it (details in the `single_client.py` docstring):
- Widget orders still go through the engine's local network loop, so its own governor holds the order round trip near
  `--target-lag` (pinned at 150-280x the lag was 150-320 frames and the bots fell apart).
- BAR's stock automation widgets (nano turrets on FIGHT etc.) do nothing for a spectator; each team gets a shimmed
  copy (`STOCK_WIDGETS`). Without them the bots spent ~35% less by 5:00.
- It pins its main thread to core 8 (`main_core_masks(4)[3]`); the engine default core is the one a normal match's P0 gets.
- LuaUI garbage outran BAR's per-Update collector at high game speed (1.2 GB, LUA_ERRMEM after END_SCORE, process
  never quit); `GC_WIDGET` now collects per sim frame (peak ~550 MB, `[MEM]` rows). BAR fixes the all-Lua limit at
  1536 MB in modrules, so it cannot be raised. `result["lua_failure"]` flags any Lua OOM or removed match widget.
- Radar blips show a unit type only with the engine's rule (seen in LOS **and** on radar ever since, bits 4+8).
- Speed (2026-10-08): single mode disables BAR's ~193 display-only widgets (`UI_WIDGET_PREFIXES`; AdvPlayersList
  alone cost ~8 s a game), and `bar_framework/threat_map.lua` scans our combatants once per frame instead of once per
  incident per call (identical results, `tests/test_threat_map_cache.py`) -- that loop was most of the unit
  controller's time. LuaUI time per 20-min LINE_CLICK_v12 vs LINE_CLICK game 170 s -> 25-56 s; game-minutes 1->20
  took 319 s before, 164 s after (one game each, games vary ~1.5x). Simulation is now the main cost.
- **Run single matches in parallel -- the remaining big speed-up.** Each match is one engine process on one core
  (~4 GB RAM; this PC has 8 physical cores). `claim_core()` locks a free physical core per match
  (`%TEMP%\metalbot_single_core_<n>.lock`, released when the process exits; cores 8, 6, 4, ... first, the three a
  normal match pins last), so just start several `bot_testing.py --server single` runs at once. Measured 2026-10-08:
  3 full 20-min v12 vs LINE_CLICK games side by side took 272 s in total (247-271 s each vs ~212 s alone: shared
  memory bandwidth costs ~20% per match) = **~2.3x throughput**, all ended cleanly. Limit by RAM (~4 GB each, more in
  long games) and leave cores for anything else running. `series.py` is still sequential; launch several series (or
  match processes) yourself. Not worth it: more bot Lua work (all widget Lua is ~20% of a game now, <1.25x even if
  removed) or a higher `--target-lag` (the governor only limits the first ~8 min; after that the sim is CPU-bound).
- Long games: from ~30 game-min the sim runs at ~1x with big armies, so a 60-min game takes roughly 40-60 min wall;
  pass `--duration` of ~5400+ (the default backstop for `--end-minutes 60` is ~27 min). Two 60-min attempts ended
  cleanly on commander kills at 32 and 39 min (lag <=50 frames, LuaUI <=390 MB); a full 60:00 run is still unchecked.
**Validation (2026-10-08, main PC):** behaviour matches normal mode (spent 3.0k/9.8k/26.7k at 3/5/8 min vs
2.9k/9.1k/25.5k; army at 10:00 11.2k vs 11.4k); fog audit (engine LOS bits vs LOS map at unit positions) agrees on
1993/1994 in-LOS checks, ~93% of enemy checks hidden; per-team metal/energy match the replay's engine team stats within
~1%; order lag p90 19-31 frames all game; zero Lua errors. Mirrors (6 x 20 min LINE_CLICK): slot0/slot1 END_SCORE
0.96, 1.21, 1.04, 0.99, 1.03, 0.59 -- geo-mean 0.95, no slot-0 edge, per-game spread ~1.28x. v12 vs LINE_CLICK
(12 games): v12 3 commander kills, score-game geo-mean 0.96 -- the TreeServer 1.36x did NOT reproduce, but normal mode
on the main PC didn't either (2 games, geo-mean 0.89). **Normal mode's late game runs under huge order lag on the main
PC** (governor at its 2x floor from ~12 min: lag ~160 frames at 15:00, 600-850 at 18:00, slot 1 worse); single mode
holds ~20-30 frames all game, so the two modes are not comparable and 20-min normal-mode results are partly a lag test.

### Remote test machine: TreeServer (Windows laptop)

A second Windows laptop, set up 2026-10-05, runs the same harness so the main PC stays free.
(`remote_testing.py` only knows the two Raspberry Pis; TreeServer is not wired into it.)

- Tailscale IP `100.104.234.20`, login `malco` (the device name is `TreeServer`, not the login).
  Key-only SSH: `ssh -i ~/.ssh/id_ed25519_nopass malco@100.104.234.20`.
- Repo clone: `C:\Users\malco\Documents\GitHub\MetalBot` (plain Documents, not OneDrive); update with
  `git pull`, then run `deploy.ps1` there. BAR is installed in the same place as on the main PC, so the
  harness works unchanged.
- Node.js is not installed, so `replay_analysis.py` won't run there yet.
- It sleeps after 30 min idle on purpose. Start the keep-awake script on it before a test session; SSH
  and Tailscale drop while it sleeps and it can't be woken remotely.
- Run both bots of an A/B on the same machine. TreeServer's CPU differs from the main PC's, so the
  speed governor reaches a different game speed and results are not directly comparable across machines.
- If a match there ends implausibly early (the first smoke test ended after ~38 game-seconds with every
  building self-destroyed; later runs were normal), rerun before trusting it. Cause unknown.

## How matches end

A match runs normally until **`--end-minutes`** of game time (default 60). Then both commanders
self-destruct and the winner is declared from stats, not from which suicide the engine
processed first. Each process scores only its **own** team (a headless client cannot see the
other; the tracker's `[TRK] init` line logs `fullview=0` in both), and Python compares the two:

    score = army metal value (finished, armed, mobile units) + --eco-weight (default 60) x metal income/s

A score must beat the other by 10% to win; otherwise the result is a draw (`end_score_tied`) —
it deliberately does NOT fall back to units built. `--duration` is only a real-time backstop; if
it fires first the result is tagged `end_score_wallclock` / `end_reason: wallclock` and is not a
full-length verdict. Default `--duration` is derived from `--end-minutes` (~frames/80 + 300s).

## Stats tracker

`metalbot_stats_tracker.lua` is a general widget (also deployed to BAR by `deploy.ps1`). Each
headless process gets its own copy, so it logs only what that bot can see. Every 30 game-seconds it
writes `[TRK] eco | units | army | intel | combat` rows plus once-only `event` lines; the harness
parses them into `result["tracker_timeline"]` (dicts with `kind`, `frame`, `team` and the fields).
The header comment in the file is the reference for every field. The signals that matter for finding
weaknesses:

- **Economy/production:** stall and float fractions, metal pull vs income, `units_total`/`unit_cap`,
  factories busy/idle, build power idle.
- **Threat response:** `first_enemy_seen`, `first_enemy_near_base` (with `warned_dist`/`lead_frames`),
  `first_damage_taken`, `first_army`, `first_defense`, `first_aa` (dedicated AA only), and how much
  of the army/defence can hit air (`*_hits_air`, `aa_dedicated`) or ground.
- **Awareness:** `los_frac`, `radar_frac`, `explored_frac` (share of the map ever seen);
  `fresh_home/corridor/enemy/mex` (age-weighted, by zone), `believed_mv` (remembered enemy),
  `arrivals_n`/`arrivals_warned_n`/`lead_med`, `lost_unseen_*`. Enemies are found with
  `GetAllUnits()`; `GetVisibleUnits` is camera-culled, so intel in results before 2026-09-23 is blind.
- **Ability to act:** `fac_bp`, `fac_bp_open`, `fac_bp_useful` (lab support BP capped per
  game_mechanics 2.5), `mob_bp`, `nano_idle_bp`, `army_em`, `army_m_per_bp`, `build_sites`,
  `ground_fac`/`fac_exit_ok` (path out of each ground lab), `stuck_units`, `air_trans`, `max_tech`;
  `fac_boxed` event. Eco row: `metal_pull_avg`/`energy_pull_avg`/`*_inc_avg` (interval averages).
- **Roles and home defence:** `home_guard_gnd_mv`/`home_guard_air_mv` (armed value near base),
  `rez`, `util_intel` (mobile radar/jammer).
- **Attrition:** `cons_alive`, `lost_cons`, `cons_all_dead`/`cons_restored` events, `lost_enemy_*`
  (enemy-attributed losses; `lost_*` also counts the bot's own reclaims), `killers=`, `lost_to_air`.
- **Engagement shape:** `pm_deaths`/`pm_isolated`/`pm_support_avg` (did our units die alone?),
  `groups`/`main_share` (is the army one group?).
- **Cover and strategic threats:** `fac_aa_cover`/`fac_aa_ded_cover`, `fighters`; `antinuke`,
  `fac_antinuke_cover`, `silo`, `lrpc`; enemy `first_enemy_nuke`/`first_enemy_lrpc`.
- **Commander:** a `cmdr` row (hp, distance from base, enemies/friends/AA/anti-nuke near it) and
  `commander_lost killer=`.
- **Radar blips:** radar-only contacts are tracked; a moving blip's speed is matched to unit types
  (either/or): `first_radar_moving`, `blip_*`, and `WG.StatsTracker.DecodeSpeed(speed)` for bots.
- Not tracked: cloaked/stealth units (see `knowledge/game_mechanics.md` 7.5).

`python find_weakness.py result.json` reads those rows and ranks likely weaknesses; the
`/find_bot_weakness <bot>` command wraps it into a full diagnosis (it reports weaknesses, it does not
fix them; `improve_bot` does that).

## Reading test results

The test prints a summary at the end:

```
Non-commander units built:
  Team 0 (BOT_A): 758    ← more units = better economy/production
  Team 1 (BOT_B): 602

Sanity checks:
  [PASS] Team 0 built 758 non-commander unit(s)
  [PASS] Team 1 built 602 non-commander unit(s)
```

**Do not compare two bots with a single match.** There is a large advantage to whichever bot
is passed as `--bot1` (slot 0) — large enough that a bot beats *itself* from slot 0. Use:

```powershell
python ab_test.py --bot-a candidates/MY_BOT --bot-b pool/bots/champion_v1
```

It runs one match per slot order by default (`--repeat N` for more) and compares the bots
**within each match** (A value / B value), which cancels match-wide swings; the geometric
mean over both slot orders cancels the slot bias. A winner must lead in every match and clear
~2σ of the paired noise: ×1.15 at one match per slot, ×1.08 at three (`PAIR_LOG_SD`,
re-measure as A/Bs accumulate). One match per slot catches ~15% effects and breakages; raise
`--repeat` for smaller effects or when ranking several bots. Also check the mechanism directly
(the log line or tracker field the change should move). **`NO DIFFERENCE DEMONSTRATED` is the
normal honest outcome** — log it as that, not as a narrow win or regression.

Two separately measured reasons a single match proves nothing: the slot-0 advantage above,
and run-to-run noise between byte-identical bots.

**Noise compounds, so measure early.** Spread between identical bots, army value: 1.07x at
frame 7200, 1.14x at 14400, ~1.35x at 18000, 2.00x at 36000. `ab_test.py` defaults to **army
value at frame 14400** (8 game-min) — the latest point still under ~1.15x noise. **Detectable
effect ≈ 15–20%; anything smaller is not measurable here at any frame.** A *longer* match is a
*worse* measurement — do not raise `--duration` hoping for a cleaner signal.

Use `python checkpoint_map.py <abtest-temp-dir>` to chart signal against noise per frame when
a result is ambiguous.

- **Cut stats where the game is clearly won (user 2026-11-30).** Trades and kills after that point are a winner killing undefended
  things; quote the [DTH] / trade numbers from the minute before the turn (phi lopsided, the enemy's army or defence gone), and say where
  the cut is. How a side gets to the winning state is what matters.
- **Army metal value at frame 18000** (10 game-minutes) is the metric, not units built. Slot 0
  saturated the old ~2000 unit cap in a 300s match (the cap is now 5000), so end-of-match numbers can't tell two
  competent bots apart.
- Each team's numbers must be read from its own process — team 0 from P0, team 1 from P1.
  `fullview=1` does not give cross-team visibility in headless.
- If a team built 0 units, the bot crashed or failed to connect.
- Game speed is automatic by default (see `--speed`); `--speed 100` was the old setting and reached
  ~1500-2000 frames/s early on this PC, but with one-sided order latency (see `--server`).
- Lua errors mentioning `gui_pip.lua` / `CreateShader` are BAR's own stock widget failing
  headless. They appear in every run and are harmless.

Everything in `knowledge/strategy_log.jsonl` logged before 2026-09-18 was measured under a
broken harness and is void — see the top of `knowledge/lessons_learned.md`.

### State-value score (`bot_score.py`, report only)

`python bot_score.py result.json [--detail FRAME] [--ref other.json:TEAM]` estimates how strong
each side's position is (phi, in metal-equivalents) at checkpoints. It breaks the score down into
materiel, economy, **ability to act** (the scarcest of metal, energy and build power, and names
that binding constraint), exposure and awareness. It is computed from the tracker rows, so old
results can be re-scored; weights live in `score_config.json`. `bot_testing.py` prints it and saves
it as `result["phi"]`, and `ab_test.py --metric phi` compares on it. It does **not** decide
winners yet. `score_eval.py <results...>` checks it against real outcomes and mirror-match noise;
the rationale and validation log are in `knowledge/scoring.md`. Update that log whenever the
weights change.

### Replays (`--save-replay` + `replay_analysis.py`)

A saved replay records **both** teams from the engine's own team statistics, so it is the one
place to see each side's numbers from a single source (each process's logs only see its own
team). The harness prints the path (`Replay saved: ...data\demos\<name>.sdfz`).

```powershell
python replay_analysis.py "<path>.sdfz" --no-history        # text report, both teams
python replay_analysis.py "<path>.sdfz" --no-history --json # full analysis as JSON
```

Omit `--no-history` to also append a record to `knowledge/replay_history.jsonl`. It reports per team:
metal/energy produced, energy wasted, peak income, units produced/lost/killed, damage
dealt/received, first combat contact, and checkpoints at 120/240/450/600 s of game time. Needs
Node.js and `npm install sdfz-demo-parser` (already installed in this repo), and a match
that ended cleanly (a killed process leaves a 0-byte `.sdfz`). Its "Duration" line is not the
game length; use the checkpoints.

## Deploying changes

After editing any Lua file, run the deploy skill so changes are reflected in the BAR widget folder:

```
/deploy
```

Or the deploy skill runs automatically when a `.lua` file is created or modified.

## Project layout

```
MetalBot/
  bot_testing.py       — test harness (single match; rarely what you want directly)
  single_client.py     — --server single: both bots in one engine process (shim, governor, stock widgets)
  ab_test.py           — CORRECT way to compare two bots: both slot orders, frame-18000 metric
  find_weakness.py     — ranks likely weaknesses from a result's tracker_timeline
  bot_score.py         — state value phi per team per checkpoint (config: score_config.json)
  score_eval.py        — does phi predict winners? noise in mirrors; weight fitting
  ledger_logger.lua    — widget: [LED] spend / fight / scouting-lead ledgers; ledger_report.py reads them (knowledge/ledgers.md)
  stance_panel.lua     — widget: stance + army-share buttons for CORE_HUMAN (MANUAL_STANCES)
  replay_analysis.py   — economy/combat telemetry from a .sdfz replay (needs a clean game-end)
  build_order_sim.py   — beam-search opening optimizer; modes incl. max_rate, `spend` (most metal spent
                          with an army floor by a deadline) and config-driven
                          `raid` (raid_configs/*.json: unit milestones, required/weight)
  blueprint_gen.py     — turns a build_order_sim.py result into a blueprint .lua + layout image;
                          reserves an exit corridor (M.keepout) for ground-unit factories
  OK_BOT/              — original reference bot (Cortex faction)
  INACTIVE_BOT/        — builds nothing: the opponent for pure-economy runs
  RAIDER_BOT/          — exploiter: air raid (bombers) on an early timer
  GROUND_RAIDER_BOT/   — exploiter: ground raid (Incisors + fighter escort) on an early timer
  candidates/          — the live bots: CORE_T1G family + CORE_v5 (each folder: macro/lab/unit_controller.lua)
  frozen/              — frozen bots, each with its own framework copy (freeze_bot.py)
  blueprint_placer.lua — shared helper (distributed build orders, mex grid expansion)
  bar_framework/       — shared modules loaded via VFS.Include; bar_framework/README.md says what each does
  tests/               — plain-Lua tests: spring_stub.lua + test_*.lua (tests/LUA_TESTING.md)
  archive/             — retired bots, candidates, framework modules, tests, root files (archive/README.md); not deployed
  blueprints/          — blueprint .lua files + the build_order_sim.py results they came from
  raid_configs/        — build_order_sim.py `raid` mode configs
  knowledge/            — game info + how bots are built (README.md indexes it; bots/ design notes, plans/ open work, sessions/ dated logs)
  knowledge/raid_runs/ — saved exploiter-bot match results and analysis
```
