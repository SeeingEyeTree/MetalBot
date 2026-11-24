# Forward spine, defence interrupts, far-out defence (2026-11-23, CORE_v4)

User's ask: the spine grows toward the fighting / the enemy's build power, in small blocks (a T1 vehicle lab + 4 nanos,
`blueprints/general/Demonstrative.lua`), so production sits closer to the front and slow units arrive sooner. Spreading the build power needs
defence interrupts (standby cons drop static defence, all nanos in reach help at HIGH priority) on the spine and on the nano columns, a
dedicated force for the nano columns, and air labs swapped in when they are threatened. Later in the session: park the nanos furthest from
where units are needed; air labs need no door paths.

## Geometry (`bar_framework/spine_grid.lua`, pure Lua)

- **Block:** corvp 96 at the centre + 4 cornanotc 48 at (+-72, +-72) = a 192 square (`blueprints/general/ForwardBlock.lua`).
- **Lattice:** blocks are 336 apart, so the lanes between them are 144 = one T2 lab (coravp / coralab / coraap). Every lab faces +u, toward
  the enemy.
  - **Side lanes** (along the axis, between columns) take T2 labs.
  - **Cross lanes** (in front of the doors) stay open.
  - **Crossings** of a 2x2 quad take a gantry (192). It overlaps the 4 inner corner nanos by 24, so those are reclaimed first.
- **Door rule:** `G.DoorPaths` is a BFS on a 24-elmo grid, with every footprint grown by the unit's clearance (t1 24 / t2 32 / t3 56; a
  Behemoth is 112). It must reach the outside of the lattice's box from the cell in front of every ground lab's door. Air labs (corap,
  coraap) need no path, but they still block others.
- A gantry's door is the next row's side lane, and the lane of its own row has its door on the crossing. **A gantry needs both lanes of its
  column free**, so its job clears what stands there first.
- **Facing:** Spring's facing 0 is SOUTH (+z). `blueprint_editor.html` labelled it "North", so the user's drawing has its T2 labs on the real
  doors. The labels are fixed.

### Engine pathing test (`combat_arena/path_out.lua`, `python combat_arena/path_out.py`, ~6 min)

The test `/give`s layouts that spine_grid itself builds.
- **Door phase:** 5 units are given in every lab's yard and MOVEd 900 past the layout.
- **Production phase:** the T1 and T2 labs build on REPEAT, with nanos guarding.
- **Open case:** one lab of each kind alone on open ground gives the baseline.
- **Results:**
  - Every lab of every spine layout gets its units out: quad, T2 swap, T2 bot lab, gantry, gantry with fill, and a 6-row chain with all of
    them.
  - The BFS agrees with the engine on every lab, including each boxed lab of the Demonstrative control, where 13 labs are stuck as drawn.
- **Exit times:**
  - The front row is 1.0x open ground.
  - Rear rows are 2.5-3.2x (14 s vs 5): they drive round the front row toward a forward goal.
  - A 6-row chain's rear labs take ~40 s, and its gantry 57 s: that is travel along the flank, not trapping.
- The first version of lane fill (2 columns of nanos at a lane's edges) left a 48 sliver a Pounder fits into that leads nowhere. Units
  wandered in it, so the fill is now 3 columns (solid).

## The spine (`slot_spine.lua` GRID; CORE_v4 `SPINE_CFG.GRID = { COLS = 2 }`; options in `M.GRID_DEFAULTS`)

- **Origin and axis:**
  - The origin is where the stacked spine's first block would sit, so the opening's timing is the same.
  - The axis points at `env.Foe()`, the enemy's build power (`mb.enemyBP`) or else its base, snapped to 4 directions and never back into
    the line.
- **Growth:**
  - A new block goes to the free neighbour cell nearest the pull point: our attacking groups' value-weighted centre (`WG.ArmyGroups`,
    remembered 60 s), else the enemy's build power.
  - A row is completed (2 blocks side by side, any adjacent columns, `SIDE` 2) before the next starts, so every block gets a lane / quad.
  - A cell is refused if it is in the line, on the nano-column strip, past `MAX_FRAC` 0.45 of home->enemy, threatened (`SAFE_R` 900), on
    bad ground (TestBuildOrder), or it would box a door.
  - Blocks open when the nano throttle wants nanos, **and also when a lab has no slot of its tier** (`GridGrow`, at most one per 20 s). Without
    the second rule the planner sat on "wants 2 more coravp / 3 more corgant" for 8 minutes.
- **T2 swap:** the T2 lab is built in a side lane. Once it stands, the 2 T1 labs beside it are reclaimed (their slots merged), and their
  blocks fill with 12 more nanos each (4x4).
- **T3:** the gantry's job reclaims the 4 inner nanos, then builds it. Once it stands, its quad's empty blocks and its own row's lane fill
  with nanos.
- **Fill nanos** are held and released by the normal nano throttle, nearest the big lab first.
- **PARK_FRONT** (user): the nanos kept working are the ones nearest `env.ReinforcePoint()`; the ones furthest from it are parked.
  - The point is a raid at home we are defending (`mb.raid.groups`), else the front our attack groups fight at, else the enemy.
- **HIGH builder priority** for spine labs / nanos is an option (`GRID.HIGH`), off: the eco's builders are HIGH already.
  `bar_framework/build_priority.lua` is the shared helper.
- **New API:** `OnLattice(x, z, pad)`, `MemberIDs()`, `GridPlan(n)`, `WantTemp(key, lab, n, ttl)`, `TempLabs(key)`, `GCfg()`.
- **GRID off is identical:** `order_check.py check` gave STANCE_ECO2, RAID_BOT, DRAGON_ECO, the vacuum game and CORE_ROWS_ECO identical
  order streams. `tests/test_slot_spine.lua`: 106 checks pass.

### eco_sim (CORE_v4, 4 seeds, 20 min, no vacuum)

| | 12:00 | 14:00 | 16:00 | 18:00 | 20:00 |
|---|---|---|---|---|---|
| income, GRID off | 797 | 1348 | 2566 | 4151 | 5346 (mean 5676) |
| income, GRID on | 969 | 1832 | 3559 | 5030 | 5908 (mean 6186) |
| army spent m/s, off | 283 | 183 | 324 | 933 | 1501 |
| army spent m/s, on | 187 | 113 | 402 | 1272 | 1947 |

Medians; the means are in brackets.
- Army spend over the 20 minutes is about +20%.
- **12-14 min dips** while the first swaps put metal into fill nanos and lab swaps.
- Lua errors are at baseline (158-163, all pre-existing click_army / push stub errors).

## Defence interrupts (`bar_framework/defence_interrupts.lua`, macro side, `DEFENCE_INTERRUPTS = {}` in CORE_v4)

- **Input:** area_defence publishes `mb.defence.list`, one row per threat: target `ex/ez`, arrival `t`, `need`, and `built` = walls,
  borrowed army and free units that reach it in time. It also publishes `mb.defence.airs` (enemy air-to-ground per area). New areas:
  `SPINE_AREA` "spine" (members = `WG.Spine.MemberIDs`) and `NC_AREA` "nanocols" (members = `WG.NanoCols.Members`, own walls). Both are
  `prefer`red in a tie with main.
- **Shortfall, just in time:** fire when `need - built - static in reach > 0` and the threat arrives within the build time + 6 s. The build
  time is the defence's buildTime / (the con's BP + the nanos in reach). If the units can hold it, nothing is built.
- **Proximity:** an enemy within 600 of the building it heads for fires an interrupt whatever the shortfall; 800 when the con can build the
  T2 pop-up.
- **What and how many:** a Viper pop-up when the con can build it and income is at least 400, else a Twin Guard. AA gets flak or a Thistle at
  0.5x the enemy air value near the area. As many as cover the shortfall; static counts 2x its cost. No caps.
- **Cons and spots:**
  - The spine's own cons serve the spine; for the nano columns, 2 T1 air cons are held (con_broker owner "dint") and parked at the block.
  - The spot is inside the con's build range (no walking) on the threat side, never on the lattice or the nano-column strip.
  - The order is `CMD.INSERT` at the front of the con's queue, which overrides any reclaim; the con resumes its queue after.
- **Nanos:** every spine / nano-column nano in reach repairs the frame at nano_broker DEFEND (which beats reclaim claims) and HIGH priority.
  Spine nanos go back to low after.
- **Reclaim:** only while the metal bank is under 2% of storage and pull is over income, with no threat within 1500 (`WG.DefenceInterrupts.Protected`).
- **Logging:** `[DINT]` rows.

## Far-out defence for the nano columns

- **Dedicated force:** the "nanocols" area's own walls of 3 Pounders (area_defence's wall squad does it for every declared area).
- **FAR_AIR:**
  - **Trigger:** a nano-column threat that is not covered, where no free unit gets there in time (`slack < 0`) and the lab exits are further
    than its arrival time, held 15 s.
  - **Signal:** `mb.defence.farThreat`; half the air squad goes to "nanocols".
  - **Labs:** the spine holds 2 slots as T1 air labs (`WantTemp("far_air", "corap", 2, 60 s)`). lab_orders asks them for Shurikens and the
    spine's T2 air labs for Wasps, at the high tier.

## Not done / open
- Whether the spine reaching forward actually shortens reinforcement in real games (judge on the `[SLOT]` anchors vs the fight, and the
  death ledger's role trade).
- The 12-14 min army dip in eco_sim.
- Interrupts, the far-air swap and the nano-cols walls have not been seen against a real raid yet: see the game below.

## Later the same day: user feedback from game 1 and game 2, and the fixes

**Real games** vs `candidates/CORE_v4_base`, close spawns, 20 min, `--server single`:

| game | result | phi at 10:00 | notes |
|---|---|---|---|
| 1 | won on phi | 35.5k vs 28.6k | the user saw 16k banked at 11:00 |
| 2 | won by commander kill at 19:08 | 47.3k vs 22.2k | |
| 3 | won on phi | 40.3k vs 28.8k | behind at 6:00 and 8:00 |

- **`stuck_units`** stayed at 0 all game (one blip) in game 1.
- **Why game 2 was ahead:** it was not the spine. CORE_v4 had 1.8-2.2x the cons by 8-10 min (45 vs 25, 83 vs 37), so it had more mexes (195 vs 119 at 10:00) and 1.7x the income. Both built the same number of units (225 vs 216), but CORE_v4 held 2x the army value, so it lost less. CORE_v4_base is CORE_v4 as of 11-19: the leapfrog crews, the 3-way line and the unit-control flags are not in it.

**Fixes from the user's game reviews:**
- **Growth:**
  - **Float growth** (`GRID.FLOAT_*`): while the bank holds at least 20% of storage or 5 s of income, blocks open in parallel (3, one every 6 s) past the nano-use gate. Held fill nanos go first, and the spine may have 4 cons past `CON_CAP` / `EARLY_CONS`.
  - **4 nanos built at once** per block (`GRID.CORE_NANOS`).
  - **No `MAX_BLOCKS`:** `SpendCapacity` counts the blocks we have + 8.
  - **Build help** (`GridHelpBuild`, `BUILD_HELP` 6): the nearest nanos in reach (spine or line, parked too) repair each block frame at `PRIO.HANDOFF`.
  - **Idle line cons** (`LANE_CON_TO_SPINE` 3 in CORE_v4, `slot_spine.WantsBuilders`): line cons that finished their lane join the spine whenever it wants builders.
  - **The first block piggy-backs on the line's nanos** (`GridAnchorToLine`): the origin moves at most 480 so that block (0, *) is within 350 of a line nano.
  - **Labs sized by reach** (`REACH_NANOS` t1 8 / t2 32 / t3 60): `M.Counts` caps what a lab absorbs by the nanos that reach its slot.
  - **Gantries:**
    - one gantry job at a time;
    - lanes are cleared for it only when their lab is surplus;
    - a job no air con takes in 120 s is cancelled.

    (Working T2 plants had been cleared for gantries that never came, and army spend fell to 22 m/s at 16:00 in eco_sim.)
- **Sink** (`metal_sink.lua`): with GRID, its spots start beside the nano-column strip, on the side away from the enemy that is on the map. Every spot keeps off the spine's lattice (and the next row) and off the strip.
- **Interrupts:**
  - at most 2 per builder (`MAX_PER_CON`);
  - only cons within 700 of the target;
  - spots near the target and in reach of many nanos (`NANO_BONUS`);
  - walks at most 400;
  - proximity sized by the real shortfall (game 1: 10 Twin Guards for one raid our units held);
  - keep-out includes the spine's next row;
  - **CLEAR:** an unstarted interrupt build is taken out of its con's queue once it is stale or its threat has left (game 2: a con had 5 Twin Guards queued before its grid).

  In game 3 there were 3 orders all game, which shows they are now rare.

**Army-spend baseline** (user): `knowledge/baselines/army_spend_slimegirl_2026-11-21.json` (slimegirl3's army m/s per minute in the 11-21 game, from `replay_logs.py` ledger rows, logs in `knowledge/sessions/baseline_2026-11-21_slimegirl/`). `python army_baseline.py ecosim/runs/<tag>` compares an eco_sim run against it.

| min | 8 | 10 | 12 | 14 | 16 | 18 | 20 |
|---|---|---|---|---|---|---|---|
| baseline (2-min mean) | 94 | 137 | 198 | 267 | 506 | 492 | 446 |
| CORE_v4 GRID (`grid_help`) | 68 | 173 | 226 | 199 | 106 | 626 | 1637 |
| CORE_v4, GRID off | 76 | 172 | 283 | 183 | 324 | 933 | 1501 |

- **Short at 6-8 min** in both.
- **Short at 14-16 min:** the T3 stance switch. `legacy/t3_demons` is Demons + AA only, so the T2 plants drop out of the plan before the gantries (8000 metal each, placed by air cons) can carry the spend. Tested and not the fix: `WAVE_SWAP` (209 / 102). The fix is a stance / machine choice: keep T2 units in the T3 comp until N gantries stand, or gate the switch on them.

## Round 3 (user review of game 3): start, Lashers, T3 swap; game 4

**Changes:**
- **Faster start:** `GRID.EARLY_BLOCKS` 3 (the first 3 blocks, 12 nanos, go up together).
- **Line con gap:** cons #6-#12 wait 12 s (was 5). 12 s for every con from #6 on cut 20:00 income 5500 -> 4438 in eco_sim, so it is only this window.
- **Lashers:** game 3 had 39 Lashers by 9:00. `support/aa.lua` `per_air` (CORE_v4 1.0): the when_air element was a fixed 12 Lashers per raid group for any enemy air (536 metal of air near a raid made it want 24). It is now sized to the air it answers.
- **T3 swap:** in game 3 the T2 labs stopped making units ~15:30, and the gantry stood ~18:30.
  - `WAVE_SWAP` on in CORE_v4. In GRID, `IsReplacing` = every spine lab the plan no longer needs keeps making the previous stance's units. `SwapWaves` does not clear in GRID.
  - corgant is out of `AIR_LABS`: a T2 / T3 lab job takes any con that can place it and orders an air con too.
  - Lab frames get `BUILD_HELP_LAB` 24 nanos in reach.
  - A gantry's own-row lane is filled (released at once) when its job starts.
  - eco_sim: gantry job -> standing 25-90 s; 14:00 army spend 335 vs baseline 267; 16-18 min still short (255 / 354 vs 506 / 492); 20:00 income -13% vs GRID off (early blocks + con gap).

**Game 4** (close spawns): **LOST**. The commander was killed at 15:48 by Incisors while hiding at the nano columns' edge (`CMDR_HIDE`). CORE_v4 was ahead all game until then: army 73.8k vs 51.7k at 15:00, income 1151 vs 700.
- The "nanocols" area's 4 walls had **0 Pounders**: every Pounder went to main's 12 walls, and the spine's 3 walls had none. Nothing asked the labs for wall Pounders; they only came from the stance's ratio.
- No interrupt fired there: the raids were assigned to main.
- Fix: area_defence `FAR_WALL_POUNDERS` (on in CORE_v4) asks the labs (lab_orders "defence:far_wall") for the Pounders the far walls lack.
- **Open:** a new Pounder joins the nearest area's walls, so the spine's walls fill before the nano columns'.

## Round 4: the swaps (user: fixes 1 + 2; cap mode untouched, tests raise the cap: `--phys MAX_UNITS=10000`)

**Why the swaps were slow** (stance walk test `candidates/CORE_v4_STANCES` + `machines/test_random.lua`):
- **T2:** the T2 labs themselves stood in ~15-25 s. Two things held the units back:
  - the old labs on the previous stance's units took most of the army budget (18 vehicle plants vs 1-3 new T2 plants);
  - lane spots were blocked by units standing in them.
- **T3:** the gantry jobs waited for a con.
  - The T1 vehicle con can't place a gantry, and the spine never ordered a T2 con, because the float con cap counted its 5 T1 cons.
  - The "air con ordered" went to the line's T1 air lab, whose cons can't place a gantry either.
  - The 17 T2 air cons at the nano columns all belonged to non-preemptable jobs.
  - T2 and T1 air labs filled the lanes of every gantry column.

**Fixes:**
- **Budget reserve** (`lab_rules` `PREV_RESERVE_S` 8): a previous-stance pick only spends what the new stance's labs leave in the bucket, at least 8 s of army income.
- **Cons past the cap:** a spine job waiting for a con type none of the spine's cons is orders it past `CON_CAP` / `EARLY_CONS`.
- **A held gantry con** (`slot_spine` `HOLD_T3_CON`): a con-broker job "spinet3" (prio 150, above the nano columns' jobs) holds an air con that can place the gantry while the plan wants one, and gives it to the gantry jobs. Plus `TakeConHard`, a preempting take.
- **Lanes:** while a gantry is wanted, lanes next to a free crossing take no T2 or air lab. Once the con is held, a gantry may clear lane labs the plan still needs.

**Result** (4 seeds):
- The gantry con is held by 16:01-16:20.
- The first gantry stands at 17:01-17:34 (was 19:11-19:16); each takes 23-65 s from job to standing; 3-4 stand by 20:00.
- Demons only 6-15 by 20:00. The old labs keep the army up with Brutes.
- Army spend vs baseline: 16:00 286 / 506, 18:00 380 / 492.
- `order_check`: the other 5 bots are identical.

**T2 bot lab:** back in CORE_v4's `LAB_CANDIDATES`. `t2_skuttle` now builds Skuttles; before, it built none, because no spine lab could make them.
