# The heavy push: rez bots, targets, one group (CORE_v5, 2026-11-30)

The user's push: Pounders with rez bots behind them, Lashers for air cover. All options are in `bar_framework/heavy_push.lua` (CFG, default
off) and are on in `candidates/CORE_v5/unit_controller.lua` `HEAVY_PUSH`. Tracking: `knowledge/tracking_log.md` #16.

## What the push does now
- **One group (`ONE_GROUP`).** The first squad lines up at the rally (`RALLY_LINE`) and goes when 3 Pounders, 6 of its rez bots and its
  Lashers stand there, or after 75 s (`LAUNCH`). After that every new Pounder joins the same group: it MOVEs to its slot and counts in the
  group's centre once within 900. The line is everyone in sideways order, rows past 14 wide (staggered half a slot).
- **Orders (`MOVE_CLEAR`).** MOVE while the threat 300 ahead (EI.ThreatAt) is under 15% of the group's value and it is more than 700 from its
  target; FIGHT otherwise, held 6 s. Arc spacing = footprint + 64 (`ARC.GAP`).
- **Targets (`TARGET = "cluster"`).** The nearest group of enemy buildings (static records on a 600 grid, a cell + 8 neighbours), biased to
  labs and build power, and toward the enemy commander (`CMD_BIAS`; the commander itself is a candidate and the fallback). The raids score
  targets near the push x0.5 (click_army `PUSH_AVOID`) until the push is within 2500 of the commander (`CMD_NEAR_R`).
- **AA (`AA`).** 1 Lasher per 3 Pounders, taken before the ground-AA screen (`NET.push.TakeAA`), MOVE 100 behind the rearmost Pounder.
- **Rez bots (`REZ`).** Each squad adopts rez bots and runs them as JOBS (`JOB_MAX` 5 per job): repair a hurt member or a unit they raised,
  resurrect a wreck behind the front row. Greedy (bot, job) pairs: walk distance - STICK - STARTED + REZ_EXTRA. Standing escort 1 per 2
  Pounders (`ESCORT_PER`), plus damage / wrecks on top, at most 1 per Pounder. A job's bots stand 72 clear of the Pounders (`STANDOFF`) and walk
  round behind the line (`DETOUR_LAT`). Their wrecks are off limits to rez_broker's reclaim job (`RB.SetForeign`). Resurrected units are healed
  by the bots that raised them (`NoteCreated`).
- **Supply.** The push orders its own rez bots (lab orders `push:rez`, tier high) from the 5 bot labs nearest it, and asks the spine for
  1 bot lab per 8 rez bots wanted, nearest the push (`LABS_PER`, `slot_spine.SetLabMin`). The Thug share is gone (`UNIT_SWAP = { corthud = false }`).
- **Pounder count.** Lab rule `PUSH.MAX_UNITS` 30 (anchors are extra and join the group).
- **Anchors in CORE_v5.** macro `GUARDS` (`needs/guard_runner.lua`: needs/guard.lua without the needs system) + unit_runtime `ANCHORS`.

## Results (one game each, so read as direction)
- vs CORE_T1G: lost on eco before the push changes; with Lashers + spacing: won (commander by bombers 17:07); one group: won (commander 14:59).
- vs CORE_T1G_NEEDS: game 8 (focused rez jobs) won on phi; the push traded 4-7x in 10-16 min, then broke when the rez bots fell behind.
- Rez sweep (vs CORE_T1G_NEEDS, after the supply fixes): 1 per 2 won and met the health targets; 1 per 1 and 2 per 1 had small pushes and lost.

## Measures
- `[PUSH] health` (always on, every 30 s): units >= 40% hp, total hp, wreck ages, waiting wrecks, rez have / want. Targets (user): most
  units above 40%, total >= 80%, wrecks raised in ~15 s.
- `[RB] ... healed=` (rez_broker): hp healed by rez bots and by the push's.
- `push_watch.lua` (replay widget): rez-bot deaths with killer and distance to the nearest Pounder.

## Open
- Wrecks: median 25-60 s, 30-60 waiting -- not the 15 s target. Size the wreck want for 15 s; maybe reclaim cheap wrecks, resurrect the rest.
- Supply late: want 28-40, have 16-29 at the 6-lab cap.
- The needs bot answers the push with its own Pounders / anchors; from 15:00 our rez bots died to them.
- Spine settings tried today: CHAIN, all labs, REAL_OBSTACLES, SLOT_GROUND_TEST, LAB_UTIL_GATE, one-deep offshoots, pull toward the enemy
  (on); CON_PLAN + NEAR_CONS cost 10-23% income in eco_sim (off).
- Close spawns are now the harness default (`bot_testing.py`, both at the front of their start boxes); `far` = the old corner spawns.
