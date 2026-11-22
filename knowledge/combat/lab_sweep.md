# Lab throughput sweep (real engine, 2026-11-22)

User's request (KPF 27 / KPF 44): find how lab output scales with nanos, 1 vs 2 labs, in the real engine.

**How it was measured.** `combat_arena/lab_sweep.lua`, run by `python lab_sweep.py`; rows are in `knowledge/combat/lab_sweep.jsonl`, and
`python lab_sweep.py --table knowledge/combat/lab_sweep.jsonl` prints them.
- **Eco:** one spectator game, each team on a big eco (~1000 m/s, 27k E/s; no stalls in any row).
- **Setups:** team 0 ran 1 lab per setup and team 1 ran 2. Each lab was on REPEAT for one unit, with N `cornanotc` (200 BP each) in rings
  round it, guarding.
- **Units:** finished units were removed once 450 from the lab or 20 s after they finished, so roll-off time counts.
- **Window:** 15 s warm-up, then units finished in 45 s were counted.

## Results (seconds per unit per lab; util = (build time / BP per lab) / measured s per unit)

| unit (lab) | build time | 0 nanos | 5 | 10 | 15 | 20-25 | 40 | 50 | floor |
|---|---|---|---|---|---|---|---|---|---|
| corvamp T2 fighter (coraap, 600 BP), 1 lab | 10500 | 15.0 | 7.5 | 5.0 | 4.1 | 2.05 | 1.5 | 1.5 | <= 1.5 s |
| corveng T1 fighter (corap, 150 BP), 1 lab | 3330 | - | 3.5 | 2.0 | - | 1.0 | 1.0 | (0.5?) | ~1.0 s |
| corgator Incisor (corvp, 150 BP), 1 lab | 2300 | 15.0 | 3.5 | 2.5 | 2.05 | 2.0 | 1.5 | 1.5 | ~1.5-2 s |
| correap Tiger (coravp, 600 BP), 1 lab | 16000 | - | 11.3 | 7.5 | 6.4 | 4.5-5.0 | - | 3.0 | < 3 s |

- **The T2 air lab keeps scaling:** almost linearly, util 0.7-0.9, up to ~40 nanos (8.6k BP). Only ~37 nano spots are in reach of one T2 air
  lab (49 round two side by side), so the space round the lab is the real limit, not the pad.
- **A second lab adds output only once the first is at its floor.** corvamp at the same total nanos: 40 -> 30 units on 1 lab vs 28 on 2;
  50 -> 30 vs 33. corgator: 1 lab flattens at ~15 nanos (2 s / unit); 2 labs reach 36 vs 30 units only past 40 nanos.
- **T1 ground labs saturate at ~10-15 nanos** (2-3k BP). The spine's T1 labs had 1.4-5.8k BP of help in game 4, so many of their nanos
  add nothing (KPF 44).
- **Floors used from now on** (`bar_framework/lab_util.lua` `FLOOR_AIR` 1.5 / `FLOOR_GROUND` 2.0, and the tracker's `LAB_FLOOR_*`):
  - air units 1.5 s, ground units 2.0 s. The old flat 2.5 s read a lab as saturated with half the nanos that still help.
  - A T2 air lab on fighters is "full" at ~7000 BP (600 + ~32 nanos); 50% utilized = ~15 nanos.

## Known flaws of this first run
- Some setups found no lab (`labs 0` rows, mostly the first setup of a unit series). Their /give was likely blocked by the previous setup's
  leftovers. Those rows are void.
- A few nano counts are higher than the room allows (left-over nanos counted).
- 45 s windows quantize slow units (Tiger: 3-18 units).
- Next run: a longer gap between setups, check the area is empty before /give, a 90 s window for T2 ground units.
