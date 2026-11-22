# Combat strength from arena fights (2026-11-20)

User request: measure unit / army strength from combat stats (hp, speed, weapon, range), not flat metal value, by spawning
units with cheats and letting them fight in the engine; many fights per game in map sections; defend-eco scenarios too.
v1 scope (user): two control levels, a fitted Lanchester-style formula, measure + report only (bot decisions still use value).

## What was built
- **`combat_arena.py` + `combat_arena/referee.lua`:** the arena.
  - **Engine setup.** One single-client game (cheat + godmode), deathmode `neverend`. Both bots are `combat_arena/bot/noop.lua`.
  - **The referee** is injected UNSHIMMED, so it has the host's full view and orders both teams.
  - **Cells:** 5000-elmo cells, 2000-elmo gaps (`--cell` / `--gap`); 2x2 on Full Metal Plate. Units 300 inside the edge are leashed back.
  - **Commanders** start in the gap; the referee removes them on frame 10.
  - **Power.** Each team gets 4 `corafus` + 1 `coruwadves` at the gap centre (>= ~1800 from any leashed unit; the longest ground weapon in the pool is the Tremor's 1470). Without this, energy weapons (Sumo) stop firing after a few shots. `[ARS] POWER LOST` if one dies; none did.
  - **Removal.** Select the units, then `/remove`: no wreck, no explosion. `/destroy <id>` does nothing; `destroy` with a selection leaves wrecks; self-d explodes.
  - **Clearing a cell:**
    1. remove every unit;
    2. 8 `coraca` area-reclaim every wreck;
    3. after 60 s, reclaim each leftover feature by ID (added after the run: area reclaim left 4-17 features in 24 cells);
    4. remove the cons;
    5. a round starts only when the cell holds just its start features.

    A cell not clean in 240 s is dead: a `{"kind":"dirty","names":...}` row. Since the fix, the referee also quits when every cell is dead (batch 14 hung on that).
  - **Levels:**
    - L1: plain FIGHT.
    - L2: `behavior_host`, with range_kite on armed ground units and demon_press on Demons. Plus focus fire (SET_TARGET 34923 on the weakest in reach, about a 2 s overkill cap).
  - **Unit state.** Every unit is set to fire at will / manoeuvre (BAR's stock widget puts bombers on hold fire).
  - **Scenario kinds:**
    - duels: equal cost, budgets `--budgets 5000,10000,15000` (`BUDGETS`);
    - mixed: unequal budgets allowed;
    - eco: the defender has 6 mex, 12 wind, a vehicle lab and 4 nanos; the attacker raids;
    - static: turrets vs attackers.

    Unit costs come from `ecosim/unitdefs.lua`. `corftiger` / `corgatreap` are not in this game version.
- **`combat_fit.py`:** fit / report / units. Its docstring has the model. Outputs: `knowledge/combat/coef.json`, `unit_strength.json`, and `bar_framework/combat_strength_coef.lua` (generated).
- **`bar_framework/combat_strength.lua`:** the same model in Lua. `Index`, `Worth`, `Army`, `Predict` agree with Python to 1e-5 over 300 random fights.
- **Report hooks (report only):**
  - `death_ledger` `[DTHS]` rows (worth lost / killed per role, kept in `bot_echo`);
  - the tracker's army row `cs_g=` / `cs_a=`;
  - bot_score `army_strength` (role "report"; phi unchanged).

  Checked in a 10-min CORE_v4 vs CORE_v4_base single game: the fields appear and there is no Lua failure. That game ended on the wall-clock backstop because it shared the CPU with the arena.

## The run (all scenarios, seed 1)
- **Size.** 4,580 rows / 4,547 fights (3,939 duels, 400 mixed, 120 eco, 120 static), 3 engines in parallel, ~2 h.
- **Data.** Results are in `knowledge/combat/arena_results.jsonl`, one JSON row per fight.
- **Mirror duels** (204): mean y = -0.001, wins split evenly by side. No side bias.

Winner accuracy on decisive fights (|y| >= 0.1). Train = 80% of duel matchups; everything else is held out. The table is printed by `python combat_fit.py report`.

| set | metal value | raw sqrt(dps x hp) | fitted model |
|---|---|---|---|
| test duels L1 / L2 | 0.55 / 0.52 | 0.68 / 0.60 | 0.61 / 0.68 |
| test mixed L1 / L2 | 0.58 / 0.61 | **0.74 / 0.73** | 0.62 / 0.64 |
| test eco L1 / L2 | 0.74 / 0.64 | 0.76 / 0.69 | **0.86 / 0.79** |
| test static L1 / L2 | 0.72 / 0.71 | **0.79 / 0.78** | 0.64 / 0.62 |

**Read:**
- **Stats beat flat value everywhere.** Even the raw sqrt(dps x hp) with only the outcome exponent fitted does.
- **The fitted extra terms are not proven yet.** On winner accuracy they lose to raw stats in mixed and static fights; they lower the squared error in most sets, and that error is what the fit optimises.
- **Coefficients sit on bounds or look odd:** `k_aoe` 20 (the bound), `k_range` ~8, `c_close1` ~0.1, `p` ~0.42. The range term (free shots while closing) probably has the wrong shape.

**Per-unit index:** `python combat_fit.py units`, which writes `knowledge/combat/unit_strength.json`.
- It is per metal vs the hp-weighted average ground / air unit, with 1.0 = median.
- It has NO range term, so artillery reads too low: Catapult 0.30, Mortar 0.37, Diplomat 0.50.
- Paralyse weight came out 0, so the Bladewing's index is 0.
- Top ground: Leveler 2.3, HLLT 2.3, LLT 2.2, Shadow 2.1. Lasher 0.95, Banisher 0.58.

**Behaviour effect (L2 minus L1, the unit's net-survival change in its duels):**
- Gains: Sokolov +0.54, Banisher +0.40, Mortar +0.34, Lasher +0.27, Hellfire +0.20, Demon +0.17. Kiting and focus fire help ranged units.
- Losses: Thud -0.33, Wolverine -0.32, Leveler -0.31, Can -0.31, Martyr -0.27, Gol -0.21.

  The losers are short-ranged or artillery units. range_kite steps them back and loses them free shots, or the kiting enemy gets them. That points at range_kite (or the focus fire) hurting these unit types.

## Next steps (when picked up)
1. **Model shape.**
   - Fit on winner accuracy (or log-loss), not squared error.
   - Replace the range term with a multiplicative range-advantage factor.
   - Try one coefficient per weapon type.
   - Model timeouts / stalemates (both sides survive) separately.
   - Add range to the per-unit index, against a reference opponent.
2. **More data where it is thin.** Eco / static have only 120 each; L2 static is the bot's real use case.
3. **Behaviours.** Find out why range_kite hurts Thud / Wolverine / Leveler / Can at L2. Is it the outranged check, artillery that should not kite, or focus fire SET_TARGET breaking FIGHT?
4. **Seed from real games.** Use `[DTHL]` locations + `[SNAP]` comps.
5. Only after that: an opt-in flag to use `CS` in threat_map / cover_defence.

## How to run
```
python combat_arena.py run --set smoke                       # 4 cells, 24 fights: checks the arena (~1 min)
python combat_arena.py run --set all --parallel 3            # everything (~2 h); --set duels|mixed|eco|static, --units t1,t3,corsumo, --sample N
python combat_fit.py fit        # refit + report + rewrite the coef files
python combat_fit.py units      # per-unit table
```
Results append to `knowledge/combat/arena_results.jsonl`. Delete it first for a clean run.
