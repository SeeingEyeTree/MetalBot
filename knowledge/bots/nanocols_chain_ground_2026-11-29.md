# Nano columns: chained nanos, ground cons, line-con pool, keep off the spine (2026-11-29, CORE_NEEDS clean-up package B)

Branch `needs-nanocols` (MetalBot and bar_framework). Plan: `knowledge/plans/needs_cleanup_2026-11-29.md` section B. Tracking: `knowledge/tracking_log.md` #13.
Every option is off by default. They are on in `candidates/CORE_NEEDS` only, and `order_check.py check` is IDENTICAL for the other 7 bots.

## What changed (LT_CFG options)

| Option | Where | What it does |
|---|---|---|
| `NC_CHAIN = { HELP = 4, HANDOFF = 0.05, WAIT = true, MAX_WAIT_S = 90, PARK_GATE = 0.25 }` | `nano_cols/fronts.lua`, `nanos.lua`, `nano_broker.lua` (`PRIO.CHAIN` 1.4) | A nano row's 3 nanos are ordered by how many block nanos reach each spot, then nearest first. Every nano frame in the block gets up to `HELP` standing block nanos from its first second (`ChainHelp`, `PRIO.CHAIN`, above the eco focus and the park). A front whose next row no standing nano reaches waits; after `MAX_WAIT_S` it builds alone. Nano rows hand off at `HANDOFF`. `PARK_GATE`: no new nano row while more than this share of the block's nanos is parked (unless the bank holds over `FLOAT_S`, default `NC_PARK_FLOAT_S` 20, seconds of income). |
| `NC_GROUND = { AIR = "fallback", LIFT_R = 1500, FAIL_AIR = 2 }` | `fronts.lua`, `con_broker.lua` (`prefer`, `labWant`) | The block's T1 nano and build jobs take `kind = "any"` cons, ground first (`job.prefer`). An air con goes to a walled-off front first. `AIR = "none"` would keep air cons for T2 and walled-off fronts only; the labs then make air cons only for those (`labWant`). A ground con more than `LIFT_R` away is flown (`WG.AirLift.Request`). A front with `FAIL_AIR` unfinished ground sessions in a row counts as walled off. Ground cons build blocks in step-back order: the deepest items first, the open end last. |
| `LINE_DONE = "pool"` | `line_crew.lua`, `lane_air_lab.lua`, `line_transition.lua` | A line con whose lane is done leaves the crew and becomes a free ground con of the broker (no HELP_LANES guard). A done lane no longer counts as free, so no new con is made for it. The spine takes pool cons with no `LANE_CON_TO_SPINE` cap, and the block's jobs take the rest. `[LAL] pool` rows each minute show the idle seconds and who holds the cons. |
| `NC_KEEP_OFF_SPINE = { PAD = 200 }` | `fronts.lua` | A row that passed the fixed tests is checked again against `slot_spine.OnLattice` (within PAD), at most once a second. The cache had kept a "yes" from before the offshoots came. `nc.extent` is recomputed every 10 s from the building columns actually in use. |
| `NC_MEASURE` | `fronts.lua` | One `[NCM]` row a minute, reads only. `nc_measure.py <run dirs>` reads these rows. |

## Results (eco_sim, 6 seeds, `--no-vacuum`)

`b_meas_*` = CORE_NEEDS with only `NC_MEASURE` (its orders match `p0_base`); `nanocols_*` = the final config.

| | before | after |
|---|---|---|
| metal spent 4 / 6 / 10 / 14 / 20 min (`p0_base`) | 6.4k / 21.9k / 124.7k / 359k / 881k | 6.4k / 21.9k / **120.5k (−3%)** / 383k (+7%) / 858k (−3%) |
| income 18-20 window | 2709 | 3113 (+15%) |
| `army_baseline.py` SHORT windows | 6, 16, 18, 20 | 6, 20 (16 and 18 cleared, no new one) |
| army spend by window vs P0 | 10: 205, 12: 427, 14: 548, 16: 332 | 248, **242**, 496, 794 |
| herr | 0 | 0 |
| block slow builds 10 / 20 min | 51.5 / 382.5 | 25.5 / 185 |
| block slow nanos 10 / 20 min | 18.5 / 124.5 | 7.5 / 38 |
| whole-base `slow_all` 8-10 / 10-12 / 12-14 / 14-16 | 68 / 90 / 96 / 95 | 30 / 74 / 68 / 59 |
| first nano of a row in reach | 125 of 158 | all |
| block rows past extent / near the spine (20:00) | 10 / 8 | 0 / 0 |
| T1 sessions air / ground (20 min) | 52 / 0 | 53.5 / 9.5 |
| line-pool idle seconds (20 min, all cons) | (they guarded lanes) | 209 |

What we learned on the way (`ecosim/runs/b*_10`):
- **Chain help without a gate overbuilt.** Fast nanos let the fronts finish twice as many (block BP:eco 1.7 → 2.5), and army spend at 8-10 min fell 204 → 112 m/s. The baseline's slow nanos had been the brake: at 9:00, 22 of 34 block nanos stood parked. `PARK_GATE` puts the brake where it belongs.
- **The gate's float override must be loose.** At 3 s of income, nano rows went on while their nanos were parked for the army share, and army spend at 10-12 fell 322 → 175 (a new SHORT at 12:00). At 20 s (the default) the gate is fine.
- **Releasing a lane-done con made its lane look free.** The starter lab then made new cons for finished lanes (cons 88 → 108 by 10:00), so `FreeConLane` now skips done lanes in pool mode.
- **Chain help needs its own priority.** At FOCUS every in-reach nano was already held by an eco frame, so `ChainHelp` got none.
- Chain only: 10:00 spend 124.8k (≥ P0), no new SHORT. Pool + ground only: −1%. Together: −3% at 10:00, and better from 12:00.

## What's left
- **10:00 spend is 3% under P0.** It is a float (bank ~4.6k in the 8-10 window) while the block's nanos are parked and the army is at its share. Fewer air cons are made because the block wants fewer. The trade buys +7% at 14:00 and the army ahead from 8:00 to 18:00. To get it back, loosen `PARK_GATE` (0.25), lower `FLOAT_S`, or give the float to the spine (package A).
- **Ground cons do little yet.** Before T2, 9.5 ground sessions against 53.5 air: the spine takes most pool cons (7-9 of 11 at 9:00), and no lab makes ground cons for the block. `AIR = "none"` (plus a ground-con request through `WG.LabOrders`) is the strict form of the user's rule; it is untested.
- **Walls and pathing.** eco_sim models neither, so the step-back order and walled-off detection (`FAIL_AIR`) are unverified; the first real game should check them. `escape_guard.WouldSeal` is not wired in (NC sessions are not distributed placer states).
- **"Fly 2 nanos in" when nothing is in reach** is not built: the front waits up to 90 s, then builds alone. With crews, every row had a nano in reach.
- **The fronts' T1 build gate and outer columns** (`NcLeapStartable`, HOP_AT) are unchanged. Crews end at income 300 (~6:55), after which all fronts open.
- Late in the game the `[NCM]` nano-row count reaches the hundreds to thousands per seed. These are rows started near the unit cap and re-queued, before and after this change alike; the cause is not traced.
