---
name: track-fix
description: End-of-session capture for MetalBot. After a session found and fixed a real problem, name its root cause, check whether existing tracking (tracker, find_weakness, phi, ledgers, eco_sim compare) flags it, add the smallest measure that separates before from after if not, and log it in knowledge/tracking_log.md.
---

# /track-fix: capture a fix in tracking

Use at the end of a session that found and fixed a real problem (not for tweaks). The user's rule (2026-11-21): "you found a problem, fix it
and update tracking". Read `knowledge/tracking_log.md` first: its header is the procedure and its entries are examples.

1. **Root cause.** One or two sentences on what in the ORIGINAL bot caused the problem (the mechanism, not the symptom). Point to the
   code / config.
2. **Does something already catch it?** Run the existing tools on a before run and an after run (eco_sim runs and / or a real game result /
   rebuilt replay logs):
   - `python eco_sim.py compare <before> <after>` (`payback_s`, `bp_eco`, `bpt_*`, `bp_idle%`, `spent_*` ...)
   - `python find_weakness.py result.json` and `python match_summary.py result.json`
   - `python ledger_report.py <team log>` (SPEND / FIGHT / SCOUT / GAPS)
   - `python bot_score.py result.json` (phi)
   If one of them separates before from after, say which, and note in the log that it was there but not acted on.
3. **If nothing catches it:** add the smallest measure that does, in the tool where it belongs:
   - sim-only effects: `eco_sim.py`;
   - real-game effects: `ledger_report.py`, `find_weakness.py` (a detector), or a new tracker field.
   Check that it separates before from after on real runs (several seeds or games; give the ranges). A measure that does not separate
   is not added.
4. **Log it:** a numbered entry in `knowledge/tracking_log.md`: problem, root cause, why nothing flagged it, the fix, the measure and
   where it lives, thresholds, before -> after numbers, and the runs checked.
5. Tell the user in 3-5 lines: the root cause, the measure, before -> after.

Keep it small: no new unit tests (house rule), no phi weight changes (those need their own validation, `knowledge/scoring.md`).
