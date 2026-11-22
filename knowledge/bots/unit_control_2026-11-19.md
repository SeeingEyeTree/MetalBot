# CORE_v4 unit control, 2026-11-19 (loop session)

User request: improve CORE, one aspect at a time, mainly unit control with the full spatial picture; move on after 5-6 attempts without a
measurable gain.  Every change is an opt-in flag, on in `candidates/CORE_v4` only; `candidates/CORE_v4_base` is CORE_v4's three controller files
copied at the start of the session (the frozen opponent: the shared framework is the same, the flags are off).

## How it is measured
- Batches of 4 games, `--server single`, 20 min, CORE_v4 vs CORE_v4_base, 2 per slot order, 4 at a time (~13 min wall).  Each batch tests the
  whole stack so far against the baseline.
- **phi and wins are too noisy for unit control**: in mirror games income at 20:00 swings 2-3x between identical bots (3394 vs 1073 m/s), and
  the final phi ratio of identical bots ranged 0.47 .. 2.4.
- **Main metric: the death ledger's army trade** (all value our units killed / all value we lost, per game, geo-mean over the batch; identical
  bots ~1.0), plus per-role numbers for the mechanism.
- **`bar_framework/death_ledger.lua`** (new, logging only, always on via unit_runtime): `[DTH] m:ss role:kind=lost/killed(n/n) ...` once a minute
  (cumulative; role = army_broker role at death / of the killer; kind gnd / air / static) and one `[DTHL] frame role unit value x z killer` row per
  army loss.  bot_testing.py keeps `[DTH]` rows in `result["bot_echo"]`.

## Findings (baseline)
Per side per 20-min game: RETREAT (hurt units walking home) lost 10-17k and killed ~1k -- 70-100 units, most > 7k from home: hurt raiders
walking the whole map back through the enemy.  BLOB (click_army raid groups) traded 0.66-0.76.  COVER (area defence's borrowed army) lost
30-60k in some games attacking the enemy's PROXY base (4k from its own base): walls + static killed it.  Fighters / scouts were not the problem
(AIRWING trades very well; WING / PICKET scout planes cost ~5-8k a game for vision).

## Changes (all on in CORE_v4)
| # | Flag | What | Batch result (4 games each, stack so far vs base) |
|---|---|---|---|
| 1 | `CLICK_ARMY.HURT_STAY_DEEP = 0.6`, `RETREAT_DEEP = { FRAC = 0.6 }` | a hurt unit farther than 0.6 x home-foe from our eco stays and fights instead of walking home | retreat losses halved; ledger 1.05, 1W 2L 1D -- no measurable gain |
| 2 | `AREA_DEFENCE.THREATS.FORT_R = 1200` (`defence/threats.lua`, `defence/army.lua`) | a threat with known enemy armed static within 1200 is FORTIFIED: the line stops at the static's reach + 150, contact alone is no fight (a dive at the eco still is); `[DEF] threat #n ... FORTIFIED` | COVER k/l 1.0 -> 1.67; ledger 1.10, 3W 1L, phi geo 1.28 |
| 3 | `CLICK_ARMY.SLOW_MEMORY = { SPEED = 60, AGE = 1800 }` | slow enemy units (walls on posts) stay in click_army's threat picture (ArmedValueNear / SteerValueNear / LocalThreat) for 60 s after they leave sight, fading from 10 s | BLOB k/l 0.64 -> 0.97; ledger 1.13, 1W 1L 2D |
| 4 | `CLICK_ARMY.FOCUS_FIRE = { SCAN = 900, RANGE = 0.9, OVERKILL_S = 2 }` | raid-group cores SET_TARGET armed enemy ground units / defences in reach, best value per remaining hp, no overkill (weapon dps), dropped out of reach; building SetTargets for the rest | ledger 1.20, 3W 1L, phi geo 1.18 |
| 5 | (SLOW_MEMORY) | PickTarget also counts remembered slow units round a target as its defence | ledger 1.07, 3W 1L; BLOB k/l 1.08 (first time positive) |
| 6 | `SCOUT_WING = { FLEE_R = 1300, AA_MEMORY = 1800 }` (`scout_wing.lua`) | an air scout with enemy armed air within FLEE_R flies 1500 away (bent home) for 4 s; ring / rover danger counts mobile AA seen up to 60 s ago; `[SW] ... flees n` | ledger 1.23, 3W 1L; scout plane losses NOT measurably lower (our side was already ~20% lower before), cov60 not hurt -- no gain, kept |
| 7 | `CLICK_ARMY.STATIC_W = 2.0` | armed enemy static counts 2x in ArmedValueNear / SteerValueNear / LocalThreat (dps x hp / cost^2: LLT 10.5, HLLT 11.1, Incisor 4.2, Brute / Pounder 2.2, Tzar 0.5) | ledger 1.19, 2W 1L 1D (the loss: a ~9k multi-group raid at 9:00 killed 47 nanos, income 235 vs 525 at 12:00) -- within noise, kept |
| 8 | `AREA_DEFENCE.ARMY.GROUP_NEAR_R = 2000` (`defence/army.lua`) | raid-group units within 2000 of our eco can be borrowed | ledger 1.04, 1W 1L 2D, COVER traded 0.81 -- worse, **off** (code kept, default false) |

| 9 | `CLICK_ARMY.EVADE_ALLY = { PULL = 0.5, R = 3000 }` | an evading group's heading is pulled toward our nearest other attack group | fired 0-13x a game; 8 games 3W 2L 3D, ledger 1.32 / 1.01 -- no gain, **off** |
| 10 | `RETREAT_AWAY = { R = 900, D = 700 }` (`unit_runtime` NET.AwayPoint; click_army hurt squads via CFG.RETREAT_AWAY) | a retreating unit with an armed enemy within R moves D straight away from it, bent toward its heal point | first 8 games broken by a nil heal-point z (fixed); rerun 6W 2L but RETREAT losses 30k / 47k per 4 games (was ~35k) -- mechanism did not move, **off** |

Stack 1-7 vs CORE_v4_base, batches 2-7: 15W 6L 3D in 24 games; ledger k/l geo-mean per batch 1.10, 1.13, 1.20, 1.07, 1.23, 1.19.

## Vs DEFENCE_BOT (20 min, single; phi ratio geo-mean per 4-game set) -- a false alarm, and a lesson about noise
- CORE_v4_base: 1.17, then 0.92.  Full stack: 0.63, 0.75, 0.77 (the FORT_R-off set: FORT_R never fired vs DEFENCE_BOT, so it is the stack).
- Ablations of the stack (4 games each): minus 1 -> 0.67; only 1, 2, 6 -> 0.83; minus 4 -> 0.70; minus 6 -> 0.63; minus 3, 5, 7 -> 0.48.
- **Control: CORE_v4_base's exact files under another folder name -> 0.63.**  So the baseline's first 8 games were lucky; no regression from
  the stack is shown.  A 4-game set's geo-mean phi ratio vs DEFENCE_BOT ranges ~0.5-1.2 for the SAME bot.  Any 4-game verdict is weak; judge on
  pooled sets and on the mechanism rows.
- Real finding: at 20:00 CORE_v4 (any version) loses to DEFENCE_BOT on phi (~0.7-0.9): DEFENCE_BOT's income reaches ~4-7k m/s vs our ~3k
  (it also reclaims our raiders' wrecks in its base); our raid groups trade ~0.87 into its walls and static.  (CLAUDE.md's 4/4 wins vs
  DEFENCE_BOT were 30-min games, where the proxy base pays.)

## What decides a mirror game (45 mirror games, tracker rows)
- The 20:00 income ratio (log sd 0.51, ~1.7x) decides phi.  It is predicted by the BUILD POWER ratio at 10-12 min (corr 0.59 / 0.72), far better
  than by income at 10 min (0.19).  Eco lost to raids explains it at 12:00 (corr 0.46) but not at 20:00 (0.09), and nanos / cons lost before
  12:00 are only 0-2k a side while bp differs up to 25%: the gap is what each bot chooses to build (army share bursts reacting to threats,
  the proxy), not unit control.
- Five raid-group tweaks (3, 4, 5, 7, 9) moved BLOB's own trade between 0.64 and 1.08 per batch; none showed a separate gain at 4-8 games.

## Totals
Kept on in CORE_v4: 1, 2, 3, 4, 5, 6, 7.  Off (code kept, default off): 8, 9, 10.  Mirror record of the kept stack (and its runs with 9 / 10 on)
vs CORE_v4_base: 25W 14L 9D in 48 games.  Vs DEFENCE_BOT at 20 min: no difference from the baseline shown (both lose ~0.7-0.9 on phi).
Uncommitted.  Scratch tools (outside the repo): uc_metrics.py, summ.py, vs.py, batch*.sh in the session scratchpad.
