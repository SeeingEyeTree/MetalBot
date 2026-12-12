# How high-level BAR is actually played (replay study, 2026-12-12)

Measured from engine playback of real games, not from memory or forum lore. Every number below comes from
`replay_study/*.py` run on Gex dumps (see "Data and method" at the end); the raw working notes are in
`working_notes.md`. Read the caveats before leaning on a number: 41 1v1 games is a small sample and the same
top players appear in many of them.

**Datasets**
- **1v1, 41 tournament games (APM site):** BPL season 10 (Sept 2026), with TM_autopilot (66-67 OS), PRO_RevanXFL (63-65),
  PRO_rANDY, BM_akumar6, Chronopolize, TM_SlickLikeVik, Ubivator and FlyingDuck; plus the BPL season 9 qualifier
  (TM_Sashkorin 64, Raider, YUN, Emre ...). Maps: Cape Violet, Isidis Crack, Mithril Mountain, Feast of Hades,
  Red Comet, Aurelia, Prismatic Anomaly, Avalanche, Red Rock Desert, Cold Place, SailAway.
- **8v8, 20 public games:** average OS 46-52, no player under 30, 15-45 min long. Maps: All That Glitters (x5),
  Rosetta (x5), Bismuth Valley, Flats and Forests, Tartar Steppe, Hellas Basin, Hades Ponds, Koom Valley,
  Starwatcher, All That Simmers, Supreme Isthmus.

"prog" = position along the line between the two sides' start centres: 0 = own base, 1 = enemy base, 0.5 = the middle.

**Part 2, army control:** `unit_control.md` covers how units are moved and fought (MOVE vs FIGHT, spacing, kiting, when to leave a fight, groups, raid routes, teammates). It is built from the replays' own order streams.

**Map type matters.** These games are on normal maps, where metal sits on fixed spots. On a full-metal map like FMP (MetalBot's test map), a mex can go anywhere, so "metal comes from territory" (principles 1 and 2, MetalBot item 1) does not carry over as written. What does carry over is the general rule behind it: income is limited by the scarcest input.
- **Normal maps:** the scarce input is mex spots, which means territory and the army that holds it.
- **FMP:** it is build power, energy and the safety of what has been built, and the economy is a question of how fast it is built and kept.
The eco-against-army results (principles 3-5) do not depend on spots.

---

## The short version: ten principles

1. **Metal comes from territory.** In 1v1, income is 2.1-2.3 m/s per T1 mex held, and almost nothing else until about 15:00.
   - Converters: median 0 alive at 10:00 and 2-3 at 15:00. Reclaim is small. Energy is not a metal source early.
   - So income is the number of mexes you hold, and holding mexes is an army problem.
2. **The map runs out of mexes by about 10:00.** The median mex count is ~12 at 5:00, ~24 at 10:00, ~25 at 15:00 and ~24 at 20:00.
   - From there income grows only through mohos, converters and fusion. Median income is ~50 m/s at 10:00, ~70 at 15:00 and ~100 at 20:00.
   - That is orders of magnitude below the 8k m/s our bots reach in a vacuum. A real game is a fight over 25-45 spots.
3. **The early-game winner is the one with more standing economy, not the bigger army.**
   - Gex's eco value (standing mexes and energy): the winner leads in 27 of 39 games at 5:00 (behind in 6) and in 25 of 35 at 8:00 (behind in 4).
   - Army value is a coin flip: the winner leads in 19 and trails in 19 at 5:00; 13 and 15 at 10:00.
4. **Match the army, out-build the economy, then cash it in.** At 5:00-10:00 winners spend 14% more in total than losers (12.5k against 11.0k metal).
   - Their split is 29% eco and 36% army; losers put 24% into eco and 43% into army.
   - At 10:00-15:00 winners switch to 45% army.
   - Losers over-build army early and still trade worse: metal killed / metal lost at 2-6 min is 1.27 for winners and 0.79 for losers.
5. **Protect cons and eco: the losses are lopsided.** At 5:00-10:00 winners lose 920 metal of eco and 1 con (medians); losers lose 1,570 and 3.
   - A lost con costs its metal plus every mex it would have taken.
6. **Most fights are army against army over the middle.**
   - 55-60% of metal killed in every phase is army; mexes, cons and energy together are ~20%.
   - Both armies sit at a median 0.3-0.4 of the way across; fights happen at 0.3-0.6.
   - Fights in the middle are coin flips (47% won by the nearer side). The biggest 10% of fights decide games: the eventual winner wins 70% of them.
7. **Raids that get deep are one-sided, and the attacker wins them.**
   - Deep fights (inside one side's back fifth): the defender wins only 37% overall and 29% of the big ones; the median loss ratio is 18:1.
   - Defence is about not letting raiders in (scouting, radar, towers on the approaches), not out-fighting them once they arrive.
8. **Static defence pays at this level, and only next to mexes.**
   - Winners have more static defence at 8:00 (ahead 26, behind 8) and 10:00 (23 against 6).
   - Guards (T1 LLT, ~90 metal) return ~0.67x their cost in kills, and 47% of them survive the game. Fights where towers get kills are won by the tower side 56% of the time.
   - They go up at 2-6 min, at 0.1-0.4 of the way across, a median 150-260 elmos from the nearest own mex. They guard contested mexes, not the base.
9. **The commander stays home.**
   - Its median position is 0.03-0.07 all game. Only in a quarter of the 4-10 min samples is it past 0.2-0.33 (expanding or helping a fight). After 14:00 it is basically home.
   - Real commander kills are rare: a commander walked into enemy Guards at 3-6 min, or got caught in a mid-map fight. Most games end by resign: the loser's commander dies at home with no attacker.
10. **In 8v8 the seats have different jobs.**
    - **T2 feeder.** A back-row player rushes a T2 lab at 3-5 min and gives T2 cons to 5-8 teammates between 6 and 13 min.
    - **Air player.** A back seat opens an air lab at 0:40-1:00 in about half the games.
    - **Front players.** They open a bot lab about 80% of the time and spend 30-35% on army and 6-8% on defence.
    - **What wins.** Team net trade at 15:00 picks the winner in 16 of 18 games, team income in 13 of 18.

---

## 1. The opening (first 3 minutes, 1v1)

The sequence is close to universal (82 player-openings; M = mex, E = wind/solar, F = factory, C = con, a = army unit):

    MMM EEE(E) F  E C EE C EE C ...   factory at 0:36-1:05 (median ~0:50), first con at ~1:10

- **Commander.** It builds 2-3 mexes, then 3-5 wind or solar, then the factory, then more energy. It does not go out to fight.
  - Why mexes first: the 1,000 starting metal and the commander's build power are the only economy there is; metal is what's short.
  - Why the factory waits until ~0:50: it needs the energy first.
- **Factory choice.** Vehicle plant (corvp) on most land maps, bot lab (corlab/armlab) on some (Isidis, Mithril, Avalanche, Cold Place), shipyard on water maps (Cape Violet, SailAway, Tabula). Cortex in almost every 1v1 at this level.
- **The factory's first units.** Vehicle openers make 1-3 Rascals (corfav, 26 metal), then cons; bot openers make Ticks or Grunts.
  - Rascals scout, kill the enemy's scouts and pick off lone cons and mexes. corfav>corfav and corfav>cormex are the top kill pairs before 5:00.
  - Then the main T1 unit comes in bulk: Incisor (corgator) for vehicles, Grunt (corak) for bots.
- **Totals at 3:00 (medians):** 7 mexes, 10 energy buildings, 3-4 cons, ~9 army units, 1 radar, 0 defences, 1 factory.
- **Energy.** Wind on almost every map here (corwin 3,049 started before 15:00, against 564 solars); tidal on water.
  Advanced solar appears at 8-12 min.
- **Income:** ~6 m/s at 1:00, ~10 at 3:00, ~24 at 5:00.

The two best players' openers (Feast of Hades) differ by a few seconds: both went 3 mexes, then wind, then a vehicle plant at
0:54-0:56, a con at 1:13-1:16, Rascals from 1:30. **The opening is solved; the game is decided after it.**

## 2. Expansion and holding mexes (3-10 min)

- **How far out.** Mexes go further out over time: median prog 0.08 at 2-4 min, 0.20 at 4-6 and 0.28 from 6 min on. The 90th percentile reaches 0.44-0.58 (the middle).
- **Churn.** After 10:00 players still start 100-250 mexes per 2 minutes while the count stays at ~25. Middle mexes die and get rebuilt all game.
  - The fight for the middle mexes never stops. Rebuilding fast (cons near the front, cheap mexes) is part of holding them.
- **Exploiters (corexp).** Cortex's armed mex. Players build 5-9 per 2 minutes on contested spots: a mex that shoots back.
- **Guard towers.** They go up next to contested mexes and the approaches to them, not in the base (see principle 8).
- **Cons.** ~5-6 by 5:00 and ~10-14 by 10:00. Winners lose a median 1 con at 5-10 min; losers lose 3.
- **Build power.** Players carry 45-60 build power per m/s of income: roughly 1.5-2x what they can spend. They use 60-70% of it, so build power is never what limits them.
- **Banking.** The metal bank stays at 200-450 all game; top players do not float metal. The energy bank grows to 5-10k by 15:00 (buffer and converter feed).

## 3. The army and how fights go

- **The T1 core in the Cortex mirror:**
  - **Incisor** (corgator, light tank, 120 metal): the workhorse, the top killer at 5-15 min.
  - **Pounder** (corlevlr, anti-swarm riot tank): built against Incisor and Grunt swarms from ~8 min.
  - **Wolverine** (corwolv): light artillery.
  - **Brute** (corraid): medium tank, from ~12 min.
  - Thug / Grunt in bot openings.
  - At 15-25 min the main killers are still mostly T1 (Brute, Pounder, Thug), with the T2 Tiger (correap, 690 metal) taking over.
- **Air from 8-10 min (air lab median ~8-9 min in 1v1).**
  - **Fighters:** Valiant (corveng, 73 metal) and Nighthawk (corvamp), 10-35 per 2 minutes per player in long games. Air control is a constant spend: fighters are ~6-7% of all metal spent (whole-game split: army 39%, energy 13%, mex 11%, factories 8%, fighters 6%, nanos 5%, ground defence 5%, cons 5%, bombers/gunships/drones 3%).
  - **Shuriken** (corbw): EMP drones that paralyse; they kill nothing themselves.
  - **Bombers** (Shadow, then Hurricane at T2) and **Wasp** gunships hit eco: energy 25%, factories 12%, nanos 11%, mexes 9% of what non-fighter air kills.
    - In the 40-minute RevanXFL game, 16 Shadows and 30 Brutes at 14-16 min killed autopilot's T2 plant in his base.
- **What decides a fight.** Fights cluster into trades around 0.3-0.6 of the way across. The side nearer its own half is not favoured (47%).
  - What you have and when matters more than where. The eventual game winner wins 52% of the fights at 5-15 min but 70% of the biggest 10%: the game turns on a few big fights.
- **Unit value (metal killed / metal spent, 41 games; final-blow credit, so rough):**
  - Incisor 0.80, Pounder 0.78, Tiger 0.88, Thug 0.99, Guard (LLT) 0.67, Brute 0.61, Valiant 0.61, Grunt 0.51.
  - Static defence 0.51 overall; dedicated AA 0.77; armed units overall 0.68.
- **Rez bots** (Graverobber, cornecro): median 1 per player by 20:00 (max 37); some players reclaim the battlefield with them.

## 4. Going T2 in 1v1

- **Timing.** The T2 plant comes at 8-15 min (median ~12) or never.
  - Many top 1v1s end at T1: in 24 of 41 games neither player started a T2 lab.
  - It comes when the map's mexes are taken (~25 held) and income has stalled at ~60-80 m/s: T2 is how you grow once expansion is done.
- **Order.** First a T2 con, then mohos (T2 mexes) on the safest mexes, fusion at 14-20 min, advanced solar and converters.
- **Danger.** The T2 plant and its first fusion are bomber targets. Players add AA and fighter cover around them; walls (Dragon's Teeth) at the T2 site.
- **What T2 buys.** Mohos and converters lift income from ~120 to ~300-400 m/s by 25-30 min.
  - In the 40-minute game RevanXFL got there first because he held the map (army at 0.63) while adding 15 mohos and 12 makers: 194 m/s against 134 at 20:00.

## 5. Team games (8v8, 20 games, average OS 46-52)

- **Seats (sorted back to front by start position).**
  - **Back corner (seat 0).** Bot lab, earliest T2 (median 8.6 min, often 3.5-5 min). Usually the **T2 feeder**: it hands T2 cons
    (armack / corack / coracv) to teammates from ~6 min. One feeder gave 6-8 cons to 6-7 different teammates.
  - **Seat 1 (back).** The **air player** in half the games: air lab at 0:40-1:00, 2-8% ground army, 9-22% air.
  - **Front seats (3-7).** Bot lab about 80% of the time (vehicles are the 1v1 choice), 30-35% army, 6-8% static defence (more than in 1v1), T2 at 11-13 min.
  - **Everyone.** ~30% eco, ~30% build power. Income per player ~20 m/s at 5:00, ~33 at 10:00, ~50-60 at 15:00, ~70-110 at 20:00.
- **Sharing.** Metal sharing is small (median ~0-200 metal sent per player by 20:00). Energy flows a lot (overflow share).
  - The big transfers are T2 cons (deliberate) and a leaving player's whole base (winds, mexes, nanos given at ~12-24 min).
- **What predicts the winning team:**
  - **At 5:00, nothing** (army 8/9, income 9/9). Static defence is ahead 13, behind 6.
  - **At 10:00:** net trade 14/6, army 13/6, income 10/5.
  - **At 15:00:** net trade 16/2, income 13/3, army 12/2.
  - Unlike 1v1, army value predicts in 8v8. Lanes are crowded, so whoever wins the front fights takes the map.

## 6. Game ends

- **1v1 games end when the commander dies** (deathmode com). Most of those deaths are a resign at home.
  - A real early kill comes from a commander that walked into the enemy's Guard line or got caught in the middle (akumar6 at 3:04 by an LLT, LordVedor at 5:23, RevanXFL at 6:51 to Incisors).
- **Length.** 6-50 min, typically 15-35.

---

## What this means for MetalBot (ranked by expected effect; not yet tested)

- **1. Map control is the economy (normal maps only; on FMP read it as "build power and the safety of what is built").**
  - **Evidence:** In real games income = 2.2 x mexes held, the mid mexes are contested all game, and the winner is the one with more standing eco at 5-8 min while matching the army.
  - **Implication:** A bot that builds a huge home eco (converters, grids) is optimising the part that matters least before 15:00. What matters is taking and holding mexes out to the middle: cons that expand fast, Guards and armed mexes on contested spots, fast rebuilding of lost mexes.
  - **Suggested measurement:** Mexes held at 5/8/10 min, and mexes beyond prog 0.3.
- **2. Don't lose cons.**
  - **Evidence:** Losers lose 3x the cons at 5-10 min.
  - **Implication:** Con safety (retreat on enemy sight, never expand alone into the dark, radar first) is worth more than raw con count.
- **3. Army just big enough, never bigger.**
  - **Evidence:** Losers spend 43% on army at 5-10 min against 36% for winners, and still trade worse.
  - **Implication:** The army share should follow the enemy army (scouted), not a fixed ramp. Spend the rest on eco until ~10 min, then convert.
- **4. Raids that get in win.**
  - **Evidence:** Defenders lose deep fights 63-71% of the time.
  - **Implication:** Early warning (radar ring, scouts on the approaches) and towers in front of the eco beat a home army.
- **5. Towers next to contested mexes.**
  - **Evidence:** Top players build 1-4 Guards per 2 minutes from 2:30, beside forward mexes.
  - **Implication:** CORE builds defence at home or not at all.
- **6. Fighters are a standing cost from ~8 min, and bombers target energy, factories and nanos.**
  - **Implication:** Cover the T2 plant, fusions and nano blocks with AA and fighters before they go up.
- **7. T2 when the map is full.**
  - **Evidence:** Players go T2 at ~25 mexes held and income flat around 60-80 m/s, about 10-14 min in 1v1. In 8v8 one back player goes at 4-5 min and feeds T2 cons.
- **8. Commander.**
  - **Implication:** It builds the opening and stays home after ~10:00. Never walk it into towers.

Caveats: small samples, same players repeating, coarse 30-second unit positions, final-blow kill credit, and a straight-line
"prog" axis on maps whose lanes are not straight. Effects of about 10% are within noise; the large effects above
(eco-value predictor, con losses, deep-raid ratio, seat roles) are clear in the data.

---

## Data and method

- **Source:** Gex (`gex.honu.pw`) runs every replay headless and stores the engine's events: units created (type, position,
  frame), killed (killer type, both positions), factory output, positions of mobile units every 900 frames, and team stats plus
  extra stats (army / eco / defence value, build power available / used, banked metal) every 450 frames.
  - The API is `/api/game-event/<id>?include...=true` (see `replay_study/fetch_gex.py`) and `/api/match/search`
    (filters `gamemode=3` (large team), `minimumAverageOS`, `playerCountMinimum`, ...).
  - Tournament games come from `apm.bar/tournament/<slug>/replays` (`replay_study/collect_apm.py`); its replay ids are the same as
    BAR's and Gex's.
- **Known data bugs:** Gex's `teamStats.metalUsed` holds the frame number (don't use it). Some 8v8s are not simulated
  (`processing.replaySimulated` is null, so the events are empty); pick ones with it set.
- **Tools** (all in `replay_study/`):

| Tool | What it does |
|---|---|
| `gex_game.py` | Loader and categories |
| `report_game.py` | Eco curve, build order, spend split, trades for one game |
| `narrative.py` | Minute-by-minute story of one game |
| `survey.py` | Per-team key facts for many games |
| `unit_value.py` | Metal killed per metal spent, by unit |
| `fights.py` | Clusters kills into fights and tests what wins them |

- **Raw replays:** `.sdfz` files are at `https://storage.uk.cloud.ovh.net/v1/AUTH_10286efc0d334efd917d476d7183232e/BAR/demos/<fileName>`.
  The demo parser (`sdfz-demo-parser`) gives each player's commands with build orders already named (the game's UNITDEFS Lua message).
  This study used Gex's simulated data instead.
