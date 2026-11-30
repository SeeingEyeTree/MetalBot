# Package D (2026-11-29): con pacing vs the army baseline, and the vehicle-lab opener

Branch `needs-opener` (MetalBot + bar_framework). Plan: `knowledge/plans/needs_cleanup_2026-11-29.md` section D.
All numbers are eco_sim, CORE_NEEDS, `--no-vacuum`, 6 seeds, 10 min, medians. The baseline `p0_base_10` was re-run here as `d_base_10` (same numbers).

## 1. Cons back to back vs the army baseline
`army_baseline.py` on the P0 base: the 4-6 min window is SHORT, **18 m/s vs 40** (0.45). Every other window to 10:00 passes (8:00 0.95, 10:00 1.50).

**Why (s1 log):**
- The first line vehicle lab is queued at 4:20 with the bank short and finishes at **4:54** (plan: done by 4:15). The starter lab makes a con
  every ~5 s until ~5:15, so the bank sits at ~30.
- The lab then has only its own 2 nanos behind it (~500 BP, about 30 m/s of Incisors). VP2 comes at 5:24.
- The baseline game spent 4.8k on army in 4:00-6:00. The bot spends 2.1k (12-16 Incisors, 8-16 Rascals, 1 Raider). Reaching 4.3k
  (90%) needs the lab up by ~4:00 AND more build power on it. A con gap alone does neither.

| variant (all opt-in) | army 6:00 | army 8:00 | spent 6:00 | spent 8:00 | spent 10:00 |
|---|---|---|---|---|---|
| base (cons back to back) | 0.45 SHORT | 0.95 | 21.9k | 56.4k | 124.4k |
| `GOV_ROWS` (no row con while the governor pauses eco) | 0.60 SHORT | 0.98 | 22.0k | 54.8k | 111.7k |
| `CON_HOLD_VP` (VP1 + VP2, ≤60 s each) | 0.89 SHORT | 0.81 SHORT | 21.1k | 48.7k | 100.5k |
| `CON_GAP_SPAN` #6-#12 12 s | 0.77 SHORT | 0.75 SHORT | 21.0k | 50.6k | 109.5k |
| `CON_GAP_SPAN` #12-#30 10 s | 0.92 | 0.91 | 21.0k | 48.7k | 94.4k |
| LT `VP_NANO_ASSIST` until 6:00 | 0.89 SHORT | 1.03 | 21.6k | 53.4k | 112.8k |
| `VP_NANO_ASSIST` until 6:00 + `GOV_ROWS` | **0.97** | 0.95 | 21.8k | 51.9k | 107.7k |
| `VP_NANO_ASSIST` until 6:00 + `CON_HOLD_VP` 20 s | 1.04 | 0.91 | 20.5k | 48.3k | 100.1k |

The cheapest variant that clears 6:00 (VP assist to 6:00 + `GOV_ROWS`) still spends **-13% by 10:00**; con gaps alone cost -12 to -24%.
The army money comes out of the compounding eco, and the "done" rule (metal spent at 10:00 no worse than P0) rules all of them out.
**CORE_NEEDS is unchanged** (cons back to back). The options stay in the framework, off by default.

What would clear it without the eco cost is more build power on the first vehicle lab sooner, without starving the line. That is
package A's work (the spine's con first and the chained nanos; `spine-con-first` above `scout-first`).

## 2. Vehicle-lab opener trial (`STARTER_BP = "line_com_vp"`, `EARLY_SCOUTS = { after = 4, unit = "corfav", n = 2 }`, `EARLY_GRUNT = "corgator"`)
| | spent 4:00 | 6:00 | 8:00 | 10:00 | army 6:00 | army 8:00 |
|---|---|---|---|---|---|---|
| bot-lab opener (base) | 6.4k | 21.9k | 56.4k | 124.4k | 0.45 | 0.95 |
| vehicle-lab opener | 6.2k (-3%) | 20.5k (-6%) | 52.9k | 118.8k | 0.35 | **0.80 SHORT** |

Spend at 4 and 6 min is within the 10% rule, but **an army window is lost (8:00)** and 6:00 gets worse. **Verdict: keep the bot lab; the
option stays off.** No real game was run (the rule said one only if kept).
- corcv costs 145 m against corck's 120, so con #4 comes out at 2:41 instead of 2:06.
- The radar ring finds no corck lab until the spine builds one (7:07 vs ~5:00).
- The starter VP itself makes no army: it is held for the macro's cons all game (cons on repeat).
- Not tried: handing the starter VP to the spine (`SPINE.AdoptLab`, `VP2 = false`). The lab broker would have to treat one lab as both
  "held for cons" and an army lab (lab_rules `lab.held` skips army wants). That is lab_rules work (packages A/C), and interleaving army
  would slow the cons on repeat.

## Framework options added (all off; `order_check` IDENTICAL for the 7 bots)
- macro_runtime `CON_HOLD_VP` / `CON_HOLD_VP_FROM` / `CON_HOLD_VP_MAX`: no con from #FROM while a line vehicle lab is under way (VP1: its
  nanos queued or frame up; VP2: from its earliest start, while it waits for the bank), at most MAX frames each. `[LN] con #n held` row.
- macro_runtime `CON_GAP_SPAN = { from, to, s }`: a per-con gap settable from config / `--set` (CON_GAP's metatable form cannot be).
- macro_runtime `EARLY_SCOUTS = { after, unit, n }`: n scouts ahead in the starter lab once con #after is out. `[LN] early scouts` row.
- blueprint `blueprints/general/line_com_vp.lua`: line_com with corvp in place of corlab.
