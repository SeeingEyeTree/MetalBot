# Safe routes, screen dives, Demon-only T3, velocity kiting (CORE_v4, 2026-11-09)

User request: units crossing the map walk or fly over the enemy and die; Tzar groups never dive and a trickle stops them; Demons were used as a
screen, blocked each other's fire and were too hesitant; at T3 build only Demons (+ AA if needed), no Tzar groups; kiting should be high frequency
and velocity-aware. Everything is opt-in (default off) because the opponent `candidates/CORE_v4_proxy` (frozen at 3e77c6b) runs on the same
framework; `order_check.py check` gave IDENTICAL orders for STANCE_ECO2, RAID_BOT, DRAGON_ECO, STANCE_ECO2_vac and CORE_ROWS_ECO.

## What was added
| Piece | Where | On in CORE_v4 by |
|---|---|---|
| Safe routes: threat grid (remembered buildings, mobile units fading 30-90 s, radar dots, our deaths for 2 min; ground / air layers), A* relative to the mover's strength, string-pulled; least-threat fallback when every way is closed | `bar_framework/safe_route.lua` (`WG.SafeRoute`) | unit_runtime `SAFE_ROUTE = {}` |
| Group marches route (target > 2.5k away), proxy groups too | `click_army` `ESC.Route` (UpdateAttack march, UpdateHold) | same |
| Any other far MOVE / FIGHT (> 2.5k: support walking out, stragglers, scouts, fighters, retreats) goes to its own route's next corner | `army_broker.SetRouter`; `spec.route = false` opts out | same |
| Screen dive: light front (< 0.35x the core within 1.2k of the screen) -> half the screen splits off as a raid group (`g.dive`: MOVE only, no commit, no support, not in MAX_GROUPS); `g.push` -> Tzars MOVE their step (SET_TARGET keeps them firing) | `click_army` `ESCORT_DIVE`, `ESC.Dive`; `army_groups` `rec.push`; `support/arty.lua` `PUSH` (stop.lua sets it) | `CLICK_ARMY.ESCORT_DIVE = true` |
| Demons never screen | `click_army` `SCREEN_SKIP` | `CLICK_ARMY.SCREEN_SKIP = { cordemon = true }` |
| T3 = Demons only, AA element only while air is near, no Tzars, no Juggernauts | `stances/legacy/t3_demons.lua` (plan.group_support, plan.line) | machine `v4_demons` |
| Late node also on the first finished lab that builds Demons | signal `t3_lab`, `machines/v4_demons.lua` | `MACHINE = "v4_demons"` |
| Demon line abreast (140 apart, side order kept), standing 0.75 x 500 short of the target | `click_army` `LINE` (`M.SetLine`, stance `plan.line`) | t3_demons |
| `demon_press`: every 4 frames, GROUND range (the Demon's `maxWeaponRange` 700 is its AA weapon -- range_kite held enemies at ~600, out of the 500 flamer's reach: the hesitance), predicted enemy spot: press in past 88%, short step back only when it closes under 55%, close in on what outranges us, hold and fire, sidestep a Demon in the line of fire; not under 30% hp (pull back / repair stays) | `behaviors/demon_press.lua` | t3_demons |
| `range_kite` `velocity` / `chase` / `period` options; behaviour host `cfg.period` (runs between its 10-frame ticks); `host:Order` gap | `behaviors/range_kite.lua`, `behavior_host.lua` | not used yet |

## Game (30 min vs CORE_v4_proxy, single, default spawns)
**Won on phi**: end 1.34M vs 0.81M (army 969k vs 460k, income 6.2k vs 5.8k m/s). No Lua errors, no desync. Replay
`2026-11-09_22-57-12-291_Full Metal Plate 1.7_2026.07.04.sdfz`.
- Stance went `t2_raid -> late` (t3_demons) at 20:55 on the cap edge (no Demon lab before that, so `t3_lab` did not fire first).
- Demons (our view, before 30:00): **killed 318 enemy Demons, lost 89 to the enemy** (+37 to our own team, likely cap-mode self-destructs).
  `[DPRESS]` totals: press 570, close 1154, hold 348, lane sidesteps 109, back 105 -- they mostly push in. "close" is high because the enemy's
  Demons report 700 range (the same AA-weapon issue) and so "outrange" ours: closing in on them is what we want anyway.
- Line mode on at T3; `line of N marches` rows for groups of 8-22.
- `[ROUTE]` 138 rows: detours of +9..+33% round known threat. 7.3k of 15.3k plans found every way closed (lone units into enemy ground)
  and went straight -- **fixed after the game**: they now take the least-threat route (not yet seen in a game).
- **The dive / push never ran**: our groups never entered escort mode (0 `escort ON`; the frozen copy 3) -- Tzars were in groups 18:00-21:00 but
  escort needs 2 landed Tzars within ESCORT_JOIN_R. Untested; check in a game where escorts form (or loosen ESCORT_MIN / JOIN_R).

## Open
- Dive / push untested in a real game (see above).
- The least-threat fallback detours far (a full wall sends a lone unit to the map edge): fine for scouts / support, maybe cap the detour.
- `ctx.EnemiesNear` range is `max_weapon_range` (AA weapons count): other range-based behaviours have the same blind spot.

## Later the same day
- **Name ping** (macro_runtime `PING_NAME_FRAME`, already on by default): the harness now publishes each team's folder (`WG.MetalBotFolder`, `bot_testing.patch_team`),
  so two copies sharing a `NAME` ping differently: `CORE_v4 - team 0`, `CORE_v4_proxy (CORE_v4) - team 1`.
- **Block radar** (line_transition `NC_RADAR`, off by default, on in CORE_v4): once the 2 ferried nanos stand, a T1 con builds a radar tower in the free side slot of
  the first one's row (the nano assists; the row stays the radar's; rebuilt if lost). eco_sim seed 1: nanos placed 7:05, radar built 7:30.
- **Proxy start** (click_army `PROXY_FROM_NEW` + `PROXY_DIVERT`, off by default, on in CORE_v4): the beachhead is made of new units (half the free units, launched at
  1.5k, topped up to 3k or ProxyMore's want), never the raid groups that are out; while the proxy is asked for, raid targets are weighted by distance from its spot
  (x0.2 next to it .. x2). First game: the new group was removed the tick it was made (its units were not in that tick's lists) -- fixed (`FillProxy(frame, free, byGroup)`).
  The old path that launches a proxy group from free units has the same bug; left as is so CORE_v4_proxy is unchanged.
  Game after the fix (15 min vs CORE_v4_proxy): proxy group of 14 new units (1.9k) at 9:30, 3.1k by 9:40, GO 11:56, landed 12:11 with the convoy; the raid groups kept
  raiding. Lost on phi at 15:00 (95k vs 112k; income 970 vs 1086). Raid kills at group ends: 7 kills / 1285 bp vs the frozen copy's 4 / 800 -- small numbers, one game.
