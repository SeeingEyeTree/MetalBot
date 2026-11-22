# Tools

A **tool** is a set of units, their behaviours, and notes on when to use them. The goal system (`bar_framework/goal_system.lua`) picks
tools to hit a region of interest: the enemy commander, its labs / build power, its eco, a reclaim field. It also picks tools to defend
ours. Tools are Cortex only for now. Design notes: `knowledge/bots/goal_system_2026-11-22.md`.

## Editing
- **Editor:** open `tool_editor.html` in a browser. It is the stance editor's unit picker plus the tool's fields.
- **Saving:** **Export Lua** downloads `<name>.lua`. Put it here, then run `python tool_index.py` so the editor's lists and the
  arena see it.
- **Checking:** `python tool_index.py --check` checks every tool: unknown units or behaviours, links that point nowhere, and
  min > max.

## File format (`tools/<name>.lua`; the file name is the tool's name)
```lua
local M = {}
M.name    = "whirlwind_bombers"
M.desc    = [[what it is]]
M.control = [[how its units should be controlled]]
M.targets = { "eco", "labs" }          -- the regions it is for: commander | labs | eco | reclaim | army | home (defend ours)
M.budget  = { min = 1200, max = 9000 } -- metal + energy/70: not worth sending below min; the most it scales to
M.pros    = { "...", ... }
M.cons    = { "...", ... }
M.good_vs = { { ref = "tag:no_aa", note = "..." }, { ref = "tool:pounder_wall", note = "" }, { ref = "unit:corllt", note = "" } }
M.bad_vs  = { { ref = "tag:fighters", note = "" } }
M.units   = { { n = "corshad", share = 1.0, note = "", behaviors = { "bomber_run" }, cfg = { bomber_run = { min = 6 } }, max = nil } }
return M
```
- **`share`**: the unit's fraction of the tool's spend. The shares are normalised to sum to 1.
  - A budget buys `floor(budget x share / cost + 0.5)` of each unit (`tool_loader.Comp`).
  - `max` caps that count.
- **`behaviors`**: names from `bar_framework/behaviors/`, in order. The first behaviour that claims a unit wins.
  - `cfg` overrides a behaviour's tunables.
  - A unit with no behaviour that acts just FIGHTs.
- **`good_vs` / `bad_vs` refs**:
  - `tool:<name>`: another tool;
  - `unit:<name>`: any faction's unit;
  - `tag:<name>`: an enemy situation from `tags.lua`.

## `tags.lua`
Each tag has three fields:
- **`desc`**: one line.
- **`when(F, me)`**: does the tag fit the enemy now? The goal system uses it. `F` is enemy_intel's facts plus the air / ground army
  values; `me` is our income and army. Thresholds scale with our income.
- **`arena`**: the set-up the counter test fights. A tag without one cannot be tested.

## Testing in the combat arena
```
python combat_arena.py run --set tools      # every tool against every tool (mirrors included = the noise level)
python combat_arena.py run --set counters   # each tool against its own good_vs / bad_vs refs
python tool_index.py --report               # the matrix, each claim's verdict, which behaviours really acted
```
- **Options:** `--tools a,b` limits the run to those tools, `--repeat n` adds fights, and `--budgets` sets the budgets (default
  2000,6000,12000, clipped to each tool's min..max).
- **Running:** each scenario runs both ways round, at level 3: every unit runs its tool's behaviours on its own cell's behaviour
  host, plus focus fire. Results go to `knowledge/combat/tool_results.jsonl`.
- **Measure:** `y` = our survival − theirs (value left / value at start; eco and statics count), the same measure as
  `combat_fit.py`.
- **Verdicts:**
  - **confirmed** when the mean y is past ±0.15 the way the claim says;
  - **contradicted** when it is past ±0.15 the other way;
  - **unclear** otherwise, or with fewer than 4 fights.
- **Noise:** mirror fights swing |y| ~0.2.

**Arena limits.** The arena's context for behaviours is cell-local: no enemy_intel, no click_army, no commander.
- `gator_raid` / `brute_raid` are names only: their orders come from click_army in a real game, so in the arena those units FIGHT.
- `bomber_run` strikes only buildings, so in a duel it does nothing and the bombers FIGHT the army.
- The behaviour-claims part of `--report` shows which behaviours really acted.
