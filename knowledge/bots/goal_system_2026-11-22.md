# Goal system: tools first (2026-11-22)

## Why
The user: "Right now the bot just kind of attacks everywhere all the time. I want to add a little bit more focus to its attacks."
The **goal system** will do that, and will largely replace the stances.
- **It tracks ROIs** (regions of interest) on the enemy side. The model tracks where they are and what defends them. Default
  priorities, which the enemy model mostly decides; the aim is the softest target:
  1. **The enemy commander** (priority 1): kill it and the game is won.
  2. **Eco** (2): they cannot make as many units.
  3. **Labs / build power** (3): they cannot keep up unit production.
  - **Reclaim fields** are also ROIs, but only if a field is worth at least 10 s of our income. A field counts double: we get the
    metal and the enemy doesn't. Sized to eco: 2k on the ground means nothing at 1k m/s.
- **It picks tools to get damage on an ROI**, several at once. Example: when the enemy has little AA, or we have air superiority,
  pick bombers.
- **It reads the whole picture**: our eco, lab types and build power; threats to our own ROIs; the defences and tools the enemy
  uses.
- **It handles defence.** If many attacks failed, it holds and ecos as hard as it can to catch up.
- **It manages the eco / army share.**

**This session: the tool system only, plus a stub of the goal system.** The goal system depends on which tools exist. The user
will suggest tools from games and has a sheet of unit stats.

## Tools (`tools/*.lua`, `tools/README.md`)
A tool is units + behaviours + notes. Its fields:
- `targets`: the ROI kinds it is for;
- `budget` {min, max};
- `pros` / `cons`;
- `good_vs` / `bad_vs`: links (`tool:` / `unit:` / `tag:`) with a note (user's choice: links + note, so the goal system can read
  them and the arena can test them);
- `units`: shares of the tool's spend, plus behaviours.

Size = shares + min / max budget (user's choice). Cortex only for now.
- **Tags** (`tools/tags.lua`): enemy situations, each with a test `when(F, me)` that scales with our income, and an arena set-up.
  The first seven: no_aa, heavy_aa, fighters, static_defence, t1_spam, heavy_army, air_to_ground.
- **Seed tools**: six first guesses made from existing stances / elements, for the user to rewrite: incisor_raid, brute_blob,
  pounder_wall, lasher_screen, whirlwind_bombers, tzar_push.
- **Code:**
  - `bar_framework/tool_loader.lua`: `All`, `Load`, `Tags`, `Comp(tool, budget)`.
  - `tool_index.py`: check, the editor's data, report.
  - `tool_editor.html`: a copy of the stance editor's unit picker plus the right-hand panel (targets, budget, pros / cons, good /
    bad vs with arena verdict badges, the matrix pop-up).
  - `tools/` ships with matches (`bot_testing.py`) and `deploy.ps1`.

## The arena test (user's choice: tool vs tool matrix + each tool's own claims)
- **Running it:** `combat_arena.py run --set tools | counters` (see `tools/README.md`). Level 3 gives every unit its tool's
  behaviours on a behaviour host per cell and team, with a cell-local context: `Rank`, `ThreatAt` / `AirThreatAt`, `Home`, `Axis`,
  `Friends`, ...
- **Rows:** `tool_a`, `tool_b`, `ref`, `claim`, and `beh_claims` (how many units each behaviour ever took over).
- **First run** (seed tools, 110 fights; the engine ran 38 s + 50 s of wall time):
  - **Behaviours:** bomber_run took over all bombers in eco / static fights (0 in duels, where there are no buildings).
    range_kite took over Lashers against shorter-ranged enemies only.
  - **Matrix:** whirlwind_bombers beat every ground tool with no AA (+0.9 to +1.0). tzar_push beat every T1 tool (+0.85 to +1.0).
    Pounders beat Incisors (+0.81, 6 fights).
  - **Claims:** 12 of the 21 seed claims confirmed, 2 contradicted, 7 unclear (6 have only 2 fights, so use `--repeat 2`;
    "lasher_screen bad vs brute_blob" sits at y −0.06 over 4). The 2 contradicted:
    - "lasher_screen good vs whirlwind_bombers": y −0.17. The bombers bombed the Lashers.
    - "tzar_push bad vs heavy_army": the Tzar + Lasher mix beat Tzar + Arbiter, y +0.55.
  - **Noise:** mirror fights give |y| 0.20 (14 fights).
- **Open: the measure for raids.** y counts our whole loss against their eco loss. incisor_raid vs `no_aa` killed 83% of the eco
  for the whole pack (traded x5.6), but its y is −0.05: "unclear". For a raid tool, eco killed per value lost may be the better
  verdict. The report already shows `traded`.

## The goal-system stub (`bar_framework/goal_system.lua`, unit_runtime `GOALS`, on in CORE_v4)
**It only logs.** It gives no orders and sets neither stance nor share. Every 10 s:
- **ROIs:**
  - the commander, if seen in the last minute;
  - lab / build-power clusters and eco clusters from `EI.RaidTargets`;
  - reclaim fields from `rez_crew.Wrecks`, grouped within 600 and kept only at >= 10 s of income (worth 2x).
  - Each gets its ground and air defence from `EI.ThreatAt`, and `soft = value x prio weight / (1 + min(defG, defA) / value)`.
- **Missions:** each tool whose `targets` include the ROI's kind and whose `budget.min` our army covers is scored
  `soft x (1.5 per good_vs tag that fits now) x (0.5 per bad_vs tag that fits)`. It keeps the best few, one per ROI.
- **Output:** `[GOAL]` rows (in `bot_echo`) and `WG.MetalBot.goal` = { rois, missions = {tool, kind, x, z, score}, top }.
- **`GS.Decide()`** returns `{ missions, share = nil, posture = nil }`: the interface the real system fills in.

## Next (for the goal system proper)
1. **More tools** from the user's games and stats sheet, each with its claims checked in the arena.
2. **The enemy model per ROI:** lab and build-power positions, AA cover, and the army near each ROI over time (KPF 18). The
   systems also need to share their state (KPF 28).
3. **Missions that act:**
   - lab orders for a tool's units (`WG.LabOrders`);
   - an army group per mission (click_army `Retask`);
   - a tool's success measured per mission (death ledger trade).
4. **Posture:** attack / hold / eco catch-up when missions keep failing; defend our own ROIs (area_defence already has the threat
   model); the eco / army share from the goal.
5. **Stances become "what the goals build"**, then go away.
