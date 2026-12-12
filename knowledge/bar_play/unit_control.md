# How top players control units (replay study part 2, 2026-12-12)

Part 1 (`README.md`) is about the economy and the shape of the game. This part covers army control:
- how top players fight;
- when they pull back;
- the routes units take;
- how groups and teammates work together;
- the *why* behind each, so the rules carry over to other maps and units.

Same 61 games: 41 tournament 1v1s (BPL S9/S10) and 20 8v8s at 46-52 average OS.

**How it was measured**
- **Orders.** The replay files hold every order every player gave: the selection, the command, its target, and the shift / ctrl / alt / drag flags. In total 1.3 M orders, about 318k of them to army units.
- **Positions.** Gex gives every unit's position every 30 s, plus exact positions at each kill (both killer and victim).
- **Filling the gaps.** Between the 30 s samples, each unit is walked along its own order queue at its own speed, and the drift is corrected against the next sample. Checked against held-out samples 60 s apart, the median error is 91 elmos; straight-line interpolation gives 409. Players' orders really do decide where units are.
- **Situation of each order.** Each army order is described by where the units are and the nearest enemy combatant. It also records the local force within 900 elmos (towers counted at cost), losses nearby in the last 15 s, and what the order does relative to that enemy:
  - **forward:** target more than 150 elmos closer to the enemy;
  - **back:** target more than 150 elmos further away;
  - **side:** anything in between;
  - **hold:** a step of under 80 elmos.

A number marked "1v1" is from the tournament games and "8v8" from the team games.

---

## The short version

1. **The army is driven with MOVE, not FIGHT.**
   - 96% of army orders are plain MOVE (right-click). FIGHT (attack-move) is 3%, and orders to attack a specific unit are under 1% in 1v1 (5% "set target" in 8v8).
   - 63-65% of moves to 5 or more units are line drags (one target per unit).
   - *Why:* a moving unit in BAR still fires at anything in range. FIGHT hands the spacing decision to the unit, which walks toward whatever it sees and stops to shoot. MOVE lets the player decide where every unit stands, at no cost in firing.
2. **In contact, units are kept moving at the edge of their range, mostly sideways and backward.**
   - Of the moves in contact (1v1): 53% back, 32% side, 11% forward.
   - Orders come in bursts every 0.1-0.3 s. Each step is 200-600 elmos.
   - When ordered, units are a median 1.2x their own range from the nearest enemy. Kills happen at a median 0.7x the killer's range (p75 0.88).
   - *Why:* see "Fighting" below. It keeps a range advantage usable, makes slow projectiles miss, never stands still inside a stronger enemy's range, and makes the chaser walk away from its support.
3. **Range is the unit stat that decides fights.**
   - In army-against-army matchups where the ranges differ, the longer-ranged unit killed more metal in 203 of 261 matchups, and 2.45x as much metal overall.
   - The exceptions are fast units with enough range to close in, such as the Marauder (armmar) against Razorbacks (armraz).
4. **A local edge under 2x is a coin flip; over 2x wins big.**
   - Exchange won by local force (army plus towers):
     - 0.8-2x: 49-53%;
     - over 2x: 70%, with a median loss ratio of 1:3.7;
     - under 0.5x: 29%, keeping only 18% of the army.
   - Top players treat the middle band as "fight only with something extra": a tower, home ground, better range, or reinforcements arriving.
5. **Pulling back is gradual, not a threshold.**
   - Full disengages (a step to more than 2.5x range, over 600 elmos) are:
     - 24% of contact orders below 0.5x local force;
     - 15-17% when even or ahead;
     - 22% in the enemy half, against 15% at home.
   - Moving forward only becomes the most common order at more than 4x local force.
6. **Force beats micro, and micro is the entry fee.**
   - Fight exchange vs local force: elasticity about 0.7 (1v1). Twice the force gives about 1.6x the exchange.
   - Orders per unit and attention (clicks per second) add a small edge: +0.16 and +0.24 on the log exchange per doubling, with wide error bars.
   - Kite share in a fight predicts nothing, because every top player kites.
   - The game winner gives more orders per unit than the loser in only 46% of shared 1v1 fights.
   - The gap between top players is macro. Micro is what turns a force or range edge into kills, and what lets a losing fight be left with most of the army alive.
7. **1v1 armies are split into 3-4 groups from 5:00.**
   - The largest group holds about 47% of the army, and 35-40% of the army is in the back third of the map.
   - From 10:00, 35-37% of the time two separate fights (more than 2,500 elmos apart) are going at once.
   - *Why:* deep raids are one-sided (part 1). Anything left uncovered at home is lost, and a second front splits the enemy's attention.
8. **8v8 is one army per player per lane, fighting next to teammates.**
   - A player's largest group is about 90% of their army.
   - 63% of engaged groups have at least one teammate's group fighting within 1,500 elmos.
9. **Raiders that enter tower range die twice as fast.** Units on deep trips that came within an enemy tower's range lived a median 29 s after arriving, against 61 s for those that stayed out (1v1).
   - Routes bend only a little (median path 1.15x the straight line). The skill is in where the raid is sent, not in winding paths.
10. **What a deep raid kills first is the defending army** (42% of first kills), then mexes (25%), energy (9%) and cons (6%).
    - Fast raiders (Rovers, Blitz, Fleas) live a median 34 s once deep and get a kill 34% of the time.
    - Slower, sturdier units live 184 s and get a kill 57% of the time.
    - A raid is a fight with the defenders that happens to be next to their eco.

---

## 1. How the army is controlled

| | 1v1 | 8v8 |
|---|---|---|
| army order events | 76.7k | 241k |
| MOVE | 96% | 91% |
| FIGHT | 3% | 3% |
| ATTACK a unit / set target | 0.3% / 0.1% | 0.7% / 5.3% |
| line-drag share of group moves (5+ units) | 63% | 65% |
| shift-queued (waypoints) | 13% | 10% |
| army order clicks per minute per player | median 54 (p25 38, p75 82) | median 52 |
| units per order | median 4; 27% single units; 24% 10+ | median 5 |

- **Why MOVE.** BAR units on a MOVE order still fire at anything in range on the way (the default fire state); they just don't stop or turn to chase.
  - So MOVE costs no damage and keeps three things in the player's hands: where the unit is, the distance to the enemy, and when it leaves.
  - FIGHT makes a unit walk at the nearest thing it sees and stop to shoot. A unit on FIGHT stands still inside the enemy's range and ignores better targets, towers and incoming splash.
  - Top players use FIGHT mainly for reclaim and repair sweeps and for units they are not watching.
- **Why line drags.**
  - A line facing the enemy puts every unit in range at the same time; a blob only gets its front row in range.
  - It also spreads splash damage.
  - Width in contact: a median 36 elmos per unit in 1v1 and 48 in 8v8, about 1-1.3x the units' own range in total. Out of contact lines are a bit wider (47 elmos per unit).
- **Why so many clicks.** The median gap between two orders to the same unit is 0.27 s, in or out of contact.
  - Players re-issue the move every few tenths of a second while a group travels or fights. Each click nudges the line: closer, further, rotate, slide sideways.
  - This is what "control" looks like at this level: the position is updated continuously, not set once.

## 2. Fighting: what the clicks do in contact

A typical sequence (BPL S10, FlyingDuck, 6:06-6:28):
- **The setup.** 16 Incisors (range 230, speed 85) at 0.57-0.80 of the way into the enemy side, against Grunts (range 215) and a Guard.
- **The rhythm.** The group gets a new MOVE every 0.1-0.2 s for 20 s.
  - The nearest enemy stays at 150-330 elmos: in range of the Incisors, at the edge of the Grunts' range.
  - The orders alternate. Sideways steps of about 250 elmos hold the distance; back steps of 450-600 elmos come when it drops below about 170 or a unit is lost.
- **The trade.** Enemy losses in the area went 42 → 292 metal while the Incisors lost 146.
- **The exit.** When the Guard came into play the group stepped back 550 elmos and left.

Across all contact moves:

| | back | side | forward | hold |
|---|---|---|---|---|
| 1v1 (31.7k) | 53% | 32% | 11% | 3% |
| 8v8 (114k) | 37% | 38% | 20% | 5% |

**Step sizes (median)**
- back: 569 elmos (p25 376, p75 906);
- forward: 444;
- side: 279.

**Where the targets put the units**
- **Forward moves:** at 0.71x own range from the enemy. They close to firing distance.
- **Side moves:** at 1.3x.
- **Back moves:** at 2.6x. A back move usually leaves the enemy's reach rather than just shuffling.

**Where units are when ordered:** a median 1.2x own range from the nearest enemy (p25 0.74, p75 1.81).

**Range classes (1v1)**
- **Short range (≤250: Grunts, Incisors, Rovers, Blitz, Pawns):** ordered at 1.43x range, 56% back.
- **Long range (>450: Shivas, ships):** ordered at 0.86x range, 21% forward. They are let closer because they outrange what they face.

**Kill distance / killer's range, army against army:** p10 0.28, p25 0.49, median 0.70, p75 0.88, p90 0.99.
- Long-range units kill closer to their maximum: Rockos (armrock) at 0.91, Storms (corstorm) 0.86, Levelers (corlevlr) 0.85.
- Short-range units kill nearer: Pawns 0.58, Blitz 0.61, Grunts 0.65.

**Why this works (the mechanisms)**
- **Range turns into free damage only if the gap is kept.**
  - A unit that outranges its target fires every shot from outside the target's reach, as long as it keeps stepping back when the target closes in.
  - Matchups show it: Shiva (800 range) against Reaper (410) killed 40.7k metal and lost 6.4k; Fido (650) against Grunts (215) 22.8k against 5.7k; Leveler (315) against Incisor (230) 18k against 2.6k.
  - Without the step back, the faster short-range unit closes in and the edge is gone.
- **Moving targets make slow shots miss.**
  - Plasma cannons and artillery have travel time and aim where the target was heading. A unit that changes direction every few tenths of a second makes those shots land behind it.
  - This is BAR mechanics knowledge, not measured here: the data has no per-shot hits.
- **Never stand inside a stronger enemy's range.**
  - Units are ordered at about 1.2x range, and back steps are the most common order even at 2-4x local force (49%).
  - Units step in, fire, and step out, rather than trading face to face.
- **The chaser leaves its support.**
  - Backing 500 elmos pulls whoever chases away from its towers and the rest of its army, toward ours.
  - The defender advantage in deep fights (part 1) is partly this: a defender can back into towers and reinforcements.

## 3. When to fight and when to leave

Local force ratio (own army ÷ enemy army plus towers in range, 10 s before the first kill) against the exchange (1v1 fights where both sides had 300+ metal of army; 1,330 fights):

| local force | fights won on exchange | median exchange | own army surviving |
|---|---|---|---|
| < 0.5x | 29% | 0.27 | 18% |
| 0.5-0.8x | 45% | 0.92 | 50% |
| 0.8-1.2x | 49% | 1.00 | 68% |
| 1.2-2x | 53% | 1.08 | 69% |
| > 2x | 70% | 3.67 | 88% |

8v8 is the same shape (37 / 49 / 50 / 50 / 63%).

**Why the middle band is flat.** Fights are chosen. Top players take an even or slightly worse fight only with something that isn't in the force count:
- terrain;
- range;
- a tower;
- being the defender;
- or reinforcements arriving, which the 10 s snapshot misses.

The weaker side also disengages early, so its losses stay small (it keeps 50% at 0.5-0.8x).

**The rule.**
- Commit at 2x or more.
- At 0.8-2x, fight only with an extra edge, and keep stepping back.
- Under 0.5x, leave. Staying loses more than four times what it kills.

**How the orders change with the local ratio (1v1, contact moves)**

| local ratio | disengage | kite back | side | forward |
|---|---|---|---|---|
| < 0.5 | 24% | 38% | 29% | 5% |
| 0.8-1.25 | 15% | 42% | 33% | 7% |
| 2-4 | 17% | 32% | 36% | 13% |
| > 4 | 17% | 28% | 32% | 21% |

- **No sharp threshold.** Even far ahead, most contact orders keep the distance.
- **Being ahead shows up as more forward moves, not fewer back moves.** At more than 4x, forward orders are 21% in 1v1 and 29% in 8v8.
- **Disengaging is more common in enemy territory:** 22% of contact orders in the enemy half against 15% at home.
  - Away from home a unit lost is not replaced quickly and enemy reinforcements are close.
- **8v8 players disengage less** (5-13%). The front is continuous and a teammate is usually beside them.

**What decides the exchange** (regression over sides of 1v1 fights, log exchange, 90% bootstrap intervals in brackets)

| term | coefficient |
|---|---|
| log force ratio (towers included) | +0.70 [0.55, 0.88] |
| log orders per unit | +0.16 [-0.01, 0.33] |
| log clicks per second | +0.08 [-0.13, 0.27] |
| log units (more, smaller units) | -0.15 |
| fight on own side | -0.23 (lost value counts eco killed at home) |

In 8v8 force is +0.25 and clicks per second +0.24 [0.13, 0.36].

**Reading.** Force first. Attention is worth something. The *share* of kiting moves is worth nothing in this comparison (coefficient -0.18 [-0.40, 0.07] in 1v1). Everyone kites, and kiting also goes up when a fight turns bad.

## 4. Groups, fronts and teammates

**1v1, per player, army split into groups (single link at 600 elmos, groups of 200+ metal)**

| time | groups (median, p75) | largest group's share | two fights > 2,500 apart at once | army in the back third |
|---|---|---|---|---|
| 1-5 min | 1, 2 | 49% | 2% | 36% |
| 5-10 | 3, 4 | 47% | 20% | 42% |
| 10-15 | 4, 5 | 44% | 37% | 35% |
| 15-20 | 4, 6 | 53% | 35% | 34% |
| 20-30 | 4, 6 | 51% | 33% | 37% |

**What the groups are for**
- A main army, about half the value.
- One or two raid or harass groups.
- A home group in the back third: a third or more of the army, kept there all game.
- *Why:* raids that get in win 63-71% of deep fights (part 1), so a home with no army in it loses eco faster than the main army can make it back.
- Winners keep slightly more in the enemy half (28% against 22%) and less at home (38% against 44%).

**Second fronts.** From 10:00 a top 1v1 player is fighting in two places a third of the time. The enemy can't put full attention or full force on both. A raid of 2-6 units does not need to win; it needs to pull an answer worth more than itself.

**Answering raids (1v1).** Of enemy groups of 300+ metal seen 0.65+ of the way into a player's side:
- 47% got an army order targeting their spot within 60 s.
- Most of those orders were given *before* the 10 s snapshot showed the group deep. The defender was already moving, presumably off radar or scouts.
- The answering group was a median 1.4x the raid's value, 2x for raids under 800 metal.
- Raids of 2,000+ metal were answered 76% of the time at 0.9x, often with towers making up the rest.

**8v8**
- Each player's army is one group (largest share about 90%, median 1-2 groups) in their own lane.
- **Fighting together:** of engaged groups (also for groups over 3,000 metal), 37% had no teammate's group fighting within 1,500 elmos; 40% had one, 18% two, 5% three or more.
- The front is a chain of player-armies next to each other. The winner of a lane fight is whoever gets a neighbour's army in on it first.
- Winners keep more army in the enemy half (27% against 14%).

## 5. Routes and raids

Deep trips, 1v1: 1,551 trips by army units from under 0.4 to over 0.75 of the way across, more than 2,500 elmos straight-line.

**Routes**
- Path length is a median 1.15x the straight line (p75 1.52). The largest sideways offset is a median 450 elmos.
- About a quarter of trips cross a tower's range, both on the actual route and on the straight line.
- Routes do not swing wide of towers or of the enemy army. The closest approach to enemy army is the same as on the straight line (381 against 384 elmos).
- **What matters is the destination.** Raids are sent to spots without towers. Units that entered tower range lived a median 29 s after arriving; those that stayed out lived 61 s.
- **8v8:** trips are straighter (1.03) and 62% cross a tower's range, because the front is full of towers; deep units live a median 23-34 s.

**What deep units kill first (1v1):** army 42%, mex 25%, energy 9%, con 6%, tower 6%, radar / util 4%, air 3%.
- **The defenders come first.** The raid has to beat or dodge the home group, so raid with enough to win that fight, or go where the home group is not.
- **Mexes over energy.** At this stage income is mexes (part 1), and a mex is cheap to kill.

**By unit speed (1v1)**

| | trips | median detour | lived after arriving | got a kill |
|---|---|---|---|---|
| fast ≥ 90 (Rover, Blitz, Flea) | 528 | 1.06 | 34 s | 34% |
| mid 60-90 (Grunt, Incisor, Stout) | 874 | 1.24 | 67 s | 40% |
| slow < 60 (Shiva, Leveler, subs) | 149 | 1.27 | 184 s | 57% |

- **Fast units** scout and snipe; they die quickly once deep.
- **Sturdy units** pushed deep stay and do damage.
- **Game winners' deep units** live longer (68 s against 38 s) but don't get more kills: they get out alive.

---

## What perfect play looks like (synthesis)

1. **Every army unit is on a MOVE target the player chose, re-chosen every few tenths of a second in contact.** FIGHT is for things nobody is watching.
2. **Spacing:**
   - stand at about 1.2x own range from the nearest enemy;
   - step in to about 0.7x to fire;
   - slide sideways about 250 elmos to hold the distance;
   - step back 500-600 elmos when the enemy closes in or a unit dies.
   - Long-range units take the fight closer to their maximum (0.85-0.9x); short-range units dive in (0.6x) and out again.
3. **Lines, not blobs:** drag a line facing the enemy, about as wide as the units' range, with about 1-2 unit widths between units. Every unit fires at once and splash hits few.
4. **Pick fights by local force, towers included:**
   - commit at 2x;
   - at 0.8-2x, fight only with an extra edge (range, tower, home ground, reinforcements arriving);
   - under 0.5x, leave at once.
   - Every fight is left from a distance of about 2.5x range, never run out of from inside it.
5. **Build the range edge into the composition.** In mixed matchups, the longer-ranged unit kills about 2.5x the metal.
6. **Split the army (1v1):** a main army (about half), 1-2 raid groups, and a standing home group of a third or more. From 10:00, keep two fights going at once a third of the time.
7. **Raid where the towers are not.**
   - A raider in tower range lives half as long.
   - Expect to fight the home group first; mexes are the eco target.
   - Send fast units to scout and snipe, and sturdy units to stay deep.
8. **Answer a raid before it arrives** (radar, scouts) with 1.5-2x its value. Small raids get 2x.
9. **In 8v8, fight next to a teammate.** Two thirds of engagements have another player's army in them.

## What this means for MetalBot (not yet tested)

- **1. Fight with MOVE, not FIGHT.**
  - **Evidence:** `click_army.lua` engages with CMD_FIGHT in about 15 places (escort, hold, push and raid paths: lines 1299-1371, 1510, 1649, 1896-1902, 2008, 2570). I have not audited each path; some already switch to MOVE when backing off (line 1307). Top players use MOVE for 96% of army orders.
  - **Implication:** A group in contact should get MOVE targets from a spacing controller every 0.3-1 s (`range_kite` is the start of this):
    - hold the nearest enemy at about 1.2x own range;
    - step in to 0.7x when it can fire safely;
    - slide sideways to keep the distance;
    - back off 500 elmos when the enemy closes in or the local ratio drops.
- **2. Local force with towers counted, and a 2x commit rule.**
  - **Implication:** Commit at 2x or more of (enemy army + towers in range). At 0.8-2x, hold only with an extra edge (range, own towers, defending). Disengage below 0.5x, to about 2.5x range.
  - **Measure it:** exchange per fight, and the share of the army kept in fights the bot loses.
- **3. Lines facing the enemy.** Formation width about the group's range, about 40 elmos per unit, re-dragged as the enemy moves.
- **4. Range in the composition.**
  - **Implication:** Stances should favour the unit that outranges what the enemy fields: Fido against Grunts and Pawns, Leveler against Incisors, Shiva or Bulldog against Reapers.
  - **Note:** The scouted enemy composition is already in `WG.MetalBot`.
- **5. Group structure (1v1).**
  - **Implication:** A standing home group of a third of the army, plus one or two raid groups, alongside the main army. CORE_v4's area_defence walls and raid groups already go this way. The numbers to check are the 47% / 35-40% split and having two fights going at once from 10:00.
- **6. Raid targets.**
  - **Implication:** Pick raid spots outside tower range, and size the raid to beat the home group there, not just the eco. Mexes before energy before cons.
- **7. Measuring this in bot games.** The same tools run on a bot replay:
  - `tools/orders.mjs` for the orders;
  - the Gex-style dump comes from the bot's own tracker. A bot game has no Gex dump unless uploaded, but `replay_logs.py` can give positions.
  - Compare the bot's contact moves (back / side / forward), the distance-to-range ratio when ordered, and the force ratio of the fights it takes with the tables above.

## Caveats

- **Positions are estimated between 30 s samples.** Median error 91 elmos at 60 s gaps, so less at 30 s, but fast units in sharp fights can be off by several hundred. "Nearest enemy" uses the same estimates.
- **No fog of war.** We don't know what the player could see. A move "away from the nearest enemy" may be a move away from a unit the player never saw.
- **Fights are chosen.** All fight tables show fights that happened. Players avoid fights they expect to lose, so the force-ratio table is the outcome of choosing, not the outcome of random fights.
- **Correlation, not causation.** That holds for the attention and kiting coefficients above all. Projectile dodging is game knowledge, not measured here.
- **Classification of a move as back / side / forward** is relative to one enemy unit and is noisy, especially in big fights.
- **Small samples, repeated players:** 41 1v1s with the same top players appearing again and again; 8v8 kill credit is the final blow.

## Data and tools

- **Replays:**
  - 8v8 from `api.bar-rts.com` + `storage.uk.cloud.ovh.net`;
  - the APM tournament files from `apm-images.s3.eu-west-2.amazonaws.com`, matched to Gex ids by file time (`data/s3_replays.txt`).
- **Orders:** `replay_study/tools/orders.mjs <replay.sdfz> <out.json>` (sdfz-demo-parser). Each order becomes frame, player, kind, command, params, flags, units:
  - C = COMMAND + the current SELECT;
  - A / P / M = AICOMMAND(S) with unit ids;
  - flag r = line drag.
- `replay_study/micro.py`: Gex game + orders, `where(uid, frame)`.
- `replay_study/unit_control.py extract`: one record per army order event (situation + what it does).
- `replay_study/fight_micro.py`: per fight, per side: force, towers, orders, losses, survival.
- `replay_study/paths.py`: deep trips (route, towers, enemy army, edge, kills, lifetime).
- `replay_study/groups.py`: 10 s snapshots of each player's groups, engaged groups, teammates.
