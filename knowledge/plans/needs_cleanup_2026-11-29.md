# CORE_NEEDS macro clean-up — split into parallel work packages

## Context
CORE_NEEDS wins but "does all the right things slowly and poorly" (user, 2026-11-29). Macro problems to fix:
- **The spine starts late.** In eco_sim the first block opens at 5:37 against a plan of "done by 4:15".
  - The first vehicle lab's 2 nanos take 53-65 s each.
  - One con serves 12 queued nanos.
  - The first nano is placed out of reach of any other nano.
  - The first spine lab is often a T1 air lab.
- **Nano columns start slowly.**
  - Only air cons build them; a con_broker job with no kind defaults to air.
  - No new column chains its first nano to existing nanos.
  - Outer building columns don't open, so the block outgrows its predicted length into the spine's offshoots.
- **Finished line cons sit idle.** A con whose lane is done guards another lane forever (HELP_LANES); at most 3 go to the spine.
- **Three extra labs:** a scout air lab, a scout vehicle lab and a rez lab. Their jobs can go to the spine.
- **Open questions on the opener:**
  - Cons back to back vs the army-spend baseline (it may need gaps).
  - A vehicle-lab opener with 2 scouts after the first 4 cons (adopt it only if within about 10%).

New design rules from the user:
- **Nothing should take more than 20 s to go up.** A half-built building is wasted metal.
- **Chain nanos** (new nanos in reach of existing ones), or fly in build power to start a site.
- **Ground cons first; air cons only for T2 and walled-off nano columns.** A ground con builds a nano column by standing inside it, building everything round it except what is behind it, then stepping back (user's images). Far cons are air-lifted.
- **The first two spine labs are vehicle labs.**

Unit control is out of scope.

## How the work is split
**Each package gets its own branch, with the same name in MetalBot and in the `bar_framework` submodule, and its own `git worktree`.**
- In each worktree, run `git submodule update --init`, then `cd bar_framework && git checkout -b <branch>`.
- eco_sim writes to `ecosim/runs/` inside the worktree, so sessions do not collide.

**Files each package owns (to keep merges clean):**

| Pkg | Owns | Touches lightly |
|---|---|---|
| P0 | `ecosim/world.lua`, `eco_sim.py`, `metalbot_stats_tracker.lua`, `find_weakness.py` | — |
| A spine start | `slot_spine.lua`, `spine_grid.lua`, `ForwardBlock.lua`, line_transition spine/VP parts (`StartSpine`, `UpdateVehicleLab`, `UpdateSpineOpen`, `Vp2`) | CORE_NEEDS `SPINE_CFG` |
| B nano cols + line cons | `line_transition/nano_cols/*`, `line_crew.lua` (lane done), `lane_air_lab.lua` (`GiveCons`) | CORE_NEEDS `LT_CFG NC_*`, `HELP_LANES` |
| C extra labs | `scout_lab.lua`, `rez_lab.lua`, `radar_ring.lua`, `scout_wing.lua`, `lab_rules.lua` (scout / rez wants) | CORE_NEEDS `SCOUT_LAB` / `REZ_LAB` / `RADAR_RING` |
| D opener | `macro_runtime.lua` (starter, con pacing, early scouts), new starter blueprint | CORE_NEEDS top keys |

Each package edits only its own lines of `candidates/CORE_NEEDS/macro_controller.lua`; expect small config conflicts.

**Merge order:** P0 first, then C, A, B, D. Rebase each on the merged result and re-run its check.

**Rules for every session:**
- **Testing:** eco_sim first (`--no-vacuum`, 6 seeds, 10 min; then 20 min to confirm). No real game unless asked. No new unit tests.
- **Opt-in:** new behaviour is an opt-in option, on in CORE_NEEDS only. `python order_check.py check` must stay IDENTICAL for the other 7 bots.
- **Performance:** follow `bar_framework/PERFORMANCE.md`; no O(n²), planners at 1-2 Hz.
- **Done means:**
  - metal spent at 4 / 6 / 10 min no worse than the P0 baseline;
  - `python army_baseline.py ecosim/runs/<tag>` shows no new SHORT window;
  - `herr` = 0;
  - fewer slow builds (P0 stat);
  - a knowledge note, a tracking_log entry for any real root cause, and a CLAUDE.md line.

---

## P0 — shared start (THIS session, before the others branch; user 2026-11-29)
P0 ends with this session creating the four worktrees and giving the user a ready-to-paste brief per package:
- `git worktree add ../MetalBot-<pkg> -b needs-<pkg> needs-cleanup`, then `git submodule update --init`, then the matching submodule branch;
- the brief is that package's section of this plan, plus "Rules for every session".
1. **Commit the current uncommitted work** (CORE_NEEDS, framework changes, opener study) to a base branch `needs-cleanup` in both repos.
2. **Build-time stat in eco_sim:**
   - `ecosim/world.lua:485` emits `finished` for army units too and adds `team` to the event.
   - `eco_sim.py` gets `build_times(res, f0, f1)` over `finished` events (`frame - born`), grouped by category: n, median, p90, max, n over 20 s, metal in builds over 20 s.
   - Wire it into `summarize` (`slow20_n`, `slow20_<cat>`, printed as `slow` next to `herr`), `_window_stats` (so `compare` shows it per window), and `cmd_report` (a table with the slowest items).
   - **Context tags:** add the builder's context to the event where cheap — spine block, nano col, line, lab-built — read from `[SLOT]` / `[NC]` ownership if available, otherwise by position against the published areas.
3. **Build-time stat in real games:**
   - `metalbot_stats_tracker.lua` records the creation frame for every own unit (`UnitCreated` :580), takes frame minus creation in `UnitFinished` (:589) per `roleOf` role, and writes a `[TRK] build` row each 30 s: `n_ / med_ / max_ / slow_<role>`.
   - `find_weakness.py` gets a `slow_builds` detector (pattern: `lab_underused`).
   - Use one category map for both (mex, wind, energy, nano, lab, con, army, defense, other).
4. **Baseline runs:** CORE_NEEDS at 10 and 20 min, 6 seeds, tag `p0_base`, plus its `army_baseline.py` output. Every package compares against these.
5. Tracking_log #12 (the measure).

## A — the spine starts on time, with 2 vehicle labs (bar_framework/slot_spine.lua, spine_grid.lua, line_transition.lua)
Causes found:
- One con until 8:00 (`CON_CAP 1` / `EARLY_CONS 1`, `SS:709-737`). That is fine (user); the con just has no build power behind it.
- The con idles until VP2 is queued + 20 s (`UpdateSpineOpen`, `LT:1490`).
- 6 Rascals (`scout-first` priority 142) come out before the spine's con (`spine-con-first` priority 126).
- The first nano is the front corner in blueprint order (`BPL:69`, `FindClaimable :1344`).
- `GridAnchorToLine` (`SS:1193`) tests the block centre at 350, not the first nano at 400, and `GridPickCell` may open a different block.
- 12 nanos are queued at once (`EARLY_BLOCKS 3` × grid `CORE_NANOS 4`).
- `FIRST_VP` counts the adopted line vehicle labs, so it never fires (`SS:2415-2442`).
- `SPINE_AIR_LAB` requires an air lab from about 3:20, and it is placed as soon as 2 nanos stand (`lab_rules.lua:2250-2260`, `SS:2364`).

Changes (opt-in options in `SPINE_CFG.GRID`):
1. **Chain rule (`CHAIN`):** a block's nanos are built nearest-first to a standing nano (or a lab with build power).
   - The anchor test uses the first nano spot within 400.
   - The block that opens is the anchored block.
   - Reorder through the placer's claim order for spine sessions only.
   - `GridHelpBuild` sends every in-reach nano to a new frame at a priority above parking.
2. **One con, with build power behind it** (user 2026-11-29: "You do not need more builders early. You only need one, it just needs the extra BP behind it").
   - Keep `CON_CAP` / `EARLY_CONS` at 1.
   - The con's first item goes where standing nanos (line nanos, the vehicle labs' nanos) reach it (item 1).
   - Each nano it finishes then helps the next.
   - When no standing nano can reach the first block, fly 2 in first (item 5, now a core part of this package).
   - Start that con sooner: `spine-con-first` goes above `scout-first`, and the con starts block 1 when vehicle lab 1 stands, not at VP2 + 20 s.
3. **First two spine labs are vehicle labs (`FIRST_LABS = {"corvp","corvp"}`):**
   - Counted from labs the spine itself builds in blocks, not the adopted line labs.
   - No other lab type (including the required air lab) is placed before them.
   - The required air lab waits.
   - Log a row when a first lab is waiting for its site or con, so "waits forever" shows.
4. **Fewer nanos queued at once early:** `EARLY_BLOCKS 1`, then open the next block when the previous one's lab is up.
   - Also fix the `vpnano` tag bug: VP2's nanos decrement lab 1's count (`LT:1407`).
5. **Air lift of build power** (`env.Lift` / `WG.AirLift`, or the nano ferry pattern in `nc/ferry.lua`): when no standing nano is within 400 of the first block's first nano spot, fly 2 nanos in before the con starts.

**Measures:**
- time from block open to each nano up, and to the first 2 spine vehicle labs up;
- the type of the first spine lab;
- slow builds in the spine (P0 tag).

Target: each spine nano and lab under 20 s; first block open by about 4:15; both spine vehicle labs up by about 5:00.

## B — nano columns chain, use ground cons, keep off the spine; finished line cons are freed
Causes found:
- Every front is air-only: `CB.AddJob` sets no kind, and `Fits` defaults to air (`con_broker.lua:189`).
- New fronts start at q=0 whatever stands nearby (`NanoForward` / `StartNano`, `fronts.lua:201-220`, :462).
- `CrewBuildSpot` chains only within 380 of a crew nano.
- Rows are built k=0..2 regardless of which side faces the neighbouring column.
- Outer build columns never open in the crews phase (`NcLeapStartable`), and the grow gate is strict.
- `nc.extent` assumes all columns are built.
- The `MakeRowOK` cache misses spine blocks added later.
- HELP_LANES makes a finished con guard another lane forever (`line_crew.lua:611-627`).

Changes:
1. **Chaining (`NC_CHAIN`):** a new column's or front's first nano goes on the side and row nearest a standing nano (adjacent column, 368-464 across, reach 424).
   - The 3 nanos of a row are built nearest-first.
   - If nothing is in reach, fly 2 standing nanos in first (reuse `nc/ferry.lua` / the crews' transports via `transport_broker`), or wait.
2. **Ground cons (`NC_GROUND`):**
   - Block jobs get `kind = "any"` and prefer ground until T2 or until a second column walls the block off.
   - Ground cons come from the line-con free pool, or the starter lab makes more.
   - A con more than 1500 away is lifted (`WG.AirLift.Request`, the `CPServed` pattern at `SS:794`).
   - **Step-back order** (the user's images): the con stands inside the column, builds every item in reach except the one(s) behind it (toward the column's open end), then steps one row back and repeats. Check the exit with `blueprint_placer.SpotReachable` / `escape_guard.WouldSeal`.
   - Air cons only at T2 or for walled-off columns.
3. **Free finished line cons (`LINE_DONE = "pool"`):** HELP_LANES guarding is replaced by release to a con_broker pool `line-free` (`LC.Release` → `CB.Release` → claim). Takers are the spine (`WantsBuilders` / `ConWanted`) and the nano-column fronts. Lifts the 3-con cap of `LANE_CON_TO_SPINE`.
4. **Keep off the spine:**
   - `nc.extent` from the columns actually built.
   - `MakeRowOK` stops caching negative spine answers and checks `WG.Spine.OnLattice(x, z, pad)` live.
   - Open outer build columns once the inner fronts reach `HOP_AT`, rather than only through the grow gate.

**Measures:**
- nano-column slow builds (P0 tag); first nano of each new column in reach (yes / no);
- air cons used before T2;
- line-con idle seconds after their lane is done;
- block rows past the predicted extent, or within 200 of a spine block.

## C — remove the extra labs; the spine makes scouts, rez bots and radar cons
1. CORE_NEEDS: `SCOUT_LAB = false`, `REZ_LAB = false`.
2. **Scout wing via lab orders:** `scout_wing.lua` turns its air / ground shortfall into `WG.LabOrders.Request("wing:air", {picks={"corfink"}, n=…})` and `"wing:gnd"` (corfav).
   - The old scout-lab gates move into the requester (7:00, income).
   - `require = true`, so the spine plans an air lab / vehicle lab if it has none. This must not jump A's "first 2 vehicle labs" rule: the request waits for A, or for `FIRST_LABS` to be satisfied.
3. **Wing claims from any lab:** `NoteCreated` / `Take` (`scout_wing.lua:128-152`) claim a scout from any lab by the lab_orders started key (`lab_orders.lua:204-211`), not by `WG.ScoutLabs` builder id. The same goes for the builder test at `lab_rules.lua:815`. Stop the generic "scout" / "scout-ahead" / "scout-first" wants from double-filling.
4. **Rez:** a `rez:floor` request (cornecro) replaces the rez lab. rez_broker already owns any rez bot.
5. **Radar ring:** takes its 2 cons from any lab that builds them (spine or starter), not only the starter bot lab (`radar_ring.lua:90-129`).
6. Update `wg_channels.lua` / `WG_CHANNELS.md`.

**Measures:**
- labs standing that are neither spine nor line nor nano-column labs (should be 0);
- the wing's air / ground shortfall over time vs before;
- rez count vs the floor;
- metal in labs by 8:00.

## D — the opener: con pacing vs the army baseline, and the vehicle-lab trial
1. **Con pacing:** run `army_baseline.py` on CORE_NEEDS (cons back to back) vs `p0_base`. If a window is SHORT, add the smallest gap that clears it (e.g. a gap only on cons #6-#12, or gate on the share machine's army spend) and rerun.
2. **Vehicle-lab opener trial** (opt-in `STARTER_BP = "line_com_vp"`: `line_com` with corvp in place of corlab):
   - `macro_runtime` (`FindConBotDefID` → corcv, already generic);
   - `EARLY_GRUNTS = 0`, or a vehicle unit;
   - radar ring from the corvp (corcv builds corrad);
   - `EARLY_SCOUTS = { after = 4, unit = "corfav", n = 2 }`: when con #4 is out, `LT.OrderCon` 2 Rascals ahead (as `EarlyGrunts` does at `macro_runtime.lua:469`);
   - consider handing the starter corvp to the spine (`SPINE.AdoptLab`, `SS:3675`) with `VP2 = false`;
   - watch the lane width: corcv is 48 wide vs corck's 32, and eco_sim won't show pathing.
   - **Decision rule (user):** metal spent at 4 / 6 min within about 10% of the bot-lab opener, with no army-baseline window lost → keep it. Otherwise keep the bot lab and leave the option off.
   - If kept, one 10-min real game to check the lanes.

## Verification (every package)
```
python eco_sim.py run --bot candidates/CORE_NEEDS --tag <pkg>_10 --minutes 10 --seeds 1-6 --jobs 6 --no-vacuum
python eco_sim.py compare ecosim/runs/p0_base_10 ecosim/runs/<pkg>_10     # spend, income, slow builds per window
python eco_sim.py report ecosim/runs/<pkg>_10/s1/run.json                 # slowest builds table
python army_baseline.py ecosim/runs/<pkg>_10
python eco_sim.py run ... --minutes 20 --tag <pkg>_20                     # no regression later on
python order_check.py check                                               # other 7 bots IDENTICAL
```
Plus each package's own `[SLOT]` / `[NC]` / `[LN]` rows and its measure above. After all merges: one full re-run of the list on the merged branch, then `.\deploy.ps1 -Bot candidates\CORE_NEEDS` and one real game if the user wants it.
