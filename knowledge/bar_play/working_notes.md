# Working notes (raw, while analysing; the clean write-up is bar_play/README.md)

Data: Gex (gex.honu.pw) game-event dumps = engine playback of real replays. 41 1v1 games from APM tournaments
(BPLS10 Sept 2026 -- TM_autopilot 67 OS, PRO_RevanXFL 65, rANDY 57, akumar6 57, ...; BPLS9 qualifier June 2026 --
TM_Sashkorin 64, Raider 55, YUN 54 ...). Tools: replay_study/*.py.

## 1v1 facts (41 games, OS 50-67)
- Income: ~10 m/s at 3:00, ~24 at 5:00, ~50 at 10:00, ~70 at 15:00, ~100 at 20:00 (medians). Max seen ~300-400 at 25-30 min.
- Income = 2.1-2.3 m/s x mex held. Mex held: ~12 at 5:00, ~24 at 10:00, ~25 at 15:00 (flat: map spots run out).
  Converters ~0 before 15:00. After that growth = moho + converters + fusions.
- Energy income ~270 at 5:00, ~730 at 10:00, ~1500 at 15:00, ~2300 at 20:00.
- Army value at 10:00 2-8k.  T2 lab 8-15 min, or never (many games end at T1).
- Winner predictors (winner ahead / behind): eco value (standing mex+energy) 27/6 at 5:00, 25/4 at 8:00;
  army value is a coin flip (19/19 at 5:00, 13/15 at 10:00); static defence 26/8 at 8:00; net trade 27/12 at 8:00.
- Early trade ratio (metal killed / lost, 2-6 min): winners median 1.27, losers 0.79. Army median position ~0.3 of
  the way to the enemy for both; fights at 0.3-0.6.
- Most games end with the loser's commander dying at home with no attacker = resign/self-d. Real com kills: early
  forward commander (dies at enemy LLTs at 3-6 min) or caught in the mid fight.
- Commander position: median 0.03-0.07 all game; q3 0.2-0.33 at 4-10 min (forward to expand / fight), home later.
