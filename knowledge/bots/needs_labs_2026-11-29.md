# CORE_NEEDS clean-up, package C: no scout or rez labs (2026-11-29)

Plan: `knowledge/plans/needs_cleanup_2026-11-29.md`, package C. Branch `needs-labs` in MetalBot and in `bar_framework`.

## What changed
All of it is opt-in. It is on in CORE_NEEDS only, and the other bots' orders are unchanged (order_check).

| Option | Where | What it does |
|---|---|---|
| `SCOUT_LAB = false`, `REZ_LAB = false` | CORE_NEEDS `LT_CFG` | No scout air lab, scout vehicle lab or rez lab, and none of their nanos. |
| `SCOUT_WING.ORDERS` | `scout_wing.lua` | The wing's shortfall goes to the labs as lab-order requests `wing:air` (corfink) and `wing:gnd` (corfav), at tier `ORDER_TIER` ("normal"). The scout labs' gates now sit in the wing: air from 7:00 at 60 m/s, ground from 7:00 at 250 m/s, each latched once passed. A scout started for one of these requests belongs to the wing (`LO.Origin` in `Take`). |
| `REZ_ORDERS = "normal"` | `lab_rules.lua` (needs `SUPPORT_ORDERS`) | The rez room (floor or rez_broker demand) becomes the request `rez:floor`. The `rez` and `rez-overflow` wants are off. `rez-starter` stays, so the starter lab still makes rez bots between its cons. |
| `RADAR_RING_ANY_LAB` | `radar_ring.lua`, `line_transition.lua` | The ring's 2 cons come from any finished lab that makes a T1 ground con. Spine labs come first, other labs next, and the starter lab last. A vehicle lab makes corcv. A ring con from a spine lab is not taken into the spine's pool (`OnUnitFromFactory`). |

Additions to `lab_orders.lua`, which the requests above use:
- `LO.Origin(uid)`: the request a unit was started for, kept until the unit dies.
- `require` may be a function.
- `free_labs`: a held lab outside the spine (the line's air lab, the starter lab) does not count as a lab that makes the pick, so the spine is asked to plan one.
- `LO.FirstLabsReady()`.

lab_rules:
- A scout started for `wing:*` is not counted among lab_rules' own scouts.
- `WingUp()` stops the generic `scout` / `scout-ahead` wants once the wing orders its own scouts, so they do not double-fill. `scout-first` (the first 6) still runs.

## Coordination with package A (the first 2 spine labs are vehicle labs)
- The wing and rez requests may make the spine plan a lab only when `LO.FirstLabsReady()` is true.
- **Contract for A:** if `WG.Spine.FirstLabsDone()` exists, that is the answer. A should add it to slot_spine with FIRST_LABS.
- **Fallback until A merges:** the spine has 2 finished vehicle labs. This counts adopted line labs, the same flaw as `FIRST_VP`.
- Until that point, the requests are still filled by labs that already stand. They only cannot cause a new lab to be placed.

## Results (eco_sim, 6 seeds, against `p0_base_10` / `p0_base_20`, medians)
| | P0 | C |
|---|---|---|
| metal used at 4 / 6 / 8 / 10 min (m/s) | 42 / 130 / 298 / 580 | 42 / 127 / 297 / 619 |
| income at 10 / 14 / 20 min | 574 / 1150 / 2709 | 600 / 1251 / 2955 |
| metal in finished labs by 8:00 | 4255 | 2870 |
| labs standing at 8:00 | 8 | 5 |
| slow builds (over 20 s) in the 10:00 window | 66 (nano 27) | 52 (nano 18) |
| army_baseline SHORT windows | 6, 16, 18, 20 | 6, 16, 20 |
| herr / err | 0 | 0 |

Scout wing over time (posts manned, air scouts alive / wanted):
- **8:00:** air 0-4 of 10 (P0: 6 of 9), posts 6-7 of 10 (P0: 0).
- **9:00-9:30:** both reach full strength (air 11-13, posts 8 of 8).
- The first air scouts wait for a free air lab: the line's air lab owes air cons. The ground posts fill earlier, from the spine's vehicle labs.

The metal bank floats more at 8:00 (3.2k vs 1.6k), because the ~1.4k that went into the extra labs is not spent yet. It is spent by 10:00, where metal used is 7% higher.

## Not yet seen
- **Rez via orders:** no rez bot was made in either run. The sim has no wrecks, so with `REZ_FLOOR_PAYS` the room stays 0. The `rez:floor` path is untried; it needs a real game.
- **Radar ring:** its cons now come from a spine vehicle lab (corcv), built 5:51-5:55, and it builds the same 6 towers.
