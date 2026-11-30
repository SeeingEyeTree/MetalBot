# Spine start on time (needs clean-up package A, 2026-11-29)

Branch `needs-spine` (MetalBot and bar_framework). Plan: `knowledge/plans/needs_cleanup_2026-11-29.md`, section A.
Measure: `python spine_start_report.py ecosim/runs/<tag>` (tracking_log #13).

## What changed (all opt-in; on in CORE_NEEDS only)
- `slot_spine` `GRID.CHAIN`:
  - The first block is the anchored one. The anchor test (`GridAnchorChain`) shifts the origin at most `ANCHOR_R`, so that a row-0 cell's
    NANO SPOT is within nano reach (buildDistance - 16 = 384) of a standing nano. That cell (`S.anchorCell`) opens, not GridPickCell's
    pull-point pick.
  - Every block's nanos are queued nearest-first, by a greedy chain from the standing nanos (any: line, vehicle lab, spine).
  - When nothing standing reaches the first nano, `CHAIN_LIFT` (2) nanos are flown in (`env.Lift`). This never fired in eco_sim: the
    vehicle lab's 2 nanos always reach block 0:1.
- `slot_spine` `GRID.FIRST_LABS = { "corvp", "corvp" }`:
  - Counted from the spine's own slot labs that STAND, not the adopted line labs.
  - Until both stand, the next one is the only lab the spine places, the required air lab included, one at a time.
  - It goes in the block with the most standing spine nanos in reach.
  - Its job may take the con off the block's nanos.
  - The next block opens as soon as every block's lab is started.
  - `[SLOT] first labs: ...` every 15 s says what it waits for.
  - `M.FirstLabsDone()` tells the host when both stand.
- `EARLY_BLOCKS = 1`.
- `line_transition`:
  - `VP2 = false` + `SPINE_AT_VP`: the spine stays shut until the line's vehicle lab stands, then opens at once. The spine's 2 vehicle labs
    replace the second line vehicle lab. Without `SPINE_AT_VP`, VP2 off let the early metal float open 4 blocks at 1:32.
  - `AIR_LAB_AFTER_SPINE` (a frame; OFF in CORE_NEEDS): the line air lab waits for the first spine labs.
  - VP2's nanos get their own tag `vp2nano`. As `vpnano` they counted down lab 1's pending nanos (harmless so far; order_check identical).
- `lab_rules` `SPINE_CON_PRIO` (default 126; CORE_NEEDS 143 = above scout-first's 142).

## Numbers (eco_sim, --no-vacuum, 6 seeds; baseline `p0_base_10` / `p0_base_20`)
| | baseline | now (`a5_10`) |
|---|---|---|
| block 1 opens | 6:08 | 4:53 |
| block-1 nano build time (mean / max) | 21 s / 56 s | 14 s / 38 s (first nano 11-13 s) |
| spine lab 1 / lab 2 stand | 8:02 / 8:30 | 5:51 / 6:36 (corvp, corvp in 6/6) |
| spine nanos + labs over 20 s (to 10:00) | 80 / 178 | 37 / 265 |
| all slow builds by 10:00, per game | 83.8 | 67.5 |
| metal spent 4 / 6 / 8 / 10 min (k) | 6.4 / 22.0 / 57.0 / 124.4 | 6.4 / 22.1 / 59.7 / 121.0 |
| herr | 0 | 0 |

20 min, metal spent (k):

| seeds | build | 10:00 | 12:00 | 15:00 | 20:00 |
|---|---|---|---|---|---|
| 1-6 | base | 124 | 225 | 454 | 940 |
| 1-6 | now | 121 | 209 | 405 | 808 |
| 7-12 | base | 121 | 215 | 414 | 786 |
| 7-12 | now | 120 | 209 | 399 | 806 |

- Seeds 1-6's 20:00 gap is mostly two seeds that hit the 3000 unit cap with army at 41% of the spend.
- Pooled over 12 seeds: -2% at 10:00, -4% at 12:00, -7% at 15:00.
- With VP2 back on and the old open timing, the result is as low (748k at 20:00), so VP2 is not the cause. The earlier spine gives the army
  lab capacity sooner, and the needs system spends the share on mass T1 units: army spend at 8:00 is 120 vs 90 m/s.

`army_baseline.py`:
- Baseline: SHORT at 6 / 16 / 18 / 20 min.
- Now: SHORT at 6 / 16 / 20; 18:00 is no longer SHORT.
- 6:00 got lower (0.45 -> 0.25): the line's second vehicle lab made units there.
- 10-14 min was already 1.5-2x the baseline's army spend before this change.

## Targets not met, and why
- **Open by 4:15:** the spine's one con comes from the line's vehicle lab. That lab is queued at 4:20 with the bank short and stands at
  4:48-4:57, so the block opens at 4:53. An earlier block needs that lab earlier (opener, package D) or a con that is not from it.
- **Both spine vehicle labs by 5:00:** they stand at 5:51 / 6:36. Every step is chained, but the bank is near zero (the starter lab queues
  cons back to back, "reason bank"), and lab 2 waits for `LAB_MIN_NANOS` (4 spine nanos).
- **"No other lab before them":** the line air lab (5:46-6:03) and the rez lab (~6:25) still stand first.
  - Holding the air lab (`AIR_LAB_AFTER_SPINE` = 8:00) cost 16% income at 10:00 for 14 s on lab 2, so it is off.
  - The rez lab goes in package C.
