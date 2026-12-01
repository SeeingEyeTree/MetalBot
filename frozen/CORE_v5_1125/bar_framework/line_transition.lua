-- bar_framework/line_transition.lua  (economy line; used by LINE_CLICK_v16)
-- The line's transition: an air lab, two nanos beside it, then air cons running mex grids.
--
--   1. WAIT.  The line builds as usual; no slot is reserved.  Each tick the closest 6 open slots (3x2) to an outer
--      lane's con (lane 4, else 3) are the candidate site.
--   2. TRIGGER.  The air lab goes down when it can be built flat out, not limited by metal:
--          T = lab buildTime / (build power that can reach it)         seconds
--          metal bank + metal income * T  >=  lab metal cost
--      (BP = that con + every nano in range of the spot.)  A latest-frame fallback forces it.
--   3. LAB.  The site's 6 slots are taken (the line stops using them) and the lab is a line_crew job on that con.
--   4. NANOS.  Two nanos on open slots beside the lab, then idle nanos in reach guard the lab while it owes air cons.
--   5. GRIDS.  Air cons run mex_grid_alab blueprints.  The first grid sits GAP elmos (48 = 3 cells) beyond the
--      line's outer edge, centred on the lab; the rest follow the normal adjacency expansion, minus any cell
--      that would overlap the line.  From here it is TILE_BOT's grid system: spend-pressure hand-off, the T2 air
--      lab capstone, and T2 retrofits of finished grids (not ported: wind consolidation, the spine, the silo capstone).
--
-- Log lines: "[LT] ...".
--
-- Layout (2026-10-16): this file is the sequencer -- LT.New / Update / the entry points, the air lab and vehicle lab, and the spine
-- host.  Every job is a module in line_transition/ (see its header for the options it reads): con_orders (ordering cons, CON_HOLD,
-- reserve), grid_core, grid_interrupts, grid_helpers, grid_retrofit, grid_recovery, energy, nano_crew, silo, line_recovery,
-- second_lab, spine_cons.  A module is `Install(X)`: its functions take the state table T and are exported on X for the others;
-- its con_broker job (X.jobs.<name>) carries a `section`.  To add a job: a new module (copy a small one such as silo.lua), add it to the
-- install list and its job name to JOB_ORDER below.  Tests: tests/test_line_transition_modules.lua (a module on its own, via LT._X),
-- tests/check_lua_unbound.py (a name used without being bound), order_check.py (the whole game's order stream is unchanged).

local LT = {}
local CH = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/wg_channels.lua")   -- typed WG access (bar_framework/wg_channels.lua)
local CB = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/con_broker.lua")   -- every air con's owner: jobs ask it for cons (see the header there)
local BC = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/bot_config.lua")   -- Apply(): merge overrides + one [CFG] log row
local ROLES = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")   -- unit roles per faction (C4)
local BT = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/build_tree.lua")   -- the build tree (C1): who can build what
local LEDGER = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/eco_ledger.lua")   -- spend / energy / unit-cap questions (C3)
local UQ = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_query.lua")   -- the per-frame unit snapshot (C5)
local RegisterJobs                                                       -- defined below the jobs it registers

LT.NIL_OPTIONS = { "NC_ESTOR", "NC_LINE_CONSOLIDATE", "GRID_FOCUS", "AIR_LAB_INCOME", "NANO_CREW_PAUSE_SHARE", "SHARE_GOV_ALPHA_FLOOR", "SHARE_GOV_ALPHA_CAP", "SHARE_GOV_MIN_ALPHA", "NANO_FIRST", "ANTINUKE_GRIDS", "BANK_LOW", "CAPSTONE_MAX", "CAP_SLACK_FRAC", "CONSOLIDATE_MAX", "CON_HOLD", "EARLY_CAPSTONES", "EARLY_CAPSTONE_NANOS", "FAST_OPEN_CAP", "HELP_ANY", "HELP_MAX", "HELP_NANOS", "NANO_CREW_NANOS", "PLANNER_CFG", "PLANNER_NEW_CELLS", "PLANNER_ONLY", "RECLAIM_BUDGET_FRAC", "RECLAIM_EVERY", "RETROFIT_FLOAT_BATCH", "RETROFIT_FLOAT_FRAC", "SPEND_SLOW", "STACK_HALF", "TIGHT_FLOAT_FRAC", "TIGHT_FLOAT_FRAMES", "TIGHT_FLOAT_START", "WIND_LATTICE", "EP_RATIO", "EP_BANK_SECONDS", "NC_BUILD_AFTER_NANOS", "NC_WIND_UNTIL_FUSION", "NC_T2_LAB_TARGET_S", "LANE_AIR_LAB_LABS", "VP_ASSIST_PRIO" }   -- options whose default is nil on purpose (bot_config.lua does not warn about them)
LT.CFG = {
    GAP            = 48,          -- elmos between the line's outer edge and the first grid
    NANO_FIRST     = nil,         -- n: every grid's first jobs are n nanos, chained (a nano a finished nano reaches first); nil = the blueprint's order
    GRID_FOCUS     = nil,         -- n: grid focus (user 2026-10-28) -- no new grid opens while the newest has fewer than n nanos, and every idle air con guards the con that started it (grid_helpers.lua)
    GRID_FOCUS_GATE = true,       -- ... false: only the helpers focus (new grids still open as before)
    GRID_FOCUS_MAX = 2700,        -- ... a grid holds the focus at most this many frames (a grid that cannot place its nanos must not freeze the expansion)
    GRID_REACH     = false,       -- a new grid cell opens only if a finished nano reaches one of its nano spots (after the first grid)
    GRID_REACH_WAIT = 3600,       -- ... after this many frames of waiting for one it opens the best cell anyway (GRID_REACH_FALLBACK_OK: wait for ever)
    GRID_REACH_FALLBACK_OK = false,
    GRID_BRIDGE    = false,       -- with NANO_FIRST: a new grid none of whose nano spots a finished nano reaches first gets a bridge nano from the next grid built by its con
    GRID_BRIDGE_RANGE = 700,      -- ... the bridge spot must be within this of the grid's nano spots
    GOV_AIR_LAB    = false,       -- with SHARE_GOV: the air lab waits while the governor holds the eco pipeline paused (army starved), at most GOV_AIR_LAB_MAX frames
    GOV_AIR_LAB_MAX = 3600,
    SPINE_EARLY    = false,       -- true: start the spine as soon as the vehicle lab has its site (needed when the air lab is late, CORE_ROWS)
    AIR_LAB        = true,        -- false: no air lab (and so no mex grids / air cons); the line, the vehicle lab and the spine only (CORE_LONGLINE)
    LATEST_FRAME   = 6 * 60 * 30, -- build the lab by now whatever the bank says
    EARLIEST_FRAME = 10 * 30,     -- the bank test is the real gate; this only waits for the outer con to exist
    CLAIM_WHEN_OPEN = 14,         -- hold the site once the lane has this few open slots (6 lab + 2 nano + spare)
    LOG_EVERY      = 450,
    LAB_WATCHDOG   = 1800,        -- frames after the air lab job began before a standing lab finishes it (the job callback can be lost)
    GRIDS_OPENING  = 3,           -- grids "opening" at once; all there is while the line is unfinished
    GRIDS_OPENING_MAX = 8,        -- ceiling for the bank / fast triggers once the line is built (a 6:00 log had 13 open)
    GRID_BANK      = 500,
    GRID_BANK_GAP  = 15 * 30,
    GRID_FAST_INCOME = 90,        -- metal income (M/s, smoothed) at which an idle air con opens a grid at once, bank or not:
                                  -- once units soak up the income the bank sits near 0 and the bank triggers never fire
                                  -- (20:02 match: 750-890 M/s at 14-16 min, bank ~200, one grid opening, 8-10 cells waiting)
    GRID_BANK_FAST = 3000,        -- ...or the bank at which it does so (no 15 s gap)...
    GRID_FAST_ENERGY = 0.05,      -- ...provided the energy bank is at least this share of storage
    GRID_HANDOFF   = 0.30,
    AIR_CON_CAP = false,          -- { n, from, per_income, max }: T1 air cons alive + ordered stay under n (+1 per per_income m/s over from), con_orders AirConCapFull
    AIR_CON_RESERVE = 2,          -- T1 air cons kept ready beyond what the jobs want (con_broker reserve; the labs make up the shortfall)
    HELPER_CAP      = nil,        -- most air cons that may sit on the two helper jobs (grid helpers + fusion helpers) at once; nil = every open slot
                                  -- (3 per grid: 40-120 helpers by 15 min, and the labs kept ordering cons to fill them).  Free cons beyond it stay in
                                  -- the pool (the reserve), so production stops once helpers + jobs + reserve are covered.
    T2_CON_RESERVE  = 0,          -- same for T2 cons (0: they are made when an energy / retrofit job has none)
    T2_CONS_PER_GRID = false,     -- number: keep this many T2 cons per retrofit-eligible grid (extra builders on the retrofits; demand alone stalled at ~36 T2 cons while metal floated)
    T2_TOPUP_METAL_FRAC = 0.10,   -- ...ordered only while the metal bank holds at least this share of its storage
    RETROFIT_HOLD_FRAC = false,   -- number: while the metal bank holds this share of storage, retrofits may take the T2 cons the hold keeps for fusions / consolidation
    -- NO_IDLE (user, 2026-10-14, replay review): an air con must never stand doing nothing.
    IDLE_CON_SWEEP = false,       -- true: every IDLE_CON_FRAMES a con that is not building or moving gets an unfinished structure to assist; and while more than
    IDLE_CON_FRAMES = 240,        --   IDLE_CON_MAX cons have nothing to assist, no new air cons are ordered
    IDLE_CON_MAX = 3,
    CREW_CHAIN = false,           -- true: the nano crew builds the nanos finished nanos can reach (so they get assisted), grid after grid
    LAB_NANOS_FIRST_GRID = false, -- true: until the first grid's nanos stand, the air lab's nanos help that grid instead of guarding the lab
    -- RETROFIT_MIN_NANOS (user, 2026-10-14): a grid is retrofit-eligible when this many of its nanos stand -- nothing else (not the 70% / mexes-up /
    --   nano-threshold triggers).  RETROFIT_BANK_GATE: new retrofits start while the bot is banking (bank >= this share of storage, or income above
    --   pull); while all income is spent only RETROFIT_MIN_RUNNING keep going -- and a running retrofit is never paused (set RETROFIT_STALL_FRAC 0).
    RETROFIT_MIN_NANOS = false,
    RETROFIT_BANK_GATE = false,
    RETROFIT_MIN_RUNNING = 4,
    T2_TOPUP_AHEAD = false,       -- number (3): grids with this many nanos standing count for the top-up before they are eligible
    T2_LAB_DEPTH = 3,             -- retrofit T2 cons: at most this many queued per advanced air lab (orders go to the least loaded lab)
    UPGRADE_CONS_PER_LAB = 2,     -- T2 cons each finished advanced air lab orders at once, when T2_CONS_UP_FRONT (else they are built only on demand)
    T2_CONS_UP_FRONT = false,     -- true: the pre-2026-10-14 rule (a finished advanced air lab orders UPGRADE_CONS_PER_LAB T2 cons straight away)
    RETROFIT_STALL_FRAC  = 0.15,  -- retrofit builders stop below this share of metal storage...
    RETROFIT_RESUME_FRAC = 0.30,  -- ...and resume above this
    SPEND_FAST = 0.15, SPEND_SLOW = 0.60,   -- grid hand-off progress: under-spending / short of metal
    BANK_HIGH = 0.25, BANK_LOW = 0.08,
    -- Unit-cap relief (TILE_BOT's values).  "Tight" = headroom under 1000 units, but never more than 20% of the cap.
    CONSOLIDATE_SLACK = 1000, CAP_SLACK_FRAC = 0.20, WIND_LATTICE = 48,
    CONSOLIDATE_SCAN = 300, CONSOLIDATE_MAX = 60,
    RECLAIM_TRIGGER_FRAC = 0.20, RECLAIM_BUDGET_FRAC = 0.02, RECLAIM_EVERY = 90,
    -- ENERGY PUSH (2026-10-08): from ~16:00 of a mirror game metal sat at
    -- its 30k cap and was wasted (pull 380 of 635 M/s) while energy ran at 93% of income -- army units cost ~15 E per
    -- metal, so energy, not metal, capped spending.  When metal floats and energy is the binding resource, free T2 cons
    -- turn 2x2 blocks of winds into fusions (the consolidation job, before the unit cap), up to EP_INFLIGHT at once;
    -- with no free T2 con an idle advanced air lab makes one.
    -- GRID EXPANSION (2026-10-08).  In a 30-minute game v12 sat at 2
    -- grids from 4:00 to 7:40 and at 7-8 from 9:30 to 15:00 with 2-4 air cons idle and 0 cells waiting:
    --   COLLECT_ALWAYS: new cells were only looked for while the bank held GRID_BANK metal, and the army spends the
    --     bank -- look whenever the list is empty;
    --   GRID_ENEMY_SIDE: cells were never allowed past the line's enemy-facing edge, i.e. toward the map interior; with
    --     the base ~850 from the map edge that left one row of grids.  Allow cells this many elmos past that edge (0 = old).
    COLLECT_ALWAYS = true,
    GRID_ENEMY_SIDE = 1500,
    --   LINE_GATE: while the line is unbuilt only GRIDS_OPENING grids may open (v13 run: 3 grids from 5:00 to 7:30 with 2
    --     air cons idle and cells waiting).  false = the bank / fast rules apply while the line is still being built.
    LINE_GATE = false,
    --   GRID_BALANCE / GRID_INTR_MIN_NANOS (user, watching v13): grids were built in blueprint order -- nanos first --
    --     while metal was short.  The metal interrupt only fires under 150 metal banked AND needs 2 nanos in reach of
    --     the mex.  GRID_BALANCE adds the placer's utilisation interrupts (mex when metal is the pressed resource, wind
    --     when energy is, a nano only when neither is used); GRID_INTR_MIN_NANOS = 0 lets an air con place a mex with
    --     no nano in reach yet.  false / nil = the old behaviour.
    GRID_BALANCE = true,
    GRID_INTR_MIN_NANOS = 0,
    ENERGY_PUSH = true,
    SHARE_GOV_UNTIL = nil,        -- frame: the governor runs only until then (then eco is un-paused for good); nil = the whole game (CORE: 6:30, the 4k opening)
    SHARE_GOV_ALPHA_CAP = nil,    -- the governor's target share is at most this (nil = the spine's share as it is)
    SHARE_GOV_ALPHA_FLOOR = nil,  -- ... and it always asks for at least this share of actual spending (nil = the spine's share)
    SHARE_GOV_MIN_ALPHA = nil,    -- ... and it does nothing under this share (nil = always)
    GOV_KEEP_GRIDS = false,       -- user 2026-10-27: the governor's eco pause leaves the mex grids (new grids, grid builders, their helpers) running; it pauses only retrofits, consolidation, energy, silos ...
    SHARE_GOV = false,            -- bar_framework/spend_governor.lua: make the spine army share bind (pauses grids / tunes the spine)
    FAST_OPEN_CAP = nil,          -- max grids opening at once in the fast-income path (nil = no cap)
    COLLECT_DONE_ONLY = false,    -- new cells only next to grids whose nanos are up (DRAGON_BOT's rule), not next to every assigned grid
    ANTINUKE_GRIDS = nil,   -- grids crowned with an anti-nuke (corfmd) the same way, e.g. { [4] = true, [9] = true }; nil = none
    SILO_GRIDS = { [6] = true, [12] = true },   -- grids crowned with a nuke silo (built by a T2 con once the grid is up)
    CAPSTONE_MAX = nil,           -- grids numbered above this skip their T2 lab capstone
    AIR_CON_LABS = true,          -- user 2026-10-25: a T1 air con deficit turns an open grid's capstone into a T1 air lab (grid_core.UpdateAirConRecovery)
    AIR_CON_LABS_MAX = 3,         -- ... at most this many of them
    AIR_CON_START_FRAME = 8 * 60 * 30,   -- ... not before this (and the first grid's air-con cap lifted): the opening always wants more cons
    AIR_CON_DEFICIT = 2,          -- ... when jobs + reserve want this many more T1 air cons than stand ready ...
    AIR_CON_DEFICIT_S = 60,       -- ... for this long
    AIR_CON_LAB_TAKE_T2 = false,  -- true: a grid's T2 air lab capstone may become the T1 air lab too (default: only skipped capstones)
    ENERGY_BUILDING = nil,        -- what a wind block becomes under energy push / consolidation (default corfus; corafus = 3000 E in the same 96x96)
    EARLY_CAPSTONES = nil, EARLY_CAPSTONE_NANOS = 4,   -- the first N grids build their T2 lab once this many nanos stand
    RETROFIT_FLOAT_CONS = false, RETROFIT_FLOAT_FRAC = 0.2, RETROFIT_FLOAT_BATCH = 2,   -- idle T2 labs make cons while metal floats and grids wait
    GRID_PLANNER = false, PLANNER_CFG = nil,   -- bar_framework/eco_planner.lua: simulate the next 90 s to pick mex / wind / nano
    GRID_STALL_RULE = false,      -- grid builders: metal stalling -> mex, energy stalling -> wind, neither -> nano (blueprint_placer.StallRuleInterrupts)
    -- NANO_CREW (user, 2026-10-12): once NANO_CREW_AFTER grids are open, the next NANO_CREW_SIZE air cons are a crew that builds NANOS in
    --   grids with fewer than NANO_CREW_NANOS finished nanos: each idle member goes to the grid nearest it and takes NANO_CREW_NANOS of that
    --   grid's unbuilt nano items (build orders on the same spots the grid's own builder uses, so the two assist each other).
    --   The crew works TOGETHER: all idle members on one grid at a time, ALL on one nano first and then the next (a finished nano adds its BP to the next), until it has NANO_CREW_NANOS
    --   finished, then the whole crew moves to the next nearest grid.
    --   NANO_CREW_GRIDS = a number makes the count follow demand: one crew per that many open grids that still have fewer than
    --   NANO_CREW_NANOS nanos (and nano spots left), at least NANO_CREW_MIN and at most NANO_CREW_SIZE, a surplus idle member
    --   going back to the grid pool.  false (default, 2026-10-12: the 4-con crew measured better than 5 grids per crew, one game each)
    --   = a fixed crew of NANO_CREW_SIZE.
    -- GRID_UNITS / GRID_CAP_FRAC (user, 2026-10-12): grids are counted by what they LEAVE once retrofitted and
    --   consolidated -- the mexes and fusions that belong to the grid (GRID_UNITS = 32; the nanos can help a lab or self-destruct and the
    --   winds go) -- not by their 73 blueprint items.  A new grid opens only while (grids opened + pending + 1) x GRID_UNITS fits under
    --   cap x GRID_CAP_FRAC.  (A limit on how many grids may be unfinished at once froze the economy: tried and removed.)  false = no limit.
    GRID_UNITS = 32, GRID_CAP_FRAC = false,
    -- FUSION_HELPERS (user, 2026-10-12): energy is priority #1 once wind consolidation starts (income falls as winds go).  The
    --   consolidation keeps T2 cons back from retrofits for fusions, makes T2 cons when none is free, always builds fusions while
    --   energy binds or its income is falling (below CONSOL_FALLING of its peak), and every available air con (FUSION_HELPERS = true; a number caps each job) guards a fusion job's
    --   builder, spread evenly (false = none).  CONSOL_FUSION_CONS = T2 cons kept back from retrofits for fusion jobs.
    FUSION_HELPERS = false, CONSOL_FALLING = 0.9, CONSOL_FUSION_CONS = 4,
    -- ENERGY_PRIORITY (user, 2026-10-12): while energy is stalling (the energy push / consolidation / energy cell wants energy), every
    --   builder that can help puts energy buildings first: nano turrets in reach of a fusion job guard its builder at the broker's top
    --   priority (NANO.PRIO.ENERGY), and idle air cons come from the free pool, the grid helpers and the idle nano crew.  false = off.
    ENERGY_PRIORITY = false,
    -- AUDIT_EVERY (frames, false = off): a "[AUDIT]" row per interval -- over every grid box (GRID_SPACING square round each anchor):
    --   nanos / T1 and T2 mexes / fusions, how many grids have fewer than 2 nanos, and how many are FULLY upgraded (AUDIT_FULL_MOHO T2
    --   mexes and AUDIT_FULL_FUS fusions of the upgrade blueprint, 12 nanos).
    -- RETROFIT_MEX_DONE (user, 2026-10-12): a grid may be retrofitted as soon as every mex of it stands (the winds trail for minutes and
    --   are consolidated anyway) -- before, only a fully built grid (73 items) could be, and with 56 grids open that was one grid at 14:00.
    --   Such a grid stops building winds.
    RETROFIT_MEX_DONE = false,
    AUDIT_EVERY = false, AUDIT_FULL_MOHO = 18, AUDIT_FULL_FUS = 4, AUDIT_FULL_NANOS = 12,
    NANO_CREW = false, NANO_CREW_AFTER = 6, NANO_CREW_SIZE = 4, NANO_CREW_NANOS = 2, NANO_CREW_GRIDS = false, NANO_CREW_MIN = 1,
    NANO_CREW_PAUSE_SHARE = nil,   -- a share (0.5): the nano crew stops and releases its cons while the spine's army share is at least this, or the governor holds the eco paused (nil: only recruiting stops under the governor)
    NANO_CREW_PAUSE_HOLD = 600,    -- frames the pause is held once it starts
    NANO_CREW_GROUP = 4,      -- the crew works in groups of this many cons, each group on its OWN grid
    NANO_CREW_SIZE_FULL = false,   -- a number (16): once every grid is open (no new grid can open) the crew grows to this many, so new air cons go to nanos
    NANO_CREW_FULL = false,   -- a number (12): once every open grid has NANO_CREW_NANOS, the crew works grids up to this many nanos
    GRID_HELPERS = false, HELP_NANOS = 2, HELP_MAX = 2, HELP_ANY = false,   -- HELP_ANY: idle air cons guard the builder of ANY unfinished grid (oldest first, HELP_MAX each), not only one short of nanos
       -- idle air cons guard the builder of a grid with fewer than HELP_NANOS nanos up
    GRID_COMPACT = false,         -- open the candidate cell nearest the line's centre first
    TIGHT_ON_FLOAT = false, TIGHT_FLOAT_FRAC = 0.5, TIGHT_FLOAT_FRAMES = 20 * 30, TIGHT_FLOAT_START = 9 * 60 * 30,   -- see CheckCapPressure
    RETROFIT_EARLY = true,       -- grids are retrofit-eligible once their nanos are up (not at 70% built / the unit cap going tight)
    EP_START = 10 * 60 * 30, EP_MFRAC = 0.30, EP_MIN_METAL = 3000,   -- "metal floats"
    EP_EFRAC = 0.50, EP_EPULL = 0.85,                                -- "energy binds": bank under half, pull >= 85% of income
    ECELL_FIRST = false,      -- an energy cell does not wait for the wind blocks to be consolidated first (a cell is 16 fusions, a block 1)
    ECELL_MAKE_CON = false,   -- an energy cell with no free T2 con asks an advanced air lab for one
    EP_CON_FORCE = false,   -- make the T2 con in any advanced air lab, not only one with an empty queue
    EP_RATIO = nil, EP_RATIO_MIN_INCOME = 300,   -- look-ahead: energy income under EP_RATIO x metal income counts as binding (nil = off)
    EP_BANK_SECONDS = nil,   -- also "energy binds" when the bank holds fewer than this many seconds of pull (nil = only the EP_EFRAC share)
    EP_INFLIGHT = 2, EP_EVERY = 300, EP_CON_EVERY = 1800, EP_CON_BATCH = 1,
    -- ENERGY CELLS (2026-10-09): the mex grids have no room for more fusions, and wind blocks
    -- run out.  When energy binds while metal floats (the ENERGY PUSH test) a free T2 con opens a whole lattice cell for
    -- fusions -- blueprints/general/energy_cell.lua, 12 nanos + 16 fusions, derived from fussion_grid_60x60 -- next to the
    -- grids, on our side of the map.  Prefers wind blocks while some are left, unless T2 cons are idle.
    ECELL = true, ECELL_MAX_ACTIVE = 2, ECELL_TOTAL = 8, ECELL_EVERY = 300, ECELL_PROBE_MIN = 9,
    ECELL_ALWAYS_BELOW = 0.35,     -- also when the energy bank is under this share of storage and pull >= income (no metal test)
    AIR_CON_TIMEOUT = 80 * 30,
    -- Vehicle lab (the spine's seed): finished by ~4:30 (the human reference had its lab done at 3:57 and its
    -- units arrived at ~5:30); it is queued backwards from that deadline.  4 slots (2x2) on the other outer lane.
    VP_DONE_FRAME = 3 * 60 * 30 + 30 * 30,
    VP_MARGIN     = 10 * 30,
    VP_COLS       = 2,
    -- user 2026-10-26: the vehicle lab keeps its normal timing, but once its frame is placed every nano in reach builds it (NANO.PRIO.VP,
    -- re-checked each second) and, if an enemy was seen, its first units are VP_FIRST x VP_FIRST_UNIT (ahead of the spine's con).  false = old.
    VP_RUSH       = true,
    -- VP_NANO_ASSIST (user 2026-10-26, a 4k army at 6:00): after the vehicle lab stands, every nano in reach keeps building it (NANO.PRIO.VP, above the
    -- eco jobs) while the army share is VP_ASSIST_SHARE or more, the lab has units queued, and the frame is before VP_ASSIST_UNTIL.  false = off.
    VP_WAIT_AIR_LAB = true,       -- the vehicle lab is queued only after the air lab's frame is up; false (CORE, 4k opening) = on its own deadline
    -- VP2 (user 2026-10-26, a real game: the line's one vehicle lab left its nanos idle while its units walked out): a SECOND vehicle lab on the line,
    -- queued VP2_AFTER_S after the first stands, with its own two nanos.  The spine's first block opens only after it stands (or VP2_WAIT_MAX_S), plus
    -- SPINE_DELAY_S.  RAID_FOCUS: while a raid worth RAID_FOCUS_VALUE  is on the base, every nano in reach of an army lab assists it at
    -- NANO.PRIO.ARMY (above home_defence's repairs), for RAID_FOCUS_HOLD_S after the last sighting.
    AIR_LAB_AFTER_SPINE = false,  -- needs clean-up A: a frame -- the air lab waits for the spine's first labs (FIRST_LABS) until then; false = off
    SPINE_AT_VP = false,          -- needs clean-up A: VP2 off and the spine's first block waits for the vehicle lab to stand (StartSpine / UpdateSpineOpen)
    VP2 = false, VP2_AFTER_S = 10, VP2_MIN_FRAME = 4 * 60 * 30 + 30 * 30, VP2_WAIT_MAX_S = 90, SPINE_DELAY_S = 20,
    RAID_FOCUS = false, RAID_FOCUS_VALUE = 500, RAID_FOCUS_HOLD_S = 15,
    VP_NANO_ASSIST = false,
    VP_ASSIST_FREE_FOR_FRAMES = false,   -- (kept off in CORE_NEEDS: VP_ASSIST_PRIO does it better)
    VP_ASSIST_PRIO = nil,         -- 2026-11-30: the nano-broker priority of the assist's hold (nil = PRIO.VP 0.25, above nearly everything); 2.2 = below the
                                  -- spine's frame help (HANDOFF 2) and the block's CHAIN / FOCUS, so a frame in reach takes the nano and it comes back after   -- 2026-11-30: a nano held on the vehicle lab is let go while one of our building frames is in its reach
    -- NANOS_FIRST (user 2026-10-27): the lab's nanos are built BEFORE the lab (the con places them, then the lab) so they stand free and the lab is built fast and the line keeps scaling; false = the lab, then its nanos.
    VP_NANOS_FIRST = false, AIR_LAB_NANOS_FIRST = false, NANOS_FIRST_LEAD = 20 * 30,   -- LEAD: frames added to the lab's start time for the nanos
    SECOND_SPINE   = false,        -- true: line cons that finish their row start a second slot_spine instance elsewhere on the enemy side (line_transition/spine2.lua)
    SPINE2_CONS    = 2,            -- ... how many finished line cons it takes
    SPINE2_MIN_FRAME = 9000,       -- ... not before this frame (5:00)
    SPINE2_SIDE    = "away",       -- ... "away": behind the line, away from the enemy (enemy raiders killed its cons on the enemy-facing strip, mirror 2026-10-27); falls back to the enemy side if there is no room.  "enemy": beside the first spine
    SPINE2_OFFSET  = 2400,         -- ... enemy side: its base sits this far along the line from the first spine's (tried on both sides, the one nearer the map centre wins); away side: the offsets tried are 0, 1/3, 2/3 and 1 of this, either way
    SPINE2_FRAC    = 0.4,          -- ... its share of the income it plans with while both stand (the first gets 1 - this); the one that stands alone gets all of it, the other keeps this much to rebuild
    SPINE2_CFG     = { MAX_BLOCKS = 4 },   -- slot_spine overrides of the second spine (it also drops the first spine's air labs from LAB_CANDIDATES: it has no air cons)
    AIR_LAB_FLOAT = false,         -- true: after EARLIEST_FRAME the air lab also goes down on a metal float (besides the bank + income test); LATEST_FRAME is the backstop
    AIR_LAB_INCOME = nil,          -- m/s: after EARLIEST_FRAME the air lab also goes down once metal income reaches this, whatever the bank holds
    AIR_LAB_FLOAT_FRAC = 0.25,     -- the bank counts as floating at this share of the metal storage ...
    AIR_LAB_FLOAT_FRAMES = 90,     -- ... held this many frames
    AIR_LAB_NANO_ASSIST = true,   -- false: the air lab's nanos are not ordered to guard it (UpdateLabAssist off); the engine's own auto-assist
    VP_ASSIST_SHARE = 0.6,
    VP_ASSIST_UNTIL = 7 * 60 * 30,
    VP_FIRST      = 2,
    VP_FIRST_UNIT = ROLES.Get("raider_veh"),
    VP_NAME       = ROLES.Get("lab_t1_veh"),
    SPINE_GAP     = 0,            -- elmos between the line's outer edge and spine cell 1 (in front of the vehicle lab)
    VP_CONS       = 1,            -- ground cons the vehicle lab makes first: they build the spine (no air cons do)
    SPINE_EARLY_CONS = 1,         -- ground cons the spine may have (alive + ordered) until its cell 1 is built
    AIR_CON_AT_BACK = false,      -- true: an air con goes on the END of the air lab's queue, so a defence insert (Shuriken) ahead of it
                                  -- is built first; false: it is inserted ahead of the queue (after the unit in progress)
    -- GRID_START (user 2026-10-26): a gentler start for the mex grids.  nil = the old start.  { cap = air cons allowed until the first grid's first
    -- nano stands (2), eco = eco buildings the first grid places first, by need, nearest the air lab's nanos (4), nanos = nanos that follow (1) }.
    -- No second grid opens until that nano stands, then the usual pace opens the next two; the early air con cap lifts then (not when the
    -- lab nanos stand).  Pair with FAST_OPEN_CAP to keep the fast-income path from opening many grids at once.
    GRID_BACKLOG  = nil,          -- number: open a new grid only while the open grids have fewer than this many eco items left (one more trigger next to the income / bank ones); GRID_BACKLOG_GAP frames apart (120)
    GRID_START    = nil,       -- (wait = frames after the first grid starts at which the cap lifts even without its nano; nil = wait for the nano)
    AIR_CON_CAP_EARLY = 3,        -- air cons allowed (alive + ordered) until the air lab's two nanos stand (or, as a
    AIR_CON_CAP_UNTIL = 0.30,     -- fallback, the first grid is this share built)
    -- CON_HOLD (RAID_BOT): function() -> true while no air lab should make constructors (a ground raid on the base: the air
    -- labs make Shurikens / Wasps instead).  Holds new air-con / T2-con orders; the air-con reserve catches up afterwards.
    CON_HOLD      = nil,
    -- GRID_RECOVER (RAID_BOT, user 2026-10-13: "the mex grids died early and did not recover"): a finished grid used to be
    -- forgotten.  Now its mex spots are watched; once a spot has stood empty for two looks in a row (and no raid cluster
    -- is within RECOVER_SAFE_R), a plain grid is re-run through the normal grid pipeline (standing items are skipped), and a
    -- retrofitted one is opened for retrofit again (a T2 con rebuilds the moho mexes straight away).
    GRID_RECOVER      = false,
    RESERVE_COUNT_IDLE = false,   -- RAID_BOT: idle air cons (any book) count toward the air-con reserve (it re-ordered 2 forever; 38 sat idle)
    RECOVER_EVERY     = 300,      -- frames between looks
    RECOVER_MIN_MEX   = 1,        -- empty mex spots in a grid that trigger a rebuild
    RECOVER_SAME_MAX  = 2,        -- the same spots empty again after this many re-runs in a row: left alone (not refillable)
    RECOVER_SAFE_R    = 1500,     -- no raid cluster (WG.MetalBot.threats) this close to the grid
    -- SECOND_AIR_LAB (RAID_BOT): once the line is built, a second T1 air lab on it -- a 3x2 block of wind (or free) slots
    -- is reserved, the winds reclaimed, and the lab built with nanos on the slots beside it.  It is not the macro's air
    -- lab (no air-con hold), so the lab controller keeps it on Shurikens / fighters.
    SECOND_AIR_LAB    = false,
    -- RADAR_POSTS (user, 2026-10-16): a radar tower beside each blob of the maneuver plan (WG.MetalBot.blobs, maneuver_defence.lua),
    --   built by a free air con.  Inert under any other plan (no blobs published).  A blob with no radar within RADAR_COVER gets one,
    --   RADAR_BACK elmos behind its post; at most RADAR_AT_ONCE cons at a time, RADAR_MAX radars in all; a started site is not retried
    --   for RADAR_RETRY frames.
    RADAR_POSTS = true, RADAR_NAMES = { "corrad" }, RADAR_FRAME = 4 * 60 * 30, RADAR_COVER = 900, RADAR_BACK = 200,
    RADAR_AT_ONCE = 1, RADAR_MAX = 10, RADAR_RETRY = 1800,
    LAB2_FRAME        = 7 * 60 * 30,   -- not before this
    LAB2_LATEST       = 10 * 60 * 30,  -- ...and from here even if the line still has open slots
    LAB2_NANOS        = 4,             -- nano slots beside the lab
    LINE_RECOVER      = false,         -- rebuild destroyed line nanos near the T1 air labs (a free air con, two looks, no raid near)
    LINE_RECOVER_R    = 700,           -- ...within this of an air lab
    T2BOT_LAB         = false,         -- CORE (user 2026-10-16): a T2 bot lab on the line's last slots (line_transition/t2bot_lab.lua) makes the T2 bot cons
                                       -- the spine's blocks keep; reserved at the start, built at T2BOT_INCOME, then adopted by the spine
    T2BOT_INCOME      = 600,           -- metal income (m/s) at which it is built: not before, so the early eco is not eaten
    T2BOT_CONS        = 2,             -- T2BOT_CON_UNIT cons the lab makes first
    T2BOT_CON_UNIT    = ROLES.Get("con_t2_bot"),
    T2BOT_LAB_UNIT    = ROLES.Get("lab_t2_bot"),
    T2BOT_NANOS       = 2,             -- nano slots beside it that help build it
    DECOY_LINE        = false,         -- CORE (user 2026-10-16): once the spine is saturated the line is eaten, 3x2 slots at a time, into T2 bot labs that
                                       -- make decoy commanders (line_transition/line_decoy.lua); 8 decoys assist each, then the sink labs
    DECOY_LINE_MAX    = 6,             -- labs at most
    DECOY_LINE_PER_LAB = 8,            -- decoys that assist one line lab (lab_rules fills these first)
    DECOY_LINE_FRAC   = 0.85,          -- first lab when income >= this x the spine's spend capacity ...
    DECOY_LINE_MIN_INCOME = 800,       -- ... and never under this income
    DECOY_LINE_GAP    = 1800,          -- frames between labs
    DECOY_LINE_HELPERS = 3,            -- spine cons that repair the frame
    DECOY_LINE_LAB    = ROLES.Get("lab_t2_bot"),
    REZ_LAB           = false,         -- CORE (user 2026-10-25): a T1 bot lab on the line for rez bots (line_transition/rez_lab.lua), site reserved at the
                                       -- start like the T2 bot lab's, built early; the spine / sink / decoy labs never take it
    REZ_LAB_INCOME    = 40,            -- metal income (m/s) at which it is queued ...
    REZ_LAB_FRAME     = 2 * 60 * 30,   -- ... and not before this
    REZ_LAB_UNIT      = ROLES.Get("lab_t1_bot"),
    REZ_LAB_URGENT    = true,          -- the lane builder drops its slot and goes to the lab at once (else the job waits behind the slots: 171 s in eco_sim)
    REZ_LAB_NANOS     = 0,             -- nano slots beside it that help build it (0: a nano first delayed the lab by ~2 min in eco_sim)
    REZ_LAB_LANES     = { 4, 2, 1 },   -- outer lanes tried for the site, in order (after the T2 bot lab has taken its own)
    SPAM_LAB          = false,         -- SUPPORT (user 2026-10-30): a T1 bot lab + nanos on the line for the army groups' spam element (line_transition/spam_lab.lua;
                                       -- bar_framework/army_groups.lua); site reserved at the start, built once a group record opts into spam
    SPAM_LAB_INCOME   = 120,           -- metal income (m/s) at which it is queued ...
    SPAM_LAB_FRAME    = 5 * 60 * 30,   -- ... and not before this
    SPAM_LAB_UNIT     = ROLES.Get("lab_t1_bot"),
    SPAM_LAB_URGENT   = false,         -- the lane builder finishes its slot first
    SPAM_LAB_NANOS    = 4,             -- nano slots beside it (two columns before the block); they guard the lab once it stands
    SPAM_LAB_LANES    = { 1, 2, 3, 4 },   -- lanes tried for the site, in order (searched from the lane's end backwards, after the rez / T2 bot labs)
    SPAM_LAB_BEYOND_K = 4,             -- no free block on the line: the lab's centre this many columns past a lane's last slot (its nanos in the two columns between)
    SCOUT_LAB         = false,         -- SCOUT WING (user 2026-10-30): an air lab + a vehicle lab past a lane's end that make only scouts, each with nanos
                                       -- (line_transition/scout_lab.lua; the units are the scout wing's, unit_runtime SCOUT_WING); rebuilt when killed
    SCOUT_LAB_FRAME   = 7 * 60 * 30,   -- the air lab: not queued before 7:00 (it stands ~1.5 min later, then a Finch every ~15 s: the wing is up by ~9:30, user 2026-10-30) ...
    SCOUT_LAB_INCOME  = 60,            -- ... nor under this metal income (m/s)
    SCOUT_LAB_GND_FRAME  = 7 * 60 * 30,   -- the vehicle lab (ground posts), the same two gates (eco_sim 2026-10-30: both labs at 6:00, urgent, cost
    SCOUT_LAB_GND_INCOME = 250,           -- 7-24% of the 20:00 income over 3 seeds, so the posts wait for a bigger economy)
    SCOUT_LAB_KINDS   = { "air", "ground" },   -- which labs, in build order
    SCOUT_LAB_NANOS   = 2,             -- nanos per lab (two rows, in the column 3 before it)
    SCOUT_LAB_LANES   = { 4, 3, 2, 1 },   -- lanes whose end the labs go past, in order (4 = the outer lane away from the enemy)
    SCOUT_LAB_AIR_K   = 4,             -- the air lab's centre this many columns past the lane's last slot ...
    SCOUT_LAB_GND_K   = 9,             -- ... and the vehicle lab's
    SCOUT_LAB_URGENT  = true,          -- the air lab's lane builder drops its slot and builds it at once ...
    SCOUT_LAB_GND_URGENT = true,       -- ... and the vehicle lab's (false: it waits behind the lane's slots -- in a real game it never came)
    SCOUT_LAB_REBUILD_S = 60,          -- seconds after a scout lab dies before it is queued again
    RADAR_RING        = false,         -- RADAR RING (user 2026-10-31): two T1 bot cons from the line's bot lab at RADAR_RING_FRAME build radar towers
                                       -- round the base and rebuild lost ones (line_transition/radar_ring.lua)
    RADAR_RING_FRAME  = 5 * 60 * 30,
    RADAR_RING_CONS   = 2,
    RADAR_RING_N      = 6,             -- towers on the ring, the first toward the enemy
    RADAR_RING_OUT    = 900,           -- elmos outside our structures (90th-percentile radius round their centre)
    RADAR_RING_COVER  = 700,           -- a site with a tower of ours this close is done
    RADAR_RING_RETRY  = 3600,          -- frames before two new cons are ordered once both are dead
    RADAR_RING_ANY_LAB = false,        -- (package C, 2026-11-29) the cons come from any finished lab that makes a T1 ground con (bot or vehicle), the
                                       -- spine's first, the starter lab last (it makes the line's cons back to back); false = the lowest-id bot lab
    -- LANE AIR LABS (user 2026-11-23, KIDNAP_BOT; line_transition/lane_air_lab.lua): a line con that finishes its lane builds a T1 air lab + nanos past
    -- the lane's end; the lab and nanos are handed to the spine (AdoptLab keep / AdoptNano), so the spine's army / eco spend rules run them
    LANE_AIR_LAB      = false,
    LANE_AIR_LAB_MAX  = 4,             -- labs at most (one per lane)
    LANE_AIR_LAB_NANOS = 4,            -- nanos per lab (two rows, in the columns 3-4 before it)
    LANE_AIR_LAB_K    = 4,             -- the lab's centre this many columns past the lane's last slot ...
    LANE_AIR_LAB_K_SCOUT = 14,         -- ... and past the lane the scout labs stand at (they take columns 4 and 9)
    LANE_AIR_LAB_INCOME = 0,           -- no lab under this metal income (m/s) ...
    LANE_AIR_LAB_FRAME = 0,            -- ... nor before this frame
    LANE_CON_TO_SPINE = 0,             -- up to this many line cons that finished their lane join the spine when one of its jobs waits for a con they can be
    LINE_DONE         = false,         -- "pool" (2026-11-29): a line con whose lane is done goes to the broker's free ground cons (no HELP_LANES guard); the
                                       -- spine (no LANE_CON_TO_SPINE cap) and the nano-column jobs (NC_GROUND) take them; [LAL] pool rows
    LANE_AIR_LAB_LABS = nil,           -- { { role = "lab_t1_air" | "lab_t2_bot" | ..., income = m/s }, ... }: the n-th lab (nil = all T1 air labs)
    SCOUT_LAB_HIGH    = true,          -- the labs and their nanos on HIGH builder priority (BAR GameCMD.PRIORITY): every builder but the commander is low,
                                       -- so in a metal stall the lab got nothing (eco_sim 2026-10-30: one Finch took 3 min); a scout is 51 metal
    T2BOT_LANES       = { 3, 4 },      -- outer lanes tried for the site, in order (3 first: the lab faces out of the line there; 4 faced into it)
    LAB2_NANO_HELP    = false,         -- every nano in reach reclaims what stands on the site, then builds the lab frame
    -- NANO COLUMNS (user 2026-10-30; line_transition/nano_cols/*.lua): instead of the mex grids, a block of nano columns with a building column on each side
    -- (B N B N B N B), built by fronts that grow up and down from the origin row and T2 cons retrofitting behind them.  See nano_cols/fronts.lua.
    NANO_COLS         = false,
    NC_NANO_COLS      = 3,             -- nano columns (building columns = this + 1); fewer when the block does not fit beyond the line
    NC_GAP            = 48,            -- elmos between the line's away edge (rows included) and the block
    NC_MARGIN         = 96,            -- the block keeps this far from the map edge
    NC_MIN_ROOM       = 20,            -- block rows of room (up + down) the away side must have with all NC_NANO_COLS columns; else both ends of the line are tried too
    NC_NANO_PATTERN   = "1010",        -- the nano rows of a block (4 per block, repeating): 1 = built in T1, 0 = left for the T2 fill
    -- NC_LEAP (user 2026-11-21, nano_cols/crews.lua; false = off): the block STARTS with leapfrog crews instead of nano columns -- FRONTS build fronts, each
    -- one T1 air con + a crew of CREW nanos an air transport leapfrogs along (one at a time) as its blocks advance; one more front while every crew works
    -- and the bank holds FRONT_S s of income; the columns fill as before once FILL is met ({ income = m/s } | { t2lab = true } | { t2 = true } | { frame = f }).
    -- { FRONTS = 4, MOST_FRAC = 0.75, CREW = 3, PULL_UNTIL = 8, TRANSPORTS = 3, TRANSPORTS_MAX = 8, HOP_AT = 0.5, FILL = { income = 450 } } -- crews are filled by pulling finished
    -- line / spine nanos (rebuilt there) until they hold PULL_UNTIL; one more front once MOST_FRAC of the crews work; transports: one per waiting hop, up to TRANSPORTS_MAX
    NC_LEAP           = false,
    NC_FILL           = true,          -- T2: the nano fronts go back and fill the rows the pattern skipped
    NC_NANO_AHEAD     = 1,             -- block rows a nano front may run ahead of the building fronts beside it (false = no limit)
    NC_BUILD_AFTER_NANOS = nil,        -- (nil = off) once this many nanos stand the block's build job outranks its nano job (user 2026-10-30: mex / wind waited for all the nanos) ...
    NC_BUILD_EARLY_MAX = 3,            -- ... at most this many block sessions at once ...
    NC_BUILD_EARLY_NANOS = 12,         -- ... until the block has this many nanos
    NC_WIND_UNTIL_FUSION = nil,        -- (nil = off) T1 wind blocks go on after T2 starts until this many fusions stand (user 2026-10-30: wind stopped before any fusion could be built, energy stalled)
    NC_BUILD_LEAD     = 1,             -- block rows a building front may run ahead of the nano fronts beside it
    NC_CONS_PER_FRONT = 3,             -- cons (block sessions) working one T1 front (nano / build) at once
    NC_RETRO_CONS_PER_FRONT = 4,       -- T2 cons working one retro front at once
    NC_MEX_TO_ENERGY  = true,          -- a retro front with energy short and no wind block / gap left turns a T1 mex block into an energy block
    NC_FERRY_NANOS    = 2,             -- line nanos an air transport carries to the middle nano column to start the block (nano_cols/ferry.lua; 0 = off) ...
    NC_FERRY_TRANSPORTS = 1,           -- ... transports made for it ...
    NC_RADAR          = false,         -- a radar tower in the block once NC_RADAR_AFTER ferried nanos stand (nano_cols/fronts.lua "ncradar" job; user 2026-11-09) ...
    NC_RADAR_AFTER    = 2,
    NC_RADAR_PRIO     = 78,            -- ... con job priority (over the block's nano 72 / build 70-74 jobs) ...
    NC_RADAR_RETRY    = 900,           -- ... frames before another try after a failed one
    NC_FERRY_RELEASE_ROWS = 8,         -- ... carried back to the line once this many nano rows stand (or at T2) ...
    NC_FERRY_REARM    = 12,            -- ... and again whenever the block is down to fewer nanos than this with nano rows to rebuild (false = once)
    NC_HELP_NANO      = 2,             -- free T1 cons that guard each nano-row builder (the "nchelp" job) ...
    NC_HELP_BUILD     = 1,             -- ... and each T1 block builder ...
    NC_HELP_RETRO     = 0,             -- ... and each retrofit (T2) builder ...
    NC_HELPER_CAP     = 16,            -- ... at most this many helpers in all
    NC_E_RATIO_T1     = 15,            -- T1: a wind block when energy income (+ blocks being built) < this x metal income (eco_sim nc2: 12 -> 15 = income at 16:00 3.8k -> 4.8k)
    NC_E_RATIO        = 15,            -- T2: an energy gap / energy retrofit when energy < this x metal (the T1 mex blocks counted as mohos for a new block)
    -- NC_PLAN (user 2026-11-04, nano_cols/plan.lua): the block's metal / energy choice from a look-ahead against the ledger's energy target (the sink's unit
    -- once it is wanted, else army share x the spine comp + the rest x NC_PLAN_ECO_RATIO) with moho / mex upkeep; replaces NC_E_RATIO_T1 / NC_E_RATIO
    NC_PLAN           = false,
    NC_PLAN_EVERY     = 60,            -- frames between plan updates
    NC_PLAN_HORIZON   = 120,           -- seconds of look-ahead (the income trend is projected this far)
    NC_PLAN_TREND_MAX = 0.5,           -- the trend adds at most this share of the income
    NC_PLAN_PLANNED_W = 0,             -- weight of work not started yet (T1 mex blocks still to retrofit, energy gaps waiting for a T2 con); eco_sim 2026-11-04: 0.5 counted
                                       -- a retrofit backlog of minutes as coming metal (~1k m/s at 12 min, 60% army) and the block overbuilt energy
    NC_PLAN_BAND      = 0.05,          -- |short| under this: balanced -- the kind with fewer blocks in flight (frames of both for the nano focus)
    NC_PLAN_FLOAT_S   = 30,            -- metal "floats" while the bank holds more than this many seconds of income
    NC_PLAN_FLIGHT_W  = 1,             -- blocks in flight count this much of their output (0.5 was tried: energy overbuilt, eco_sim 2026-11-04)
    NC_PLAN_MSTALL_PULL = 1.25,        -- metal is short (for a severe "metal") only while the pull is at least this x the income with the bank empty
    NC_PLAN_ECO_RATIO = 12,            -- E per metal of the eco's own spending (moho 12.7, fusion 6.1, nano 13.9) for the share blend
    NC_PLAN_LOG_EVERY = 900,
    NC_FORECAST_BLOCK_UNITS = 21,      -- eco units one more block takes (15 extractors + its share of the nano rows): the budget room in blocks (log only)
    NC_FORECAST_UNIT_COST = 1300,      -- metal one free eco unit of the budget will still cost, retrofits included (eco_sim 2026-11-04, 0% army: the eco spent
                                       -- 1.73M from 14:00 on, with ~1000 free units and a 0.4M retrofit backlog then)
    NC_SKIP           = true,          -- with NC_PLAN: while the plan is severe (stall one way, float the other for NC_SKIP_HOLD), build fronts skip the other kind
    NC_SKIP_HOLD      = 20 * 30,       -- frames the stall + float must hold
    NC_SKIP_MAX_DONE  = 0.6,           -- a session more built than this share runs on
    NC_SKIP_PER_TICK  = 2,             -- sessions stopped per plan tick at most
    NC_ENERGY_UNIT    = "fusion",      -- what an energy block becomes at T2: roles "fusion" (4x2) or "afus" (3x2)
    NC_T2_LAB_INCOME  = 600,           -- metal income at which the first T2 air lab block is placed (or NC_T2_LAB_CAP_FRAC of the unit budget filled) ...
    NC_T2_LAB_CAP_FRAC = 0.5,
    NC_T2_LAB_STEP    = 400,           -- ... one more per this much income above it ...
    NC_WIND_ROWGAP    = false,         -- wind blocks with a 16-elmo gap between rows: 18 winds instead of 24, so a dying wind does not chain the block (user 2026-11-21)
    NC_LAB_ONE_FIRST  = false,         -- a T2 lab block holds ONE lab unless two are wanted now (user 2026-11-21: one for a while, more later for fighters)
    NC_T2_LABS_MAX    = 6,             -- ... at most this many LABS (a lab block holds two; the free ones answer raids with Wasps: lab_rules' raid / defence wants)
    NC_T1_AIR_LAB = 0,                 -- (2026-11-01) >0: one T1 air lab block in the nano-col block once metal income >= this (air_lift transports, fighters; not an air-con lab)
    NC_T2_LAB_AIR_EXTRA = 0,           -- (user 2026-10-31) raidAir.active (enemy air-to-ground units near a raid): this many more labs ...
    NC_T2_LAB_AIR_INCOME_FRAC = 0.6,   -- ... and the first from this share of NC_T2_LAB_INCOME
    NC_T2_LAB_FLOAT_S = 0,             -- one more lab while the metal bank holds more than this many seconds of income (0 = off)
    NC_T2_LAB_NEED    = false,         -- (2026-11-22, KPF 27) true: the first T2 air lab at NC_T2_LAB_INCOME, then one more only when every block lab runs
                                       -- at >= NC_T2_LAB_UTIL of its possible output (bar_framework/lab_util.lua), one at a time, no cap; the STEP / AIR /
                                       -- FLOAT / MAX options are ignored
    NC_T2_LAB_UTIL    = 0.5,           -- (NEED) every finished block lab at least this utilized (60 s average) before the next one
    NC_T2_LAB_UTIL_AGE_S = 60,         -- (NEED) ... and sampled for at least this long
    NC_T2_LAB_TARGET_S = nil,          -- (NEED) seconds per unit that saturate a lab; nil = lab_util's measured floor (air 1.5 s, ground 2.0 s; lab_sweep)
    NC_LAB_FEED       = false,         -- (2026-11-22, KPF 27) { R = 400, UTIL = 0.9 }: while fighters are short and enemy air is known (X.NcAirDemand), feed the
                                       -- block's T2 air labs instead of adding labs -- nanos within R
                                       -- of a lab that is building are never parked, and while such a lab is under UTIL the nano fronts beside it fill the
                                       -- rows the pattern skipped within R of it first (also in T1).  false = off          -- (NEED) seconds per unit that saturate a lab (the unit must roll off the pad; a guess, unit-dependent)
    NC_AIR_PREP       = false,         -- (2026-11-26, CORE_T1G_AIR) a table (nano_cols/fronts.lua X.NcAirPrep): while the stance's plan has air_prep, the
                                       -- T2 air labs (+ fed nanos) for SPEND_FRAC of the income on the air comp UNITS, and an energy target >= E_RATIO
    NC_LAB_RESERVE    = false,         -- (2026-11-26) { EVERY = 4, OFFSET = 2 }: T2 air lab spots kept empty in the building columns so every nano reaches one
                                       -- (nano_cols/fronts.lua Reserved); labs are built only there, and only when wanted
    NC_LAB_SPACING    = 4,             -- ... no two within this many block rows in neighbouring building columns
    NC_CON_LAB        = true,          -- ... the oldest is held for T2 cons (macro TileLabHold) while the retro fronts want cons
    NC_RECOVER        = true,          -- rebuild lost blocks and nano rows (nano_cols/recovery.lua) ...
    NC_RECOVER_EVERY  = 300,           -- ... looked at this often ...
    NC_RECOVER_SAFE_R = 1200,          -- ... not while an enemy is this close ...
    NC_RECOVER_NANOS  = 2,             -- ... a lost block waits for this many nanos in reach (its con helps the nano rows meanwhile) ...
    NC_RETRO_NANOS    = 40,            -- ... while the block has fewer nanos, T2 cons rebuild nano rows first ...
    NC_HELPER_CAP_RECOVER = 40,        -- ... and up to this many free T1 cons help the nano rows ...
    NC_REDO_CONS_PER_FRONT = 6,        -- ... and a T1 front with lost rows / blocks to rebuild takes up to this many cons
    NC_AIRLAB_RECOVER = true,          -- no T1 air lab standing: a block becomes one (a borrowed ground con builds it when no air con is left)
    NC_UNIT_FRAC      = 0.7,           -- the fronts stop while the eco units (extractors, energy, storage, nanos) are over this share of the unit cap (nc2: 0.6 / 0.7 / 0.8 = 8.7k / 8.9k / 9.1k at 20:00)
    NC_CAP_WIND_FIRST = 0.85,          -- eco units over this share of that budget: the retro fronts take wind blocks first
    NC_HANDOFF        = 0.30,          -- a con leaves a frame to the nanos at this build progress
    NC_FOCUS          = true,          -- nanos in reach of an eco frame of the type the economy needs focus on it (nano_cols/nanos.lua)
    NC_FOCUS_MAX      = 6,             -- ... at most this many per frame
    NC_FOCUS_HIGH     = true,          -- ... and are switched to high builder priority while they do
    NC_PARK           = true,          -- the block's nanos are parked to meet the army share
    NC_MIN_ACTIVE     = 0.3,           -- ... at least this share of them always active
    NC_PARK_STEP      = 0.1,           -- ... parked / unparked this share at a time ...
    NC_PARK_LOW_S     = 5,             -- ... more while the bank holds under this many seconds of income ...
    NC_PARK_FLOAT_S   = 20,            -- ... fewer while it holds over this many
    NC_RECLAIM_NANOS  = true,          -- T2: nanos whose blocks are all finished are reclaimed (frees unit cap)
    NC_LAB_NANOS      = 4,             -- ... except this many nearest each T2 air lab of the block
    NC_RECLAIM_BATCH  = 20,            -- ... at most this many started per look (every 10 s)
    NC_LOG_EVERY      = 1800,          -- [NC] status row
    NC_MAP_EVERY      = 5 * 60 * 30,   -- [NC] map dump (false = off)
    -- package B (2026-11-29, knowledge/bots/nanocols_chain_ground_2026-11-29.md); all off by default
    NC_CHAIN          = false,         -- { HELP = 4, HANDOFF = 0.05, WAIT = true }: a nano row's nanos nearest-first to a standing nano; nanos in reach
                                       -- help a block nano frame from the start (PRIO.FOCUS, parked ones too); a front whose next row no standing nano
                                       -- reaches waits while another front can chain (WAIT); nano rows hand off at HANDOFF
    NC_GROUND         = false,         -- { AIR_NO_GROUND = true, LIFT_R = 1500, FAIL_AIR = 2 }: the block's T1 nano / build jobs prefer ground cons; an air
                                       -- con only at T2, for a walled-off front (FAIL_AIR ground sessions on it failed) or while no ground con is ours
                                       -- (AIR_NO_GROUND); a ground con further than LIFT_R is flown (WG.AirLift); step-back item order
    NC_KEEP_OFF_SPINE = false,         -- rows checked live against the spine lattice (no cached "no"); nc.extent from the columns actually built
    NC_MEASURE        = false,         -- [NCM] row each minute: chain / ground / line-pool / extent measures (reads only)
}

local HALF_GRID = 240
local LINE_BOX  = { x0 = -176, x1 = 1152, z0 = -432, z1 = 320 }   -- b-frame: starter + all slot rows

local CMD_STOP   = 0
local CMD_INSERT = (CMD and CMD.INSERT) or 1
local OPT_ALT, OPT_CTRL, OPT_INTERNAL = (CMD and CMD.OPT_ALT) or 128, (CMD and CMD.OPT_CTRL) or 64, (CMD and CMD.OPT_INTERNAL) or 8
local CMD_GUARD  = (CMD and CMD.GUARD) or 25

local function Clock(frame)
    if frame ~= frame or frame == math.huge or frame == -math.huge then return "--:--" end      -- the second vehicle lab's start is math.huge until the first stands
    return string.format("%d:%02d", math.floor(frame / 1800), math.floor(frame / 30) % 60)
end

local function Key(ax, az) return ax .. "," .. az end

-- ── The modules ──────────────────────────────────────────────────────────────
-- The transition's jobs live in bar_framework/line_transition/*.lua.  Each module's Install(X) defines its functions (all take the
-- state table T) and exports what the others need on X; the order matters (a module binds the exports of those before it).
local INC = "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/line_transition/"
local X = { LT = LT, CB = CB, BC = BC, CH = CH, Clock = Clock, Key = Key, jobs = {},
            HALF_GRID = HALF_GRID, LINE_BOX = LINE_BOX, CMD_STOP = CMD_STOP, CMD_INSERT = CMD_INSERT, OPT_ALT = OPT_ALT,
            OPT_CTRL = OPT_CTRL, OPT_INTERNAL = OPT_INTERNAL, CMD_GUARD = CMD_GUARD }
-- a module reading an export that no earlier module made is an install-order mistake: fail at load, not 20 minutes into a game
setmetatable(X, { __index = function(_, k) error("line_transition: X." .. tostring(k) .. " read before a module exported it (install order)", 2) end })
for _, name in ipairs({ "con_orders", "grid_recovery", "grid_core", "grid_interrupts", "grid_helpers", "grid_retrofit",
                        "energy", "nano_crew", "silo", "line_recovery", "second_lab", "t2bot_lab", "rez_lab", "spam_lab", "scout_lab", "lane_air_lab", "radar_ring", "line_decoy", "radar_posts", "spine_cons", "spine2",
                        "nano_cols/nanos", "nano_cols/ferry", "nano_cols/plan", "nano_cols/fronts", "nano_cols/crews", "nano_cols/recovery" }) do
    VFS.Include(INC .. name .. ".lua").Install(X)
end
local JOB_ORDER = { "silo", "consolidate", "retrofit", "lab2", "linenano", "nanocrew", "grid", "fusionhelp", "gridhelp", "radar", "spine", "spinet3",
                    "ncnano", "ncbuild", "ncretro", "nchelp", "ncradar" }   -- registration order (the nc* jobs register only with NANO_COLS; ncradar only with NC_RADAR)
-- NANO_COLS replaces the mex grids: their jobs are not registered
local NC_REPLACES = { consolidate = true, retrofit = true, nanocrew = true, grid = true, fusionhelp = true, gridhelp = true }

-- what the line / lab / spine code below calls from the modules
local FindAirConDef, LiftAirConCap, ConHold, OrderT2Con = X.FindAirConDef, X.LiftAirConCap, X.ConHold, X.OrderT2Con
local QueueAirCon, AirConOrderDone, SetReserves, KeepAirConReserve = X.QueueAirCon, X.AirConOrderDone, X.SetReserves, X.KeepAirConReserve
local IsT2Con, AssignCons, InsideLine, OpenFirstGrid = X.IsT2Con, X.AssignCons, X.InsideLine, X.OpenFirstGrid
local ReleaseCandidates, UpdateEligibility, UpdateGridHelpers, UpdateRetrofitCons = X.ReleaseCandidates, X.UpdateEligibility, X.UpdateGridHelpers, X.UpdateRetrofitCons
local UpdateT2Deferred, UpdateT2TopUp, UpdateRetrofits, UpdateSpendPressure = X.UpdateT2Deferred, X.UpdateT2TopUp, X.UpdateRetrofits, X.UpdateSpendPressure
local AuditGrids, RememberGridMexes, ThreatNear, UpdateRecovery = X.AuditGrids, X.RememberGridMexes, X.ThreatNear, X.UpdateRecovery
local CapSlack, UpdateWindReclaim, CheckCapPressure, MakeEnergyT2Con = X.CapSlack, X.UpdateWindReclaim, X.CheckCapPressure, X.MakeEnergyT2Con
local UpdateConsolidation, UpdateNanoCrew, UpdateIdleCons, UpdateLineRecovery = X.UpdateConsolidation, X.UpdateNanoCrew, X.UpdateIdleCons, X.UpdateLineRecovery
local SpineTakeCon, SpineReturnCon = X.SpineTakeCon, X.SpineReturnCon
local PickLab2Site, UpdateSecondLab = X.PickLab2Site, X.UpdateSecondLab
local UpdateT2BotLab, T2BotJobStarted, T2BotJobDone = X.UpdateT2BotLab, X.T2BotJobStarted, X.T2BotJobDone
local UpdateRezLab, RezLabJobStarted, RezLabJobDone = X.UpdateRezLab, X.RezLabJobStarted, X.RezLabJobDone
local UpdateLineDecoy, LineDecoyFinished = X.UpdateLineDecoy, X.LineDecoyFinished

function LT.New(o)
    local T = { BP = o.BP, LC = o.LC, crew = o.crew, L = o.layout, gridBP = o.gridBP, teamID = o.teamID,
                CFG = LT.CFG, phase = "wait", frame = 0,
                gridStates = {}, pendingGrids = {}, assigned = {}, completed = {}, completedKeys = {},
                allAnchors = {}, gridCands = {}, pendingSince = {}, gridsAssigned = 0, nanoCrew = {},
                airConsOrdered = 0, orders = {}, lastReserve = -1e9, lastBankGrid = -1e9,
                pendingStops = {}, airLabNanos = {}, labNanoIDs = {}, labTries = 0,
                spineMod = o.spine, spineBPs = o.spineBPs, spineOn = false, WG = o.WG,
                airConsAlive = {}, firstGridOK = false, helpers = {}, fusHelpers = {},
                vpPhase = o.spine and "wait" or "off", vpTries = 0,
                upgradeBP = o.upgradeBP, upgradeStates = {}, upgradedKeys = {}, gridFinished = {}, gridRotation = {},
                retrofitPaused = false, siloPending = {}, siloJobs = {}, lab2Sessions = {}, lineRecQueue = {},
                consolidateOn = false, consolidateJobs = {}, consolidatedKeys = {}, windBlocks = {}, reclaimingWinds = {},
                ecellBP = o.ecellBP, ecellStates = {}, ecellStarted = 0 }
    -- The line's footprint follows its geometry (more lanes on the away side, a longer line).
    LINE_BOX.x1 = o.LC.X0 + 64 * o.LC.K_LAST + 48
    for _, d in ipairs(o.LC.LANES) do LINE_BOX.z0 = math.min(LINE_BOX.z0, d.z - 24) end
    if o.LC.GROW and o.LC.ROW_MAX then                       -- rows grown later (LC.GrowRow) are inside the box from the start, so no grid lands on them
        LINE_BOX.z0 = math.min(LINE_BOX.z0, -408 - 176 * o.LC.ROW_MAX - 24)
        local c = o.LC.ROW_COLS or 16
        LINE_BOX.x1 = math.max(LINE_BOX.x1, o.LC.X0 + 64 * c + 48)
        if o.LC.ROW_BOTH then LINE_BOX.x0 = math.min(LINE_BOX.x0, o.LC.X0 - 64 * c - 48) end
    end
    -- LC.FAN behind rows run back from column FAN_K0: the box reaches back over them.  The rows past the enemy-facing edge are NOT
    -- added to z1, so the spine (placed beyond z1) does not move toward the enemy; they sit behind the starter, away from it.
    if o.LC.GROW and o.LC.FAN then
        LINE_BOX.x0 = math.min(LINE_BOX.x0, o.LC.X0 + 64 * (o.LC.FAN_K0 - o.LC.FAN_COLS + 1) - 32 - 16)
    end
    -- Which outer lane faces the enemy (the map centre): the vehicle lab and the spine go there; the air lab and the
    -- mex grids go on the other side.  b-z outward is lane 4 (north), b+z outward is lane 3 (south).
    local ex, ez = o.layout.mapX / 2 - o.layout.anchorX, o.layout.mapZ / 2 - o.layout.anchorZ
    for _, id in ipairs({ 3, 4 }) do
        local ox, oz = o.LC.Rotate(0, id == 3 and 1 or -1, o.layout.rot)
        if ox * ex + oz * ez > 0 then T.enemyLane = id else T.awayLane = T.awayLane or id end
    end
    T.enemyLane = T.enemyLane or 3
    T.awayLane = T.awayLane or (T.enemyLane == 3 and 4 or 3)
    -- Is world point (ax, az) past the line's enemy-facing edge (the half-plane the grids must stay out of)?
    T.OnEnemySide = function(self, ax, az)
        local bx, bz = self.LC.Rotate(ax - self.L.anchorX, az - self.L.anchorZ, (4 - self.L.rot) % 4)
        local out = (self.enemyLane == 3) and 1 or -1
        local edge = (out > 0) and LINE_BOX.z1 or LINE_BOX.z0
        return out * (bz - edge) > (self.CFG.GRID_ENEMY_SIDE or 0)
    end
    -- Does a grid cell at (ax, az) overlap any cell or exit lane of the spine's stack?  (480-elmo cells.)
    T.OverlapsSpine = function(self, ax, az)
        for _, b in ipairs(self.spineBoxes or {}) do
            if math.abs(ax - b.x) < 480 and math.abs(az - b.z) < 480 then return true end
        end
        return false
    end
    if o.cfg then                       -- per-bot overrides of LT.CFG (A/B variants differ only by these flags)
        T.CFG = {}
        for k, v in pairs(LT.CFG) do T.CFG[k] = v end
        BC.Apply("line_transition", T.CFG, o.cfg, o.label, LT.NIL_OPTIONS)
    end
    -- The air-con broker: one owner per con; every job below registers with it.
    T.CB = CB.New{ isT2 = function(defID) return T.IsT2(defID) end,
                   updateSession = function(st, frame, res) T.BP.Update(st, frame, res) end,
                   echo = Spring.Echo, clock = Clock }
    RegisterJobs(T)
    if o.WG then CH.Publish(o.WG, "ConBroker", T.CB) end              -- tests / other widgets can read who owns which con
    -- The line's footprint in world coordinates (rotations are multiples of 90 degrees: the box stays a box).
    local xs, zs = {}, {}
    for _, bx in ipairs({ LINE_BOX.x0, LINE_BOX.x1 }) do
        for _, bz in ipairs({ LINE_BOX.z0, LINE_BOX.z1 }) do
            local wx, wz = o.LC.World(T.L, bx, bz)
            xs[#xs + 1], zs[#zs + 1] = wx, wz
        end
    end
    T.lineBox = { x0 = math.min(unpack(xs)), x1 = math.max(unpack(xs)), z0 = math.min(unpack(zs)), z1 = math.max(unpack(zs)) }
    -- LINE_DONE = "pool": the line crew hands a con whose lane is done to the broker's free ground cons (lane_air_lab.lua)
    if T.CFG.LINE_DONE == "pool" and o.LC and o.crew then
        o.LC.LINE_DONE = "pool"
        o.crew.onLineFree = function(id) return X.LineConFree(T, id) end
    end
    return T
end

-- ── Air lab ──────────────────────────────────────────────────────────────────

-- Cheapest factory the builder can place that makes a flying constructor.
local function FindAirLabDef(builderID)
    local bd = Spring.GetUnitDefID(builderID)
    local best
    for optID in pairs(BT.Options(bd)) do
        local od = UnitDefs[optID]
        if od and od.isFactory and BT.ConMadeBy(od, { air = true }) then
            if not best or (od.metalCost or math.huge) < (UnitDefs[best].metalCost or math.huge)
               or ((od.metalCost or 0) == (UnitDefs[best].metalCost or 0) and optID < best) then best = optID end
        end
    end
    return best
end


-- Site: the 6 open slots (3 columns x 2 rows of one lane's section) closest to an outer lane's builder, plus
-- up to 2 more open slots beside them for the nanos.  Nothing is reserved until the lab is queued.
-- opts (all optional): lanes = lane ids to look in, cols = columns of the block (default 3; 2 rows each).
function LT.PickSite(T, opts)
    local LC, best = T.LC, nil
    opts = opts or {}
    local cols = opts.cols or 3
    for _, laneID in ipairs(opts.lanes or LC.TRANS_LANES) do
        local b = LC.LaneBuilder(T.crew, laneID)
        local bxw, _, bzw = nil, nil, nil
        if b then bxw, _, bzw = Spring.GetUnitPosition(b.id) end
        if bxw then
            local lane = T.L.lanes[laneID]
            local at = {}                       -- at[row][k] = slot, open ones only
            for _, s in ipairs(lane.slots) do
                if s.state == "free" then at[s.row] = at[s.row] or {}; at[s.row][s.k] = s end
            end
            for k0 = LC.K_FIRST, LC.K_LAST - (cols - 1) do
                local slots, ok = {}, true
                for row = 1, 2 do
                    for k = k0, k0 + cols - 1 do
                        local s = at[row] and at[row][k]
                        if s then slots[#slots + 1] = s else ok = false end
                    end
                end
                if ok then
                    local wx, wz, bx, bz = 0, 0, 0, 0
                    for _, s in ipairs(slots) do wx, wz, bx, bz = wx + s.wx, wz + s.wz, bx + s.bx, bz + s.bz end
                    wx, wz, bx, bz = wx / #slots, wz / #slots, bx / #slots, bz / #slots
                    local d = math.sqrt((wx - bxw) ^ 2 + (wz - bzw) ^ 2)
                    if not best or d < best.d then
                        best = { d = d, lane = laneID, builder = b.id, slots = slots, wx = wx, wz = wz, bx = bx, bz = bz, k0 = k0 }
                    end
                end
            end
        end
    end
    if not best then return nil end
    -- Nano slots: open slots of that lane beside the block (columns k0-1 and k0+3 first), nearest to it.
    local inLab = {}
    for _, s in ipairs(best.slots) do inLab[s] = true end
    local cands = {}
    for _, s in ipairs(T.L.lanes[best.lane].slots) do
        if s.state == "free" and not inLab[s] then
            local beside = (s.k == best.k0 - 1 or s.k == best.k0 + cols) and 0 or 1
            cands[#cands + 1] = { s = s, beside = beside, d = math.sqrt((s.wx - best.wx) ^ 2 + (s.wz - best.wz) ^ 2) }
        end
    end
    table.sort(cands, function(a, b) if a.beside ~= b.beside then return a.beside < b.beside end return a.d < b.d end)
    best.nanos = {}
    for i = 1, math.min(2, #cands) do best.nanos[i] = cands[i].s end
    return best
end

-- Spot: the middle of the site, facing with the lab's long side along the line.
function LT.LabSpot(T, site)
    local LC = T.LC
    local wx, wz = site.wx, site.wz
    local ud = UnitDefs[T.labDefID]
    local xs, zs = (ud.xsize or 0) * 8, (ud.zsize or ud.ysize or 0) * 8
    local lx = LC.Rotate(1, 0, T.L.rot)                     -- the line's long axis in world space
    local base = T.BP.RotateFacing(0, T.L.rot)
    local good, rest = {}, {}
    for _, f in ipairs({ base, (base + 2) % 4, (base + 1) % 4, (base + 3) % 4 }) do
        local fx, fz = xs, zs
        if f % 2 == 1 then fx, fz = zs, xs end
        local fits = (lx ~= 0 and fx >= fz) or (lx == 0 and fz >= fx)
        if fits then good[#good + 1] = f else rest[#rest + 1] = f end
    end
    for _, f in ipairs(rest) do good[#good + 1] = f end
    if not T.spotLogged then
        T.spotLogged = true
        Spring.Echo(string.format("[LT] air lab %s footprint %dx%d elmos (facing 0), slot rectangle 192x128; facings %s",
            ud.name, xs, zs, table.concat(good, ",")))
    end
    for _, f in ipairs(good) do
        local x, z = T.BP.SnapToBuildGrid(T.labDefID, wx, wz, f)
        local y = Spring.GetGroundHeight(x, z) or 0
        local ok = Spring.TestBuildOrder(T.labDefID, x, y, z, f)
        if ok and ok ~= 0 then return x, z, f end
    end
    return nil
end

-- Seconds to build the lab with everything that can reach it, and whether the bank covers it by then.
function LT.LabPlan(T, res, x, z, builderID, defID)
    local lab = UnitDefs[defID or T.labDefID]
    local bp = (UnitDefs[Spring.GetUnitDefID(builderID) or -1] or {}).buildSpeed or 0
    local nanos = 0
    for _, n in ipairs(T.BP.NanosInRange(x, z) or {}) do
        local nd = UnitDefs[Spring.GetUnitDefID(n) or -1]
        if nd then bp = bp + (nd.buildSpeed or 0); nanos = nanos + 1 end
    end
    bp = math.max(bp, 1)
    local t = (lab.buildTime or lab.metalCost or 1000) / bp
    local cost = lab.metalCost or 0
    local avail = res.metal + res.metalIncome * t
    return { t = t, bp = bp, nanos = nanos, cost = cost, avail = avail, ok = avail >= cost,
             energyOk = (res.energy + res.energyIncome * t) >= (lab.energyCost or 0) }
end

local function UpdateWait(T, frame, res)
    local LC = T.LC
    -- SPINE_EARLY: the spine starts once the vehicle lab has its site, not when the first grid opens (a late air lab must not hold the army back)
    if (T.CFG.SPINE_EARLY or T.CFG.AIR_LAB == false) and T.spineMod and not T.spineOn and T.vpSite then X.StartSpine(T, frame) end
    if T.CFG.AIR_LAB == false then T.phase = "noair"; return end
    -- before EARLIEST_FRAME nothing is queued, but the site is still claimed when its lane runs low (a line that finishes before the lab's time
    -- used to eat every open slot of the lane: "no 6 open slots", no air lab, no grids, income flat for the rest of the game)
    local early = frame < T.CFG.EARLIEST_FRAME
    if T.waitUntil and frame < T.waitUntil then return end
    if T.site and not LC.LaneBuilder(T.crew, T.site.lane) then       -- its builder died: give the slots back
        for _, s in ipairs(T.site.slots) do s.state = "free" end
        for _, s in ipairs(T.site.nanos) do s.state = "free" end
        T.site = nil
    end
    -- The air lab (and with it the mex grids) goes on the outer lane AWAY from the enemy; the vehicle lab and the
    -- spine take the enemy-facing one.
    local site = T.site or LT.PickSite(T, { lanes = { T.awayLane } })
    if not site then
        if frame % 300 == 0 then Spring.Echo("[LT] " .. Clock(frame) .. " no 6 open slots (3x2) left in an outer lane") end
        return
    end
    local b = { id = site.builder }
    if not T.labDefID then
        T.labDefID = FindAirLabDef(b.id)
        if not T.labDefID then
            Spring.Echo("[LT] the outer con cannot place an air factory; transition off")
            T.phase = "off"
            return
        end
    end
    local x, z, f = LT.LabSpot(T, site)
    if not x then
        if frame % 300 == 0 then Spring.Echo("[LT] " .. Clock(frame) .. " no legal spot for the air lab yet") end
        return
    end
    local p = LT.LabPlan(T, res, x, z, b.id)
    if frame % T.CFG.LOG_EVERY == 0 then
        Spring.Echo(string.format("[LT] %s lab plan: BP %.0f (%d nanos) -> %.0fs; bank %d + %.1f/s x %.0fs = %.0f vs cost %d (%s)%s",
            Clock(frame), p.bp, p.nanos, p.t, res.metal, res.metalIncome, p.t, p.avail, p.cost,
            p.ok and "enough" or "short", p.energyOk and "" or "; energy short"))
    end
    local late = frame >= T.CFG.LATEST_FRAME
    -- Before the bank is ready the site is only a candidate, re-picked every tick near the con.  It is claimed
    -- early only when the lane is about to run out of open slots (the line would eat the site otherwise).
    if not T.site then
        local open = 0
        for _, s in ipairs(T.L.lanes[site.lane].slots) do if s.state == "free" then open = open + 1 end end
        if p.ok or late or open <= T.CFG.CLAIM_WHEN_OPEN then
            for _, s in ipairs(site.slots) do s.state = "reserved" end
            for _, s in ipairs(site.nanos) do s.state = "reserved" end
            T.site = site
            if not (p.ok or late) then
                Spring.Echo(string.format("[LT] %s lane %d is down to %d open slots: site held (6 + %d nano) until the bank is ready",
                    Clock(frame), site.lane, open, #site.nanos))
            end
        end
    end
    -- AIR_LAB_FLOAT: from EARLIEST_FRAME on the lab also goes down as soon as the metal bank has floated (>= AIR_LAB_FLOAT_FRAC of storage for AIR_LAB_FLOAT_FRAMES), besides the bank + income test (p.ok)
    local ready = p.ok
    if T.CFG.AIR_LAB_FLOAT then
        local frac = (res.metalStorage and res.metalStorage > 0) and res.metal / res.metalStorage or 0
        if early or frac < (T.CFG.AIR_LAB_FLOAT_FRAC or 0.25) then T.labFloatSince = nil
        else T.labFloatSince = T.labFloatSince or frame end
        ready = ready or (T.labFloatSince ~= nil and frame - T.labFloatSince >= (T.CFG.AIR_LAB_FLOAT_FRAMES or 90))
    end
    -- AIR_LAB_INCOME: from EARLIEST_FRAME on, metal income at this level is enough (the army share can keep the bank near zero, so the bank test never passes)
    if T.CFG.AIR_LAB_INCOME and not early and (res.metalIncomeS or res.metalIncome or 0) >= T.CFG.AIR_LAB_INCOME then ready = true end
    if early or not (ready or late) then return end
    -- AIR_LAB_AFTER_SPINE (needs clean-up A, 2026-11-29; user: "no other lab before the first 2 spine vehicle labs"): the air lab waits until the
    -- spine's first labs stand (slot_spine FirstLabsDone), at most until this frame
    if T.CFG.AIR_LAB_AFTER_SPINE and frame < T.CFG.AIR_LAB_AFTER_SPINE and T.spineMod and T.spineMod.FirstLabsDone and not T.spineMod.FirstLabsDone() then
        if frame - (T.labSpineLogF or -1e9) >= 900 then
            T.labSpineLogF = frame
            Spring.Echo(string.format("[LT] %s air lab ready, waits for the spine's first labs (until %s)", Clock(frame), Clock(T.CFG.AIR_LAB_AFTER_SPINE)))
        end
        return
    end
    -- 2026-11-27: ready by AIR_LAB_INCOME / AIR_LAB_FLOAT with the bank test (p.ok) failing used to queue the lab on the unclaimed candidate site:
    -- no T.site, so no nanos-first, its slots open to the line, and the finish handler crashed on T.site (eco_sim, cons-on-repeat opener: the
    -- transition broke at 5:13 and the eco froze on energy from ~11:30).  Claim it now.
    if not T.site then
        for _, s in ipairs(site.slots) do s.state = "reserved" end
        for _, s in ipairs(site.nanos) do s.state = "reserved" end
        T.site = site
    end
    -- GOV_AIR_LAB: while the share governor holds the eco pipeline paused (the army is starved of metal) the air lab waits, at most GOV_AIR_LAB_MAX frames
    if T.CFG.GOV_AIR_LAB and T.ecoPaused then
        T.labGovSince = T.labGovSince or frame
        if frame - T.labGovSince < (T.CFG.GOV_AIR_LAB_MAX or 3600) then return end
    end
    local ud = UnitDefs[T.labDefID]
    if T.CFG.AIR_LAB_NANOS_FIRST and T.site then      -- the lab's nanos first (they stand free), then the lab
        if T.airNanosFirst == nil then
            T.airNanosFirst, T.airNanosFrame = true, frame
            for i, sn in ipairs(T.site.nanos) do
                LC.QueueJob(T.crew, b.id, { name = "cornanotc", x = sn.wx, z = sn.wz, f = 0, tag = "labnano", urgent = (i == 1) })
            end
            T.labNanosPending = #T.site.nanos
            Spring.Echo(string.format("[LT] %s air lab: %d nanos first, then the lab", Clock(frame), T.labNanosPending))
        end
        if T.labNanosPending > 0 and frame - T.airNanosFrame < 1200 then return end
    end
    LC.QueueJob(T.crew, b.id, { name = ud.name, x = x, z = z, f = f, tag = "lab" })
    T.phase, T.labFrame = "lab", frame
    Spring.Echo(string.format("[LT] %s AIR LAB queued (%s) at (%d, %d) facing %d: %s; BP %.0f, %.0fs, bank %d income %.1f",
        Clock(frame), ud.name, x, z, f, late and "latest-frame fallback" or "bank covers the build", p.bp, p.t,
        res.metal, res.metalIncome))
end

-- ── Air cons ─────────────────────────────────────────────────────────────────

-- The bot's macro orders its starter-lab cons the same way (LT.OrderCon(WG, lab, def, frame)).
LT.OrderCon = CB.OrderCon

-- Idle nanos in reach of the lab guard it while it owes air cons (lowest priority; any hand-off takes them back).
-- While the line is unfinished only the lab's own two nanos do: the line's nanos stay free to help its builders
-- (a guarding nano builds nothing but the lab's air cons; a 6:00 log had every nano on the lab and 40% of the line open).
local function UpdateLabAssist(T, frame)
    if frame % 30 ~= 0 or not T.airLabID or T.CFG.AIR_LAB_NANO_ASSIST == false then return end
    local NANO = T.BP.NANO
    if not NANO then return end
    -- LAB_NANOS_FIRST_GRID: the lab's nanos are there to stand the first grid's nanos sooner, not to speed the air cons out
    local gridFirst = false
    if T.CFG.LAB_NANOS_FIRST_GRID and T.firstGrid and not T.firstGrid.done then
        for _, it in ipairs(T.firstGrid.queue) do
            if it.cls == "nano" and it.act ~= "reclaim" and not (it.built or it.status == "built" or it.status == "skipped") then gridFirst = true; break end
        end
    end
    if T.airConsOrdered > 0 and not gridFirst and Spring.GetUnitDefID(T.airLabID) then
        local x, _, z = Spring.GetUnitPosition(T.airLabID)
        local lineBuilt = T.LC.SlotsRemaining(T.L) == 0
        for _, n in ipairs(T.BP.NanosInRange(x, z) or {}) do
            if lineBuilt or T.labNanoIDs[n] then
                local idle = NANO.Assignment(n) == nil and not (Spring.GetUnitIsBuilding and Spring.GetUnitIsBuilding(n))
                if (idle or T.airLabNanos[n]) and NANO.Guard(NANO.PRIO.BALANCE, n, T.airLabID) then T.airLabNanos[n] = true end
            elseif T.airLabNanos[n] then
                local a = NANO.Assignment(n)
                if a and a.target == T.airLabID and a.prio == NANO.PRIO.BALANCE then NANO.Release(n) end
                T.airLabNanos[n] = nil
            end
        end
    else
        for n in pairs(T.airLabNanos) do
            local a = NANO.Assignment(n)
            if a and a.target == T.airLabID and a.prio == NANO.PRIO.BALANCE then NANO.Release(n) end
            T.airLabNanos[n] = nil
        end
    end
end

local StartSpine      -- defined with the spine glue below

-- ── The jobs ─────────────────────────────────────────────────────────────────
-- Every job that wants an air con is registered here; con_broker hands the cons out in priority order.  A job's logic (what to
-- build, where) lives in its module under line_transition/ (X.jobs.<name>); the broker owns WHICH con does it, the reserve, and
-- the cons' return to the pool.  To add a job: write X.jobs.<name> = function(T, cb) CB.AddJob(cb, {...}) end in a module and add
-- its name to JOB_ORDER (see the header of con_broker.lua).

RegisterJobs = function(T)
    local cb = T.CB
    T.IsT2 = function(defID) return IsT2Con(T, defID) end
    cb.hooks.reserve = function(frame, res) KeepAirConReserve(T, frame, res) end
    cb.hooks.before = function() SetReserves(T) end
    local function CanBuildDef(name)
        return function(id)
            local ud = UnitDefNames[name]
            return ud and T.BP.CanBuild(Spring.GetUnitDefID(id), ud.id) or false
        end
    end

    for _, name in ipairs(JOB_ORDER) do
        -- (NC_LINE_CONSOLIDATE: the line's wind consolidation runs beside the nano columns -- its job too)
        local keep = T.CFG.NC_LINE_CONSOLIDATE and name == "consolidate"
        if not (T.CFG.NANO_COLS and NC_REPLACES[name]) or keep then X.jobs[name](T, cb) end
    end
end

local function UpdateGrids(T, frame, res)
    local NC = T.CFG.NANO_COLS          -- the nano-column block instead of the mex grids (line_transition/nano_cols)
    if not NC then
        AuditGrids(T, frame)
        UpdateRecovery(T, frame)
    end
    UpdateLineRecovery(T, frame)
    UpdateSecondLab(T, frame, res)
    UpdateT2BotLab(T, frame, res)
    UpdateRezLab(T, frame, res)
    X.UpdateSpamLab(T, frame, res)
    X.UpdateScoutLabs(T, frame, res)
    X.UpdateLaneAirLabs(T, frame, res)
    X.UpdateRadarRing(T, frame, res)
    UpdateLineDecoy(T, frame, res)
    if NC then X.UpdateNanoCols(T, frame, res) end
    if not NC then UpdateEligibility(T, frame) end
    if not NC then UpdateNanoCrew(T, frame) end
    if not T.firstGridOK and T.firstGrid then
        local st, n, done = T.firstGrid, 0, 0
        for _, it in ipairs(st.queue) do
            n = n + 1
            if it.status == "built" or it.status == "skipped" or it.built then done = done + 1 end
        end
        local GS = T.CFG.GRID_START
        if GS then
            if st.done or #st.nanoUnitIDs >= (GS.nanos or 1) then LiftAirConCap(T, string.format("the first grid's first nano stands (%d eco before it)", GS.eco or 4))
            elseif GS.wait and T.firstGridFrame and frame - T.firstGridFrame >= GS.wait then LiftAirConCap(T, string.format("the first grid had %ds and no nano yet", math.floor(GS.wait / 30))) end
        elseif st.done or (n > 0 and done / n >= T.CFG.AIR_CON_CAP_UNTIL) then
            LiftAirConCap(T, string.format("first grid %d%% built", n > 0 and math.floor(100 * done / n) or 100))
        end
    end
    -- every job's build sessions run now (grids, retrofits, fusions, silos, cells, the second lab); a finished one frees its con
    CB.RunSessions(T.CB, frame, res)
    if not NC then
        local gridsPaused = T.ecoPaused and not T.CFG.GOV_KEEP_GRIDS
        if not gridsPaused then UpdateGridHelpers(T, frame) end
        if not gridsPaused then ReleaseCandidates(T, frame, res) end
        CheckCapPressure(T, res, frame)
        if not T.ecoPaused then
            UpdateRetrofits(T, frame, res)
            UpdateT2TopUp(T, frame, res)
            UpdateT2Deferred(T, frame)
            UpdateIdleCons(T, frame, res)
            UpdateConsolidation(T, frame, res)
        end
        if frame % T.CFG.RECLAIM_EVERY == 0 then UpdateWindReclaim(T) end
        UpdateSpendPressure(T, res)
    elseif T.CFG.NC_LINE_CONSOLIDATE then
        -- NC_LINE_CONSOLIDATE (2026-11-27, user: "Wind never seemed to consolidate.  It is supposed to eat wind when it is near unit cap"): the nano
        -- columns' mode skipped the line's cap pressure, so its ~750 winds were never consolidated (wind blocks -> fusions / mohos, T2 cons) nor
        -- reclaimed near the cap (game 6: 3000 units at 17:00, income flat after)
        CheckCapPressure(T, res, frame)
        if T.consolidateOn and not T.ecoPaused then UpdateConsolidation(T, frame, res) end
        if frame % T.CFG.RECLAIM_EVERY == 0 then UpdateWindReclaim(T) end
    end
    -- hand the cons out, ask the labs for what is short (T1: the reserve; T2: the jobs' `produce`)
    CB.Update(T.CB, frame, res, true)
    X.UpdateAirConRecovery(T, frame, res)
    -- an order older than AIR_CON_TIMEOUT is forgotten only if the air lab no longer has it queued: a deep queue (30 cons ordered at
    -- once) takes longer than the timeout to work off, and forgetting orders that are still queued made the labs order the same cons again
    if #T.orders > 0 and frame - T.orders[1] > T.CFG.AIR_CON_TIMEOUT then
        local queued = 0
        if T.airConDefID and Spring.GetFactoryCommands then
            for _, lab in ipairs(X.AirConLabs(T)) do      -- every T1 air lab that makes cons (AIR_CON_LABS)
                for _, c in ipairs(Spring.GetFactoryCommands(lab, -1) or {}) do
                    if c.id == -T.airConDefID then queued = queued + 1 end
                end
            end
        end
        while #T.orders > 0 and frame - T.orders[1] > T.CFG.AIR_CON_TIMEOUT and T.airConsOrdered > queued do
            Spring.Echo("[LT] an air con order never came out; forgetting it")
            AirConOrderDone(T)
        end
        -- (still queued: re-date the oldest so the check is not repeated every frame)
        if #T.orders > 0 and frame - T.orders[1] > T.CFG.AIR_CON_TIMEOUT then T.orders[1] = frame - T.CFG.AIR_CON_TIMEOUT + 300 end
    end
    UpdateLabAssist(T, frame)
end

-- ── Spine (TILE_BOT's unit production, hosted here) ──────────────────────────────────────────────────────────
-- What the spine borrows (see SPINE_BRIEF.md): constructors from the air-con pool, a way to reserve grid cells, the
-- unit-cap test, and a lab.  Its stack of 480-cell blueprints lies on the grid lattice (anchored on the first grid
-- cell), is reserved when the air lab finishes (before any grid cell is seeded), and cell 1 opens when the vehicle
-- lab stands.  Everything unit-related lives in bar_framework/spine.lua.

-- Metal value of our finished ground army (armed, mobile, non-air, non-builder).  Gates the T2 labs.
local function SpineGroundArmyValue(T)
    if T.frame - (T.groundAVFrame or -1e9) < 15 then return T.groundAV or 0 end
    local total = 0
    for _, uid in ipairs(UQ.snapshot(T.teamID).ids) do
        local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
        if d and not d.isBuilder and not d.isFactory and not d.canFly
           and (d.speed or 0) > 0 and d.weapons and #d.weapons > 0
           and not Spring.GetUnitIsBeingBuilt(uid) then
            total = total + (d.metalCost or 0)
        end
    end
    T.groundAV, T.groundAVFrame = total, T.frame
    return total
end

-- The first three grids are at least 70% built (retrofit eligible): from here the spine releases nanos for 100% army.
local function SpineMexGridsReady(T)
    local n = 0
    for _ in pairs(T.gridFinished) do n = n + 1 end
    return n >= 3
end

local function FacingFor(dx, dz)          -- Spring facing: 0 south (+z), 1 east, 2 north, 3 west
    if dz > 0 then return 0 elseif dz < 0 then return 2 elseif dx > 0 then return 1 end
    return 3
end

-- The second vehicle lab runs the vehicle-lab code on a VIEW of T: its vp* fields live in T.vp2* (vpSite -> vp2Site ...), everything else is T's.
local VP_KEYS = { vpSite = true, vpPhase = true, vpID = true, vpBuildID = true, vpTries = true, vpFrame = true, vpDefID = true, vpSpotLogged = true, vpDoneFrame = true, vpNanosPending = true }
local function Vp2(T)
    if rawget(T, "vp2View") then return T.vp2View end
    local V = setmetatable({}, {
        __index = function(_, k)
            if k == "vpIsSecond" then return true elseif k == "vpTag" then return "vp2" end
            if VP_KEYS[k] then return T["vp2" .. k:sub(3)] end
            return T[k]
        end,
        __newindex = function(_, k, v)
            if VP_KEYS[k] then T["vp2" .. k:sub(3)] = v else T[k] = v end
        end })
    T.vp2View = V
    return V
end

-- The outer lane the vehicle lab goes on: the one the air lab did not take.
-- The vehicle lab's lane: the outer lane that faces the enemy (needs a builder on it before a site can be claimed).
local function VpLane(T)
    return T.enemyLane
end

-- Spine geometry: cell 1 sits directly in front of the vehicle lab (just outside the line, on the lab's side), so the
-- lab's two nanos reach it; the labs face away from the line and the stack of cells runs PARALLEL to the line.
-- Returns { geo, baseX, baseZ } (base = one cell behind cell 1) or nil.
local function SpineGeo(T, dbx, behind)
    local SPINE, LC = T.spineMod, T.LC
    local lane = VpLane(T)
    if not lane then return nil end
    local out = (lane == 3) and 1 or -1                           -- b-z outward: lane 3 south of the line, lane 4 north
    if behind then out = -out end                                 -- the second spine: the far side of the line, away from the enemy
    local bx = (T.vpSite and T.vpSite.bx or (LC.X0 + 64 * 8)) + (dbx or 0)       -- the lab's place along the line (dbx: the second spine's offset along it)
    local bz = out > 0 and (LINE_BOX.z1 + T.CFG.SPINE_GAP + HALF_GRID) or (LINE_BOX.z0 - T.CFG.SPINE_GAP - HALF_GRID)
    local cx, cz = LC.World(T.L, bx, bz)
    cx, cz = math.floor(cx / 16 + 0.5) * 16, math.floor(cz / 16 + 0.5) * 16
    local fx, fz = LC.Rotate(0, out, T.L.rot)                     -- front: away from the line
    local sx, sz = LC.Rotate(1, 0, T.L.rot)                       -- stack: along the line
    local geo = SPINE.GeometryFor(fx, fz, sx, sz)
    local C = T.BP.GRID_SPACING
    local baseX, baseZ = cx - fx * C, cz - fz * C
    for n = 1, 3 do
        local ax, az = SPINE.CellAnchor(geo, baseX, baseZ, n)
        if ax < 240 or az < 240 or ax > T.L.mapX - 240 or az > T.L.mapZ - 240 then return nil end
    end
    return { geo = geo, baseX = baseX, baseZ = baseZ }
end

-- GRID pull point: the value-weighted centre of our attacking groups (army_groups' records: where the army is fighting), remembered for
-- memS seconds after they last stood; nil when none (slot_spine then heads for the enemy's build power).
local function SpinePullPoint(T, memS)
    local AG = T.WG and T.WG.ArmyGroups
    local sx, sz, w = 0, 0, 0
    for _, r in ipairs((AG and AG.Groups and AG.Groups()) or {}) do
        if r.id ~= 0 and r.cx and (r.value or 0) > 0 then sx, sz, w = sx + r.cx * r.value, sz + r.cz * r.value, w + r.value end
    end
    if w > 0 then T.spinePull = { x = sx / w, z = sz / w, frame = T.frame or 0 } end
    local p = T.spinePull
    if p and (T.frame or 0) - p.frame <= (memS or 60) * 30 then return p.x, p.z end
    return nil
end

-- Is world point (x, z) on the nano-column block's strip (its width + pad, along any row)?
local function OnNanoCols(T, x, z, pad, bounded)
    local nc = T.nc
    local L = nc and not nc.off and nc.L
    if not L then return false end
    local rx, rz = x - L.ox, z - L.oz
    local c = rx * L.vx + rz * L.vz
    if bounded and nc.extent then
        local a = rx * L.ux + rz * L.uz
        if a < nc.extent.a0 - (pad or 0) or a > nc.extent.a1 + (pad or 0) then return false end
    end
    return c >= -(pad or 0) and c <= L.width + (pad or 0)
end

-- The host environment of a slot_spine instance (the first spine, and the second one: line_transition/spine2.lua).
local function SpineEnv(T, g)
    return {
        BP_PLACER = T.BP, NANO = T.BP.NANO, blueprints = T.spineBPs,
        baseX = g.baseX, baseZ = g.baseZ, mapX = T.L.mapX, mapZ = T.L.mapZ,
        geo = g.geo, GroundOnly = true,        -- built by the vehicle lab's ground cons only, never by air cons
        EarlyCons = T.CFG.SPINE_EARLY_CONS,    -- one ground con until cell 1 is built
        AnchorKey   = Key,
        Reserve     = function(key) T.assigned[key] = true end,
        CellOK      = function(ax, az) return not InsideLine(T, ax, az) end,
        TakeCon     = function(defID, t1Only) return SpineTakeCon(T, defID, t1Only) end,
        ReturnCon   = function(uid) SpineReturnCon(T, uid) end,
        QueueAirCon = function() QueueAirCon(T, T.frame) end,
        DeferStop   = function(uid) T.pendingStops[#T.pendingStops + 1] = { id = uid, fire = T.frame + 30 } end,
        CapPressure = function()
            local left = LEDGER.CapLeft(T.teamID)
            return (left and left <= CapSlack(T, T.CFG.CONSOLIDATE_SLACK)) and true or false
        end,
        Threat      = function()
            local mb = T.WG and T.WG.MetalBot
            if not mb then return nil, 0 end
            return mb.urgency, mb.threats and #mb.threats or 0
        end,
        Safe            = function(x, z, r) return not ThreatNear(T, x, z, r) end,    -- slot_spine REBUILD_NANOS
        MexGridsReady   = function() return SpineMexGridsReady(T) end,
        GroundArmyValue = function() return SpineGroundArmyValue(T) end,
        -- slot_spine GRID (the forward spine, 2026-11-23): where home and the enemy are, what pulls the growth, ground it must keep off
        Home        = function()
            local mb = T.WG and T.WG.MetalBot
            if mb and mb.homeX then return mb.homeX, mb.homeZ end
            return nil
        end,
        Foe         = function()                 -- the enemy's build power when known, else its base
            local mb = T.WG and T.WG.MetalBot
            if mb and mb.enemyBP and mb.enemyBP.x then return mb.enemyBP.x, mb.enemyBP.z end
            if mb and mb.foeX then return mb.foeX, mb.foeZ end
            return nil
        end,
        PullPoint   = function(memS) return SpinePullPoint(T, memS) end,
        TakeConHard = function(defID) return X.SpineTakeConHard and X.SpineTakeConHard(T, defID) or nil end,
        -- slot_spine PARK_FRONT: where units are needed now -- a raid at home we are defending (mb.raid's groups, value-weighted), else the
        -- front our attacking groups fight at, else the enemy's build power
        ReinforcePoint = function()
            local mb = T.WG and T.WG.MetalBot
            local f = T.frame or 0
            local r = mb and mb.raid
            if r and r.frame and f - r.frame <= 300 and r.groups and #r.groups > 0 then
                local sx, sz, w = 0, 0, 0
                for _, g in ipairs(r.groups) do
                    local v = math.max(1, g.value or 1)
                    if g.x then sx, sz, w = sx + g.x * v, sz + g.z * v, w + v end
                end
                if w > 0 then return sx / w, sz / w, "raid at home" end
            end
            local px, pz = SpinePullPoint(T, 60)
            if px then return px, pz, "front" end
            if mb and mb.enemyBP and mb.enemyBP.x then return mb.enemyBP.x, mb.enemyBP.z, "enemy" end
            return nil
        end,
        -- (bounded, OFFSHOOTS: only along the strip's predicted length -- an offshoot may stand past its far end)
        GridCellOK  = function(x, z, bounded) return not OnNanoCols(T, x, z, 336, bounded) end,
        -- slot_spine GRID LEAP (2026-11-24): fly a spine nano to (x, z) with the unit side's air lift (WG.AirLift); false when there is none
        Lift        = function(uid, x, z, key)
            local L = T.WG and T.WG.AirLift
            if not (L and L.Request) then return false end
            L.Request(uid, x, z, 10, key)
            return true
        end,
        LiftBusy    = function(uid) local L = T.WG and T.WG.AirLift; return L and L.Busy and L.Busy(uid) or false end,
        -- slot_spine CON_PLAN (2026-11-26): ask lab `labID` (not one of the spine's) for one con of `conName` ahead of its queue (lab_orders, high
        -- tier, renewed by the caller); false when there is no lab_orders
        RequestCon  = function(key, conName, labID)
            local LO = T.WG and T.WG.LabOrders
            if not (LO and LO.Request) then return false end
            LO.Request(key, { picks = { conName }, n = 1, tier = "high", require = false, budget = false,
                              where = function(lab) return lab.id == labID end })
            return true
        end,
        OnGridCell  = function(x, z) T.spineBoxes = T.spineBoxes or {}; T.spineBoxes[#T.spineBoxes + 1] = { x = x, z = z } end,
        -- slot_spine OFFSHOOTS (2026-11-25): the base's predicted final outline as world boxes -- the line's box (its grown rows included) and the
        -- nano-column strip at its predicted full length -- and whether the strip is known yet (second value)
        BaseOutline = function()
            local out = {}
            if T.lineBox then local b = T.lineBox; out[#out + 1] = { x0 = b.x0, x1 = b.x1, z0 = b.z0, z1 = b.z1, name = "line" } end
            local nc = T.nc
            local L = nc and not nc.off and nc.L
            local e = nc and nc.extent
            if L and e then
                local xs, zs = {}, {}
                for _, ac in ipairs({ { e.a0, 0 }, { e.a1, 0 }, { e.a0, L.width }, { e.a1, L.width } }) do
                    local x, z = L.World(ac[1], ac[2])
                    xs[#xs + 1], zs[#zs + 1] = x, z
                end
                out[#out + 1] = { x0 = math.min(unpack(xs)), x1 = math.max(unpack(xs)), z0 = math.min(unpack(zs)), z1 = math.max(unpack(zs)), name = "nanocols" }
            end
            return out, (L and e) and true or false
        end,
        -- area_defence's approach map (main area) and threat list (mb.defence: unit widget)
        Approach       = function() local mb = T.WG and T.WG.MetalBot; return mb and mb.defence and mb.defence.approach or nil end,
        DefenceThreats = function() local mb = T.WG and T.WG.MetalBot; return mb and mb.defence and mb.defence.list or nil end,
    }
end
X.SpineGeo, X.SpineEnv = SpineGeo, SpineEnv
X.SpineGroundArmyValue, X.SpineMexGridsReady = SpineGroundArmyValue, SpineMexGridsReady

StartSpine = function(T, frame)
    local SPINE = T.spineMod
    if T.spineOn or not (SPINE and T.spineBPs and T.spineBPs.T1) then return end
    local g = SpineGeo(T)
    if not g then
        Spring.Echo("[LT] spine: no room in front of the vehicle lab; spine off")
        T.spineMod = nil
        return
    end
    -- Every cell and exit lane of the stack: grid cells must keep off them (their own lattice differs).
    T.spineBoxes = {}
    for n = 1, 2 * SPINE.CFG.STACK_HALF + 1 do
        local ax, az = SPINE.CellAnchor(g.geo, g.baseX, g.baseZ, n)
        local lx, lz = SPINE.LaneAnchor(g.geo, g.baseX, g.baseZ, n)
        T.spineBoxes[#T.spineBoxes + 1] = { x = ax, z = az }
        T.spineBoxes[#T.spineBoxes + 1] = { x = lx, z = lz }
    end
    SPINE.Init(SpineEnv(T, g))
    -- lab_controller reads WG.Spine.  The widget's WG is passed in: a module included with VFS.Include does not
    -- see the widget environment's globals (a bare WG was nil in the real game and killed this function here).
    if T.WG then CH.Publish(T.WG, "Spine", SPINE) end
    SPINE.Start(frame, { deferOpen = true })
    if SPINE.GridPlan and SPINE.GCfg and SPINE.GCfg() then
        -- GRID: the lattice's first rows straight on (blocks add their own box as they open, env.OnGridCell) instead of the stacked cells
        T.spineBoxes = SPINE.GridPlan(6)
    end
    if T.CFG.VP2 and SPINE.SetOpenAfter then SPINE.SetOpenAfter(math.huge) end      -- the first block waits for the second vehicle lab (UpdateSpineOpen)
    -- SPINE_AT_VP (needs clean-up A, 2026-11-29): with VP2 off the spine still waits for the line's vehicle lab (its con comes from it), and opens
    -- the moment it stands (UpdateSpineOpen: no VP2, no delay); without this the early metal float opened 4 blocks at 1:32 that no con served
    if T.CFG.SPINE_AT_VP and not T.CFG.VP2 and SPINE.SetOpenAfter then SPINE.SetOpenAfter(math.huge) end
    T.spineOn = true
    -- the spine's ground cons are a broker pool (C2): the sink / the line decoy labs borrow them through CB.TakeAny and give them back by owner
    local SM = T.spineMod
    if SM.SpendCapacity then LEDGER.Register(T.WG, "spine", { capacity = function() return (SM.SpendCapacity()) end,      -- what its nanos can spend
                                                         energyPerMetal = SM.EnergyPerMetal and function() return SM.EnergyPerMetal() end or nil }) end   -- ... and its comp's E per metal
    if SM.PoolTake then            -- (the older spine.lua of LINE_CLICK_v16 / LINE_BOMB has no pool API)
        CB.AddPool(T.CB, "spine-ground", {
            take  = function(owner, req) return SM.PoolTake(owner, req) end,
            give  = function(uid, owner) SM.PoolGive(uid, owner) end,
            count = function() return SM.PoolCount() end })
    end
    local c1x, c1z = SPINE.CellAnchor(g.geo, g.baseX, g.baseZ, 1)
    Spring.Echo(string.format("[LT] %s spine: cell 1 at (%d, %d) in front of the vehicle lab, front (%d, %d), stack along (%d, %d)",
        Clock(frame), c1x, c1z, g.geo.dx, g.geo.dz, g.geo.px, g.geo.pz))
    -- The vehicle lab can already stand (air lab finished late): hand it over now.
    if T.vpID and Spring.GetUnitDefID(T.vpID) then
        SPINE.AdoptLab(T.vpID, Spring.GetUnitDefID(T.vpID), T.CFG.VP_CONS)
        T.spineOpenWanted = true                    -- UpdateSpineOpen opens the first block (after VP2 + SPINE_DELAY_S when VP2 is on)
    end
    if T.vp2ID and Spring.GetUnitDefID(T.vp2ID) then
        SPINE.AdoptLab(T.vp2ID, Spring.GetUnitDefID(T.vp2ID), T.CFG.VP_CONS)
    end
end
X.StartSpine = StartSpine   -- grid_core opens the spine once the first grid stands

-- ── Vehicle lab: 4 slots (2x2) + 2 nanos on the outer lane the air lab did not take ─────────────────────────────

-- Spot: the middle of the 2x2 block, facing outward (toward the lane's corridor, which the lab's units leave by).
local function VpSpot(T, site)
    local out = (site.lane == 3) and 1 or -1            -- b-z outward: lane 3 is south of the line, lane 4 north
    local ox, oz = T.LC.Rotate(0, out, T.L.rot)
    local face = FacingFor(ox, oz)
    if not T.vpSpotLogged then
        T.vpSpotLogged = true
        local ud = UnitDefs[T.vpDefID]
        Spring.Echo(string.format("[LT] vehicle lab %s footprint %dx%d elmos, 2x2 slot block 128x128; facing %d (outward)",
            ud.name, (ud.xsize or 0) * 8, (ud.zsize or ud.ysize or 0) * 8, face))
    end
    for _, f in ipairs({ face, (face + 2) % 4, (face + 1) % 4, (face + 3) % 4 }) do
        local x, z = T.BP.SnapToBuildGrid(T.vpDefID, site.wx, site.wz, f)
        local y = Spring.GetGroundHeight(x, z) or 0
        local ok = Spring.TestBuildOrder(T.vpDefID, x, y, z, f)
        if ok and ok ~= 0 then return x, z, f end
    end
    return nil
end

local function ReleaseVpSite(T)
    if not T.vpSite then return end
    for _, s in ipairs(T.vpSite.slots) do s.state = "free" end
    for _, s in ipairs(T.vpSite.nanos) do s.state = "free" end
    T.vpSite = nil
end

-- Queued backwards from the deadline: it must be FINISHED by VP_DONE_FRAME, so it starts when
-- frame >= deadline - build time (with everything that reaches it) - margin.  Always after the air lab is queued.
local function UpdateVehicleLab(T, frame, res)
    if T.vpPhase ~= "wait" or T.phase == "off" then return end
    local LC = T.LC
    if T.vpSite and not LC.LaneBuilder(T.crew, T.vpSite.lane) then ReleaseVpSite(T) end
    if not T.vpSite then
        local lane = VpLane(T)
        local site = lane and LT.PickSite(T, { lanes = { lane }, cols = T.CFG.VP_COLS })
        if not site then
            if frame % 300 == 0 and lane and LC.LaneBuilder(T.crew, lane) then
                local open = 0
                for _, s in ipairs((lane and T.L.lanes[lane] or { slots = {} }).slots) do if s.state == "free" then open = open + 1 end end
                Spring.Echo(string.format("[LT] %s no open 2x2 block on lane %s (builder %s, %d open slots) for the vehicle lab yet",
                    Clock(frame), tostring(lane), LC.LaneBuilder(T.crew, lane or 0) and "yes" or "no", open))
            end
            return
        end
        for _, s in ipairs(site.slots) do s.state = "reserved" end
        for _, s in ipairs(site.nanos) do s.state = "reserved" end
        T.vpSite = site
    end
    local site = T.vpSite
    local ud = UnitDefNames[T.CFG.VP_NAME]
    local bdef = Spring.GetUnitDefID(site.builder)
    if not ud or not (bdef and T.BP.CanBuild(bdef, ud.id)) then
        Spring.Echo("[LT] the lane's con cannot place " .. T.CFG.VP_NAME .. "; vehicle lab off")
        ReleaseVpSite(T)
        T.vpPhase = "off"
        return
    end
    T.vpDefID = ud.id
    local x, z, f = VpSpot(T, site)
    if not x then
        if frame % 300 == 0 then Spring.Echo("[LT] " .. Clock(frame) .. " no legal spot for the vehicle lab yet") end
        return
    end
    local p = LT.LabPlan(T, res, x, z, site.builder, T.vpDefID)
    local fire = T.CFG.VP_DONE_FRAME - math.floor(p.t * 30) - T.CFG.VP_MARGIN
    local nanosFirst = T.CFG.VP_NANOS_FIRST and not T.vpIsSecond
    if nanosFirst then fire = fire - T.CFG.NANOS_FIRST_LEAD end
    if T.vpIsSecond then                         -- VP2: VP2_AFTER_S after the first stands, and once the bank covers it (or 60 s later regardless)
        fire = T.vp2Earliest and math.max(T.vp2Earliest, T.CFG.VP2_MIN_FRAME) or math.huge
        if frame >= fire and not p.ok and frame < fire + 3600 then return end
    end
    if T.CFG.VP_WAIT_AIR_LAB and not T.labFrame then return end            -- the site is held; the air lab goes first (VP_WAIT_AIR_LAB)
    if frame % T.CFG.LOG_EVERY == 0 then
        Spring.Echo(string.format("[LT] %s vehicle lab plan: BP %.0f (%d nanos) -> %.0fs; start at %s for done by %s; bank %d",
            Clock(frame), p.bp, p.nanos, p.t, Clock(math.max(fire, 0)), Clock(T.CFG.VP_DONE_FRAME), res.metal))
    end
    if frame < fire then return end
    if nanosFirst then      -- the lab's nanos first: the lane's con places them, the lab follows once they stand (or 40 s later)
        if T.vpNanosPending == nil then
            T.vpNanosPending, T.vpNanosFrame = 0, frame
            for i, sn in ipairs(site.nanos) do
                LC.QueueJob(T.crew, site.builder, { name = "cornanotc", x = sn.wx, z = sn.wz, f = 0, tag = "vpnano", urgent = (i == 1) })
                T.vpNanosPending = T.vpNanosPending + 1
            end
            Spring.Echo(string.format("[LT] %s vehicle lab: %d nanos first, then the lab", Clock(frame), T.vpNanosPending))
        end
        if T.vpNanosPending > 0 and frame - (T.vpNanosFrame or frame) < 1200 then return end
    end
    -- urgent: the lane's con drops the slot it is on (it was seen stuck on one) and goes straight to the lab.
    LC.QueueJob(T.crew, site.builder, { name = ud.name, x = x, z = z, f = f, tag = T.vpTag or "vp", urgent = true })
    T.vpPhase, T.vpFrame = "lab", frame
    Spring.Echo(string.format("[LT] %s VEHICLE LAB queued (%s) at (%d, %d) facing %d; BP %.0f, %.0fs, bank %d income %.1f%s",
        Clock(frame), ud.name, x, z, f, p.bp, p.t, res.metal, res.metalIncome, p.ok and "" or " (bank short)"))
end

-- ── Job results: lab, then its nanos ────────────────────────────────────────

-- Called by line_crew when a job's frame appears: every nano in reach goes onto the lab (the vehicle lab was built
-- by its con alone while the nanos worked on other jobs).
function LT.OnJobStarted(T, j)
    if j.tag == "vp2" then j.tag = "vp"; LT.OnJobStarted(Vp2(T), j); j.tag = "vp2"; return end
    if j.tag == "t2bot" then T2BotJobStarted(T, j); return end
    if j.tag == "rezlab" then RezLabJobStarted(T, j); return end
    if j.tag == "spamlab" then X.SpamLabJobStarted(T, j); return end
    if X.SCOUT_LAB_TAGS[j.tag] then X.ScoutLabJobStarted(T, j); return end
    if X.IsLaneAirLabTag(j.tag) then X.LaneAirLabJobStarted(T, j); return end
    if j.tag ~= "lab" and j.tag ~= "vp" then return end
    local NANO = T.BP.NANO
    if not (NANO and j.unitID) then return end
    local x, _, z = Spring.GetUnitPosition(j.unitID)
    if not x then return end
    local n = 0
    local prio = (j.tag == "vp" and T.CFG.VP_RUSH and NANO.PRIO.VP) or NANO.PRIO.HANDOFF
    if j.tag == "vp" then T.vpBuildID = j.unitID end
    for _, nid in ipairs(T.BP.NanosInRange(x, z) or {}) do
        if NANO.Assist(prio, nid, j.unitID) then n = n + 1 end
    end
    Spring.Echo(string.format("[LT] %s %s frame up: %d nano(s) assisting", Clock(T.frame), j.tag == "vp" and "vehicle lab" or "air lab", n))
end

-- Called by line_crew when a job ends.
function LT.OnJobDone(T, j, state)
    if j.tag == "vp2" then j.tag = "vp"; LT.OnJobDone(Vp2(T), j, state); j.tag = "vp2"; return end
    if j.tag == "vp2nano" then j.tag = "vpnano"; LT.OnJobDone(Vp2(T), j, state); j.tag = "vp2nano"; return end
    if j.tag == "t2bot" or j.tag == "t2bnano" then T2BotJobDone(T, j, state); return end
    if j.tag == "rezlab" or j.tag == "rzlnano" then RezLabJobDone(T, j, state); return end
    if j.tag == "spamlab" or j.tag == "slnano" then X.SpamLabJobDone(T, j, state); return end
    if X.SCOUT_LAB_TAGS[j.tag] then X.ScoutLabJobDone(T, j, state); return end
    if X.IsLaneAirLabTag(j.tag) then X.LaneAirLabJobDone(T, j, state); return end
    if j.tag == "lab" then
        if state ~= "done" then
            T.labTries = T.labTries + 1
            Spring.Echo(string.format("[LT] air lab job %s (try %d)", state, T.labTries))
            -- never "off": a bot with no air lab has no grids and the game is lost.  Try again, waiting longer after each failure.
            T.phase = "wait"
            T.waitUntil = T.frame + math.min(T.labTries, 4) * 600
            -- Give the slots back to the line; the next try picks a fresh site.
            for _, s in ipairs(T.site.slots) do s.state = "free" end
            for _, s in ipairs(T.site.nanos) do s.state = "free" end
            T.site = nil
            return
        end
        T.airLabID, T.phase = j.unitID, "grids"
        T.airConDefID = FindAirConDef(T.labDefID)
        Spring.Echo(string.format("[LT] %s AIR LAB finished (%d); %.0fs after it was queued", Clock(T.frame), j.unitID,
            (T.frame - (T.labFrame or T.frame)) / 30))
        -- Two nanos on the open slots beside the lab, on the same con.
        local LC = T.LC
        if not T.airNanosFirst then
            for _, s in ipairs(T.site.nanos) do
                LC.QueueJob(T.crew, T.site.builder, { name = "cornanotc", x = s.wx, z = s.wz, f = 0, tag = "labnano" })
            end
            if #T.site.nanos < 2 then Spring.Echo("[LT] only " .. #T.site.nanos .. " open slot(s) for lab nanos") end
            T.labNanosPending = #T.site.nanos
        end
        if T.labNanosPending == 0 and not T.CFG.GRID_START then LiftAirConCap(T, "no lab nanos to wait for") end
        local lx, _, lz = Spring.GetUnitPosition(T.airLabID)
        if T.airConDefID and lx then
            if T.CFG.NANO_COLS then X.OpenNanoCols(T, T.frame) else OpenFirstGrid(T, T.frame, lx, lz) end
            for _ = 1, 1 + T.CFG.AIR_CON_RESERVE do QueueAirCon(T, T.frame) end
        else
            Spring.Echo("[LT] the air lab has no air constructor to build")
        end
    elseif j.tag == "labnano" then
        Spring.Echo(string.format("[LT] %s lab nano %s", Clock(T.frame), state))
        if state == "done" and j.unitID then T.labNanoIDs[j.unitID] = true end
        T.labNanosPending = math.max(0, (T.labNanosPending or 1) - 1)
        if T.labNanosPending == 0 and not T.CFG.GRID_START then LiftAirConCap(T, "the air lab's nanos are up") end
    elseif j.tag == "vp" then
        if state ~= "done" then
            T.vpTries = T.vpTries + 1
            Spring.Echo(string.format("[LT] vehicle lab job %s (try %d)", state, T.vpTries))
            T.vpPhase = T.vpTries >= 3 and "off" or "wait"
            ReleaseVpSite(T)
            return
        end
        T.vpID, T.vpPhase, T.vpBuildID = j.unitID, "done", nil
        T.vpDoneFrame = T.frame
        if not T.vpIsSecond then T.vp2Earliest = T.frame + T.CFG.VP2_AFTER_S * 30 end
        local gd = T.CFG.VP_RUSH and T.CFG.VP_FIRST_UNIT and UnitDefNames[T.CFG.VP_FIRST_UNIT]
        if gd and T.threatFrame then
            for _ = 1, T.CFG.VP_FIRST do LT.OrderCon(T.WG, j.unitID, gd.id, T.frame, true) end
            Spring.Echo(string.format("[LT] %s vehicle lab: %d %s first (enemy about)", Clock(T.frame), T.CFG.VP_FIRST, gd.name))
        end
        Spring.Echo(string.format("[LT] %s VEHICLE LAB finished (%d); %.0fs after it was queued", Clock(T.frame), j.unitID,
            (T.frame - (T.vpFrame or T.frame)) / 30))
        if T.vpNanosPending == nil then       -- (with VP_NANOS_FIRST they stand already)
            for _, s in ipairs(T.vpSite.nanos) do
                -- (VP2's nanos carry their own tag: as "vpnano" their done callback counted down lab 1's pending nanos)
                T.LC.QueueJob(T.crew, T.vpSite.builder, { name = "cornanotc", x = s.wx, z = s.wz, f = 0, tag = T.vpIsSecond and "vp2nano" or "vpnano" })
            end
        end
        if T.spineOn then
            T.spineMod.AdoptLab(j.unitID, Spring.GetUnitDefID(j.unitID), T.CFG.VP_CONS)
            T.spineOpenWanted = true
        end
    elseif j.tag == "vpnano" then
        Spring.Echo(string.format("[LT] %s vehicle lab nano %s", Clock(T.frame), state))
        if T.vpNanosPending then T.vpNanosPending = math.max(0, T.vpNanosPending - 1) end
    end
end

-- ── Air-lab watchdog.  Everything after the air lab (the grids, the air cons) waits for the lab job's "done" callback.  In a real
-- game (2026-10-26) the lab stood and was producing at 4:08 but the callback never came: the phase stayed "lab", 0 grids, for the whole game.
-- If a finished lab of the air-lab type stands at the site WATCHDOG_FRAMES after the job began, finish the job ourselves. ──
local function UpdateLabWatchdog(T, frame)
    if T.phase ~= "lab" or not T.labFrame or not T.site or frame % 60 ~= 0 then return end
    if frame - T.labFrame < (T.CFG.LAB_WATCHDOG or 1800) then return end
    local s1 = T.site.slots and T.site.slots[1]
    if not (s1 and T.labDefID) then return end
    for _, uid in ipairs(Spring.GetTeamUnitsByDefs(T.teamID, { T.labDefID }) or {}) do
        local x, _, z = Spring.GetUnitPosition(uid)
        if x and (x - s1.wx) ^ 2 + (z - s1.wz) ^ 2 <= 400 * 400 and not Spring.GetUnitIsBeingBuilt(uid) then
            Spring.Echo(string.format("[LT] %s WATCHDOG: the air lab (%d) stands but its job never reported done; finishing the job", Clock(frame), uid))
            LT.OnJobDone(T, { tag = "lab", unitID = uid }, "done")
            return
        end
    end
end

-- The macro saw an enemy unit / blip near the base before the vehicle lab stood: queue it at once (VP_RUSH).
function LT.NoteThreat(T, frame)
    if T and not T.threatFrame then
        T.threatFrame = frame
        Spring.Echo(string.format("[LT] %s enemy about: the vehicle lab will make Incisors first", Clock(frame)))
    end
end

-- While the vehicle lab's frame stands (VP_RUSH): nanos that finished after it appeared are put on it too, every 30 frames.
local function UpdateVpAssist(T, frame)
    if not (T.CFG.VP_RUSH and T.vpPhase == "lab" and T.vpBuildID and frame % 30 == 0) then return end
    local NANO = T.BP.NANO
    local id = T.vpBuildID
    if not (NANO and Spring.GetUnitDefID(id)) then T.vpBuildID = nil; return end
    local x, _, z = Spring.GetUnitPosition(id)
    if not x then return end
    for _, nid in ipairs(T.BP.NanosInRange(x, z) or {}) do NANO.Assist(NANO.PRIO.VP, nid, id) end
end

-- One of our building frames (not a unit in a lab) under construction within a nano's build reach?  (VP_ASSIST_FREE_FOR_FRAMES)
local function FrameInReach(T, nid, labID)
    local nx, _, nz = Spring.GetUnitPosition(nid)
    local nd = UnitDefs[Spring.GetUnitDefID(nid) or -1]
    if not (nx and nd) then return false end
    for _, uid in ipairs(Spring.GetUnitsInCylinder(nx, nz, (nd.buildDistance or 400) + 40, T.teamID) or {}) do
        if uid ~= labID and Spring.GetUnitIsBeingBuilt(uid) then
            local ud = UnitDefs[Spring.GetUnitDefID(uid) or -1]
            if ud and ud.isBuilding then return true end
        end
    end
    return false
end

-- VP_NANO_ASSIST: the finished vehicle lab keeps its nanos while the strategy wants a big army early (every second)
local function UpdateVpNanoAssist(T, frame)
    if not (T.CFG.VP_NANO_ASSIST and frame % 30 == 0) then return end
    local NANO = T.BP.NANO
    if not NANO then return end
    local held = T.vpGuards
    if not held then held = {}; T.vpGuards = held end            -- nano id -> the lab it guards for this (a Guard holds until released)
    local id = T.vpID
    local on = T.vpPhase == "done" and id and Spring.GetUnitDefID(id) and frame < T.CFG.VP_ASSIST_UNTIL
    if on then
        local strat = T.WG and T.WG.Strategy
        on = strat and strat.Share and strat:Share() >= T.CFG.VP_ASSIST_SHARE
    end
    local x, z
    if on then
        local q = Spring.GetFactoryCommands and Spring.GetFactoryCommands(id, 0)
        if type(q) == "number" and q <= 0 then on = false           -- an idle lab has nothing for the nanos to build
        else local px, _, pz = Spring.GetUnitPosition(id); x, z = px, pz; on = x ~= nil end
    end
    if on then
        for _, nid in ipairs(T.BP.NanosInRange(x, z) or {}) do
            -- 2026-11-30 (user, real game: "when you lock the 2 nanos right next to the starting lab it prevents them from helping build the first
            -- nanos in the spine"): a nano with one of our building frames going up in its reach builds that first, then comes back to the lab
            if T.CFG.VP_ASSIST_FREE_FOR_FRAMES and FrameInReach(T, nid, id) then
                if held[nid] then NANO.Release(nid); held[nid] = nil end
            elseif NANO.Guard(T.CFG.VP_ASSIST_PRIO or NANO.PRIO.VP, nid, id) then held[nid] = id end   -- Guard, not Assist: an assist on a finished lab expires every tick
        end
    else
        for nid, lab in pairs(held) do                                -- release what this lab held (the nanos go back to their eco jobs)
            if lab == id or not Spring.GetUnitDefID(lab) then NANO.Release(nid); held[nid] = nil end
        end
    end
end

-- The spine's first block opens after the line's vehicle labs stand (VP2 on): VP2 gets the metal first.
local function UpdateSpineOpen(T, frame)
    local C = T.CFG
    -- safety: a vehicle lab that never stands must not keep the spine shut for ever
    if T.spineOn and not T.spineOpened and not T.spineOpenWanted and C.VP2 and frame >= C.VP2_MIN_FRAME + (C.VP2_WAIT_MAX_S + 60) * 30 then T.spineOpenWanted = true end
    if not (T.spineOpenWanted and T.spineOn and not T.spineOpened and frame % 30 == 0) then return end
    local ref, delay = T.vpDoneFrame or frame, 0
    if C.VP2 and T.vp2Phase ~= "off" then
        if T.vp2Phase == "done" or T.vp2Phase == "lab" then ref = T.vp2Frame or ref   -- the spine follows SPINE_DELAY_S after VP2 was queued
        elseif T.vp2Earliest and frame < math.max(T.vp2Earliest, C.VP2_MIN_FRAME) + C.VP2_WAIT_MAX_S * 30 then return end
        delay = C.SPINE_DELAY_S * 30
    end
    if frame < ref + delay then return end
    T.spineOpenWanted, T.spineOpened = false, true
    if T.spineMod.SetOpenAfter then T.spineMod.SetOpenAfter(nil) end
    Spring.Echo(string.format("[LT] %s spine: first block opens (vehicle labs: %s, %s)", Clock(frame), tostring(T.vpPhase), tostring(T.vp2Phase)))
    T.spineMod.OpenFirst()
end

-- RAID_FOCUS: with a raid on the base every nano in reach of an army lab (the line's vehicle labs and the spine's labs, not the air labs)
-- builds units -- ahead of home_defence's repairs (a hit con or the commander used to pull every nano off the labs).
local AIR_LABS = { corap = true, coraap = true, corplat = true }
local function UpdateRaidFocus(T, frame)
    local C = T.CFG
    if not (C.RAID_FOCUS and frame % 30 == 0) then return end
    local NANO = T.BP.NANO
    if not NANO then return end
    local mb = T.WG and T.WG.MetalBot or {}
    local r = mb.raid
    local on = (r ~= nil and frame - (r.frame or -1e9) <= 300 and (r.value or 0) >= C.RAID_FOCUS_VALUE)
    if on then T.rfLast = frame end
    T.rfNanos = T.rfNanos or {}
    if not (T.rfLast and frame - T.rfLast <= C.RAID_FOCUS_HOLD_S * 30) then
        if next(T.rfNanos) then
            for nid in pairs(T.rfNanos) do NANO.Release(nid) end
            T.rfNanos, T.rfOn = {}, false
            Spring.Echo(string.format("[LT] %s raid focus over", Clock(frame)))
        end
        return
    end
    local labs, seen = {}, {}
    local function Add(id) if id and not seen[id] then seen[id] = true; labs[#labs + 1] = id end end
    Add(T.vpID); Add(T.vp2ID)
    Add(T.WG and T.WG.RezLab and T.WG.RezLab.id)                -- the rez bot lab makes units too while a raid is on (lab_rules 'rez-army')
    local ss = T.spineMod and T.spineMod.State and T.spineMod.State()
    if ss and ss.labs then for id in pairs(ss.labs) do Add(id) end end
    local nLabs, nNanos = 0, 0
    for _, id in ipairs(labs) do
        local did = Spring.GetUnitDefID(id)
        local d = did and UnitDefs[did]
        if d and not AIR_LABS[d.name] and not Spring.GetUnitIsBeingBuilt(id) then
            local q = Spring.GetFactoryCommands and Spring.GetFactoryCommands(id, 0)
            local x, _, z = Spring.GetUnitPosition(id)
            if x and not (type(q) == "number" and q <= 0) then
                nLabs = nLabs + 1
                for _, nid in ipairs(T.BP.NanosInRange(x, z) or {}) do
                    if NANO.Guard(NANO.PRIO.ARMY, nid, id) then      -- Guard, not Assist: an assist on a FINISHED lab reads as expired and was re-issued every second (the nanos stuttered)
                        if not T.rfNanos[nid] then nNanos = nNanos + 1 end
                        T.rfNanos[nid] = true
                    end
                end
            end
        end
    end
    if not T.rfOn and nNanos > 0 then
        T.rfOn = true
        Spring.Echo(string.format("[LT] %s RAID FOCUS: %d nanos on %d army labs (raid %.0f)", Clock(frame), nNanos, nLabs, r and r.value or 0))
    end
end



-- ── Entry points ─────────────────────────────────────────────────────────────

function LT.Update(T, frame, res)
    T.frame = frame
    T.lastRes = res
    local i = 1
    while i <= #T.pendingStops do
        local ps = T.pendingStops[i]
        if frame >= ps.fire then
            if Spring.GetUnitDefID(ps.id) then Spring.GiveOrderToUnit(ps.id, CMD_STOP, {}, {}) end
            table.remove(T.pendingStops, i)
        else
            i = i + 1
        end
    end
    if T.CFG.SHARE_GOV and T.CFG.SHARE_GOV_UNTIL and frame >= T.CFG.SHARE_GOV_UNTIL then
        if T.sg and (T.sg.paused or T.sg.boost ~= 1) then            -- the window is over: release everything it held
            T.sg.paused, T.sg.boost, T.sg.hold, T.ecoPaused = false, 1, false, false
            if T.spineMod then
                if T.spineMod.SetBoost then T.spineMod.SetBoost(1) end
                if T.spineMod.SetHold then T.spineMod.SetHold(false) end
            end
            Spring.Echo("[LT] SHARE_GOV window over: eco released")
        end
    elseif T.CFG.SHARE_GOV then
        if not T.sg then
            local ok, SG = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/spend_governor.lua")
            if ok and SG then
                T.sgMod, T.sg = SG, SG.New(T)
                for _, uid in ipairs(UQ.snapshot(T.teamID).ids) do
                    if not Spring.GetUnitIsBeingBuilt(uid) then T.sgMod.OnUnitFinished(T.sg, uid, Spring.GetUnitDefID(uid)) end
                end
            else
                Spring.Echo("[LT] SHARE_GOV: spend_governor failed to load: " .. tostring(SG)); T.CFG.SHARE_GOV = false
            end
        end
        if T.sg then T.sgMod.Update(T.sg, frame, res) end
    end
    if T.phase == "wait" or T.phase == "noair" then UpdateWait(T, frame, res)
    elseif T.phase == "grids" then UpdateGrids(T, frame, res) end
    if T.vp2Phase == nil then T.vp2Phase, T.vp2Tries = (T.spineMod and T.CFG.VP2) and "wait" or "off", 0 end
    UpdateVehicleLab(T, frame, res)
    UpdateVehicleLab(Vp2(T), frame, res)
    UpdateLabWatchdog(T, frame)
    UpdateVpAssist(T, frame)
    UpdateVpAssist(Vp2(T), frame)
    UpdateVpNanoAssist(T, frame)
    UpdateVpNanoAssist(Vp2(T), frame)
    UpdateSpineOpen(T, frame)
    UpdateRaidFocus(T, frame)
    if T.spineOn then
        local r1, r2 = X.Spine2Split(T, res)
        T.spineMod.Update(frame, r1)
        if r2 then T.spine2Mod.Update(frame, r2) end
    end
    X.UpdateSpine2(T, frame)
end

-- a line con finished its lane: the second spine may take it (spine2.lua), or it builds an air lab past the lane's end (lane_air_lab.lua)
function LT.OnLaneDone(T, laneID, conID)
    X.Spine2LaneDone(T, laneID, conID)
    X.LaneAirLabDone(T, laneID, conID)
end

function LT.OnUnitCreated(T, unitID, defID, builderID)
    X.RadarRingCreated(T, unitID, defID, builderID)
    if T.spineOn then T.spineMod.OnUnitCreated(unitID, defID, builderID) end
    if T.spine2On then T.spine2Mod.OnUnitCreated(unitID, defID, builderID) end
end

function LT.OnUnitFinished(T, unitID, defID, x, z)
    local d = UnitDefs[defID]
    X.RadarRingFinished(T, unitID)
    if T.sg then T.sgMod.OnUnitFinished(T.sg, unitID, defID) end
    -- A finished advanced air lab orders no T2 cons itself unless T2_CONS_UP_FRONT: they are built only when a job wants one
    -- (UpdateRetrofitCons / MakeEnergyT2Con).  Up front is what kept the old STANCE_BOT's retrofits and fusions supplied.
    if T.CFG.T2_CONS_UP_FRONT and d and d.isFactory and T.upgradeBP and unitID ~= T.airLabID and not (T.noConLabs and T.noConLabs[unitID]) then
        local t2 = FindAirConDef(defID)
        if t2 and IsT2Con(T, t2) then
            if ConHold(T, T.frame or 0, "up-front T2 cons") then
                T.t2Deferred = T.t2Deferred or {}
                T.t2Deferred[unitID] = t2                       -- ordered once the air labs are free again (UpdateT2Deferred)
            else
                for _ = 1, T.CFG.UPGRADE_CONS_PER_LAB do OrderT2Con(T, unitID, t2, T.frame) end
            end
        end
    end
    -- Air cons come out guarding the lab: stop them now and again once that order has landed.
    if T.airLabID and d and d.isBuilder and d.canFly and not d.isFactory then
        Spring.GiveOrderToUnit(unitID, CMD_STOP, {}, {})
        T.pendingStops[#T.pendingStops + 1] = { id = unitID, fire = T.frame + 30 }
        -- the broker hands the new con to the highest job that wants one (the second lab, the nano crew, a grid, ...); the
        -- spine gets it only when no job did and no grid is waiting
        local t1 = not IsT2Con(T, defID)
        if not t1 and T.t2Orders and #T.t2Orders > 0 then table.remove(T.t2Orders, 1) end
        if t1 then
            AirConOrderDone(T)
            T.airConsAlive[unitID] = true
        end
        CB.Add(T.CB, unitID, defID)
        AssignCons(T, T.frame)
        if t1 and CB.Owner(T.CB, unitID) == nil and #T.pendingGrids == 0 and T.spineOn and T.spineMod.OfferCon(unitID) then
            CB.Claim(T.CB, unitID, "spine")
        end
    end
    if T.spineOn then T.spineMod.OnUnitFinished(unitID, defID, x, z) end
    if T.spine2On then T.spine2Mod.OnUnitFinished(unitID, defID, x, z) end
    if T.nc then X.NcUnitFinished(T, unitID, defID, x, z) end
    CB.EachSession(T.CB, function(st) T.BP.OnUnitFinished(st, unitID, defID, x, z) end)
    LineDecoyFinished(T, unitID, defID, x, z)
    local L2 = T.lab2
    if L2 and L2.st then
        if defID == T.labDefID and not L2.labID and x and (x - L2.x) ^ 2 + (z - L2.z) ^ 2 < 200 * 200 then
            L2.labID = unitID
            Spring.Echo(string.format("[LT] %s SECOND AIR LAB finished (%d), %.0fs after it was started", Clock(T.frame), unitID,
                (T.frame - L2.since) / 30))
        end
    end
end

-- A ground constructor (or necro) of ours joins the broker too: the cons the line / the spine / the rez crew run are CLAIMED by
-- those systems (owner "line" / "spine" / "rez"), so defense_crew and the jobs leave them alone; one from any other factory is a
-- free ground con that a job with kind = "ground" (or `defs`) may take.  owner = nil: free.
local function IsGroundCon(d) return BT.IsGroundCon(d) end

-- a T1 bot con the radar ring ordered (line_transition/radar_ring.lua): macro_runtime does not count it as a line con
function LT.RadarRingOwns(T, unitID) return X.RadarRingOwns(T, unitID) end

function LT.AdoptCon(T, unitID, owner)
    local defID = Spring.GetUnitDefID(unitID)
    if not defID or not IsGroundCon(UnitDefs[defID]) then return false end
    CB.Add(T.CB, unitID, defID)
    if owner then CB.Claim(T.CB, unitID, owner) end
    return true
end

function LT.OnUnitFromFactory(T, unitID, defID, factID)
    if factID and factID == T.airLabID then Spring.GiveOrderToUnit(unitID, CMD_STOP, {}, {}) end
    local gd = UnitDefs[defID]
    if T.CFG.RADAR_RING_ANY_LAB and LT.RadarRingOwns(T, unitID) then return end   -- a radar-ring con from a spine lab is the ring's, not the spine's
    if IsGroundCon(gd) then
        local owner
        if gd.canResurrect then owner = "rez"
        elseif factID and ((factID == T.vpID) or (factID == T.vp2ID) or (T.spineOn and T.spineMod.IsLab and T.spineMod.IsLab(factID))) then owner = "spine"
        elseif factID and T.spine2On and T.spine2Mod.IsLab(factID) then owner = "spine2" end
        LT.AdoptCon(T, unitID, owner)
    end
    if T.spineOn then T.spineMod.OnUnitFromFactory(unitID, defID, factID) end
    if T.spine2On then T.spine2Mod.OnUnitFromFactory(unitID, defID, factID) end
end

function LT.OnUnitDestroyed(T, unitID, attackerID)
    if T.sg then T.sgMod.OnUnitDestroyed(T.sg, unitID) end
    -- A dead builder's id is KEPT in its session: the placer's Update checks Spring.GetUnitDefID(state.builderID) and
    -- ends the session itself; a nil id made that call error and removed the whole macro widget (seen at 6:30 when
    -- an enemy air raid killed an air con).
    T.airConsAlive[unitID] = nil
    CB.Remove(T.CB, unitID)
    CB.Forget(T.CB, unitID)
    if unitID == T.airLabID then T.airLabID = nil end
    if unitID == T.rzLabID then
        T.rzLabID = nil
        if T.WG and T.WG.RezLab and T.WG.RezLab.id == unitID then T.WG.RezLab = nil end    -- the other labs make rez bots again
    end
    X.SpamLabDestroyed(T, unitID)
    X.ScoutLabDestroyed(T, unitID)
    if T.spineOn then T.spineMod.OnUnitDestroyed(unitID, attackerID) end
    if T.spine2On then T.spine2Mod.OnUnitDestroyed(unitID, attackerID) end
    if T.nc then X.NcUnitDestroyed(T, unitID) end
end

-- What defense_crew needs from the broker (its `pool` option): which cons it may use, taking one, giving it back.
function LT.ConPool(T)
    return { Usable  = function(id) return CB.Usable(T.CB, id) end,
             Seize   = function(id, owner) return CB.Seize(T.CB, id, owner) end,
             Release = function(id) if CB.IsManaged(T.CB, id) then CB.Release(T.CB, id, true) end end }
end

function LT.Status(T)
    return string.format("phase %s grids %d (open %d) aircons free %d ordered %d", T.phase, T.gridsAssigned,
        #T.pendingGrids, CB.NFree(T.CB, 1), T.airConsOrdered)
end

-- For tests only (tests/test_con_hold.lua): the air / T2 con order paths that CON_HOLD gates.
LT._X = X   -- the modules' shared internals (tests/test_line_transition_modules.lua)
LT._test = { QueueAirCon = QueueAirCon, MakeEnergyT2Con = MakeEnergyT2Con, UpdateRetrofitCons = UpdateRetrofitCons,
             RememberGridMexes = RememberGridMexes, UpdateRecovery = UpdateRecovery, PickLab2Site = PickLab2Site,
             UpdateSecondLab = UpdateSecondLab }

return LT
