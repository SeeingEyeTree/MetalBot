# How the user plays Tigers (and the Mammoth plan), 2026-11-25

User: "You want a group of 10 tigers that is enough to kill a brute in 2 volleys and lose 2 and still have that capability. You don't want to get
too adventurous with them ... fight with a big group of t1 and fighting near the edge of their range ... moving parallel to the fighting and just
keep shooting and backing off only a little bit and stepping back forward. They have enough hp that if one gets to ~20 hp you can pull it back
and out of the group and heal it with rez bots and pull it back in."  Same control wanted for Mammoths (bot `candidates/CORE_v5_MAMMOTH`).

## Tools (new)
- `unit_micro_log.lua`: replay-playback widget, `[UM]` rows every 15 frames for Tigers / Mammoths / Bulls (hp, velocity, command, reload,
  nearest enemy + enemy / friendly value centres within 900, nearby Tigers, rez bots within 400), their orders, repairs, damage, deaths.
- `unit_micro_report.py <infolog> --unit correap --team N`: group size in contact, range used (at shots too), movement toward / away /
  sideways from the enemy centre, step-back / forward flips, pull-backs (hp < 30%), heals (hp +15% in 60 s), orders, trades.
- `python replay_logs.py <demo> --out <dir> --extra order_log.lua --extra unit_micro_log.lua` (one playback at a time: two clash on the port).
- Logs: `knowledge/sessions/tigers_2026-11-25/` (g_2042 = 3:42 pm game, g2 = 9:12 pm game, g_2142 = the short 4:42 pm one).

## The numbers (Tigers, range 410, hp 5300, speed 69)
| | 3:42 pm (user, t1) | 9:12 pm (user, t1) | 4:42 pm (user, 15 min) | 9:12 pm (bot, t0) |
|---|---|---|---|---|
| built / lost | 12 / 0 | 14 / 2 | 9 / 1 | 21 / 21 (game end) |
| killed (metal) | 21.3k | 24.3k | 3.2k | ~0 |
| in contact (share of life) | 67% | 75% | 31% | idle near its base |
| group in contact (median / p90) | 6 / 10 | 11 / 12 | 4 / 4 | - |
| range at shot (median / p75) | 0.78 / 0.90 | 0.73 / 0.89 | 0.55 / 0.81 | - |
| contact at 0.6-1.05 of range | 57% | 56% | 37% | - |
| sideways / toward / away / still | 59 / 23 / 11 / 7% | 67 / 15 / 10 / 9% | 60 / 15 / 20 / 5% | 99% still |
| step back <-> forward flips per contact-min | 6.9 | 8.8 | 4.7 | 0.2 |
| T1 value around them / own value (median) | 0.4 | 0.9 | 1.5 | - |
| our value / enemy value within 900 (median) | 2.0 | 3.0 | 3.6 | - |
| orders | MOVE only, ~80-110 per Tiger-min, to 4-12 Tigers at once | same | MOVE + some ATTACK/FIGHT | none |
| kills | 101 Incisors, 36 Brutes | 81 Incisors, 39 Brutes, 13 Pounders | | |

Pull-back seen (3:42 pm, 16:03): a Tiger at 29% leaves the group in 10 s (Tigers near 6 -> 0, nearest enemy 110 -> 895), 14 rez bots heal it to
93% by 17:28, back in the fight at 17:51.  Heals start at 31-62% hp (median ~0.5) with rez bots near, out of range.  The two Tigers lost in the
9:12 pm game were caught at 18-28% hp next to Incisors -- pulled too late.

**The bot's own Tigers did nothing** (9:12 pm game, opponent bot): 21 Tigers at (8000, 8850) by its base from 9:00 to the end, no command,
full hp.  Whatever bot that was (CORE_v5 has `HEAVY_PUSH.UNITS.correap`), heavy_push / click_army never took them.  First fix for any heavy-unit
control: they must be owned and sent to the fight at all.

## Rules to implement (a `heavy_line` behaviour / squad, Tigers and Mammoths)
1. **Squad**: one squad of N heavies (Tigers 10: two volleys kill a Brute with 2 down).  It does not go out alone: it attaches to the biggest T1
   group (click_army's raid / mass group) and fights where that group fights; it engages only with our value >= ~2x the enemy value within 900.
2. **Distance**: hold the nearest enemy at ~0.85 x range (band 0.7-1.0); inside 0.7 step back, beyond 1.0 step forward.  Steps are small
   (a fraction of a second of movement), re-issued ~2x per second.
3. **Move sideways**: the main motion is ALONG the front, perpendicular to the line to the enemy's value centre (60-67% of contact time),
   alternating direction, with the small back / forward steps on top (~7-9 flips a minute).  Never a straight charge.
4. **MOVE orders only**, the whole squad together (formation-style per-unit points), as the user did; the weapons fire by themselves.
5. **Hurt**: at <= 35% hp (the user said ~20%; the two losses were at 18-28%) the unit leaves the squad straight away from the enemy, to the
   nearest rez bots (rez_broker `repair` job asked for it), until ~90%, then rejoins.  The squad keeps fighting.
6. **Mammoths** (range 650, hp 15.6k, speed 23): the same rules at 0.85 x 650 ~ 550 -- far outside every T1 gun (Brute 350, Pounder 315) -- so
   the sideways motion matters less and the T1 screen in front matters more (they cannot step away from raiders); pull earlier (~45%:
   15.6k hp takes long to heal) and keep rez bots with the squad.

Existing pieces to build on: `behaviors/range_kite.lua` (per-unit kiting; best in the arena vs Brutes), `behaviors/group_kite.lua` (shared step
vector, has not beaten range_kite yet), `heavy_push.lua` (owns CORE_v5's Pounder / Tiger squads), rez_broker's `repair` job.  Test in the arena
first (`combat_arena.py run --set ctl --units correap --ctl-a ...` vs Brute / Incisor at equal value, with T1 alongside), then one real game.

## The first Mammoth game (10:06 pm, CORE_v5_MAMMOTH_HUMAN, user = team 1; playback reached 20:28 of 31:19)
First Mammoth 11:22 (eco_sim said ~11:30-13:50), 8 built, 5 lost, **43.2k metal killed for 11.0k lost** (112 Incisors, 39 Brutes, 19 rez bots,
16 nanos).  Squad 5 in contact (the cap of 6).  Fired at a median 0.52 of the 650 range (p75 0.72) -- much closer than the Tigers' 0.75-0.8;
49% sideways, 43% toward (they push, they cannot kite at speed 23), 4.3 flips a minute.  All 5 losses came at 19:07-19:46, 4 of them to
Dragons (corcrwh), each from ~28% hp with no heal: Mammoths have no answer to the sink's Dragons -- AA / a pull-back is needed at that stage.
The bot's Tigers (team 0, 14 built, all lost, 15.0k killed) again stood still 97.5% of their contact time, 0.1 orders a minute: a static defence.
