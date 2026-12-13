# eco_sim: the fast economy simulator (2026-10-14)

`eco_sim.py` + `ecosim/` run a bot folder's **real** `macro_controller.lua`, `lab_controller.lua` and `unit_controller.lua` (plus
the vacuum self-destruct snippet, `runs_stance/vac_snippet.lua`) against a simulated engine under LuaJIT.  A 20-minute vacuum game takes
~20-30 s on one core; `--jobs 7` runs ~80 games in ~5 min.  Any change to line_transition / presets / framework code is tested exactly as
it would ship.  The point is to RANK eco ideas quickly; a real vacuum game is still the verdict.

## Commands

```
python eco_sim.py run --tag x [--seeds 1-6] [--set line_transition.KEY=VALUE] [--preset line_transition:+GROUP,-GROUP] [--phys KEY=V]
python eco_sim.py sweep ecosim/sweeps/<spec>.json [--calibrate "runs_stance/simcal_*.json"]   # variants x seeds, ranked
python eco_sim.py report ecosim/runs/<tag>/run.json      # per-2-min: income/bank/counts, BP ledger, bottleneck label; grids; spend
python eco_sim.py compare ecosim/runs/<A> ecosim/runs/<B>  # per-window medians A>B (variant dirs = seed medians) -- the "why"
python eco_sim.py calibrate runs_stance/simcal_STANCE_BOT_*.json --sim ecosim/runs/<tag>/s*/run.json   # vs real [SNAP] dumps
python eco_sim.py defs <real result json>                # regenerate ecosim/unitdefs.lua from the engine's own UnitDefs
python eco_sim.py run --trace <unitID ...>               # [TRACE] every order / command pop of those units in log.txt
```
Kept on disk (git-ignored): every sweep's `sweep.json` (all summaries) plus the full runs of tune2/base, tune2/nosilo_cap15,
tune4/c10_if14 (= STANCE_ECO2), sinkeco2/eco2 and base/ (the calibrated baseline); the rest was pruned (~1.6 GB).  Each run writes `ecosim/runs/<tag>/run.json` (timeline every 10 s, unit snapshots every minute, events, the bot's whole echo log,
Lua errors, missing-API list, `blocked_by`) and `log.txt`.  Tests: `python tests/test_ecosim.py` (physics checks).

### Determinism (fixed 2026-12-13, in two steps)

**Every eco_sim run is now exactly repeatable:** the same bot, config and seed give the same orders and the same numbers, whatever
else runs at the same time.
- **Checked (after step 2):** 20 runs of CORE_v5 seed 6 (20 min, `--sink`, 4 at a time) gave one md5 for the order stream; 40 more
  16-min runs did too.

**Cause 1: `pairs` order changed from process to process** (fixed first).
- **String keys:** LuaJIT 2.1 seeds its string hash from OS randomness for every new Lua state (`LUAJIT_SECURITY_STRHASH`, `lj_prng_seed_secure`).
- **Table / function keys:** these hash by memory address (ASLR, the allocator's randomised mmap hints).
- **The effect:** a loop that keeps the first of equal candidates, or acts in visit order, chose differently and the run diverged.
  Before the fix CORE_v5 seed 6 gave income at 20:00 of 2483, 2293, 1709, 1709, 1709 in five sweeps; a 16-seed paired sweep had a
  noise floor of ~5% income / ~4% metal spent / ~9% Dragons.
- **The fix** (`ecosim/runner.lua`) replaces the global `pairs` the widgets see. Tables with only number / boolean keys pass through
  (they hash by value; 99% of calls). Every other table's keys are sorted (numbers < strings < booleans < objects; object keys ranked by
  when first seen; none occur in CORE_v5, `ECOSIM_PAIRS_STATS=1` prints the counts). No measurable cost. `next()` is left alone (the
  framework uses it only for emptiness checks).

**Cause 2: LuaJIT's trace compiler** (found the same day: step 1 was checked on 3 runs and one 8-seed sweep, which was luck; about
1 run in 7 still parted from the rest, always at the same spot).
- LuaJIT's hot counters are slots hashed by bytecode address, so where and when traces start differs per process, and compiled code
  does not always give the interpreter's floating-point bits.
- Where it showed: flak trucks pick the nearest aircraft with `<`. Four planes were parked on one spot; both runs saw the same list in
  the same order and the same distance to 17 digits, and picked different planes (3339 vs 3211). From there the game split (seed 6:
  2293 vs 2212 at 20:00).
- **The fix:** `jit.off()` in the runner (`ECOSIM_JIT=1` turns it back on). 40 of 40 runs identical. **It is also faster:** a 20-min
  CORE_v5 game took 29 s instead of 42 (the bot's code is branchy and full of short loops; the traces were mostly overhead).

**Found on the way: a sim bug.** `GetUnitsInCylinder` treated every negative team as "all units", so the flak element's `ENEMY_UNITS`
query found our own aircraft and the trucks aimed at them. The sim now handles -1 all, -2 mine, -3 allied, -4 enemy (and defines
`Spring.ENEMY_UNITS` etc.). Seed 6 at 20:00: 2293 -> 2296.

**Tools for order questions** (`ecosim/runner.lua`):
- `ECOSIM_PAIRS_SHUFFLE=<n>`: a different, repeatable `pairs` order (shuffled by a private generator; `math.random` is untouched).
  `ECOSIM_PAIRS_SHUFFLE_SITE=<file:line>,...` limits it to calls from those lines (the names `ECOSIM_PAIRS_STATS=1` prints as
  `[PAIRS-SITE]`). Use it to see which loops' choices depend on visit order, and how far a game can swing on them.
- `ECOSIM_STATE_DUMP=<file>`: every unit's id, position, build progress and hp once a game-second, to find where two runs part
  (the order dump only shows where the orders part).

**What a comparison still has to deal with:** a change still moves a game onto another path. With order alone shuffled, seed 6
reaches 1621-2796 at 20:00 (identical to 12:00), so one seed's ratio mixes the change's effect with the chaos it sets off.
- Results repeat exactly, and seeds that come out identical between variants really are unaffected.
- Judge a change over many seeds (24+ for a 5% effect: the per-seed log sd of a change's ratio at 20:00 is ~0.2).
- A `base2` A/A row is no longer needed.
- Sweeps run before 2026-12-13 mixed in rerun noise: their small effects (under ~5% income) were never measured.
- `order_check.py` baselines saved before 2026-12-13 used the old order and the JIT: run `python order_check.py save` once.
- See "Order-sensitive choices" in `knowledge/bots/core_v5_2026-12-12.md` for what the swings are made of.

## What the sim models (ecosim/world.lua; constants with sources in ecosim/physics.lua)

- Engine UnitDefs/WeaponDefs dumped from a real game (`metalbot_state_dump.lua`, now installed by the harness in both modes; its
  `[UDEF]/[UMAP]/[SNAP]` rows land in `result["state_dump"]`, the bot's `[LT]/[CB]/...` rows in `result["bot_echo"]`).
- Footprints + occupancy (8-elmo squares), engine `Pos2BuildPos`, `TestBuildOrder` 0/2, unit cap 3000.
- Orders with lag (20 frames +-6, monotonic per unit), STOP/build/MOVE/GUARD/REPAIR/RECLAIM/FIGHT/INSERT/REMOVE/ONOFF/SELFD/STOCKPILE,
  factory queues (shift x5, ctrl x20, alt front, INSERT).
- Reach: 2D distance <= buildDistance + half the target's larger footprint side.  Mobile builders fly/drive straight, lose 15 frames
  starting and 15 arriving (calibrated).
- Build: buildSpeed / buildTime per second, cost drawn pro rata.  Resources follow BAR's Builder Priority gadget (every non-commander
  builder is low priority; each is switched fully on or off in a stable order so the team keeps a margin) -- not proportional sharing.
- Metal: the engine extraction rule (cormex 0.001 x 592.5 x 4 squares = 2.37; cormoho 9.48), mex energy upkeep, BAR's Mex Upgrade
  Reclaimer (a moho goes straight onto a finished mex, which keeps extracting until the moho finishes, then is refunded).
- Energy: wind 25 (FMP constant), energyMake, negative upkeep (solar), energy converters, storage = 500 + units.
- Stock widgets: nanos get FIGHT when created/idle (unit_immobile_builder); static builders with an empty queue or WAIT auto-assist the
  nearest frame in reach ("idle" mode).  Stockpiled missiles (nuke 1500 m / 187.5k E / 180 s, anti-nuke 150 / 7.5k / 90 s).
- Army: real labs build it; armed units self-destruct 45 s after finishing (vacuum rule).  No combat, features, wrecks or pathing.

## Calibration (3 real STANCE_BOT vacuum games, `runs_stance/simcal_STANCE_BOT_*.json`, 20 [SNAP]s each)

Error = mean |ln(sim/real)| over metal income/pull and mex/moho/wind/fusion/nano/con counts at 6-20 min.  Real games differ from each
other by ~0.1-0.25 on the same measure.

| step | error | note |
|---|---|---|
| first run | -- | air lab 2:50 vs 2:54-3:39 real; 2:00 counts identical |
| + moho-on-mex (Mex Upgrade Reclaimer) | 0.215 | mohos were reclaim-then-build |
| + per-unit order sequence (jitter reordered STOP/build: seeds 2/3 stalled 1 min) | | |
| + static auto-assist, move/arrive 15 frames ("idle") | **0.168** | phys1 sweep, 8 variants |
| + stockpiling | 0.172 | |

Known bias (default physics): 10-14 min income ~20-40% above the real mean (T1 build-up too fast), 16-20 min ~equal to slightly low
(base sim 4.0-4.3k vs real 4.2-5.6k at 20:00).  Grid pacing matches (56 grids by ~10 min in both, same nano-threshold timing); retrofits
start at the same time.  Runs are not bit-identical across processes (Lua `pairs` over table keys) -- ~2-5% run-to-run, plus the
seed spread (base: 3.1-5.7k at 20:00 over 8 seeds, like the real games' 4.2-5.6k).

## Tuning log: STANCE_BOT toward 7k m/s at 20:00 (sim medians; seeds in brackets)

| sweep | finding |
|---|---|
| tune1 (20 ideas x 4) | `SILO_GRIDS = {}` 4.4k -> **6.0k**; `CAPSTONE_MAX = 20` -> 5.0k; `AIR_CON_RESERVE = 0` -> **1.0k** (the con broker stops ordering cons: bot bug); T2_UP_FRONT / reserve 5 / crew 32 / afus blocks / EP_RATIO 20 / HELPER_CAP 24: no gain |
| tune2 (12 x 6, with stockpiling) | no silos + CAPSTONE_MAX 15: **7.0k** [6.2-7.4k]; silos moved to grids 40/50 + cap 20: 6.6k; base 4.0k |
| tune3 (12 x 6 around it) | + EP_INFLIGHT 10: 7.5k; CAPSTONE_MAX 10: 7.5k; T2_CONS_PER_GRID 3: 7.2k; afus blocks / GRID_CAP_FRAC 0.7 / RETROFIT_MIN_NANOS 9 / T2_UP_FRONT x6: no gain |
| tune4 (8 x 8) | **no silos, CAPSTONE_MAX 10, EP_INFLIGHT 14: 8.2k [7.0-8.9k]**; cap 10 + inflight 10: 7.9k; silos at 40/50 + cap 10 + inflight 10: 7.1k; base 4.2k [3.1-5.7k] |

How it gets there (`compare tune2/base tune2/nosilo_cap15`): the two silo capstones (grids 6, 12) are the T2 cons' top-priority job
(prio 90) at 12-14 min and cost 2 x 7.7k metal / 82k energy plus 2 x 187.5k energy per missile -- exactly when the T2 switch is energy
bound.  Without them, and with T2 air labs (2.9k m / 28k E each) only on the first 10-15 grids instead of all 56, the energy goes into
fusions (31 vs 12 by 16:00), energy stops binding (bank 100% vs 14% at 18:00), the retrofits run (338 vs 176 mohos at 18:00, 686 vs 288
at 20:00), winds consolidate (44 left vs 520) and idle build power falls from 54% to 27%.  More fusion jobs in flight (EP_INFLIGHT)
lets the energy push absorb the floating metal faster.

Bot issues the sim surfaced (not fixed): a grid at the map edge puts its T2-lab capstone off the map and a T1 con retries it every
10 frames forever; `AIR_CON_RESERVE = 0` stops air-con production; nanos waste ~45% of their BP-seconds guarding/with nothing in reach.

## Real-game confirmation

Real vacuum games (single mode, vs INACTIVE_BOT, 20 min; `runs_stance/<tag>_<bot>_0.json`), 20:00 `metal_inc_avg`:

| bot | config | sim median | real |
|---|---|---|---|
| STANCE_BOT (simcal, 3 games) | as is | 4.0-4.3k | 4248, 5567, 4562 (mean 4.8k) |
| `candidates/STANCE_ECO` (ecoreal) | no silos, CAPSTONE_MAX 15, EP_INFLIGHT 10 | 7.4-7.5k | **5697** (12:00 750, 14:00 1106, 16:00 2335, 18:00 3472) |
| `candidates/STANCE_ECO2` (ecoreal2 + ecoreal3, 4 games) | no silos, CAPSTONE_MAX 10, EP_INFLIGHT 14 | 8.2k [7.0-8.9k] | **8081, 6599, 7663, 8213** (mean 7.6k) |

STANCE_ECO2, 4 real games vs 8 sim seeds (`calibrate`): metal income 10:00 382 vs 478 (x1.25), 12:00 930 vs 1141 (x1.23), 14:00 1838 vs
1991 (x1.08), 16:00 3141 vs 3279 (x1.04), 18:00 5106 vs 5562 (x1.09), 20:00 **7639 vs 8001 (x1.05)**; fusions/mohos/winds within
~10-20% from 16:00; calibration error 0.150 (better than for base STANCE_BOT).  Sim vs real for STANCE_ECO: the sim is ~1.3x optimistic at 18-20 min; the clearest gap is the first fusion (real: none by 14:00,
sim: 10) and T2 labs (real 25 at 20:00, sim 38).  Next calibration item: why the real energy push starts later.

## Spending the eco: the Dragon army sink (user, 2026-10-14)

"More eco is only good to spend on units."  `--sink` (physics `SINK`, world.lua "army spending sink") adds magic blocks of 1 coraap +
40 cordecom (12.6k BP) building Dragons (corcrwh 5.1k m / 72k E / 120k BP) on repeat: 535 m/s + 7.6k E/s per block, after a setup of
32.9k m / 548k E; 46 unit slots each.  A block is added while metal stays banked above max(3k, 10% storage) for 20 s, one per 20 s,
from `SINK.start` s.  Each block competes for resources like any other low-priority builder.  Score: metal into Dragons by 20/25 min.

| sweep | finding |
|---|---|
| sink1 (20 min) | Dragons by 20:00 hardly depend on the trigger (230-280k): starting early converts eco sooner but stalls it (income at 20:00 3-5k vs 8k) |
| sink25 (25 min) | **start at 16-17 min** best: 1.45M metal into Dragons by 25:00 (eager default 1.14M, 18:00 1.09M, 20:00 0.45M) |
| sinkeco (6 seeds) | with the sink, CAPSTONE_MAX 6 (1.67M) and RETROFIT_MIN_NANOS 9 (1.62M) looked better than ECO2 (1.33M); EP_RATIO 20 (0.86M) and GRID_CAP_FRAC 0.7 (1.10M) worse |
| sinkeco2 (8 seeds) | **all combos 1.60-1.71M -- within noise of ECO2 (1.60M)**: the eco knobs are on a plateau once the sink runs |

The wall is now the **unit cap**: from ~22:00 every run sits at ~2950-3000 units with 10-13 blocks, metal banks 270-600k and energy
is full while income keeps rising (~9.2k at 24:00).  More Dragons need more BP per unit slot or fewer eco units per m/s (consolidation
earlier), not more eco.  (cornanotct2 cannot be built in a normal game.)  User, 2026-10-14: in a real game Dragons start trading out at ~50 alive, so the
sink's ~300 Dragons by 25:00 is a spending capacity, not an army; the sim has done its job for this round.
