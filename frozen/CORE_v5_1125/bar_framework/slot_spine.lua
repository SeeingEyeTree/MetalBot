-- bar_framework/slot_spine.lua
-- The SLOT SPINE: permanent blocks of nanos with lab slots in front, labs chosen from the unit comp.
--
-- WHY (user, 2026-10-12)
--   spine.lua hard-codes its labs: each cell kind (T1 / T2 / T3 / AIR) is a blueprint with fixed labs, so a new unit
--   type, or a switch to bombers, means opening a new cell and building its nanos from scratch -- a lab with no build
--   power for minutes.  Here the build power is the permanent part and the labs are tenants:
--     * BLOCK = 16 nanos (4x4) + 2 SLOTS on the enemy-facing side (blueprints/general/NanoBlock.lua).  Blocks are opened
--       AHEAD of need: enough nanos stand to spend `nanoShare x income`, whether or not a lab is there yet.
--     * LABS are decided at run time.  SetUnits() gives the comp (unit defs + share of army spend); the planner finds the
--       cheapest set of labs that can build it (a lab that already stands costs nothing), sizes the count by how much
--       each lab can absorb, and puts missing labs in free slots.
--     * SWAP: a lab no unit in the comp needs is reclaimed (only when its slot is wanted, and only once it has stood
--       unneeded for RECLAIM_DELAY), and the slot is reused.  The nanos stay, so the new lab has all its BP at once.
--     * NANOS guard the labs in reach, split by what each lab can absorb; nanos beyond what the spend needs are parked.
--     * SLACK (CFG.SLACK_BLOCKS): from SLACK_INCOME metal/s, two spare blocks (every nano standing, both slots free) are kept
--       ahead, so a comp change can put new labs straight into free slots with their BP already there.
--   Cons: a lab is placed by a con that can build it (a T1 bot / vehicle con for T2 plants, any con for T1 plants) --
--   taken from the host's pool, or made by one of our labs when NextOrder is asked (conWanted).  T2 air is excluded.
--
-- USAGE (macro_controller; same shape as spine.lua so a host can swap one for the other)
--   SS.Init{ BP_PLACER, NANO, blueprint = NanoBlock, baseX, baseZ, mapX, mapZ, AnchorKey, Reserve, TakeCon, ReturnCon,
--            DeferStop, MexGridsReady (opt), ArmyValue (opt) -> ground army value, Floating (opt) -> bool, geo (opt) }
--   SS.Start(frame)  SS.Update(frame, res)  SS.OnUnitCreated / OnUnitFinished / OnUnitFromFactory / OnUnitDestroyed
--   SS.SetUnits({ {defID=, share=}, ... })   the comp (strategy.lua: Strategy:UnitList()); SS.SetShare(s); SS.SetNanoFloor(f)
-- USAGE (lab_controller): SS.IsLab(uid)  SS.IsLeaving(uid)  SS.NextOrder(labID, labDefID) -> a con to queue, or nil.
-- Log rows are "[SLOT]".

local SP
do
    local ok, r = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/spine.lua")    -- geometry helpers only
    SP = ok and r or nil
end

local ROLES = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")   -- unit roles per faction (C4)
local BT = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/build_tree.lua")   -- the build tree (C1): who can build what
local SG, BPR                                                           -- GRID (the forward spine): its lattice, and HIGH builder priority
do
    local ok1, r1 = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/spine_grid.lua");    SG = ok1 and r1 or nil
    local ok2, r2 = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/build_priority.lua"); BPR = ok2 and r2 or nil
end

local M = {}

M.CFG = {
    BLOCK_PITCH     = 272,    -- elmos between blocks along the stack axis (240 + 32: room for the energy storages in the gap)
    FRONT           = 480,    -- elmos from the base to the first block anchor (same as spine's first cell)
    MAX_BLOCKS      = 9,
    STACK_HALF      = 4,
    UPDATE_EVERY    = 30,
    LAB_CANDIDATES  = { ROLES.Get("lab_t1_bot"), ROLES.Get("lab_t1_veh"), ROLES.Get("lab_t1_air"), ROLES.Get("lab_t2_bot"), ROLES.Get("lab_t2_veh"), ROLES.Get("lab_t3") },   -- labs the planner may use (no T2 air)
    AIR_LABS        = { [ROLES.Get("lab_t2_air")] = true },     -- labs only an AIR con can place (a T1 ground con cannot build a T2 air plant; the T1 air lab is placed by ground cons):
                                             -- a T1 air con is pulled from the host's pool and one is ordered (env.QueueAirCon) when none is free
    WIDE_LABS       = { [ROLES.Get("lab_t2_air")] = true },     -- labs that take both slots of a block whatever their footprint (user 2026-10-16: one T2 air lab per block; two T1 air labs fit)
    WIDE_ELMOS      = 160,    -- a lab wider than this takes BOTH slots of a block (the gantry), centred between them
    WIDE_X          = 72,     -- where a wide lab's centre sits in front of the block
    COVER_FRAC      = 0.95,   -- stop adding labs once this share of the comp can be built
    MIN_UNIT_SHARE  = 0.02,   -- units under this share do not justify a lab of their own
    ABSORB_SECONDS  = 2.5,    -- a lab takes at most buildTime/this BP, i.e. absorbs metalCost/this metal per second
    LAB_UTIL        = 0.8,    -- fraction of that a lab really sustains
    NANO_CAP        = nil,    -- { max = n, untilF = frame }: at most n spine nanos before that frame (CORE_6K); nil = sized from the spend
    RUSH_NANOS      = false,  -- user 2026-10-26: while the labs rush units out every spine nano guards a lab, at NANO.PRIO.RUSH (CORE: true)
    RUSH_SHARE      = 0.8,    -- ... an army share this high counts as rushing
    CORE_NANOS      = 4,      -- nanos built when a block opens; the rest are released as the spend needs them
    NANO_HEADROOM   = 1.15,   -- nano capacity kept over what the spend absorbs
    BUILD_AHEAD     = 1.0,    -- nanos are sized for this share of income whatever the army share (1 = all of it) ...
    NANO_SHARE_CAP  = nil,    -- user 2026-10-27 (8k metal of idle nanos; the machine's attack share is 1.0): nanos are sized for at most this share of income
    NANO_BUILD_UTIL = 0,      -- >0: no NEW nano is built (past LAB_MIN_NANOS' floor) while fewer than this share of the standing nanos are building something
    NANO_UTIL_GATE  = 0,      -- CORE (user 2026-10-26): >0 = build-ahead sizing and every lab beyond the first of its type wait until this share of the
                              -- standing nanos is building something (smoothed, NanoUtil); 0 = off.  Labs/nanos still follow the army share.
    BUILD_AHEAD_INCOME = 500, -- ... but only from this metal income; below it nanos/labs follow the army share alone, so the
                              -- metal goes to the mex grids (sized for 100% from the first minute they starved the grids)
    NANO_BATCH      = 6,      -- nanos released per tick
    NANO_INFLIGHT   = 12,     -- released nanos that may be unfinished at once
    MOVES_MAX       = 6,      -- nano assignment changes per tick
    BLOCK_LAB_NANOS = 0,       -- >0: a block gets a lab in a free slot for every this-many of its nanos that stand (0 = the plan alone decides)
    PARK_NANOS      = true,
    PARK_FRONT      = false,   -- user 2026-11-23: park the nanos furthest from where units are needed (env.ReinforcePoint), not by unit id
    GUARD_NANOS     = true,    -- false: the spine never orders a nano to guard / assist (the engine's own assist does it); surplus nanos are still parked to the army share
    BUILDERS_PER_JOB = 2,     -- cons on a job (a block or a lab slot)
    MAX_JOBS        = 3,      -- lab slot jobs (build or clear) at once
    FLOAT_MULT      = 1,      -- while both banks float (free run) nanos and labs are planned for this multiple of income (capacity look-ahead)
    MAX_JOBS_FLOAT  = 6,      -- ... while metal and energy both bank (free run): spending capacity is what is short then
    RECLAIM_DELAY   = 900,    -- frames a lab must have been unneeded before it may be reclaimed
    -- (2026-11-26, CORE_T1G_AIR, user: "As soon as an air lab is not needed it should be eaten.  Every second it is a lab you are 'losing' 30 m/s ...
    -- If you stall on m eat a lab ... you want the lag time between what you were doing and what you are doing now to be as low as possible")
    FAST_CLEAR      = false,  -- a lab being cleared is reclaimed by every spine nano in reach at once (nano_broker, ahead of the spine's guards), not only the con
    EAT_HOLD_S      = 60,     -- (RECLAIM_ON_STALL) no lab of a type eaten on a stall is planned again for this long, and none at all while metal stalls
    RECLAIM_ON_STALL = false, -- while metal stalls, SURPLUS labs (more of a type than the plan needs) are cleared too, past RECLAIM_DELAY
    KEEP_UNTIL_BUILT = false, -- (see PlanLabs)
    -- CON_PLAN (2026-11-26, bar_framework/con_plan.lua; user: "make sure the spine has a good way to get the cons it needs ... a plan to get to a con
    -- to build any lab it needs"): a lab job no con can serve now asks the lab with the lowest ETA (any of ours, not only the spine's) for a placer --
    -- a spine lab through conWanted, any other through lab_orders (env.RequestCon), the con adopted as it comes out; a con further than CP_LIFT_DIST
    -- from its site is flown (env.Lift); an air con is ordered only for a lab an air con can place (a T2 bot lab's lane job ordered one); a lab is
    -- planned when ANY con or lab of ours can serve it (HasConSource).  [CP] rows: the route and the wait.  false = as before.
    CON_PLAN      = false,
    NEAR_CONS     = false, -- 2026-11-30: a block's nanos take the free con nearest the block (not any), flown in past CP_LIFT_DIST
    CP_LIFT_DIST  = 1500, -- CORE_NEEDS 2026-11-26: make before break -- while a planned lab is missing, no lab that builds the comp is surplus (PlanLabs)
    RECLAIM_UNNEEDED = false, -- DRAGON_ECO: a lab the plan no longer has at all (slot or adopted) is reclaimed after RECLAIM_DELAY even when
                              -- no slot is wanted, once a lab that builds the comp stands (false: only when its slot is wanted)
    CLEAR_NEEDS_CON = false,  -- DRAGON_ECO: a lab is cleared (any path) only while one of the spine's cons that can build its replacement is
                              -- within CLEAR_CON_R of it, so the slot is rebuilt at once
    CLEAR_CON_R     = 900,
    LAB_TAKES_BLOCK_CON = false,  -- DRAGON_ECO: a lab job with no free con takes one off a nano block's job (a block keeps held
                                  -- nanos for minutes, so its builders never came free and the T2 bot labs never got a con)
    WAVE_SWAP       = false,  -- CORE (user 2026-10-16): on a stance change the labs the plan no longer needs are swapped in two waves: half at
                              -- once (no RECLAIM_DELAY, no job cap), the other half SWAP_WAVE_GAP after the first wave's new labs stand, so the
                              -- kept half keeps producing (from the previous stance's units: see IsReplacing); nanos near a clearing/building
                              -- slot are never parked (they assist its builder); the plan ignores the "standing lab is free" bias
    SWAP_WAVE_GAP   = 900,    -- frames between wave 1 finishing and wave 2 starting
    SLOT_BAD_FRAMES = 450,    -- a slot whose lab the placer gave up on (its ground was blocked: units standing there) rests this long
    SWAP_WINDOW     = 5400,   -- the plan ignores standing labs, and a dropped lab goes at once, only this long after the comp's unit set changed
    SWAP_TIMEOUT    = 3600,   -- wave 1 that has not finished after this many frames lets wave 2 go anyway
    BLOCK_CONS      = false,  -- CORE: every block keeps a resident T1 vehicle con and T2 bot con (BLOCK_CON_UNITS) that only place/reclaim its own
                              -- slot labs (other jobs fall back to the shared pool while one is missing)
    BLOCK_CON_UNITS = { ROLES.Get("con_t1_veh"), ROLES.Get("con_t2_bot") },
    IDLE_LAB_T2     = false,  -- CORE: a slot lab with nothing queued or building for IDLE_LAB_FRAMES is replaced by a T2 bot lab (always usable:
                              -- decoy commanders for the sink), at most one per block per IDLE_LAB_GAP
    IDLE_LAB_FRAMES = 900,
    IDLE_LAB_GAP    = 1800,
    IDLE_LAB_UNIT   = ROLES.Get("lab_t2_bot"),
    IDLE_LAB_MIN_BANK = 0.25, -- ... and only while the metal bank is at least this share of storage (or both banks float): a T2 lab costs metal
    REBUILD_NANOS   = false,  -- DRAGON_ECO (user 2026-10-14): a nano an enemy destroyed is built again at its spot (a lab is always rebuilt by the
                              -- planner; without this a lost nano stays lost)
    REBUILD_DELAY   = 900,    -- frames after the loss before the nano is re-queued ...
    REBUILD_SAFE_R  = 1200,   -- ... and only while no threat (env.Safe) is this close to its spot
    GATE_COST       = 1000,   -- labs this expensive wait for army value (below)
    KEEP_REQUIRED   = false,  -- true (KIDNAP_BOT): the first standing lab that builds a unit a live lab_orders request names is never surplus (else a
                              -- lab only a tool wants is reclaimed the moment its request is met)
    REQUIRED_MAX    = false,  -- at most this many of a lab planned only for a lab_orders request (false = no cap)
    REQUIRED_SHARE  = 0.05,   -- the plan share given to a lab only lab_orders' requests need (SetRequired); counts once, ranks under the comp's labs
    GATE_MARGIN     = 1.0,    -- ground army value must reach margin x lab cost (env.ArmyValue); floating overrides
    LOG_EVERY       = 1800,
    CON_ORDER_TTL   = 1800,
    CONS_MIN        = 3,      -- ground cons our labs keep making while a block or lab slot has work ...
    CONS_PER_INCOME = 150,    -- ... plus one per this much metal income, up to CONS_MAX
    CONS_MAX        = 8,
    -- user 2026-10-26 (slimegirl game: ~5 ground cons far too early): until EARLY_CONS_UNTIL (frame) or EARLY_CONS_LABS labs stand, the spine keeps at most
    -- EARLY_CONS ground cons (one is enough to place the nanos and the labs).  0 = off.
    EARLY_CONS      = 0,
    CON_CAP         = 0,                  -- >0: until CON_CAP_UNTIL (frame) the spine has at most this many ground cons in total (residents and every order kind count)
    CON_CAP_UNTIL   = 10 * 60 * 30,
    EARLY_CONS_LABS = 2,
    EARLY_CONS_UNTIL = 6 * 60 * 30,
    -- the first FIRST_VP spine labs are vehicle plants (VP_NAME), and each waits until FIRST_LAB_NANOS spine nanos stand ("two nanos, vp, then two
    -- more": the other CORE_NANOS are built right after the lab is placed).  0 = off (the stance comp picks the labs).
    FIRST_VP        = 0,
    FIRST_VP_NAME   = ROLES.Get("lab_t1_veh"),
    FIRST_LAB_NANOS = 2,
    LAB_MIN_NANOS   = 0,      -- user 2026-10-27: no spine lab is started until LAB_MIN_NANOS spine nanos stand for it (this many x (1 + the labs already placed in slots)); 0 = off
    EXPECT_UNTIL    = 10800,  -- frames (6:00): the host's own lab (S.expect) is awaited, not duplicated in a slot, until then
    BLOCK_OPEN_FRAC = 0.75,   -- the next block opens once this share of the released nanos stand
    SLACK_BLOCKS    = 2,      -- spare blocks (all nanos standing, both slots free) kept ready for a transition; 0 = off
    SLACK_INCOME    = 500,    -- ... once metal income reaches this (and the mex grids are ready)
    NANOS_PER_BLOCK = 16,
    STORE_UNIT      = ROLES.Get("storage"),   -- the storages in the NanoBlock side gaps (held until the energy income needs them)
    STORE_SECONDS   = 5,      -- energy storage kept = this many seconds of energy income, so the bank fraction is a signal
    STORE_INCOME    = 300,    -- ... once metal income reaches this (and the mex grids are ready)
    STORE_BATCH     = 2,      -- held storages released per tick
    STORE_INFLIGHT  = 4,      -- released storages that may be unfinished at once
    STORE_MIN_BANK  = 0.10,   -- ... and only while the metal bank is at least this share of storage (a storage costs metal)
    FREE_ON         = 0.50,   -- FREE RUN: both banks (metal and energy) at least this share of storage -> no nano controls ...
    FREE_OFF        = 0.30,   -- ... until either falls under this (hysteresis)
    SLACK_MIN_BANK  = 0.30,   -- slack nanos are only started while the metal bank is at least this share of storage (res.metal /
                              -- res.metalStorage): spare metal pays for them, labs and units keep what they need
    QUEUE_DEPTH     = 3,      -- units kept queued in each lab (lab_controller)
    -- GRID (user 2026-11-23, the FORWARD SPINE; blueprints/general/Demonstrative.lua, bar_framework/spine_grid.lua): false = the stacked
    -- NanoBlocks above.  A table (keys: M.GRID_DEFAULTS) = small blocks (a T1 lab + 4 corner nanos, blueprints/general/ForwardBlock.lua) on a
    -- 336 lattice that grows toward the fighting / the enemy's build power.  T2 labs go in the 144 lanes between two blocks (the two T1 labs
    -- beside one are reclaimed once it stands), a gantry at a quad's crossing (its 4 inner nanos are reclaimed first); blocks and lanes a
    -- swap emptied are filled with nanos.  Nothing is ever placed where it would box in a lab's door (spine_grid.DoorPaths).
    GRID            = false,
    T1_LABS         = { [ROLES.Get("lab_t1_bot")] = true, [ROLES.Get("lab_t1_veh")] = true, [ROLES.Get("lab_t1_air")] = true },   -- labs the lab controller also runs the normal picks on
}

-- The macro loads blueprints by this table (as it does for spine.lua).
M.BLUEPRINT = { T1 = "NanoBlock", GRID = "ForwardBlock" }

-- GRID's options (CFG.GRID = { ... } overrides any of them)
M.GRID_DEFAULTS = {
    COLS          = 2,      -- blocks across the axis at first (2: every block has an open outer flank)
    SIDE          = 2,      -- the lattice may grow this many columns past them, toward a pull point off the axis ...
    SIDE_COST     = 400,    -- ... a cell outside the first COLS columns scores this much further away
    MAX_BLOCKS    = nil,    -- user 2026-11-23: no cap on the blocks (a number caps them)
    NANO_HELP_R   = 350,    -- the first block stands this close to a line nano (they help build it: GridAnchorToLine) ...
    ANCHOR_R      = 480,    -- ... moving the lattice's origin at most this far
    MAX_FRAC      = 0.45,   -- no block further from home than this share of the home -> enemy distance
    SAFE_R        = 900,    -- no new block with a threat this close (env.Safe)
    PULL_MEMORY_S = 60,     -- the fighting pulls the growth while it was seen this recently (env.PullPoint), else the enemy's build power
    -- PULL (2026-11-26, CORE_T1G_AIR, user: "have the spine grow around the base instead of towards the enemy"): "home" = the cells nearest the
    -- base (GridHome: env.Home, the eco footprint) come first, so the lattice grows outward round it (with a wide SIDE / low SIDE_COST it
    -- widens instead of running ahead); nil = the fighting / the enemy's build power (as before).  Labs still face the enemy (door rule).
    PULL          = nil,
    FILL          = true,   -- nanos fill a block whose T1 lab a T2 / T3 swap reclaimed, and a gantry's free side lanes
    T2_CLEARS     = true,   -- a T2 lab in a lane reclaims the T1 labs beside it once it stands (its 8 nanos then all go to it)
    HIGH          = false,  -- the spine's labs and nanos at HIGH builder priority (the eco's builders are HIGH already: off by default)
    BAD_CELL_S    = 30,     -- a cell that failed its checks is not tried again for this long
    GROW_GAP_S    = 20,     -- a lab with no slot of its tier opens a block at most this often (GridGrow)
    -- FLOAT GROWTH (user 2026-11-23, game 1: "it floated way too much, 16k in the bank at 11 min ... it needs to grow way faster"; blocks came one per
    -- ~1.5 min): while metal floats the lattice opens blocks in parallel past the nano-use gate, releases held fill nanos, and may have more cons
    FLOAT_BANK    = 0.20,   -- metal floats: the bank is at least this share of storage ...
    FLOAT_S       = 5,      -- ... or at least this many seconds of income (20 s missed a 21k bank at 1.4k m/s income in eco_sim)
    FLOAT_GAP_S   = 6,      -- a block at most this often while floating
    PARALLEL      = 3,      -- blocks being built at once while floating
    FLOAT_CONS    = 4,      -- spine ground cons wanted while floating (past CON_CAP / EARLY_CONS)
    CORE_NANOS    = 4,      -- nanos built at once when a block opens (all of them: a block is small)
    GANTRY_WAIT_S = 120,    -- a gantry job no air con took in this long is cancelled
    HOLD_T3_CON   = true,   -- while the plan wants a gantry, the spine holds a con that can place one (env.TakeConHard: pulled from a busy job if
                            -- need be -- the nano columns' T2 air cons) and gives it to the gantry jobs; released when no gantry is wanted for 60 s
    BUILD_HELP    = 6,      -- nanos in reach that help build each frame of a block going up (GridHelpBuild) ...
    BUILD_HELP_LAB = 24,    -- ... and each T2 / T3 lab frame
    EARLY_BLOCKS  = 3,      -- user 2026-11-23 (game 3: 2 spine nanos at 7:00, the stacked spine had 10): the first blocks open together
    REACH_NANOS   = { t1 = 8, t2 = 32, t3 = 60 },   -- nanos that reach a lab of each tier (its block / lane / quad, with fill): caps what it absorbs (M.Counts)
    -- LEAP (2026-11-24, user: "give the spine labs the ability to leap frog.  You can open a new grid that is closer to target by 2 grids, instead
    -- of one directly next to existing ones.  You can just air trans 2 nanos to help build the first few leapfrogged grids out ... Only do the
    -- leap frogging if it is really far like more than 4k elmos and safe"): while a complete front row stands more than LEAP_DIST from the pull
    -- point, the next block may open LEAP_CELLS rows ahead of it (safe: no threat within LEAP_SAFE_R; up to LEAP_MAX_FRAC of home -> enemy), and
    -- ahead of every other candidate.  The first LEAP_LIFT_BLOCKS leap blocks get LEAP_LIFT_NANOS of the spine's rearmost nanos flown in
    -- (env.Lift: the unit side's air_lift) to help build them.  false = adjacent cells only (as before).
    -- SHORT_GROW (2026-11-24, user: "The problem is how fast the spine expands ... You just need way more nanos and labs"; game I1: 32 spine
    -- nanos stood at 12:40 for a need of 50, the army got 20-25% of the spend from 12:00 at an army share of 0.6-0.7): while the nanos the
    -- spend needs exceed the released ones by more than MARGIN (from frame FROM), the lattice grows as if metal floated -- a block every
    -- FLOAT_GAP_S, PARALLEL blocks at once, FLOAT_CONS spine cons (and no CON_CAP).  false = off (growth only for a lab or a float).
    --   { MARGIN = 4, FROM = 6 * 60 * 30, AHEAD = 1.5 }
    --   AHEAD (game vs DRAGON_ECO 2026-11-24: the lab plan asked 12-24 labs, 6-9 stood 10:40-14:40 -- the labs come ~2 min behind an income that
    --   doubles every 2-3 min): from FROM, labs and nanos are planned for AHEAD x the spend (nil = 1).
    SHORT_GROW    = false,
    LEAP          = false,
    LEAP_DIST     = 4000,
    LEAP_CELLS    = 2,
    LEAP_SAFE_R   = 1500,
    LEAP_MAX_FRAC = 0.55,
    LEAP_LIFT_BLOCKS = 3,
    LEAP_LIFT_NANOS  = 2,
    LEAP_MIN_BLOCKS  = 4,          -- no leap before this many blocks stand (never in the opening: game C1 2026-11-24, the 3rd opening block leaped
    LEAP_FROM        = 7 * 60 * 30, -- out of the line nanos' reach and the first army came ~1 min late) nor before this frame
    -- REAL_OBSTACLES (2026-11-26, user: "the spine grids growing into the starter line and labs getting blocked, when planning a new one check where
    -- buildings are actually placed"): the door check (spine_grid DoorPaths) knew only the lattice's own footprints, and its "escape" was the
    -- lattice's bounding box, so a door facing the line's mexes / winds passed.  With this on, every standing building within REAL_OBS_R of the
    -- lattice that is not the spine's own (any team) is an obstacle in the door search, and a door must get out past them.  Cached REAL_OBS_S.
    -- SLOT_GROUND_TEST: before a lane / crossing slot takes a lab, the lab's footprint is tested there (Spring.TestBuildOrder); a slot a building
    -- stands on rests SLOT_BAD_S instead of being handed to a con that cannot place it.  false = off (as before).
    REAL_OBSTACLES   = false,
    REAL_OBS_R       = 480,
    REAL_OBS_S       = 3,
    SLOT_GROUND_TEST = false,
    SLOT_BAD_S       = 60,
    -- LAB_UTIL_GATE (2026-11-27, user: "it is adding on too many t2 labs and not enough nanos.  It is better to add nanos around the t2 labs that exist
    -- to spend more on the better units than to add more labs, you only really want to add on more labs when you are nearing 40-50% utilization"):
    -- { UTIL = 0.45, AGE_S = 60, FEED_S = 30 }.  A second+ T2 / T3 lab of a type is started only when EVERY standing one runs at >= UTIL of its
    -- possible output (bar_framework/lab_util.lua, as the nano columns' NC_T2_LAB_NEED), sampled AGE_S at least, one at a time; a T2 / T3 lab under
    -- UTIL is FED instead: a free lane beside its blocks, else an empty block in the rows next to it, is filled with nanos (one fill per lab per
    -- FEED_S) -- only while it is BUSY (>= BUSY of the time building) but short of build power (fed < UTIL).  false = off.
    LAB_UTIL_GATE    = false,
    -- CHAIN (2026-11-29, needs clean-up package A; user: "nothing should take more than 20 seconds to go up ... chain nanos"): every block's nanos
    -- go up nearest-first to the build power that stands (any standing nano: the line's, the vehicle labs', the spine's own), so each one is
    -- built with nanos helping and then helps the next.  The first block is the cell whose first nano spot is in reach (nano build range) of a
    -- standing nano (GridAnchorToLine tests the nano spots, not the block centre at NANO_HELP_R), and that cell is the one that opens.  When no
    -- standing nano reaches the first block, CHAIN_LIFT nanos are flown in first (env.Lift).  false = off (blueprint order, as before).
    CHAIN            = false,
    CHAIN_LIFT       = 2,
    -- FIRST_LABS (package A; user: "the first two spine labs are vehicle labs"): a list of lab names, e.g. { "corvp", "corvp" }.  Until that many
    -- labs stand (or are building) in the spine's OWN slots (the adopted line labs do not count, unlike FIRST_VP), the next one on the list is
    -- the only lab the spine places -- every other type waits, the labs lab_orders requires included.  A [SLOT] row says what the next first lab
    -- waits for (nanos, a site, a con).  false = off.
    FIRST_LABS       = false,
}

local S = nil
local CMD_STOP = 0
local GCfg            -- GRID's options or nil (defined in the GRID section; used above it)
local LabUtilHold     -- LAB_UTIL_GATE (GRID section)
local StartClearFwd   -- StartClear, for GridFreeSlot above it
local LabTier         -- a lab's lattice tier (GRID section; M.Counts above it uses it)

local function Alive(uid) return uid ~= nil and Spring.GetUnitDefID(uid) ~= nil end
-- A lab only an AIR con can place: the AIR_LABS option forces it, else the build tree says so (no ground con has it in its options).
local CPmod                                                           -- CON_PLAN: con_plan.lua, loaded on first use
local function CP() if CPmod == nil then local ok, m = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/con_plan.lua"); CPmod = ok and m or false end; return CPmod or nil end
local function AirOnly(name)
    if (M.CFG.AIR_LABS or {})[name] then return true end
    local d = UnitDefNames[name or ""]
    return d ~= nil and d.isFactory == true and BT.NeedsAir(d.id)
end
local function Cfg() return M.CFG end
local function Log(fmtStr, ...)
    local f = S and S.frame or 0
    local sec = math.floor(f / 30)
    Spring.Echo(string.format("[SLOT%s] %d:%02d " .. fmtStr, S and S.env and S.env.logTag or "", math.floor(sec / 60), sec % 60, ...))
end

local function RotateOffset(x, z, r)
    if r == 0 then return x, z elseif r == 1 then return -z, x elseif r == 2 then return -x, -z elseif r == 3 then return z, -x end
    return x, z
end
local function Dist2(ax, az, bx, bz) return (ax - bx) ^ 2 + (az - bz) ^ 2 end
local function HalfExtent(d) return math.max(d.xsize or 0, d.zsize or d.ysize or 0) * 8 / 2 end

-- ── Geometry (the spine.lua surface line_transition uses to find room and reserve ground) ─────────────────────────
-- A "cell" here is a block: line_transition reserves a 480 box around each anchor, which covers the 192 x 240 block and
-- the lab slots in front of it.
function M.GeometryFor(dx, dz, px, pz) return SP.GeometryFor(dx, dz, px, pz) end
function M.Geometry(baseX, baseZ, mapX, mapZ) return SP.Geometry(baseX, baseZ, mapX, mapZ) end
function M.StackOffset(i) return SP.StackOffset(i) end

function M.CellAnchor(geo, baseX, baseZ, i) return M.BlockAnchor(geo, baseX, baseZ, i) end
function M.LaneAnchor(geo, baseX, baseZ, i)
    local ax, az = M.BlockAnchor(geo, baseX, baseZ, i)
    return ax + geo.dx * 480, az + geo.dz * 480
end

function M.BlockAnchor(geo, baseX, baseZ, i)
    local k = SP.StackOffset(i)
    return baseX + geo.dx * Cfg().FRONT + geo.px * k * Cfg().BLOCK_PITCH,
           baseZ + geo.dz * Cfg().FRONT + geo.pz * k * Cfg().BLOCK_PITCH
end

-- ── The comp -> labs planner ─────────────────────────────────────────────────

local function Metal(defID) local d = UnitDefs[defID]; return d and d.metalCost or 0 end

-- Which candidate labs can build which comp units.  Returns { [labName] = { defID, units = {unit defID...} } }
local function LabTable(units)
    local out = {}
    for _, name in ipairs(Cfg().LAB_CANDIDATES) do
        local ld = UnitDefNames[name]
        if ld and ld.buildOptions then
            local opt = BT.Options(ld.id)
            local list = {}
            for _, u in ipairs(units) do if opt[u.defID] then list[#list + 1] = u end end
            if #list > 0 then out[name] = { name = name, defID = ld.id, cost = ld.metalCost or 0, units = list } end
        end
    end
    return out
end

-- Greedy cover: the lab that covers the most uncovered comp share per metal (a standing lab costs nothing) is taken
-- first.  `standing` = { [labName] = count }; `allowed(name)` gates expensive labs.  Returns { [labName] = share covered }.
function M.Cover(units, standing, allowed, noBias)
    local K = Cfg()
    local tab = LabTable(units)
    local covered, plan, total = {}, {}, 0
    for _, u in ipairs(units) do if u.share >= K.MIN_UNIT_SHARE then total = total + u.share end end
    if total <= 0 then return plan end
    local got = 0
    while got < K.COVER_FRAC * total do
        local best, bestScore, bestShare
        for name, L in pairs(tab) do
            if not plan[name] and (not allowed or allowed(name) or (standing and (standing[name] or 0) > 0)) then
                local s = 0
                for _, u in ipairs(L.units) do
                    if not covered[u.defID] and u.share >= K.MIN_UNIT_SHARE then s = s + u.share end
                end
                if s > 0 then
                    local cost = (not noBias and standing and (standing[name] or 0) > 0) and 1 or math.max(1, L.cost)
                    local score = s / cost
                    if not best or score > bestScore or (score == bestScore and name < best) then
                        best, bestScore, bestShare = name, score, s
                    end
                end
            end
        end
        if not best then break end
        plan[best] = bestShare
        got = got + bestShare
        for _, u in ipairs(tab[best].units) do covered[u.defID] = true end
    end
    -- the share each lab actually builds = the covered units assigned to it (first lab in the plan that covers a unit)
    return plan, tab
end

-- How many of each lab the comp needs at this spend (metal/s).  Every lab in the plan counts at least 1.
function M.Counts(units, plan, tab, spend)
    local K = Cfg()
    local out = {}
    for name, share in pairs(plan) do
        -- metal-weighted average unit cost of what this lab builds: absorbs avgCost / ABSORB_SECONDS metal/s
        local sm, ss, sb = 0, 0, 0
        for _, u in ipairs(tab[name].units) do
            local ud = UnitDefs[u.defID]
            sm, ss, sb = sm + u.share * Metal(u.defID), ss + u.share, sb + u.share * ((ud and ud.buildTime) or 0)
        end
        local avg = ss > 0 and sm / ss or 100
        local absorb = avg / K.ABSORB_SECONDS * K.LAB_UTIL
        -- GRID: a lab spends only what the nanos that reach its slot can build (eco_sim 2026-11-23: one gantry "absorbed" 1.2k m/s of Demons on
        -- paper, so the plan held 1 gantry while ~100 spine nanos stood at empty blocks and the army spend fell to ~100 m/s at 15-16 min)
        local G = GCfg()
        if G and G.REACH_NANOS and sb > 0 then
            local nd = UnitDefNames.cornanotc
            local ld = UnitDefNames[name]
            local n = G.REACH_NANOS[LabTier(name)] or 8
            local bp = n * ((nd and nd.buildSpeed) or 200) + ((ld and ld.buildSpeed) or 0)
            absorb = math.min(absorb, bp * (sm / sb) * K.LAB_UTIL)                 -- bp x metal per build-time unit of what it makes
        end
        out[name] = math.max(1, math.ceil(share * spend / math.max(absorb, 1) - 1e-9))
    end
    return out
end

-- ── State ─────────────────────────────────────────────────────────────────────

local HOLD = { status = "held" }
local function IsHeld(it) return it.waitsFor == HOLD end

function M.Init(env)
    env.blueprint = env.blueprint or (env.blueprints and env.blueprints.T1)
    env.ArmyValue = env.ArmyValue or env.GroundArmyValue
    S = {
        env = env, started = false, frame = 0, geo = nil,
        blocks = {}, slots = {}, sessions = {}, labs = {}, nanos = {}, cons = {},
        conWanted = {}, conPending = {},
        units = {}, share = 0, nanoFloor = 0, income = 0, nanoRate = 8,
        lastLog = -1e9, nanoAllowed = 0, nanoNeed = 0,
        plan = {}, need = {}, conOrders = 0, conOut = 0,
        expect = env.Expect or { corvp = 1 },   -- labs the host builds itself and will AdoptLab
    }
    return S
end

function M.State() return S end

-- The comp: { {defID = , share = }, ... } (strategy.lua).  Also sizes the nano throttle: metal/s one nano can spend.
function M.SetUnits(units)
    if not S then return end
    S.units = {}
    local sum = 0
    for _, u in ipairs(units or {}) do if u.defID and (u.share or 0) > 0 then sum = sum + u.share end end
    if sum <= 0 then return end
    -- WAVE_SWAP: a change of the unit SET (a stance switch) opens the swap window; share wobble inside a stance does not
    local ids = {}
    for _, u in ipairs(units) do if u.defID and (u.share or 0) > 0 then ids[#ids + 1] = u.defID end end
    table.sort(ids)
    local sig = table.concat(ids, ",")
    if S.unitSig and sig ~= S.unitSig then S.stanceChangeAt = S.frame end
    S.unitSig = sig
    local nd = UnitDefNames.cornanotc
    local bp = nd and nd.buildSpeed or 200
    local rate = 0
    for _, u in ipairs(units) do
        if u.defID and (u.share or 0) > 0 then
            S.units[#S.units + 1] = { defID = u.defID, share = u.share / sum }
            local d = UnitDefs[u.defID]
            if d and (d.buildTime or 0) > 0 then rate = rate + (u.share / sum) * bp * (d.metalCost or 0) / d.buildTime end
        end
    end
    S.nanoRate = rate > 0 and rate or S.nanoRate
end

-- The most metal/s the FULL planned spine can spend on its comp: every block it may open (MAX_BLOCKS, at most the stack's 2 x STACK_HALF + 1)
-- x NANOS_PER_BLOCK nanos x what one nano puts into the comp (bp x metalCost / buildTime, share-weighted: S.nanoRate).  Mammoths with 100k BP:
-- 100000 x 3500 / 103400 = ~3.4k m/s.  The metal sink starts when income nears it (metal_sink.lua, 85%), so the spine keeps growing until
-- it is nearly as big as it will ever be.  Returns capacity, planned nanos, standing nanos, standing capacity; nil until a comp is set.
function M.SpendCapacity()
    if not S or not S.units or #S.units == 0 then return nil end
    local K = Cfg()
    local standing = 0
    for uid in pairs(S.nanos) do
        if Alive(uid) and not Spring.GetUnitIsBeingBuilt(uid) then standing = standing + 1 end
    end
    local planned = math.min(K.MAX_BLOCKS, 2 * K.STACK_HALF + 1) * K.NANOS_PER_BLOCK
    local G = GCfg()
    -- GRID: a block is 4 nanos at T1, up to 16 once a swap fills it; no block cap -> the blocks we have + 8 more (the room the spine sees ahead),
    -- so the metal sink (85% of this) starts when the spine cannot keep up, not at a fixed size
    if G then planned = (G.MAX_BLOCKS or (#S.blocks + 8)) * 16 end
    return planned * S.nanoRate, planned, standing, standing * S.nanoRate
end

-- RUSH_NANOS: the labs are rushing units out (an urgent raid / air raid, or the army share is RUSH_SHARE or more): every spine nano guards a lab
-- (none parked) at NANO.PRIO.RUSH.  The caller says when (SetRush); a share this high counts by itself.
function M.SetRush(on) if S then S.rushFlag = on and true or false end end
-- The host (line_transition VP2) holds the first block back: no block opens before this frame (nil = no hold; math.huge = until released).
function M.SetOpenAfter(f) if S then S.openAfter = f end end
local function RushOn()
    local K = Cfg()
    if not K.RUSH_NANOS or not S then return false end
    return S.rushFlag == true or (S.share or 0) >= (K.RUSH_SHARE or 0.8)
end
function M.SetShare(s) if S then S.share = math.max(0, math.min(1, s or 0)) end end
function M.SetNanoFloor(f) if S then S.nanoFloor = f or 0 end end
-- Absolute build-power floor (metal/s of corgator production the nanos must be able to absorb), whatever the income.
-- PAINTKID_BOT: asked for ahead of its gator stream; 0 / unset changes nothing for the other bots.
function M.SetSpendFloor(mps) if S then S.spendFloor = mps or 0 end end
function M.Share() return S and S.share or 0 end
-- Energy per metal of what the spine builds: the comp's share-weighted energyCost / metalCost (the ledger's spine figure, eco_ledger EnergyTarget).
-- nil until a comp is set.
function M.EnergyPerMetal()
    if not S or not S.units or #S.units == 0 then return nil end
    local e, m = 0, 0
    for _, u in ipairs(S.units) do
        local d = UnitDefs[u.defID]
        if d then e, m = e + u.share * (d.energyCost or 0), m + u.share * (d.metalCost or 0) end
    end
    return m > 0 and e / m or nil
end
-- { [unitName] = true }: units other systems ask the labs for (lab_rules passes WG.LabOrders.Wanted() every tick); PlanLabs keeps a lab for each
function M.SetRequired(names) if S then S.required = names end end

-- ── Sessions (placer states for blocks and slot jobs) ────────────────────────

local function NewSession(kind, layout, ax, az, extra)
    local env = S.env
    -- OFFSHOOTS: a block / lab of an offshoot lattice faces that lattice's own way (its doors point out of the base)
    local L = extra and (extra.lat or (extra.slot and extra.slot.lat) or (extra.block and extra.block.lat))
    local geo = (L and L.geo) or S.geo
    local st = env.BP_PLACER.NewDistributed({ layout = layout }, ax, az, geo.rot, {})
    for _, item in ipairs(st.queue) do
        if item.cls == "factory" then item.f = geo.facing end
    end
    local ses = { kind = kind, state = st, ax = ax, az = az, since = S.frame }
    for k, v in pairs(extra or {}) do ses[k] = v end
    st.onComplete = function() ses.done = true end
    S.sessions[#S.sessions + 1] = ses
    return ses
end

-- A lab job's lab item: the last item that is not a reclaim (a gantry's job reclaims nanos first; every other lab job is one item)
local function LabItem(ses)
    local q = ses.state.queue
    for k = #q, 1, -1 do if q[k].act ~= "reclaim" then return q[k] end end
    return q[1]
end

local function PendingDefs(st)
    local defs, reclaim = {}, false
    for _, it in ipairs(st.queue) do
        if it.status ~= "built" and it.status ~= "skipped" and not IsHeld(it) then
            if it.act == "reclaim" then reclaim = true
            elseif it.defID then defs[it.defID] = true end
        end
    end
    return defs, reclaim
end

local function BuilderCan(st, defID)
    for _, b in ipairs(st.builders) do
        local bd = Spring.GetUnitDefID(b)
        if bd and S.env.BP_PLACER.CanBuild(bd, defID) then return true end
    end
    return false
end

-- Is this con one of a block's residents (block.cons[role] == uid)?
local function IsResident(uid)
    for _, b in ipairs(S.blocks) do
        if b.cons then for _, id in pairs(b.cons) do if id == uid then return true end end end
    end
    return false
end

local function TakeOwnCon(defID, x, z)
    local best, bestD
    for uid, state in pairs(S.cons) do
        local bd = Spring.GetUnitDefID(uid)
        if not bd then S.cons[uid] = nil
        elseif state == true and (not defID or S.env.BP_PLACER.CanBuild(bd, defID)) then
            if not x then
                S.cons[uid] = "busy"
                return uid
            end
            local ux, _, uz = Spring.GetUnitPosition(uid)         -- the free con nearest the job
            local d = ux and (ux - x) ^ 2 + (uz - z) ^ 2 or 1e18
            if not bestD or d < bestD or (d == bestD and uid < best) then best, bestD = uid, d end
        end
    end
    if best then S.cons[best] = "busy"; return best end
    if Cfg().BLOCK_CONS then          -- no free con: an idle resident of a block with no swap going on does the job (and goes back after)
        local swapping = {}
        for _, slot in ipairs(S.slots) do
            if slot.state == "clear" or slot.state == "build" or slot.wantLab then swapping[slot.block] = true end
        end
        for _, b in ipairs(S.blocks) do
            if b.cons and not swapping[b] and not (S.swap and S.swap.stage) then
                for _, role in ipairs(Cfg().BLOCK_CON_UNITS) do
                    local uid = b.cons[role]
                    if uid and S.cons[uid] == "res" and Alive(uid) then
                        local bd = Spring.GetUnitDefID(uid)
                        if not defID or S.env.BP_PLACER.CanBuild(bd, defID) then
                            S.cons[uid] = "resbusy"
                            return uid
                        end
                    end
                end
            end
        end
    end
    return nil
end

local function ReleaseBuilders(ses)
    local env, st = S.env, ses.state
    local list = {}
    for i, uid in ipairs(st.builders) do list[i] = uid end
    for _, uid in ipairs(list) do
        env.BP_PLACER.RemoveBuilder(st, uid)
        if Alive(uid) and uid == S.t3con then
            -- (HOLD_T3_CON: the held gantry con stays the spine's)
        elseif Alive(uid) then
            local d = UnitDefs[Spring.GetUnitDefID(uid)]
            if d and d.canFly then env.ReturnCon(uid)
            elseif S.cons[uid] then
                S.cons[uid] = (S.cons[uid] == "resbusy") and "res" or true
                Spring.GiveOrderToUnit(uid, CMD_STOP, {}, {})
            end
        end
    end
end

-- LAB_TAKES_BLOCK_CON: a builder of a nano block's session that can build defID moves to a lab job
local function TakeBlockCon(defID)
    for _, other in ipairs(S.sessions) do
        if other.kind == "block" and not other.done then
            for _, b in ipairs(other.state.builders) do
                local bd = Spring.GetUnitDefID(b)
                if bd and S.cons[b] and S.env.BP_PLACER.CanBuild(bd, defID) then
                    S.env.BP_PLACER.RemoveBuilder(other.state, b)
                    S.cons[b] = "busy"
                    Log("con %d moves from block #%d to a %s job", b, other.block and other.block.index or 0,
                        (UnitDefs[defID] or {}).name or "?")
                    return b
                end
            end
        end
    end
    return nil
end
-- POOL API (C2; con_broker's CB.AddPool / CB.TakeAny / CB.GiveBack wrap these).  Another system (the metal sink, the line decoy labs) borrows
-- one of the spine's ground cons that can place req.defID: a free one (the nearest to req.near), else an idle block resident, and with
-- req.allowBlock a builder off a nano block's job.  The con is "busy" for the spine, and its borrower is remembered: only that borrower can
-- give it back, and a resident goes back to being a resident (it used to come back as a plain pool con, and the block lost it for good).
function M.PoolTake(owner, req)
    if not S then return nil end
    req = req or {}
    local x, z = req.near and req.near[1], req.near and req.near[2]
    local uid = TakeOwnCon(req.defID, x, z)
    if not uid and req.allowBlock and req.defID then uid = TakeBlockCon(req.defID) end
    if uid then
        S.borrowed = S.borrowed or {}
        S.borrowed[uid] = { owner = owner }
    end
    return uid
end
function M.PoolGive(uid, owner)
    if not S or not S.cons[uid] then return false end
    local b = S.borrowed and S.borrowed[uid]
    if b and owner and b.owner ~= owner then return false end       -- not the one that took it
    if S.borrowed then S.borrowed[uid] = nil end
    if Alive(uid) then
        S.cons[uid] = IsResident(uid) and "res" or true
        Spring.GiveOrderToUnit(uid, CMD_STOP, {}, {})
    else
        S.cons[uid] = nil
    end
    return true
end
-- The host asked this lab for cons first (AdoptLab conWant) and it has not made them all yet.
local ConCapReached        -- defined below (CON_CAP)
function M.FirstConWanted(labID)
    local L = S and S.labs[labID]
    return L ~= nil and not L.leaving and L.conWant ~= nil and (L.conMade or 0) < L.conWant and not ConCapReached()
end
-- A pending job waits for a con type none of the spine's cons is, and this lab makes one (2026-11-25, CORE_v5_MAMMOTH: the T2 bot lab needs a
-- con BOT, the spine's cons are vehicles, and its bot lab's queue stayed full of rez bots, so the "spine" top-up never asked; the lab job sat with
-- 0 builders for minutes).  lab_rules' spine-con-first puts that con ahead of the queue.
function M.MissingConWanted(labID, labDefID)
    local L = S and S.labs[labID]
    if not L or L.leaving or next(S.conWanted) == nil then return false end
    local ld = UnitDefs[labDefID]
    if not ld then return false end
    for wanted in pairs(S.conWanted) do
        local nobody = true
        for uid in pairs(S.cons) do
            local bd = Alive(uid) and Spring.GetUnitDefID(uid)
            if bd and BT.CanBuild(bd, wanted) then nobody = false; break end
        end
        if nobody then
            for _, od in ipairs(BT.ConsMadeBy(ld)) do
                -- the cheapest con that can place it; if one is on its way, wait for it (2026-11-30: falling through to the next type
                -- ordered amphibious Muskrats whenever a corcv was pending)
                if BT.CanBuild(od.id, wanted) then return not S.conPending[od.id] end
            end
        end
    end
    return false
end
function M.PoolCount()
    local total, idle = 0, 0
    if S then
        for uid, st in pairs(S.cons) do
            if Alive(uid) then
                total = total + 1
                if st == true or st == "res" then idle = idle + 1 end
            end
        end
    end
    return { total = total, idle = idle }
end

-- (the older entry points: the DRAGON_ECO macro and the tests call these; a borrow here may also take a builder off a block job)
function M.BorrowCon(defID)
    return M.PoolTake("borrow", { defID = defID, allowBlock = true })
end
function M.GiveBackCon(uid)
    M.PoolGive(uid, nil)
end


-- BLOCK_CONS: the block's resident con (one of BLOCK_CON_UNITS) that can build defID (nil: any) moves to a job of its slots.
local function TakeResident(block, defID)
    if not (block and block.cons and Cfg().BLOCK_CONS) then return nil end
    for _, role in ipairs(Cfg().BLOCK_CON_UNITS) do
        local uid = block.cons[role]
        if uid and Alive(uid) and S.cons[uid] == "res" then
            local bd = Spring.GetUnitDefID(uid)
            if not defID or S.env.BP_PLACER.CanBuild(bd, defID) then
                S.cons[uid] = "resbusy"
                return uid
            end
        end
    end
    return nil
end

-- EARLY_CONS: true while the spine is capped at EARLY_CONS ground cons (fewer than EARLY_CONS_LABS labs stand, before EARLY_CONS_UNTIL)
local function EarlyConCap()
    local K = Cfg()
    if S.gridFloat then return false end            -- GRID: floating metal needs builders
    if (K.EARLY_CONS or 0) <= 0 or S.frame >= K.EARLY_CONS_UNTIL then return false end
    local labs = 0
    for uid, L in pairs(S.labs) do if Alive(uid) and not L.leaving then labs = labs + 1 end end
    return labs < K.EARLY_CONS_LABS
end
local function AliveGroundCons()
    local n = 0
    for uid, st in pairs(S.cons) do
        if Alive(uid) and st ~= "res" and st ~= "resbusy" then n = n + 1 end
    end
    return n
end
-- CON_CAP (user 2026-10-27: 6 vehicle cons made for no reason, one is enough for the spine): until CON_CAP_UNTIL the spine has at most CON_CAP ground cons in
-- all, counting residents and every kind of order (AdoptLab quotas, a job's wanted con, block residents).  A lost con is replaced (the count drops).
ConCapReached = function()
    local K = Cfg()
    if S.gridFloat or S.gridShort then
        local n = 0
        for uid in pairs(S.cons) do if Alive(uid) then n = n + 1 end end
        return n + math.max(0, S.conOrders - S.conOut) >= GCfg().FLOAT_CONS + 1
    end
    if (K.CON_CAP or 0) <= 0 or S.frame >= K.CON_CAP_UNTIL then return false end
    local n = 0
    for uid in pairs(S.cons) do if Alive(uid) then n = n + 1 end end
    return n + math.max(0, S.conOrders - S.conOut) >= K.CON_CAP
end

-- A resident con a block still lacks and this lab can make: returns defID, block, role (nil if none).  An order is remembered
-- (b.conOrdered) for CON_ORDER_TTL so one lab does not order it twice.
local function ResidentWanted(ld)
    local K = Cfg()
    if not K.BLOCK_CONS or EarlyConCap() or ConCapReached() then return nil end
    local opt = BT.Options(ld.id)
    for _, b in ipairs(S.blocks) do
        b.cons, b.conOrdered = b.cons or {}, b.conOrdered or {}
        for _, role in ipairs(K.BLOCK_CON_UNITS) do
            local rd = UnitDefNames[role]
            local uid = b.cons[role]
            if uid and not Alive(uid) then b.cons[role], uid = nil, nil end
            local t = b.conOrdered[role]
            if t and S.frame - t > K.CON_ORDER_TTL then b.conOrdered[role], t = nil, nil end
            if rd and not uid and not t and opt[rd.id] then return rd.id, b, role end
        end
    end
    return nil
end

-- OFFSHOOTS: may an offshoot's jobs take air cons (GRID.OFFSHOOTS.AIR_CON)?
local function OffAirCon()
    local G = GCfg()
    local O = G and G.OFFSHOOTS
    if not O then return false end
    if type(O) == "table" and O.AIR_CON ~= nil then return O.AIR_CON end
    return M.OFFSHOOT_DEFAULTS.AIR_CON
end

local CPRoute, CPServed
-- CON_PLAN: route a con to a lab job none can serve now (con_plan.lua), at most every 10 s per job
local function CPKey(ses) return "j" .. tostring(ses) end
CPRoute = function(ses, defID, sx, sz)
    local cp = CP()
    if not cp or not sx then return end
    if S.frame - (ses.cpF or -1e9) < 300 then return end
    ses.cpF = S.frame
    local team = Spring.GetMyTeamID()
    local name = (UnitDefs[defID] or {}).name or "?"
    local best = cp.Best(defID, sx, sz, team)
    local via
    if best then
        local cname = (UnitDefs[best.conDefID] or {}).name or "?"
        if S.labs[best.labID] then
            via = "spine lab " .. best.labID .. " makes a " .. cname       -- (conWanted is set: NextOrder in that lab orders it)
        elseif S.env.RequestCon and S.env.RequestCon("cp:" .. name, cname, best.labID) then
            S.cpLab = S.cpLab or {}
            S.cpLab[best.labID] = { con = best.conDefID, frame = S.frame }
            via = "lab " .. best.labID .. " (" .. ((UnitDefs[best.labDefID] or {}).name or "?") .. ") makes a " .. cname
        end
    end
    if not via then via = (#BT.Placers(defID).air > 0) and "an air con" or "nobody (an enabler lab)" end
    cp.Wait(CPKey(ses), S.frame, name, via, best and math.floor(best.eta))
end
-- a builder came: the wait ends; a ground con far from the site is flown there
CPServed = function(ses, uid, sx, sz, defID)
    local cp = CP()
    if cp then cp.Arrived(CPKey(ses), S.frame) end
    local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
    if not (d and not d.canFly and sx and S.env.Lift) then return end
    local x, _, z = Spring.GetUnitPosition(uid)
    if x and (x - sx) ^ 2 + (z - sz) ^ 2 > (Cfg().CP_LIFT_DIST or 1500) ^ 2 and not (S.env.LiftBusy and S.env.LiftBusy(uid)) then
        if S.env.Lift(uid, sx, sz, "cp") then
            Log("con %d is flown to its %s job (%d away)", uid, (UnitDefs[defID or -1] or {}).name or "lab", math.sqrt((x - sx) ^ 2 + (z - sz) ^ 2))
        end
    end
end

local function ServiceBuilders(ses)
    local env, st = S.env, ses.state
    local defs, reclaim = PendingDefs(st)
    if next(defs) == nil and not reclaim then
        if #st.builders > 0 then ReleaseBuilders(ses) end
        return
    end
    for defID in pairs(defs) do
        if BuilderCan(st, defID) then
            S.conWanted[defID] = nil
        else
            local air = AirOnly((UnitDefs[defID] or {}).name)
            local sx, sz = ses.slot and ses.slot.wx, ses.slot and ses.slot.wz
            -- (GRID: a T2 / T3 lab takes any con that can place it -- a ground T2 con from the spine's plants, or an air con from the broker)
            local anyCon = GCfg() ~= nil and ses.slot ~= nil and (ses.slot.kind == "t3" or ses.slot.kind == "t2")
            -- (OFFSHOOTS AIR_CON: an offshoot's lab may take an air con from the broker -- the spine's ground cons are far away, at the front)
            local offAir = ses.slot ~= nil and ses.slot.off ~= nil and OffAirCon()
            local uid = (ses.slot and not air and TakeResident(ses.slot.block, defID)) or (not air and not offAir and TakeOwnCon(defID, sx, sz))
                        or ((not env.GroundOnly or air or anyCon or offAir) and env.TakeCon(defID, false))
                        or (offAir and TakeOwnCon(defID, sx, sz))
                        or (ses.kind ~= "block" and not air and (Cfg().LAB_TAKES_BLOCK_CON or (S.firstLabsForcing and ses.slot and not ses.slot.off)) and TakeBlockCon(defID)) or nil   -- (FIRST_LABS: the one con leaves the block's next nano for a first lab)
            if uid then
                env.BP_PLACER.AddBuilder(st, uid)
                if Cfg().CON_PLAN then CPServed(ses, uid, sx, sz, defID) end
            else
                S.conWanted[defID] = true
                if Cfg().CON_PLAN then CPRoute(ses, defID, sx, sz) end
                -- an air lab waits for a T1 air con: the line's air lab makes one (once per CON_ORDER_TTL); GRID's T2 / T3 lab jobs order one too
                -- (any con may place them: whichever comes first)
                -- (CON_PLAN: only when an air con CAN place it -- a T2 bot lab's lane job ordered air cons none of which could)
                local airCan = not Cfg().CON_PLAN or #BT.Placers(defID).air > 0
                if (air or anyCon) and airCan and env.QueueAirCon and S.frame - (S.airConAskF or -1e9) >= Cfg().CON_ORDER_TTL / 2 then
                    S.airConAskF = S.frame
                    env.QueueAirCon()
                    Log("an air con is ordered for the %s job", (UnitDefs[defID] or {}).name or "?")
                end
            end
        end
    end
    if reclaim and #st.builders == 0 then
        local uid = (ses.slot and TakeResident(ses.slot.block, nil)) or TakeOwnCon(nil) or (not env.GroundOnly and env.TakeCon(nil, true)) or nil
        if uid then env.BP_PLACER.AddBuilder(st, uid) end
    end
    if ses.kind == "block" then
        local nano = UnitDefNames.cornanotc
        while nano and #st.builders < Cfg().BUILDERS_PER_JOB do
            local offAir = ses.lat ~= nil and ses.lat.off and OffAirCon()
            -- NEAR_CONS (2026-11-30, user: "cons in the spine don't seem to understand that they should try and build near them" -- a free con anywhere
            -- walked across the map to an offshoot block): the free con nearest the block, flown in if it is far (CPServed's CP_LIFT_DIST rule)
            local near = Cfg().NEAR_CONS
            local uid = (offAir and env.TakeCon(nano.id, true)) or TakeOwnCon(nano.id, near and ses.ax or nil, near and ses.az or nil)
                        or (not env.GroundOnly and env.TakeCon(nano.id, true)) or nil
            if not uid or not env.BP_PLACER.AddBuilder(st, uid) then break end
            if near then CPServed(ses, uid, ses.ax, ses.az, nano.id) end
        end
    end
end

-- ── GRID: the forward spine's lattice (spine_grid.lua) ───────────────────────

-- GRID's options merged over M.GRID_DEFAULTS, or nil when GRID is off
GCfg = function()
    local K = Cfg()
    if not K.GRID or not SG then return nil end
    if S and S.gcfg then return S.gcfg end
    local out = {}
    for k, v in pairs(M.GRID_DEFAULTS) do out[k] = v end
    if type(K.GRID) == "table" then for k, v in pairs(K.GRID) do out[k] = v end end
    if S then S.gcfg = out end
    return out
end
M.GCfg = GCfg

-- A lab's lattice tier by footprint: 96 -> a block's t1 slot, 144 -> a lane (t2), 192 -> a crossing (t3)
LabTier = function(name)
    local d = UnitDefNames[name or ""]
    local h = d and math.max(d.xsize or 0, d.zsize or 0) * 4 or 48
    if h >= 96 then return "t3" elseif h >= 72 then return "t2" end
    return "t1"
end

-- Every queue of a block: its own and its fill sessions'
local function BlockQueues(b)
    local out = { b.ses.state.queue }
    for _, fs in ipairs(b.fillSes or {}) do out[#out + 1] = fs.state.queue end
    return out
end

-- OFFSHOOTS (2026-11-25): the spine may hold more than one lattice.  S.lat0 is the main one (S.grid / S.cells / S.gslots / S.badCells are its
-- tables); an offshoot lattice is { id, grid, cells, gslots, badCells, geo, off = true, ... } in S.lats.  A block / slot of an offshoot carries .lat.
local function LatOf(x) return (x and x.lat) or S.lat0 end

-- The lattice as spine_grid sees it, from the slots (a lab counts from the moment its job starts until its clear is done)
local function GridState(extra, L)
    L = L or S.lat0
    local st = { blocks = {}, lanes = {}, cross = {} }
    local function Lab(s) return (s.state == "lab" or s.state == "build" or s.state == "clear") and (s.labName or "corvp") or nil end
    for _, b in ipairs(S.blocks) do
        if b.gi and LatOf(b) == L then
            st.blocks[b.gi] = st.blocks[b.gi] or {}
            local s1 = b.slotsIdx[1]
            st.blocks[b.gi][b.gj] = { lab = (s1 and Lab(s1)) or false, nanos = b.filled and "fill" or "corner" }
        end
    end
    for _, s in ipairs(S.slots) do
        if (s.kind == "t2" or s.kind == "t3") and LatOf(s) == L then
            local t = (s.kind == "t2") and st.lanes or st.cross
            local v = Lab(s) or (s.fill and "fill") or nil
            if v then t[s.gi] = t[s.gi] or {}; t[s.gi][s.gj] = v end
        end
    end
    if extra then extra(st) end
    return st
end
-- REAL_OBSTACLES: the buildings that actually stand round lattice L (not the spine's own labs / nanos: GridState models those), as spine_grid
-- items in L's local frame.  One GetUnitsInRectangle per REAL_OBS_S per lattice.
local function RealObstacles(L)
    local G = GCfg()
    if not (G and G.REAL_OBSTACLES and Spring.GetUnitsInRectangle) then return nil end
    L.realObs = L.realObs or {}
    local ro = L.realObs
    if ro.frame and S.frame - ro.frame < (G.REAL_OBS_S or 3) * 30 then return ro.items end
    ro.frame = S.frame
    local x0, z0, x1, z1 = 1e18, 1e18, -1e18, -1e18
    local any = false
    for _, b in ipairs(S.blocks) do
        if b.gi and LatOf(b) == L then
            local x, z = SG.ToWorld(L.grid, SG.BlockUV(L.grid, b.gi, b.gj))
            x0, z0, x1, z1 = math.min(x0, x), math.min(z0, z), math.max(x1, x), math.max(z1, z)
            any = true
        end
    end
    local items = {}
    ro.items = items
    if not any then return items end
    local pad = (G.REAL_OBS_R or 480) + SG.CFG.PITCH          -- the next row's cells are tested too
    for _, uid in ipairs(Spring.GetUnitsInRectangle(x0 - pad, z0 - pad, x1 + pad, z1 + pad) or {}) do
        if not (S.labs[uid] or S.nanos[uid]) then
            local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
            if d and (d.isBuilding or d.isFactory or d.isImmobile) and not d.canFly then   -- (factories carry canMove = true in BAR's defs)
                local x, _, z = Spring.GetUnitPosition(uid)
                if x then
                    local u, v = SG.ToLocal(L.grid, x, z)
                    local half = 4 * math.max(d.xsize or 2, d.zsize or 2)   -- (a turned footprint: the larger side, conservative)
                    items[#items + 1] = { n = d.name, u = u, v = v, half = half, lab = false, kind = "real", key = "r" .. uid }
                end
            end
        end
    end
    return items
end

local function WithObstacles(items, L)
    local obs = RealObstacles(L)
    if obs and #obs > 0 then
        -- only the buildings near the lattice's items count (a long line far along would stretch the search box for nothing)
        local r = (GCfg().REAL_OBS_R or 480)
        local n0 = #items
        for _, o in ipairs(obs) do
            for k = 1, n0 do
                local it = items[k]
                if math.abs(it.u - o.u) <= r + it.half and math.abs(it.v - o.v) <= r + it.half then items[#items + 1] = o; break end
            end
        end
        return items, true
    end
    return items, false
end

local function GridDoorsOK(extra, L)
    L = L or S.lat0
    local items, real = WithObstacles(SG.Items(L.grid, GridState(extra, L)), L)
    local ok, res = SG.DoorPaths(items)
    if ok or not real then return ok end
    -- REAL_OBSTACLES: a door the real buildings had ALREADY boxed in must not veto every candidate (eco_sim 2026-11-26: one lab boxed by the line
    -- and the spine stopped at 6 blocks for the game).  The candidate fails only if it blocks a door that was open without it, or its own.
    L.realBase = L.realBase or {}
    local rb = L.realBase
    if rb.frame ~= S.frame then
        local bi = WithObstacles(SG.Items(L.grid, GridState(nil, L)), L)
        local _, r0 = SG.DoorPaths(bi)
        rb.frame, rb.res = S.frame, r0
    end
    for key, open in pairs(res) do
        if not open and rb.res[key] ~= false then return false end
    end
    return true
end

local function GridHome()
    local env = S.env
    if env.Home then local hx, hz = env.Home(); if hx then return hx, hz end end
    return env.baseX, env.baseZ
end

-- Where the growth heads: the fighting (env.PullPoint: our army's fights / threats seen in the last PULL_MEMORY_S), else the enemy's build
-- power / base (env.Foe), else straight on along the axis.
local function PullPoint()
    local G, env = GCfg(), S.env
    if G.PULL == "home" then local hx, hz = GridHome(); if hx then return hx, hz, "home" end end   -- PULL "home": grow round the base
    if env.PullPoint then local px, pz = env.PullPoint(G.PULL_MEMORY_S); if px then return px, pz, "fight" end end
    if env.Foe then local fx, fz = env.Foe(); if fx then return fx, fz, "foe" end end
    local x, z = SG.ToWorld(S.grid, 1e5, 0)
    return x, z, "axis"
end

-- Can block (i, j) open?  Returns its world centre, or nil and why.
local function GridCellOK(i, j, maxFrac, L)
    local G, env = GCfg(), S.env
    L = L or S.lat0
    local side = L.side or G.SIDE
    if i < 0 or j < -side or j > G.COLS - 1 + side then return nil, "range" end
    if L.maxRow and i > L.maxRow then return nil, "ring" end          -- (OFFSHOOTS ROWS: an edge strip one block deep)
    local key = i .. ":" .. j
    if L.cells[key] then return nil, "taken" end
    if L.badCells[key] and S.frame < L.badCells[key] then return nil, "rests" end
    local x, z = SG.ToWorld(L.grid, SG.BlockUV(L.grid, i, j))
    local m = 200 + 96
    if x < m or z < m or x > env.mapX - m or z > env.mapZ - m then return nil, "map edge" end
    if env.CellOK and not env.CellOK(x, z) then return nil, "line" end
    if env.GridCellOK and not env.GridCellOK(x, z, L ~= S.lat0) then return nil, "eco" end
    if L ~= S.lat0 then
        -- an offshoot keeps off the other lattices' blocks (and the main spine's next row)
        if M.OnLattice(x, z, 200, true, L) then return nil, "lattice" end
    elseif env.Foe then
        local fx, fz = env.Foe()
        local hx, hz = GridHome()
        if fx and hx and math.sqrt(Dist2(x, z, hx, hz)) > (maxFrac or G.MAX_FRAC) * math.sqrt(Dist2(fx, fz, hx, hz)) then return nil, "too far" end
    end
    if env.Safe and not env.Safe(x, z, L.safeR or G.SAFE_R) then return nil, "threat" end
    if Spring.TestBuildOrder then
        local vp, nd = UnitDefNames[Cfg().FIRST_VP_NAME or "corvp"], UnitDefNames.cornanotc
        if vp and Spring.TestBuildOrder(vp.id, x, Spring.GetGroundHeight(x, z) or 0, z, (L.geo or S.geo).facing) == 0 then return nil, "ground" end
        if nd then
            for _, c in ipairs({ { 72, 72 }, { 72, -72 }, { -72, 72 }, { -72, -72 } }) do
                local cx, cz = x + L.grid.dx * c[1] + L.grid.px * c[2], z + L.grid.dz * c[1] + L.grid.pz * c[2]
                if Spring.TestBuildOrder(nd.id, cx, Spring.GetGroundHeight(cx, cz) or 0, cz, 0) == 0 then return nil, "ground" end
            end
        end
    end
    local ok = GridDoorsOK(function(st)
        st.blocks[i] = st.blocks[i] or {}
        st.blocks[i][j] = { lab = Cfg().FIRST_VP_NAME or "corvp", nanos = "corner" }
    end, L)
    if not ok then return nil, "doors" end
    return x, z
end

-- The next block: the free lattice cell next to one we have (the first row at first) nearest the pull point.
local function GridPickCell(L)
    local G = GCfg()
    L = L or S.lat0
    local main = L == S.lat0
    local px, pz, why
    if main then px, pz, why = PullPoint() else px, pz, why = L.Pull() end
    local side = L.side or G.SIDE
    local mine = {}
    for _, b in ipairs(S.blocks) do if b.gi and LatOf(b) == L then mine[#mine + 1] = b end end
    local cand, seen = {}, {}
    local function Try(i, j)
        local k = i .. ":" .. j
        if seen[k] or L.cells[k] then return end
        seen[k] = true
        local x, z = SG.ToWorld(L.grid, SG.BlockUV(L.grid, i, j))
        local sideN = (j < 0 and -j or 0) + (j > G.COLS - 1 and j - (G.COLS - 1) or 0)
        -- a row is completed (COLS blocks side by side) before the lattice moves on: the blocks come in pairs, so every one gets a lane / quad.
        -- Any adjacent column counts (eco_sim 2026-11-23: with the axis turned toward the enemy, column 1 lay in the line, the chain went one
        -- wide and no lane ever formed); a column the row behind uses comes first, so the rows stack into quads.
        local inRow, beside = 0, false
        for jj = -side, G.COLS - 1 + side do if L.cells[i .. ":" .. jj] then inRow = inRow + 1 end end
        if L.cells[i .. ":" .. (j - 1)] or L.cells[i .. ":" .. (j + 1)] then beside = true end
        local tier = 3
        if inRow > 0 and inRow < G.COLS and beside then
            tier = (i == 0 or L.cells[(i - 1) .. ":" .. j]) and 0 or 1
        elseif i > 0 and L.cells[(i - 1) .. ":" .. j] then
            tier = 2                                              -- a new row, on a column the row behind has
        end
        cand[#cand + 1] = { i = i, j = j, tier = tier, score = math.sqrt(Dist2(x, z, px, pz)) + sideN * G.SIDE_COST }
    end
    if #mine == 0 then
        for j = 0, G.COLS - 1 do Try(0, j) end
    else
        for _, b in ipairs(mine) do Try(b.gi + 1, b.gj); Try(b.gi - 1, b.gj); Try(b.gi, b.gj + 1); Try(b.gi, b.gj - 1) end
        -- LEAP: a complete front row far from the pull point -> a cell LEAP_CELLS rows ahead of each of its blocks, tried first (main lattice only)
        if G.LEAP and main then
            local fi, inFront = nil, 0
            for _, b in ipairs(mine) do if b.gi and (not fi or b.gi > fi) then fi = b.gi end end
            for _, b in ipairs(mine) do if b.gi == fi then inFront = inFront + 1 end end
            if fi and inFront >= G.COLS and #mine >= math.max(G.LEAP_MIN_BLOCKS, G.EARLY_BLOCKS or 0) and S.frame >= G.LEAP_FROM then
                for _, b in ipairs(mine) do
                    if b.gi == fi and math.sqrt(Dist2(b.ax, b.az, px, pz)) > G.LEAP_DIST then
                        local i, j = fi + G.LEAP_CELLS, b.gj
                        local k = i .. ":" .. j
                        if not seen[k] and not L.cells[k] then
                            seen[k] = true
                            local x, z = SG.ToWorld(L.grid, SG.BlockUV(L.grid, i, j))
                            cand[#cand + 1] = { i = i, j = j, tier = -1, score = math.sqrt(Dist2(x, z, px, pz)), leap = true }
                        end
                    end
                end
            end
        end
    end
    table.sort(cand, function(a, b)
        if a.tier ~= b.tier then return a.tier < b.tier end
        if a.score ~= b.score then return a.score < b.score end
        if a.i ~= b.i then return a.i < b.i end
        return a.j < b.j
    end)
    local fails = {}
    for _, c in ipairs(cand) do
        local x, z = GridCellOK(c.i, c.j, c.leap and G.LEAP_MAX_FRAC or nil, L)
        if x and c.leap and S.env.Safe and not S.env.Safe(x, z, G.LEAP_SAFE_R) then x, z = nil, "leap: threat" end
        if x then
            c.x, c.z, c.why = x, z, why
            return c
        end
        fails[#fails + 1] = string.format("%d:%d %s", c.i, c.j, tostring(z))
        if main and c.tier <= 1 and z ~= "rests" and z ~= "range" then Log("grid: cell %d:%d (completes row %d) refused: %s", c.i, c.j, c.i, tostring(z)) end
        if z ~= "range" and z ~= "taken" and z ~= "rests" then L.badCells[c.i .. ":" .. c.j] = S.frame + G.BAD_CELL_S * 30 end
    end
    if S.frame - (L.failLogF or -1e9) >= 900 then
        L.failLogF = S.frame
        if main then Log("grid: no cell can open (%s)", table.concat(fails, ", "))
        else Spring.Echo(string.format("[OFF] offshoot %d: no cell can open (%s)", L.id, table.concat(fails, ", "))) end
    end
    return nil
end

-- A new block (i, j) completes lanes (with its left / right neighbour) and crossings (with 3 neighbours of a quad): their slots
local function GridAddSlots(block)
    if LatOf(block) ~= S.lat0 then return end        -- OFFSHOOTS: an offshoot keeps T1 blocks only (no lanes, no crossings, no swaps)
    local i, j = block.gi, block.gj
    local function Cell(a, c) return S.cells[a .. ":" .. c] end
    local function Add(kind, gi, gj, anchorBlock, nbr)
        local key = kind .. gi .. ":" .. gj
        if S.gslots[key] then return end
        local u, v
        if kind == "t2" then u, v = SG.LaneUV(S.grid, gi, gj) else u, v = SG.CrossUV(S.grid, gi, gj) end
        local bu, bv = SG.BlockUV(S.grid, anchorBlock.gi, anchorBlock.gj)
        local wx, wz = SG.ToWorld(S.grid, u, v)
        local slot = { block = anchorBlock, x = u - bu, z = v - bv, wx = wx, wz = wz, state = "free", id = #S.slots + 1,
                       kind = kind, gi = gi, gj = gj, nbr = nbr }
        S.slots[#S.slots + 1] = slot
        S.gslots[key] = slot
        Log("grid: %s slot %d at (%d, %d) [%d:%d]", kind == "t2" and "lane" or "crossing", slot.id, wx, wz, gi, gj)
    end
    for _, jj in ipairs({ j - 1, j }) do                      -- lanes (i, jj) between columns jj and jj + 1
        local a, c = Cell(i, jj), Cell(i, jj + 1)
        if a and c then Add("t2", i, jj, a, { a.slotsIdx[1], c.slotsIdx[1] }) end
    end
    for _, ii in ipairs({ i - 1, i }) do                      -- crossings (ii, jj) of the quad rows ii, ii + 1 / columns jj, jj + 1
        for _, jj in ipairs({ j - 1, j }) do
            local q = { Cell(ii, jj), Cell(ii, jj + 1), Cell(ii + 1, jj), Cell(ii + 1, jj + 1) }
            if q[1] and q[2] and q[3] and q[4] then Add("t3", ii, jj, q[1], q) end
        end
    end
end

-- GRID at Start: the lattice's origin is where the stacked spine's first block would sit (so the opening's timing is the same); its axis points
-- at the enemy (env.Foe, snapped to the 4 directions), never back into the line (the host's front, dot >= 0).
local function GridSetup()
    local env, G = S.env, GCfg()
    local host = S.geo
    local ox, oz = M.BlockAnchor(host, env.baseX, env.baseZ, 1)
    ox, oz = math.floor(ox / 16 + 0.5) * 16, math.floor(oz / 16 + 0.5) * 16
    local dx, dz = host.dx, host.dz
    local fx, fz
    if env.Foe then fx, fz = env.Foe() end
    if fx then
        local ex, ez = fx - ox, fz - oz
        local sdx, sdz
        if math.abs(ex) >= math.abs(ez) then sdx, sdz = (ex >= 0) and 1 or -1, 0 else sdx, sdz = 0, (ez >= 0) and 1 or -1 end
        if sdx * host.dx + sdz * host.dz >= 0 then dx, dz = sdx, sdz end
    end
    local geo = SP.GeometryFor(dx, dz)
    local pxr, pzr = RotateOffset(0, 1, geo.rot)        -- blueprint +z in the world: the lattice's v axis, so blueprint (x, z) == lattice (u, v)
    geo.px, geo.pz = pxr, pzr
    S.geo = geo
    S.grid = SG.New { ox = ox, oz = oz, dx = dx, dz = dz, px = pxr, pz = pzr, cols = G.COLS }
    S.cells, S.gslots, S.badCells = {}, {}, {}
    S.lat0 = { id = 0, main = true, grid = S.grid, cells = S.cells, gslots = S.gslots, badCells = S.badCells, geo = geo }
    S.lats = { S.lat0 }
    if env.blueprints and env.blueprints.GRID then env.blueprint = env.blueprints.GRID end
    Log("start (GRID): origin (%d, %d), axis (%d, %d) %s, lab facing %d, %d columns", ox, oz, dx, dz, fx and "toward the enemy" or "(the host's front)",
        geo.facing, G.COLS)
end

-- GRID, at the first block: move the lattice's origin (at most ANCHOR_R) so that the first block stands within NANO_HELP_R of a nano the line
-- already has -- those nanos build it with the con (user 2026-11-23, game 1: the first spine nano was out of the line nanos' reach and built very
-- slowly).  The line's nanos are our standing cornanotc that are not the spine's.
-- CHAIN: standing nanos (any: the line's, the vehicle labs', the spine's), as { x, z } points
local function StandingNanoPts()
    local nd = UnitDefNames.cornanotc
    local pts = {}
    if not nd then return pts end
    for _, uid in ipairs(Spring.GetTeamUnits(Spring.GetMyTeamID()) or {}) do
        if Spring.GetUnitDefID(uid) == nd.id and not Spring.GetUnitIsBeingBuilt(uid) then
            local x, _, z = Spring.GetUnitPosition(uid)
            if x then pts[#pts + 1] = { x, z, uid = uid } end
        end
    end
    return pts
end
local function NanoReach() local nd = UnitDefNames.cornanotc; return ((nd and nd.buildDistance) or 400) - 16 end

-- CHAIN: the block's 4 nano spots (world), as GridCellOK tests them
local function BlockNanoSpots(L, x, z)
    local out = {}
    for _, c in ipairs({ { 72, 72 }, { 72, -72 }, { -72, 72 }, { -72, -72 } }) do
        out[#out + 1] = { x + L.grid.dx * c[1] + L.grid.px * c[2], z + L.grid.dz * c[1] + L.grid.pz * c[2] }
    end
    return out
end

-- CHAIN: the anchor test on the nano spots -- the origin shift (at most ANCHOR_R) with the fewest elmos moved that puts a row-0 cell's nano spot
-- in reach of a standing nano; that cell is remembered (S.anchorCell) and opens first.
local function GridAnchorChain(pts)
    local G = GCfg()
    local R = NanoReach()
    local ox, oz = S.grid.ox, S.grid.oz
    local best, bestS
    for du = -G.ANCHOR_R, G.ANCHOR_R, 48 do
        for dv = -G.ANCHOR_R, G.ANCHOR_R, 48 do
            S.grid.ox, S.grid.oz = ox + S.grid.dx * du + S.grid.px * dv, oz + S.grid.dz * du + S.grid.pz * dv
            for j = 0, G.COLS - 1 do
                local bx, bz = SG.ToWorld(S.grid, SG.BlockUV(S.grid, 0, j))
                local dmin
                for _, sp in ipairs(BlockNanoSpots(S.lat0, bx, bz)) do
                    for _, p in ipairs(pts) do
                        local d = Dist2(sp[1], sp[2], p[1], p[2])
                        if not dmin or d < dmin then dmin = d end
                    end
                end
                if dmin and dmin <= R * R then
                    local score = math.abs(du) + math.abs(dv) + math.sqrt(dmin) / 1000
                    if (not bestS or score < bestS) and GridCellOK(0, j) then best, bestS = { S.grid.ox, S.grid.oz, du, dv, j, math.sqrt(dmin) }, score end
                end
            end
        end
    end
    S.grid.ox, S.grid.oz = ox, oz
    if best then
        S.grid.ox, S.grid.oz = math.floor(best[1] / 16 + 0.5) * 16, math.floor(best[2] / 16 + 0.5) * 16
        S.anchorCell = { i = 0, j = best[5] }
        Log("grid: origin moved by (%d, %d) to (%d, %d): block 0:%d has a nano spot %.0f from a standing nano (CHAIN)", best[3], best[4],
            S.grid.ox, S.grid.oz, best[5], best[6])
    else
        Log("grid: no first-block nano spot within %d of a standing nano (%d nanos); origin kept (CHAIN)", R, #pts)
    end
end

local function GridAnchorToLine()
    local G = GCfg()
    local nd = UnitDefNames.cornanotc
    if not (S.grid and nd) then return end
    if G.CHAIN then
        local pts = StandingNanoPts()
        if #pts > 0 then GridAnchorChain(pts) end
        return
    end
    local pts = {}
    for _, uid in ipairs(Spring.GetTeamUnits(Spring.GetMyTeamID()) or {}) do
        if Spring.GetUnitDefID(uid) == nd.id and not S.nanos[uid] and not Spring.GetUnitIsBeingBuilt(uid) then
            local x, _, z = Spring.GetUnitPosition(uid)
            if x then pts[#pts + 1] = { x, z } end
        end
    end
    if #pts == 0 then return end
    local ox, oz = S.grid.ox, S.grid.oz
    local best, bestS
    local R = G.NANO_HELP_R
    for du = -G.ANCHOR_R, G.ANCHOR_R, 48 do
        for dv = -G.ANCHOR_R, G.ANCHOR_R, 48 do
            S.grid.ox, S.grid.oz = ox + S.grid.dx * du + S.grid.px * dv, oz + S.grid.dz * du + S.grid.pz * dv
            local ok = false
            for j = 0, G.COLS - 1 do
                local bx, bz = SG.ToWorld(S.grid, SG.BlockUV(S.grid, 0, j))
                local near = false
                for _, p in ipairs(pts) do if Dist2(bx, bz, p[1], p[2]) <= R * R then near = true; break end end
                if near and GridCellOK(0, j) then ok = true; break end
            end
            local score = math.abs(du) + math.abs(dv)
            if ok and (not bestS or score < bestS) then best, bestS = { S.grid.ox, S.grid.oz, du, dv }, score end
        end
    end
    S.grid.ox, S.grid.oz = ox, oz
    if best then
        S.grid.ox, S.grid.oz = math.floor(best[1] / 16 + 0.5) * 16, math.floor(best[2] / 16 + 0.5) * 16
        Log("grid: origin moved by (%d, %d) to (%d, %d): the first block is in reach of the line's nanos", best[3], best[4], S.grid.ox, S.grid.oz)
    else
        Log("grid: no first block within %d of a line nano (%d line nanos); origin kept", R, #pts)
    end
end

-- The lattice rows the spine is likely to grow into (straight on, rows 0 .. n-1): world block centres, for the host's ground reservation.
function M.GridPlan(n)
    local out = {}
    if not (S and S.grid) then return out end
    local G = GCfg()
    for i = 0, (n or 6) - 1 do
        for j = 0, G.COLS - 1 do
            local x, z = SG.ToWorld(S.grid, SG.BlockUV(S.grid, i, j))
            out[#out + 1] = { x = x, z = z }
        end
    end
    return out
end

-- GRID: is world point (x, z) on the lattice (a block, a lane or a crossing we hold, plus `pad`)?  Defences and other builders keep off it.
-- ahead = true: also the ground the lattice grows into next (the next row, a column either side of its blocks): a defence put there
-- was reclaimed as a blocker when a block came (game 1, 2026-11-23: ~80 of 102 interrupt buildings gone that way)
function M.OnLattice(x, z, pad, ahead, except)
    if not (S and S.grid and S.cells) then return false end
    -- OFFSHOOTS: every lattice, each in its own frame (`except`: one lattice left out -- an offshoot testing its own cells)
    for _, L in ipairs(S.lats or { { grid = S.grid } }) do
        if L ~= except then
            local g = L.grid
            local u, v = SG.ToLocal(g, x, z)
            local P = g.pitch
            local h = P / 2 + (pad or 0)
            local function Mine(b) return b.gi and (not S.lat0 or LatOf(b) == L) end
            if ahead then
                -- (the next row and one column either side of the blocks we have: a wider box left a con in the lattice's middle no spot in reach)
                local maxI, minJ, maxJ = nil, nil, nil
                for _, b in ipairs(S.blocks) do
                    if Mine(b) then
                        maxI = math.max(maxI or b.gi, b.gi)
                        minJ, maxJ = math.min(minJ or b.gj, b.gj), math.max(maxJ or b.gj, b.gj)
                    end
                end
                if maxI then
                    local _, v0 = SG.BlockUV(g, 0, minJ - 1)
                    local _, v1 = SG.BlockUV(g, 0, maxJ + 1)
                    local vlo, vhi = math.min(v0, v1) - h, math.max(v0, v1) + h
                    if u >= -h and u <= (maxI + 1) * P + h and v >= vlo and v <= vhi then return true end
                end
            end
            for _, b in ipairs(S.blocks) do
                if Mine(b) then
                    local bu, bv = SG.BlockUV(g, b.gi, b.gj)
                    if math.abs(u - bu) <= h and math.abs(v - bv) <= h then return true end
                end
            end
        end
    end
    return false
end

-- ── Blocks and slots ─────────────────────────────────────────────────────────

local function OpenBlock(L)
    local env, K = S.env, Cfg()
    local G = GCfg()
    local ax, az, cell
    local off = L and L ~= S.lat0 and L or nil       -- OFFSHOOTS: a block of an offshoot lattice
    if G then
        -- GRID: the lattice cell nearest the pull point
        local nMain = 0
        for _, b in ipairs(S.blocks) do if not b.lat or b.lat == S.lat0 then nMain = nMain + 1 end end
        if not off and G.MAX_BLOCKS and nMain >= G.MAX_BLOCKS then return nil end
        if not off and nMain == 0 then GridAnchorToLine() end
        -- CHAIN: the first block is the anchored cell (GridPickCell's pull point picked a cell out of the standing nanos' reach)
        if G.CHAIN and not off and nMain == 0 and S.anchorCell then
            local a = S.anchorCell
            local x, z = GridCellOK(a.i, a.j)
            if x then cell = { i = a.i, j = a.j, x = x, z = z, why = "anchor" } end
        end
        cell = cell or GridPickCell(off)
        if not cell then return nil end
        ax, az = cell.x, cell.z
    else
    if #S.blocks >= K.MAX_BLOCKS then return nil end
    for _ = 1, 2 * K.STACK_HALF + 1 do
        S.opened = (S.opened or 0) + 1
        if math.abs(SP.StackOffset(S.opened)) > K.STACK_HALF then return nil end
        ax, az = M.BlockAnchor(S.geo, env.baseX, env.baseZ, S.opened)
        local m = 200
        if ax >= m and az >= m and ax <= env.mapX - m and az <= env.mapZ - m
           and (not env.CellOK or env.CellOK(ax, az)) then break end
        ax = nil
    end
    end
    if not ax then return nil end
    local bp = env.blueprint
    local ses = NewSession("block", bp.layout, ax, az, off and { lat = off } or nil)
    local block = { index = #S.blocks + 1, ax = ax, az = az, ses = ses, held = {}, heldStore = {}, slotsIdx = {}, lat = G and (off or S.lat0) or nil, openF = S.frame }
    -- CHAIN: the nanos go up nearest-first to the standing build power (greedy: each next spot is the one nearest a standing nano or a spot
    -- already chosen), so every nano after the first is in reach of one that stands; the placer's opening runs in queue order
    local chainD
    if G and G.CHAIN then
        local pts = StandingNanoPts()
        local nanos, rest = {}, {}
        for _, it in ipairs(ses.state.queue) do if it.cls == "nano" then nanos[#nanos + 1] = it else rest[#rest + 1] = it end end
        local order = {}
        while #nanos > 0 do
            local bk, bd
            for k, it in ipairs(nanos) do
                local d
                for _, p in ipairs(pts) do local e = Dist2(it.wx, it.wz, p[1], p[2]); if not d or e < d then d = e end end
                for _, o in ipairs(order) do local e = Dist2(it.wx, it.wz, o.wx, o.wz); if not d or e < d then d = e end end
                d = d or 0
                if not bd or d < bd then bk, bd = k, d end
            end
            local it = table.remove(nanos, bk)
            if #order == 0 then chainD = (#pts > 0) and math.sqrt(bd) or nil end
            order[#order + 1] = it
        end
        local q = ses.state.queue
        for k = #q, 1, -1 do q[k] = nil end
        for _, it in ipairs(order) do q[#q + 1] = it end
        for _, it in ipairs(rest) do q[#q + 1] = it end
    end
    -- the first CORE_NANOS (nearest the labs) are built at once, the rest wait to be released
    local n = 0
    for _, it in ipairs(ses.state.queue) do
        if it.cls == "nano" then
            n = n + 1
            if n > ((G and G.CORE_NANOS) or K.CORE_NANOS) then
                it.spineWaits, it.waitsFor = it.waitsFor, HOLD
                block.held[#block.held + 1] = it
            end
        end
    end
    -- energy storages wait until ThrottleStorage releases them.  A storage row in the gap between two blocks is shared: a
    -- storage whose spot another block already holds is dropped from this block's queue.
    local q, i = ses.state.queue, 1
    while i <= #q do
        local it = q[i]
        local drop = false
        if it.n == K.STORE_UNIT and it.act ~= "reclaim" then
            for _, ob in ipairs(S.blocks) do
                for _, o in ipairs(ob.ses.state.queue) do
                    if o.n == K.STORE_UNIT and math.abs(o.wx - it.wx) < 16 and math.abs(o.wz - it.wz) < 16 then drop = true; break end
                end
                if drop then break end
            end
            if not drop then
                it.spineWaits, it.waitsFor = it.waitsFor, HOLD
                block.heldStore[#block.heldStore + 1] = it
            end
        end
        if drop then table.remove(q, i) else i = i + 1 end
    end
    ses.block = block
    for _, s in ipairs(bp.slots or {}) do
        local rx, rz = RotateOffset(s.x, s.z, S.geo.rot)
        local slot = { block = block, x = s.x, z = s.z, wx = ax + rx, wz = az + rz, state = "free", id = #S.slots + 1 }
        if cell then slot.kind, slot.gi, slot.gj, slot.lat, slot.off = "t1", cell.i, cell.j, block.lat, off and off.id or nil end
        S.slots[#S.slots + 1] = slot
        block.slotsIdx[#block.slotsIdx + 1] = slot
    end
    S.blocks[#S.blocks + 1] = block
    if cell then
        block.gi, block.gj = cell.i, cell.j
        LatOf(block).cells[cell.i .. ":" .. cell.j] = block
        GridAddSlots(block)
        if env.OnGridCell then env.OnGridCell(ax, az) end
        Log("opened block #%d at (%d, %d) [%d:%d] toward the %s: %d nanos (%d held)%s", block.index, ax, az, cell.i, cell.j, cell.why or "?", n, #block.held,
            cell.leap and " -- a LEAP" or "")
        -- CHAIN: nothing standing reaches the first nano spot -> fly CHAIN_LIFT nanos in first (the spine's own rearmost, else the nearest others)
        if G.CHAIN and not off and not cell.leap then
            local R = NanoReach()
            Log("grid: block #%d chain: first nano %s from standing build power (reach %d)", block.index, chainD and string.format("%.0f", chainD) or "-", R)
            if (not chainD or chainD > R) and (G.CHAIN_LIFT or 0) > 0 then
                local pool = {}
                for _, p in ipairs(StandingNanoPts()) do
                    local N = S.nanos[p.uid]
                    if not (S.env.LiftBusy and S.env.LiftBusy(p.uid)) and not (N and N.adopted) then
                        local d = Dist2(p[1], p[2], ax, az)
                        pool[#pool + 1] = { uid = p.uid, d = d, own = N and 0 or 1 }
                    end
                end
                -- own spine nanos first, the rearmost of them; then the others, nearest first
                table.sort(pool, function(a, b)
                    if a.own ~= b.own then return a.own < b.own end
                    if a.own == 0 then if a.d ~= b.d then return a.d > b.d end else if a.d ~= b.d then return a.d < b.d end end
                    return a.uid < b.uid
                end)
                local sent = 0
                for k = 1, math.min(G.CHAIN_LIFT, #pool) do
                    local side = (k % 2 == 1) and 1 or -1
                    local lx, lz = ax + S.grid.px * 190 * side, az + S.grid.pz * 190 * side
                    if S.env.Lift and S.env.Lift(pool[k].uid, lx, lz, "spine chain " .. block.index) then sent = sent + 1 end
                end
                Log("grid: block #%d: no standing nano in reach -- %d of %d nano(s) asked to be flown in%s", block.index, sent, G.CHAIN_LIFT,
                    S.env.Lift and "" or " (no air lift)")
            end
        end
        if cell.leap then
            block.leap = true
            S.leaps = (S.leaps or 0) + 1
            -- the first few leap blocks: fly in the spine's rearmost nanos (farthest from the new block) to help build it
            if (S.leapLifts or 0) < G.LEAP_LIFT_BLOCKS and env.Lift then
                local pool = {}
                for uid, N in pairs(S.nanos) do
                    if not N.adopted and Alive(uid) and not (env.LiftBusy and env.LiftBusy(uid)) then
                        local x, _, z = Spring.GetUnitPosition(uid)
                        if x then pool[#pool + 1] = { uid = uid, d = Dist2(x, z, ax, az) } end
                    end
                end
                table.sort(pool, function(p, q) if p.d ~= q.d then return p.d > q.d end return p.uid < q.uid end)
                local sent = 0
                for k = 1, math.min(G.LEAP_LIFT_NANOS, #pool) do
                    local side = (k % 2 == 1) and 1 or -1
                    local lx, lz = ax + S.grid.px * 190 * side, az + S.grid.pz * 190 * side
                    if env.Lift(pool[k].uid, lx, lz, "spine leap " .. block.index) then sent = sent + 1 end
                end
                if sent > 0 then S.leapLifts = (S.leapLifts or 0) + 1 end
                Log("grid: leap block #%d: %d nano(s) asked to be flown in (lifted leaps %d of %d)", block.index, sent, S.leapLifts or 0, G.LEAP_LIFT_BLOCKS)
            end
        end
        return block
    end
    Log("opened block #%d at (%d, %d): %d nanos (%d held), %d slots", block.index, ax, az, n, #block.held, #block.slotsIdx)
    return block
end

local function ReleaseHeld(block, k, list)
    list = list or "held"
    local n = 0
    while n < k and #block[list] > 0 do
        local it = table.remove(block[list], 1)
        it.waitsFor, it.spineWaits = it.spineWaits, nil
        n = n + 1
    end
    return n
end

local function NanoDef() return UnitDefNames.cornanotc end

-- Blocks with both lab slots free: the "open" blocks a transition can put labs in.
local function SpareBlocks()
    local n = 0
    for _, b in ipairs(S.blocks) do
        local free = true
        for _, s in ipairs(b.slotsIdx) do if s.state ~= "free" then free = false; break end end
        if free then n = n + 1 end
    end
    return n
end

-- Share of the standing, finished nanos that are building something (parked or idle ones count as unused), smoothed.
-- nil while no nano stands (no gate then).
local function NanoUtil()
    if S.frame - (S.utilFrame or -1e9) < 15 then return S.util end
    S.utilFrame = S.frame
    local n, busy = 0, 0
    for uid in pairs(S.nanos) do
        if Alive(uid) and not Spring.GetUnitIsBeingBuilt(uid) then
            n = n + 1
            if Spring.GetUnitIsBuilding(uid) ~= nil then busy = busy + 1 end
        end
    end
    if n == 0 then S.util = nil; return nil end
    local u = busy / n
    S.util = S.util and (S.util * 0.8 + u * 0.2) or u
    return S.util
end

-- Is the build-ahead / extra-lab gate open?  (always, when NANO_UTIL_GATE is 0 or no nano stands)
local function UtilOpen()
    local g = Cfg().NANO_UTIL_GATE or 0
    if g <= 0 then return true end
    local u = NanoUtil()
    return u == nil or u >= g
end

local function ThrottleNanos()
    local K = Cfg()
    local allowed, inflight = 0, 0
    for _, b in ipairs(S.blocks) do
        for _, q in ipairs(BlockQueues(b)) do
            for _, it in ipairs(q) do
                if it.cls == "nano" and not IsHeld(it) and it.status ~= "skipped" then
                    allowed = allowed + 1
                    if it.status ~= "built" then inflight = inflight + 1 end
                end
            end
        end
    end
    local ready = (not S.env.MexGridsReady) or S.mexReady
    local ahead = (ready and S.income >= K.BUILD_AHEAD_INCOME and UtilOpen()) and K.BUILD_AHEAD or 0
    local nanoShare = math.max(S.share, S.nanoFloor, ahead)
    if K.NANO_SHARE_CAP then nanoShare = math.min(nanoShare, K.NANO_SHARE_CAP) end
    local mult = S.freeRun and K.FLOAT_MULT or 1
    do local SGr = GCfg and GCfg() and GCfg().SHORT_GROW; if SGr and SGr.AHEAD and S.frame >= (SGr.FROM or 0) and not S.freeRun then mult = SGr.AHEAD end end
    local need = math.ceil(K.NANO_HEADROOM * nanoShare * S.income * mult / math.max(S.nanoRate, 1e-6) - 1e-9)
    if (S.spendFloor or 0) > 0 then
        local g = UnitDefNames.corgator
        local nd = NanoDef()
        if g and nd and (g.buildTime or 0) > 0 and (g.metalCost or 0) > 0 then
            local gRate = (nd.buildSpeed or 200) * g.metalCost / g.buildTime    -- metal/s one nano puts into gators
            need = math.max(need, math.ceil(K.NANO_HEADROOM * S.spendFloor / gRate - 1e-9))
        end
    end
    do
        local G = GCfg and GCfg()
        local SGr = G and G.SHORT_GROW
        local was = S.gridShort
        S.gridShort = (SGr and S.frame >= (SGr.FROM or 0) and need > allowed + (SGr.MARGIN or 4)) and true or false
        if S.gridShort ~= was and SGr then
            Log("grid: %s (nanos released %d, the spend needs %d)", S.gridShort and "SHORT of nanos -- grows as if floating" or "nanos caught up", allowed, need)
        end
    end
    S.nanoAllowed, S.nanoNeed = allowed, need    -- nanoNeed (what the spend uses) drives guarding; slack nanos stay parked
    -- slack: keep SLACK_BLOCKS blocks free of labs, with every nano of theirs standing, on top of the blocks in use
    local buildNeed = need
    -- LAB_MIN_NANOS: build (not necessarily use) the nanos a waiting lab needs: LAB_MIN_NANOS per lab, placed ones + the next
    if (K.LAB_MIN_NANOS or 0) > 0 then
        local placed = 0
        for _, slot in ipairs(S.slots) do if slot.state == "build" or slot.state == "lab" then placed = placed + 1 end end
        buildNeed = math.max(buildNeed, K.LAB_MIN_NANOS * (1 + placed))
    end
    S.spare = SpareBlocks()
    if K.SLACK_BLOCKS > 0 and ready and S.income >= K.SLACK_INCOME and (S.bankFrac or 1) >= K.SLACK_MIN_BANK then
        buildNeed = math.max(need, (#S.blocks - S.spare + K.SLACK_BLOCKS) * (GCfg() and 4 or K.NANOS_PER_BLOCK))
    end
    -- NANO_CAP = { max, untilF }: until that frame at most `max` spine nanos are built (a nano is 230 metal that is not army)
    local cap = K.NANO_CAP
    if cap and S.frame < (cap.untilF or 0) then buildNeed = math.min(buildNeed, cap.max) end
    -- NANO_BUILD_UTIL: the standing nanos are mostly idle (a lab waiting for its next order, or metal short): more nanos would only add idle ones
    if (K.NANO_BUILD_UTIL or 0) > 0 and allowed > 0 and not S.gridFloat then      -- (GRID floating: metal is there, build)
        local u = NanoUtil()
        if u ~= nil and u < K.NANO_BUILD_UTIL then
            local floorNeed = (K.LAB_MIN_NANOS or 0) > 0 and K.LAB_MIN_NANOS * (1 + (function() local p = 0; for _, slot in ipairs(S.slots) do if slot.state == "build" or slot.state == "lab" then p = p + 1 end end return p end)()) or 0
            buildNeed = math.min(buildNeed, math.max(allowed, floorNeed))
            if S.frame - (S.utilLogF or -1e9) >= 900 and need > allowed then
                S.utilLogF = S.frame
                Log("nano gate: %d nanos stand, %.0f%% building (< %.0f%%): none of the %d more wanted are built", allowed, u * 100, K.NANO_BUILD_UTIL * 100, need - allowed)
            end
        end
    end
    S.nanoBuildNeed = buildNeed
    if allowed >= buildNeed then return end
    local k = math.min(K.NANO_BATCH, buildNeed - allowed, K.NANO_INFLIGHT - inflight)
    for _, b in ipairs(S.blocks) do
        if k <= 0 then break end
        k = k - ReleaseHeld(b, k)
    end
    -- every block fully released and still short: open the next (one at a time)
    if k > 0 and S.started and not (S.openAfter and S.frame < S.openAfter) then
        for _, b in ipairs(S.blocks) do if #b.held > 0 then return end end
        for _, ses in ipairs(S.sessions) do
            if ses.kind == "block" and not ses.done then
                local n, built = 0, 0
                for _, it in ipairs(ses.state.queue) do
                    if it.cls == "nano" and not IsHeld(it) then
                        n = n + 1
                        if it.status == "built" then built = built + 1 end
                    end
                end
                if n == 0 or built < Cfg().BLOCK_OPEN_FRAC * n then return end
            end
        end
        OpenBlock()
    end
end

-- Energy storage worth STORE_SECONDS of energy income (on top of whatever else stands), built from the blocks' held
-- corestors.  Without it a late game bank of 6-7k is under a second of a 16k/s income and the bank fraction says nothing.
local function ThrottleStorage(res)
    local K = Cfg()
    if not (S.mexReady and res and res.energyStorage and res.energyIncome) then return end
    local sd = UnitDefNames[K.STORE_UNIT]
    local per = (sd and sd.energyStorage and sd.energyStorage > 0) and sd.energyStorage or 6000
    local allowed, inflight, built = 0, 0, 0
    for _, b in ipairs(S.blocks) do
        for _, it in ipairs(b.ses.state.queue) do
            if it.n == K.STORE_UNIT and it.act ~= "reclaim" and not IsHeld(it) and it.status ~= "skipped" then
                allowed = allowed + 1
                if it.status == "built" then built = built + 1 else inflight = inflight + 1 end
            end
        end
    end
    local target = K.STORE_SECONDS * res.energyIncome
    local other = math.max(0, res.energyStorage - built * per)
    local need = math.max(0, math.ceil((target - other) / per - 1e-9))
    S.storeAllowed, S.storeNeed, S.storeTarget = allowed, need, target
    if allowed >= need or S.income < K.STORE_INCOME or (S.bankFrac or 1) < K.STORE_MIN_BANK then return end
    local k = math.min(K.STORE_BATCH, need - allowed, K.STORE_INFLIGHT - inflight)
    for _, b in ipairs(S.blocks) do
        if k <= 0 then break end
        k = k - ReleaseHeld(b, k, "heldStore")
    end
end

-- ── Labs: plan, place, swap ──────────────────────────────────────────────────

local function Standing()
    local have, building = {}, {}
    if S.frame < Cfg().EXPECT_UNTIL then
        for name, n in pairs(S.expect) do if n > 0 then have[name] = (have[name] or 0) + n end end
    end
    for uid, L in pairs(S.labs) do          -- a lab the host built (the line's vehicle plant) counts as standing
        if not L.slot and not L.leaving and Alive(uid) then have[L.name] = (have[L.name] or 0) + 1 end
    end
    for _, slot in ipairs(S.slots) do
        if slot.state == "lab" then have[slot.labName] = (have[slot.labName] or 0) + 1
        elseif slot.state == "build" then building[slot.labName] = (building[slot.labName] or 0) + 1 end
    end
    return have, building
end

local function LabAllowed(name)
    local d = UnitDefNames[name]
    if not d then return false end
    local K = Cfg()
    if (d.metalCost or 0) < K.GATE_COST or S.floating or not S.env.ArmyValue then return true end
    return (S.env.ArmyValue() or 0) >= K.GATE_MARGIN * d.metalCost
end

local function IsWide(name)
    local d = UnitDefNames[name]
    return d ~= nil and (math.max(d.xsize or 0, d.zsize or d.ysize or 0) * 8 > Cfg().WIDE_ELMOS or (Cfg().WIDE_LABS or {})[name] == true)
end

-- The other slot of a slot's block (a block has two).
local function Partner(slot)
    for _, o in ipairs(slot.block.slotsIdx) do if o ~= slot then return o end end
    return nil
end

-- GRID: does the plan want a gantry (or is one being placed)?
local function GridT3Wanted()
    local gd = UnitDefNames[ROLES.Get("lab_t3")]
    if not gd then return false end
    if S.need and (S.need[gd.name] or 0) > 0 then return true end
    for _, sl in ipairs(S.slots) do if sl.kind == "t3" and sl.state == "build" then return true end end
    return false
end

-- GRID: a free slot of the lab's tier (t1 block / t2 lane / t3 crossing) whose lab boxes in no door, nearest the pull point.
-- (a lane takes a T2 lab beside standing T1 labs: they are reclaimed once it stands, GridOnLab)
local function GridFreeSlot(name)
    local tier = LabTier(name)
    local gantryWanted = tier == "t2" and GridT3Wanted()
    if tier == "t3" then                                        -- one gantry job at a time (it waits for an air con)
        for _, s in ipairs(S.slots) do if s.kind == "t3" and s.state == "build" then return nil end end
    end
    local px, pz = PullPoint()
    local list = {}
    for _, s in ipairs(S.slots) do
        if s.kind == tier and s.state == "free" and not s.off and not s.merged and not s.fill and not (s.reservedF and S.frame - s.reservedF < 5400) and not (s.badUntil and S.frame < s.badUntil) then
            -- (while a gantry is wanted, a lane next to a free crossing -- its door lane or the lane whose door it is -- takes no T2 / air lab:
            -- eco_sim 2026-11-23, T2 and air labs took every gantry column's lanes and no crossing could be used for 2.5 min)
            local keepFree = false
            if tier == "t2" and gantryWanted then
                for _, ci in ipairs({ s.gi, s.gi - 1 }) do
                    local x = S.gslots["t3" .. ci .. ":" .. s.gj]
                    if x and x.state == "free" then keepFree = true end
                end
            end
            if not keepFree then list[#list + 1] = { s = s, d = Dist2(s.wx, s.wz, px, pz) } end
        end
    end
    -- FIRST_LABS: a first lab goes in the block with the most standing spine nanos in reach (a slot in a bare block was skipped after 23 s)
    if S.firstLabsForcing and tier == "t1" then
        local R2 = NanoReach() ^ 2
        for _, e in ipairs(list) do
            local n = 0
            for uid in pairs(S.nanos) do
                if Alive(uid) and not Spring.GetUnitIsBeingBuilt(uid) then
                    local x, _, z = Spring.GetUnitPosition(uid)
                    if x and Dist2(x, z, e.s.wx, e.s.wz) <= R2 then n = n + 1 end
                end
            end
            e.d = e.d - n * 1e12
        end
    end
    table.sort(list, function(a, b) if a.d ~= b.d then return a.d < b.d end; return a.s.id < b.s.id end)
    local G0 = GCfg()
    local ud0 = UnitDefNames[name]
    for _, e in ipairs(list) do
        local s = e.s
        -- SLOT_GROUND_TEST: a lane a building stands on (the line's mexes / winds the lattice grew over) rests instead of taking the lab.
        -- (lanes only: a gantry's crossing is blocked by our own inner nanos until its job reclaims them)
        local groundOK = true
        if G0 and G0.SLOT_GROUND_TEST and tier == "t2" and ud0 and s.wx then
            -- (a building that is NOT the spine's own on the lab's footprint: TestBuildOrder also failed on the spine's corner nanos touching the
            -- snapped footprint, and no T2 lab could stand in any lane -- games 6-8, 2026-11-27: never a T2 vehicle plant / bot lab / gantry)
            local h = 4 * math.max(ud0.xsize or 12, ud0.zsize or 12) - 8
            local blocked = false
            for _, uid in ipairs(Spring.GetUnitsInRectangle(s.wx - h, s.wz - h, s.wx + h, s.wz + h) or {}) do
                if not (S.labs[uid] or S.nanos[uid]) then
                    local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
                    if d and (d.isBuilding or d.isFactory or d.isImmobile) and not d.canFly then blocked = true; break end
                end
            end
            if blocked then
                groundOK = false
                s.badUntil = S.frame + (G0.SLOT_BAD_S or 60) * 30
                Log("grid: %s cannot stand in lane slot %d at (%d, %d): something is built there; it rests %ds", name, s.id, s.wx, s.wz, G0.SLOT_BAD_S or 60)
            end
        end
        local ok = groundOK and GridDoorsOK(function(st)
            if tier == "t1" then st.blocks[s.gi][s.gj].lab = name
            else
                local t = (tier == "t2") and st.lanes or st.cross
                t[s.gi] = t[s.gi] or {}
                t[s.gi][s.gj] = name
            end
        end)
        if ok then return s end
        if groundOK and S.frame - (s.doorLogF or -1e9) >= 1800 then
            s.doorLogF = S.frame
            Log("grid: %s in slot %d would box in a door; skipped", name, s.id)
        end
    end
    -- a gantry's crossing is the door of its row's lane lab (i, j), and the next row's lane (i+1, j) is the gantry's own door: the labs in
    -- those two lanes are cleared first, and the lanes kept (eco_sim 2026-11-23: a T1 air lab in a lane kept the only crossing boxed all game)
    if tier == "t3" then
        for _, e in ipairs(list) do
            local s = e.s
            local lanes = {}
            for _, li in ipairs({ s.gi, s.gi + 1 }) do
                local lane = S.gslots["t2" .. li .. ":" .. s.gj]
                if lane then lanes[#lanes + 1] = lane end
            end
            local busy, blocked = {}, false
            for _, lane in ipairs(lanes) do
                if lane.state == "lab" then
                    -- only a lab the plan does not need (eco_sim 2026-11-23: working T2 plants were cleared for gantries no air con came for, and the
                    -- army's spend fell from ~300 to 22 m/s at 16:00)
                    -- (a lab the plan still needs only once the gantry's con is held: then the gantry goes up at once and the lab comes back
                    -- in another lane)
                    local conReady = S.t3con ~= nil and Alive(S.t3con)
                    if lane.keep or not lane.uid or not (lane.surplusSince or conReady) then blocked = true else busy[#busy + 1] = lane end
                elseif lane.state ~= "free" then blocked = true end         -- a lab being built / cleared there: wait
            end
            if not blocked and #busy > 0 then
                local ok = GridDoorsOK(function(st)
                    for _, lane in ipairs(lanes) do if st.lanes[lane.gi] then st.lanes[lane.gi][lane.gj] = nil end end
                    st.cross[s.gi] = st.cross[s.gi] or {}
                    st.cross[s.gi][s.gj] = name
                end)
                if ok then
                    for _, lane in ipairs(lanes) do lane.reservedF = S.frame end   -- (3 minutes: the gantry's job takes the crossing before then)
                    for _, lane in ipairs(busy) do
                        Log("grid: %s wants crossing slot %d: lane slot %d's %s is cleared first (it boxes the gantry or its door)", name, s.id, lane.id, tostring(lane.labName))
                        StartClearFwd(lane)
                    end
                    return nil
                end
            elseif not blocked then
                for _, lane in ipairs(lanes) do lane.reservedF = S.frame end     -- both free: keep them free for it
            end
        end
    end
    return nil
end

-- A free slot; for a wide lab, a block whose slots are BOTH free.
local function FreeSlot(wide, name)
    if GCfg() then return GridFreeSlot(name) end
    for _, s in ipairs(S.slots) do
        if s.state == "free" and not (s.badUntil and S.frame < s.badUntil) then
            if not wide then return s end
            local p = Partner(s)
            if p and p.state == "free" then return s end
        end
    end
    return nil
end

local function JobCount()
    local n = 0
    for _, ses in ipairs(S.sessions) do if ses.kind ~= "block" and not ses.done then n = n + 1 end end
    return n
end

-- GRID: a crossing's 4 inner corner nanos (the gantry overlaps them by 24): { {uid, item, x, z (offset from the slot's anchor block)} }
local function GridInnerNanos(slot)
    local out = {}
    local corners = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }    -- slot.nbr = blocks (i,j), (i,j+1), (i+1,j), (i+1,j+1)
    local abu, abv = SG.BlockUV(S.grid, slot.block.gi, slot.block.gj)
    for k, b in ipairs(slot.nbr or {}) do
        local bu, bv = SG.BlockUV(S.grid, b.gi, b.gj)
        local nu, nv = bu + corners[k][1] * 72, bv + corners[k][2] * 72
        local wx, wz = SG.ToWorld(S.grid, nu, nv)
        local e = { x = nu - abu, z = nv - abv, wx = wx, wz = wz }
        for _, q in ipairs(BlockQueues(b)) do
            for _, it in ipairs(q) do
                if it.cls == "nano" and math.abs(it.wx - wx) <= 24 and math.abs(it.wz - wz) <= 24 then e.item = it end
            end
        end
        for uid in pairs(S.nanos) do
            local x, _, z = Spring.GetUnitPosition(uid)
            if x and math.abs(x - wx) <= 24 and math.abs(z - wz) <= 24 then e.uid = uid end
        end
        out[#out + 1] = e
    end
    return out
end

local function StartBuild(slot, name)
    local x, z = slot.x, slot.z
    local layout = nil
    if GCfg() and slot.kind == "t3" then
        -- the gantry's job: the 4 inner nanos (as built entries, then reclaims), then the gantry (the placer makes it wait for the reclaims)
        layout = {}
        local pre = {}
        for _, e in ipairs(GridInnerNanos(slot)) do
            if e.item then e.item.sacrificed = true; if e.item.status ~= "built" then e.item.status = "skipped" end end
            if e.uid then
                layout[#layout + 1] = { n = "cornanotc", x = e.x, z = e.z, f = 0 }
                layout[#layout + 1] = { n = "cornanotc", x = e.x, z = e.z, f = 0, a = "reclaim" }
                pre[#pre + 1] = e
            end
        end
        layout[#layout + 1] = { n = name, x = x, z = z, f = 1 }
        slot.inner = pre
    elseif IsWide(name) and not GCfg() then
        local p = Partner(slot)
        x, z = Cfg().WIDE_X, 0
        slot.wide = true
        if p then p.state, p.owner = "taken", slot end
    end
    local ses = NewSession("lab", layout or { { n = name, x = x, z = z, f = 1 } }, slot.block.ax, slot.block.az,
                           { slot = slot })
    if layout and slot.inner then
        local k = 0
        for _, it in ipairs(ses.state.queue) do        -- the standing nanos are the queue's "built" entries (the placer reclaims only its own)
            if it.act ~= "reclaim" and it.n == "cornanotc" then
                k = k + 1
                local e = slot.inner[k]
                if e and e.uid then it.status, it.built, it.frameID = "built", true, e.uid end
            end
        end
    end
    slot.state, slot.labName, slot.ses = "build", name, ses
    Log("slot %d: building %s", slot.id, name)
end

-- CLEAR_NEEDS_CON: is one of our cons that can build `labName` (or, nil, any lab the plan builds the comp with) within CLEAR_CON_R?
local function ConInRange(x, z, labName)
    local K = Cfg()
    if not K.CLEAR_NEEDS_CON then return true end
    local targets = {}
    if labName then
        local d = UnitDefNames[labName]
        if d then targets[1] = d.id end
    else
        for name, share in pairs(S.plan or {}) do
            local d = UnitDefNames[name]
            if d and share > 0 then targets[#targets + 1] = d.id end
        end
    end
    local r2 = K.CLEAR_CON_R * K.CLEAR_CON_R
    for uid in pairs(S.cons) do
        local bd = Spring.GetUnitDefID(uid)
        if bd then
            local ux, _, uz = Spring.GetUnitPosition(uid)
            if ux and (ux - x) ^ 2 + (uz - z) ^ 2 <= r2 then
                for _, t in ipairs(targets) do
                    if S.env.BP_PLACER.CanBuild(bd, t) then return true end
                end
            end
        end
    end
    return false
end

-- world position of a slot's lab (its unit), else the block's anchor
local function SlotPos(slot)
    if slot.uid then
        local x, _, z = Spring.GetUnitPosition(slot.uid)
        if x then return x, z end
    end
    return slot.block.ax, slot.block.az
end

local function StartClear(slot)
    local cx, cz = slot.x, slot.z
    if slot.wide then cx, cz = Cfg().WIDE_X, 0 end
    -- The placer finds a reclaim target only among its OWN queue entries that carry a unit (blueprint_placer FindReclaimTarget): a reclaim
    -- item alone read "nothing standing there" and finished at once, so the slot was freed with the lab still on it (CORE_STD games 4-8:
    -- the old plants stood all game and the new plant could not be placed over them).  The lab goes into the queue as a built entry first.
    local ses = NewSession("clear", { { n = slot.labName, x = cx, z = cz, f = 1 }, { n = slot.labName, x = cx, z = cz, f = 1, a = "reclaim" } },
                           slot.block.ax, slot.block.az, { slot = slot })
    do
        local first = ses.state.queue[1]
        if first and slot.uid then first.status, first.built, first.frameID = "built", true, slot.uid end
    end
    local was = slot.labName
    slot.state, slot.ses = "clear", ses
    if slot.uid then
        local L = S.labs[slot.uid]
        if L then L.leaving = true end
        Spring.GiveOrderToUnit(slot.uid, CMD_STOP, {}, {})
        -- FAST_CLEAR: every spine nano in reach reclaims it now (a T1 lab is ~630 metal: 30 m/s of mexes for every second it stands unneeded)
        local NANO = S.env.NANO
        if Cfg().FAST_CLEAR and NANO and NANO.Reclaim then
            local lx, _, lz = Spring.GetUnitPosition(slot.uid)
            local n = 0
            for uid in pairs(S.nanos) do
                local x, _, z = Spring.GetUnitPosition(uid)
                local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
                local r = (d and d.buildDistance or 400) + 60
                if x and lx and (x - lx) ^ 2 + (z - lz) ^ 2 <= r * r and NANO.Reclaim(0.2, uid, slot.uid) then n = n + 1 end
            end
            if n > 0 then Log("slot %d: %d nanos reclaim the %s", slot.id, n, tostring(was)) end
        end
    end
    slot.clearF, slot.lagFrom = S.frame, slot.surplusSince or S.frame     -- (strategy lag: from the moment the plan stopped needing it)
    Log("slot %d: clearing %s", slot.id, tostring(was))
end
StartClearFwd = StartClear

-- ── GRID: swaps and nano fill ────────────────────────────────────────────────

-- Fill nanos (spine_grid's "fill" items for one block or one lane), held until ThrottleNanos releases them, nearest (fx, fz) first.
-- `mark(st)` sets the block / lane to "fill" in a lattice state; nothing is filled if that would box in a door.
local function GridFillSession(b, mark, keyPrefix, fx, fz, why)
    local st = GridState()
    local before = {}
    for _, it in ipairs(SG.Items(S.grid, st)) do before[it.key] = true end
    mark(st)
    local items = SG.Items(S.grid, st)
    if not SG.DoorPaths(items) then Log("grid: %s fill would box in a door; not filled", why); return nil end
    local bu, bv = SG.BlockUV(S.grid, b.gi, b.gj)
    local layout = {}
    for _, it in ipairs(items) do
        if it.kind == "fill" and not before[it.key] and it.key:sub(1, #keyPrefix) == keyPrefix then
            local wx, wz = SG.ToWorld(S.grid, it.u, it.v)
            layout[#layout + 1] = { n = it.n, x = it.u - bu, z = it.v - bv, f = 0, d = Dist2(wx, wz, fx or b.ax, fz or b.az) }
        end
    end
    -- (a fill nano on the spot of a corner nano that already stands is not new: the block's own corner)
    local own = {}
    for _, it in ipairs(b.ses.state.queue) do if it.cls == "nano" then own[#own + 1] = it end end
    local keep = {}
    for _, e in ipairs(layout) do
        local wx, wz = SG.ToWorld(S.grid, bu + e.x, bv + e.z)
        local dup = false
        for _, it in ipairs(own) do if math.abs(it.wx - wx) <= 8 and math.abs(it.wz - wz) <= 8 and not it.sacrificed then dup = true; break end end
        if not dup then keep[#keep + 1] = e end
    end
    if #keep == 0 then return nil end
    table.sort(keep, function(a, c) return a.d < c.d end)
    for _, e in ipairs(keep) do e.d = nil end
    local ses = NewSession("block", keep, b.ax, b.az, { fill = true, block = b })
    for _, it in ipairs(ses.state.queue) do
        if it.cls == "nano" then
            it.spineWaits, it.waitsFor = it.waitsFor, HOLD
            b.held[#b.held + 1] = it
        end
    end
    b.fillSes = b.fillSes or {}
    b.fillSes[#b.fillSes + 1] = ses
    Log("grid: %s: %d fill nanos queued (held for the spend)", why, #keep)
    return ses
end

-- A block whose T1 lab is gone (a T2 swap merged it, or a gantry's quad) becomes a 4x4 square of nanos.
local function GridFillBlock(b, fx, fz)
    local G = GCfg()
    if not (G and G.FILL) or b.filled then return end
    local s1 = b.slotsIdx[1]
    if s1 and s1.state ~= "free" then return end
    local ses = GridFillSession(b, function(st) st.blocks[b.gi][b.gj] = { lab = false, nanos = "fill" } end,
                                "f" .. b.gi .. ":" .. b.gj .. ":", fx, fz, string.format("block %d [%d:%d]", b.index, b.gi, b.gj))
    b.filled = true                       -- (also when nothing was queued: the square stays the nanos' and never takes a T1 lab again)
    if s1 then s1.merged = true end
    return ses
end

-- A side lane with no lab (a gantry's quad): 3 columns of nanos.
local function GridFillLane(slot, fx, fz)
    local G = GCfg()
    if not (G and G.FILL) or slot.fill or slot.state ~= "free" then return end
    slot.fill = true
    GridFillSession(slot.block, function(st)
        st.lanes[slot.gi] = st.lanes[slot.gi] or {}
        st.lanes[slot.gi][slot.gj] = "fill"
    end, "l" .. slot.gi .. ":" .. slot.gj .. ":", fx, fz, string.format("lane slot %d [%d:%d]", slot.id, slot.gi, slot.gj))
end

-- LAB_UTIL_GATE: the spine's T2 / T3 labs' utilization (lab_util.lua), the hold on new ones, and the feed of nanos round the under-used ones
local LUmod
local function LUG() local G = GCfg(); return G and G.LAB_UTIL_GATE or nil end
local function UtilLabs()
    local out = {}
    for _, sl in ipairs(S.slots) do
        -- (by TECH level, not footprint: a T1 air plant sits in a lane but is a cheap lab -- eco_sim 2026-11-27 held 8 of the 9 the bombers wanted)
        if (sl.kind == "t2" or sl.kind == "t3") and sl.state == "lab" and sl.uid and Alive(sl.uid) and BT.Tier(sl.labName or "") >= 2 then out[#out + 1] = sl end
    end
    return out
end
LabUtilHold = function(name, have, building)
    local U = LUG()
    if not (U and S.lu) then return false end
    if BT.Tier(name) < 2 then return false end                              -- (T2 / T3 labs by tech level)
    if S.floating then return false end                                     -- (a real float: the labs cannot spend it -- game 5, 2026-11-27: one Dragon lab, 184k banked)
    if (building[name] or 0) > 0 then return true end                       -- one at a time
    if (have[name] or 0) == 0 then return false end                         -- the first of a type is never held
    for _, sl in ipairs(UtilLabs()) do
        if sl.labName == name then
            local u = S.lu.Util(sl.uid)
            if not u or S.lu.Age(sl.uid, S.frame) < (U.AGE_S or 60) * 30 or u < (U.UTIL or 0.45) then
                if S.frame - (S.luHoldLogF or -1e9) >= 1800 then
                    S.luHoldLogF = S.frame
                    Log("lab util gate: no new %s -- lab %d runs at %.0f%% (< %.0f%%): it is fed nanos instead", name, sl.uid, (u or 0) * 100, (U.UTIL or 0.45) * 100)
                end
                return true
            end
        end
    end
    return false
end
local function LabUtilStep()
    local U = LUG()
    if not U then return end
    if not LUmod then local ok, m = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/lab_util.lua"); LUmod = ok and m or false end
    if not LUmod then return end
    S.lu = S.lu or LUmod.New{ teamID = Spring.GetMyTeamID() }
    local labs = UtilLabs()
    local ids = {}
    for _, sl in ipairs(labs) do ids[#ids + 1] = sl.uid end
    table.sort(ids)
    S.lu.Sample(S.frame, ids)
    if S.frame - (S.luFeedF or -1e9) < 300 then return end
    S.luFeedF = S.frame
    for _, sl in ipairs(labs) do
        local u = S.lu.Util(sl.uid)
        -- (fed only when BUSY but short of build power: an idle lab -- no orders -- gains nothing from nanos; eco_sim 2026-11-27 filled blocks round an
        -- idle T1 air plant at 1-9%)
        local busy, fed = S.lu.Busy(sl.uid) or 0, S.lu.Fed(sl.uid) or 1
        if u and busy >= (U.BUSY or 0.6) and fed < (U.UTIL or 0.45) and S.lu.Age(sl.uid, S.frame) >= (U.AGE_S or 60) * 30 and S.frame - (sl.feedF or -1e9) >= (U.FEED_S or 30) * 30 then
            u = fed
            -- the lab's own blocks: a lane (i, j) lies between blocks (i, j) and (i, j + 1); a gantry's quad is (i..i+1, j..j+1)
            local i, j = sl.gi, sl.gj
            local cands = {}
            if sl.kind == "t2" then
                cands = { { "lane", i, j - 1 }, { "lane", i, j + 1 }, { "block", i - 1, j }, { "block", i - 1, j + 1 }, { "block", i + 1, j }, { "block", i + 1, j + 1 } }
            else
                cands = { { "lane", i - 1, j }, { "lane", i + 2, j }, { "block", i - 1, j }, { "block", i - 1, j + 1 }, { "block", i + 2, j }, { "block", i + 2, j + 1 } }
            end
            local done = false
            for _, c in ipairs(cands) do
                if c[1] == "lane" then
                    local lane = S.gslots["t2" .. c[2] .. ":" .. c[3]]
                    if lane and lane.state == "free" and not lane.fill and not lane.temp then
                        GridFillLane(lane, sl.wx, sl.wz)
                        if lane.fill then done = true; Log("lab util: lab %d (%s) at %.0f%%: lane slot %d filled with nanos", sl.uid, sl.labName or "?", u * 100, lane.id) end
                    end
                else
                    local b = S.cells[c[2] .. ":" .. c[3]]
                    local s1 = b and b.slotsIdx and b.slotsIdx[1]
                    if b and not b.filled and (not s1 or s1.state == "free") then
                        GridFillBlock(b, sl.wx, sl.wz)
                        if b.filled then done = true; Log("lab util: lab %d (%s) at %.0f%%: block %d filled with nanos", sl.uid, sl.labName or "?", u * 100, b.index) end
                    end
                end
                if done then break end
            end
            sl.feedF = S.frame
        end
    end
    if S.frame - (S.luLogF or -1e9) >= 1800 and #labs > 0 then
        S.luLogF = S.frame
        local parts = {}
        for _, sl in ipairs(labs) do parts[#parts + 1] = string.format("%d %s %.0f%% (busy %.0f%%, fed %.0f%%)", sl.uid, sl.labName or "?", (S.lu.Util(sl.uid) or 0) * 100, (S.lu.Busy(sl.uid) or 0) * 100, (S.lu.Fed(sl.uid) or 0) * 100) end
        Log("lab util: %s (new T2 / T3 lab at %.0f%% on every one)", table.concat(parts, ", "), (U.UTIL or 0.45) * 100)
    end
end

-- A slot's lab now stands.  T2 in a lane: the T1 labs beside it are reclaimed (merged) and their blocks filled.  A gantry: its quad's empty
-- blocks and its free side lane are filled.
local function GridOnLab(slot)
    local G = GCfg()
    if not G then return end
    if slot.kind == "t1" and slot.merged then
        Log("grid: slot %d (%s) stands in a merged block: reclaimed", slot.id, tostring(slot.labName))
        StartClear(slot)
        return
    end
    if slot.kind == "t2" and G.T2_CLEARS and not slot.temp then
        local d = UnitDefNames[slot.labName or ""]
        if d and (d.metalCost or 0) >= Cfg().GATE_COST then
            for _, n in ipairs(slot.nbr or {}) do
                if not n.merged then
                    n.merged = true
                    if n.state == "lab" then StartClear(n)
                    elseif n.state == "free" then GridFillBlock(n.block, slot.wx, slot.wz) end
                    Log("grid: %s stands in lane slot %d: T1 slot %d merged", slot.labName, slot.id, n.id)
                end
            end
        end
    elseif slot.kind == "t3" then
        for _, b in ipairs(slot.nbr or {}) do
            local s1 = b.slotsIdx[1]
            if s1 and s1.state == "free" then GridFillBlock(b, slot.wx, slot.wz) end
        end
        local lane = S.gslots["t2" .. slot.gi .. ":" .. slot.gj]       -- the lane whose door is this crossing: it can never hold a lab now
        if lane and lane.state == "free" then GridFillLane(lane, slot.wx, slot.wz) end
    end
end

-- FAST_CLEAR: spine nanos that reach a slot's lab (game 13: 11 surplus labs stood 5 min after the burst -- clearing waited for a spine con in range,
-- though the nanos do the reclaiming)
local function NanosInReach(slot)
    if not slot.uid then return 0 end
    local lx, _, lz = Spring.GetUnitPosition(slot.uid)
    if not lx then return 0 end
    local n = 0
    for uid in pairs(S.nanos) do
        local x, _, z = Spring.GetUnitPosition(uid)
        local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
        local r = (d and d.buildDistance or 400) + 60
        if x and (x - lx) ^ 2 + (z - lz) ^ 2 <= r * r then n = n + 1 end
    end
    return n
end

-- RECLAIM_UNNEEDED: labs the plan has dropped (need 0) are cleared once one that builds the comp (plan share > 0) stands.  Slot labs
-- go through StartClear; an adopted lab (the host's own, not in a slot) gets a reclaim session at its own position.
local function ReclaimUnneeded(need, plan, have)
    local K = Cfg()
    local ready = false
    for name, share in pairs(plan) do if share > 0 and (have[name] or 0) > 0 then ready = true end end
    if not ready then return end
    local maxJobs = S.freeRun and K.MAX_JOBS_FLOAT or K.MAX_JOBS
    local stall = false
    if K.RECLAIM_ON_STALL then
        local m, ms, mp, mi = Spring.GetTeamResources(Spring.GetMyTeamID(), "metal")
        stall = m ~= nil and ms and ms > 0 and m < 0.03 * ms and (mp or 0) >= (mi or 0)
    end
    S.stallNow = stall
    if K.FAST_CLEAR then maxJobs = math.max(maxJobs, #S.slots) end       -- (clears are fast with the nanos: never queue one behind a build)
    for _, slot in ipairs(S.slots) do
        if JobCount() >= maxJobs then return end
        local unneeded = slot.state == "lab" and (need[slot.labName] or 0) == 0 and slot.surplusSince
        -- FAST_CLEAR (game 14: 5 T1 air plants stood 60-100 s after the T2 switch -- the plan still wanted 1-2 of the type, so they were SURPLUS,
        -- not "unneeded", and only a stall ate them): any lab over the plan's count goes, after RECLAIM_DELAY
        if K.FAST_CLEAR and not unneeded and slot.state == "lab" and slot.surplusSince then unneeded = slot.surplusSince end
        local stallSurplus = stall and slot.state == "lab" and slot.surplusSince ~= nil
        if (unneeded and S.frame - slot.surplusSince >= K.RECLAIM_DELAY or stallSurplus) and (ConInRange(SlotPos(slot)) or (K.FAST_CLEAR and NanosInReach(slot) > 0)) then
            if stallSurplus and not unneeded then Log("slot %d: metal stalls -- surplus %s eaten", slot.id, tostring(slot.labName)) end
            S.eatenF = S.eatenF or {}
            S.eatenF[slot.labName] = S.frame       -- (EAT_HOLD_S: no new lab of an eaten type for a while -- no eat / rebuild churn)
            StartClear(slot)
        end
    end
    local ids = {}
    for uid, L in pairs(S.labs) do if L.adopted and not L.leaving then ids[#ids + 1] = uid end end
    table.sort(ids)
    for _, uid in ipairs(ids) do
        local L = S.labs[uid]
        if (need[L.name] or 0) == 0 and Alive(uid) and not L.keep then
            L.surplusSince = L.surplusSince or S.frame
            if S.frame - L.surplusSince >= K.RECLAIM_DELAY and JobCount() < maxJobs then
                local x, _, z = Spring.GetUnitPosition(uid)
                if x and ConInRange(x, z) then
                    local cses = NewSession("clear", { { n = L.name, x = 0, z = 0, f = 1 }, { n = L.name, x = 0, z = 0, f = 1, a = "reclaim" } }, x, z,
                                            { adoptedUid = uid })
                    local first = cses.state.queue[1]
                    if first then first.status, first.built, first.frameID = "built", true, uid end
                    L.leaving = true
                    Spring.GiveOrderToUnit(uid, CMD_STOP, {}, {})
                    Log("adopted %s %d: clearing (no longer in the plan)", L.name, uid)
                end
            end
        else
            L.surplusSince = nil
        end
    end
end

-- Can anything we have make a con that can place this lab?  A con already standing, or a standing lab that builds one.
local function HasConSource(labName)
    local target = UnitDefNames[labName]
    if not target then return true end
    if AirOnly(labName) then return S.env.QueueAirCon ~= nil or S.env.TakeCon ~= nil end    -- an air con can be pulled / ordered
    for uid, state in pairs(S.cons) do
        local bd = Spring.GetUnitDefID(uid)
        if bd and S.env.BP_PLACER.CanBuild(bd, target.id) then return true end
    end
    for uid in pairs(S.labs) do        -- a standing lab that makes a ground con able to place it
        local ld = UnitDefs[Spring.GetUnitDefID(uid) or -1]
        if ld and BT.ConMadeBy(ld, { canPlace = target.id }) then return true end
    end
    -- CON_PLAN: any con or lab of ours (the line's bot labs make the T1 bot con a T2 bot lab needs)
    local cp = Cfg().CON_PLAN and CP()
    if cp and cp.Reachable(target.id, Spring.GetMyTeamID(), { air = S.env.QueueAirCon ~= nil }) then return true end
    return false
end

-- A planned lab nobody can place (a T2 plant needs a T1 con, which a T1 lab makes) pulls in the cheapest T1 lab that
-- makes such a con.  `plan` gets the lab with share 0, so it counts once.
function M.Enablers(plan, hasSource)
    local K = Cfg()
    for _ = 1, 3 do                               -- a T3 plant needs a T2 con, whose lab needs a T1 con...
    local names = {}
    for name in pairs(plan) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        local d = UnitDefNames[name]
        if d and (d.metalCost or 0) >= K.GATE_COST and not hasSource(name) then
            local allow = {}                          -- the candidate labs not in the plan yet
            for _, cand in ipairs(K.LAB_CANDIDATES) do if not plan[cand] then allow[cand] = true end end
            local e = BT.EnablerLab(d, allow)
            local best = e and e.name
            if best then plan[best] = 0 end
        end
    end
    end
end

-- ── WAVE_SWAP / IDLE_LAB_T2 (CORE) ──────────────────────────────────────────

-- Is a lab of the previous stance that waits to be swapped out: it keeps producing the previous stance's units (lab_rules asks).
-- GRID (user 2026-11-23, game 3: "the T2 labs completely stopped making units ... a transition needs to be fast and units still need to be made"):
-- with WAVE_SWAP every spine lab the new stance has no use for keeps making the previous stance's units -- a lab with nothing in the comp
-- would otherwise stand idle while the new labs go up (the army budget still caps the total)
function M.IsReplacing(labID)
    if not S or not Cfg().WAVE_SWAP then return false end
    local L = S.labs[labID]
    local slot = L and L.slot
    if GCfg() then return slot ~= nil and slot.state == "lab" and not L.leaving and (S.need[L.name] or 0) == 0 end
    return slot ~= nil and slot.state == "lab" and slot.surplusSince ~= nil and not L.leaving
end

local function LabBusy(uid)
    if S.env.LabBusy then return S.env.LabBusy(uid) end
    local cmds = Spring.GetFactoryCommands and Spring.GetFactoryCommands(uid, -1) or Spring.GetUnitCommands(uid, -1)
    if type(cmds) == "table" and #cmds > 0 then return true end
    return Spring.GetUnitIsBuilding(uid) ~= nil
end

-- Clear the slots in `list` (most-wanted-first order is the caller's).  No RECLAIM_DELAY, no job cap, no con-in-range test.
local function ClearWave(list)
    for _, slot in ipairs(list) do StartClear(slot) end
end

-- WAVE_SWAP: replace the surplus labs where a lab the plan needs is missing and no free slot takes it.  Wave 1 = half (spread over
-- the blocks, round robin), wave 2 = the rest SWAP_WAVE_GAP after wave 1's new labs stand.
local function SwapWaves(need, have, building)
    local K = Cfg()
    local missing, wideWanted = 0, false
    for name, n in pairs(need) do
        local m = n - (have[name] or 0) - (building[name] or 0)
        local d0 = UnitDefNames[name]
        if m > 0 and not (d0 and (d0.metalCost or 0) >= K.GATE_COST and not HasConSource(name)) then
            missing = missing + m * (IsWide(name) and 2 or 1)        -- a wide lab (the gantry) takes both slots of a block
            if IsWide(name) then wideWanted = true end
        end
    end
    local free, clearing, victims = 0, 0, {}
    local forced = S.swapFresh or S.swap ~= nil
    for _, slot in ipairs(S.slots) do
        if slot.state == "free" then free = free + 1
        elseif slot.state == "clear" then clearing = clearing + 1
        elseif slot.state == "lab" and slot.surplusSince and not slot.keep and not slot.wide
               and ((forced and S.plan[slot.labName] == nil) or S.frame - slot.surplusSince >= K.RECLAIM_DELAY) then
            -- a lab the plan dropped (a stance change) goes at once; one only beyond its count (the need wobbles with income) waits
            victims[#victims + 1] = slot
        end
    end
    local want = missing - free - clearing
    -- a lab the stance dropped goes whether or not another lab is missing (its BP would idle; the freed slot is refilled by the planner,
    -- else the idle-lab rule / spare blocks use it): reclaim all of them, in the two waves
    if forced then
        local obsolete = 0
        for _, v in ipairs(victims) do if S.plan[v.labName] == nil then obsolete = obsolete + 1 end end
        want = math.max(want, obsolete)
    end
    local sw = S.swap
    if sw and sw.stage == 1 then
        local done = true
        for _, e in ipairs(sw.slots) do
            local sl = e.slot
            local ok = (sl.state == "lab" and sl.uid ~= e.old) or (sl.state == "free" and missing == 0)
            if not ok then done = false end
        end
        if done or S.frame - sw.since >= K.SWAP_TIMEOUT then
            sw.stage, sw.gapUntil = 2, S.frame + K.SWAP_WAVE_GAP
            Log("swap: wave 1 done, wave 2 at +%ds", K.SWAP_WAVE_GAP / 30)
        end
    elseif sw and sw.stage == 2 then
        if S.frame >= sw.gapUntil then
            S.swap = nil
            if want > 0 and #victims > 0 then
                local n = math.min(want, #victims)
                table.sort(victims, function(a, b) return a.surplusSince < b.surplusSince end)
                local list = {}
                for i = 1, n do list[i] = victims[i] end
                Log("swap: wave 2, %d labs", #list)
                ClearWave(list)
            end
        end
    elseif not sw and want > 0 and #victims > 0 and clearing == 0 then
        local n = math.min(want, #victims)
        -- round robin over the blocks so each block keeps half its labs producing
        local byBlock, order = {}, {}
        table.sort(victims, function(a, b) return a.id < b.id end)
        for _, v in ipairs(victims) do
            local b = v.block.index
            if not byBlock[b] then byBlock[b] = {}; order[#order + 1] = b end
            table.insert(byBlock[b], v)
        end
        local picked, k = {}, 1
        if wideWanted then
            -- a wide lab needs BOTH slots of a block: take whole blocks (those with the most victims first)
            table.sort(order, function(a, b)
                if #byBlock[a] ~= #byBlock[b] then return #byBlock[a] > #byBlock[b] end
                return a < b
            end)
            for _, b in ipairs(order) do
                if #picked >= n then break end
                for _, v in ipairs(byBlock[b]) do picked[#picked + 1] = v end
            end
        else
            while #picked < n do
                local any = false
                for _, b in ipairs(order) do
                    local v = byBlock[b][k]
                    if v and #picked < n then picked[#picked + 1] = v; any = true end
                end
                if not any then break end
                k = k + 1
            end
        end
        n = #picked
        local half = n == 1 and 1 or math.ceil(n / 2)
        if wideWanted and n > 2 then                 -- keep the halves on whole blocks
            half = 2 * math.ceil(n / 4)
            if half >= n then half = n - (n % 2 == 0 and 2 or 1) end
            if half < 1 then half = n end
        end
        local wave = {}
        S.swap = { stage = 1, since = S.frame, slots = {} }
        for i = 1, half do
            wave[i] = picked[i]
            S.swap.slots[i] = { slot = picked[i], old = picked[i].uid }
        end
        Log("swap: wave 1, %d of %d labs", #wave, n)
        ClearWave(wave)
    end
end

-- IDLE_LAB_T2: a slot lab with nothing queued or building for IDLE_LAB_FRAMES is replaced by a T2 bot lab.
local function IdleLabs()
    local K = Cfg()
    for _, slot in ipairs(S.slots) do
        if slot.state == "lab" and slot.uid and Alive(slot.uid) then
            local L = S.labs[slot.uid]
            if L and not L.leaving then
                if LabBusy(slot.uid) then
                    L.emptySince = nil
                else
                    L.emptySince = L.emptySince or S.frame
                    local b = slot.block
                    -- (KEEP_REQUIRED: a lab that builds a unit a live lab_orders request names is never swapped -- COMPLEMENT's Tiger lab idles
                    -- whenever the Tigers are at their share)
                    local req = false
                    if K.KEEP_REQUIRED and S.required then
                        local Ld = UnitDefNames[slot.labName or ""]
                        for name in pairs(S.required) do
                            local ud = UnitDefNames[name]
                            if Ld and ud and BT.Options(Ld.id)[ud.id] then req = true; break end
                        end
                    end
                    if not req and slot.labName ~= K.IDLE_LAB_UNIT and S.frame - L.emptySince >= K.IDLE_LAB_FRAMES
                       and S.frame - (b.idleSwapAt or -1e9) >= K.IDLE_LAB_GAP and not slot.wide
                       and (not GCfg() or slot.kind == LabTier(K.IDLE_LAB_UNIT))     -- GRID: a T2 lab never goes into a T1 block's slot
                       and (S.floating or (S.bankFrac or 0) >= K.IDLE_LAB_MIN_BANK) and UnitDefNames[K.IDLE_LAB_UNIT]
                       and LabAllowed(K.IDLE_LAB_UNIT) and HasConSource(K.IDLE_LAB_UNIT) then
                        b.idleSwapAt = S.frame
                        slot.wantLab = K.IDLE_LAB_UNIT
                        Log("idle lab slot %d (%s) empty %ds -> %s", slot.id, slot.labName, (S.frame - L.emptySince) / 30, K.IDLE_LAB_UNIT)
                        StartClear(slot)
                    end
                end
            end
        end
    end
end

-- A freed slot that was promised a lab (IDLE_LAB_T2) gets it before the planner's missing loop.
local function FillWanted()
    local K = Cfg()
    for _, slot in ipairs(S.slots) do
        if slot.wantLab and slot.state == "free" then
            if JobCount() < math.max(K.MAX_JOBS, #S.slots) and HasConSource(slot.wantLab) then
                StartBuild(slot, slot.wantLab)
                slot.keep = true
            end
            slot.wantLab = nil
        end
    end
end

local function PlanLabs()
    local K = Cfg()
    if #S.units == 0 or #S.slots == 0 then return end
    local have, building = Standing()
    local standing = {}
    for n, c in pairs(have) do standing[n] = c end
    for n, c in pairs(building) do standing[n] = (standing[n] or 0) + c end
    local fresh = K.WAVE_SWAP and S.stanceChangeAt ~= nil and S.frame - S.stanceChangeAt <= K.SWAP_WINDOW
    S.swapFresh = fresh
    local plan, tab = M.Cover(S.units, standing, LabAllowed, fresh)
    -- REQUIRED (lab_orders, 2026-11-01): a unit another system asks the labs for (WG.LabOrders.Wanted: the Quakers of the arty element) that no
    -- planned lab builds gets the cheapest candidate lab that does, with a small share, past the army-value gate (the requester gates its timing)
    local reqOnly = {}    -- labs planned only for a lab_orders request
    for name in pairs(S.required or {}) do
        local ud = UnitDefNames[name]
        local covered = ud == nil
        for ln in pairs(plan) do
            local L = UnitDefNames[ln]
            if covered or (L and BT.Options(L.id)[ud.id]) then covered = true; break end
        end
        -- (an ADOPTED lab that stands and builds it covers it too: line_transition's lane labs, KIDNAP_BOT's T2 bot lab for the spies)
        if not covered then
            for uid, L in pairs(S.labs) do
                local Ld = L.adopted and not L.leaving and Alive(uid) and UnitDefNames[L.name]
                if Ld and BT.Options(Ld.id)[ud.id] then covered = true; break end
            end
        end
        if not covered then
            local best, bestCost
            for _, ln in ipairs(K.LAB_CANDIDATES) do
                local L = UnitDefNames[ln]
                if L and BT.Options(L.id)[ud.id] and (not best or (L.metalCost or 0) < bestCost) then best, bestCost = ln, L.metalCost or 0 end
            end
            if best then
                reqOnly[best] = true
                plan[best] = K.REQUIRED_SHARE
                tab[best] = tab[best] or { name = best, defID = UnitDefNames[best].id, cost = bestCost, units = {} }
                if not (S.reqLogged or {})[best] then
                    S.reqLogged = S.reqLogged or {}
                    S.reqLogged[best] = true
                    Log("required lab %s (for %s, asked by lab_orders)", best, name)
                end
            end
        end
    end
    if next(plan) then
        M.Enablers(plan, HasConSource)
        for name in pairs(plan) do
            if not tab[name] then
                local d = UnitDefNames[name]
                tab[name] = { name = name, defID = d.id, cost = d.metalCost or 0, units = {} }
            end
        end
    end
    local ahead = (((not S.env.MexGridsReady) or S.mexReady) and S.income >= K.BUILD_AHEAD_INCOME and UtilOpen()) and K.BUILD_AHEAD or 0
    local spend = S.income * math.min(math.max(S.share, S.nanoFloor, ahead), K.NANO_SHARE_CAP or 1) * (S.freeRun and K.FLOAT_MULT or 1)
    do local SGr = GCfg() and GCfg().SHORT_GROW; if SGr and SGr.AHEAD and S.frame >= (SGr.FROM or 0) and not S.freeRun then spend = spend * SGr.AHEAD end end
    local need = M.Counts(S.units, plan, tab, spend)
    -- REQUIRED_MAX (nil = no cap; 2026-11-25, CORE_v5_MAMMOTH): a lab planned only for a request is at most this many (the Mammoth's 65k build
    -- time made the REQUIRED_SHARE's spend ask for a second 2600-metal T2 bot lab for 6 Mammoths)
    if K.REQUIRED_MAX then for name in pairs(reqOnly) do if need[name] then need[name] = math.min(need[name], K.REQUIRED_MAX) end end end
    -- FIRST_VP: until that many labs stand (or are building), the missing ones are vehicle plants, whatever the comp says
    local forcedVp, forcedNeed = false, 0
    local forcedName = K.FIRST_VP_NAME
    local FL = GCfg() and GCfg().FIRST_LABS
    if type(FL) == "table" and #FL > 0 then
        -- FIRST_LABS (package A): the spine's OWN slot labs (building or standing) in the order they were started; the adopted line labs do not count
        -- (counted when they STAND: a placed second plant let the required air lab in, which then stood first)
        local own = 0
        for _, slot in ipairs(S.slots) do
            if (slot.state == "lab" or slot.state == "clear") and slot.labName and not slot.off then own = own + 1 end
        end
        S.firstLabsOwn = math.max(S.firstLabsOwn or 0, own)        -- (never counts back down: a lab lost later is the plan's business)
        local k = S.firstLabsOwn
        if k < #FL and UnitDefNames[FL[k + 1]] then
            forcedName = FL[k + 1]
            local vp = forcedName
            forcedNeed = (have[vp] or 0) + (building[vp] or 0) + 1
            need[vp] = math.max(need[vp] or 0, forcedNeed)
            plan[vp] = plan[vp] or 1
            if not tab[vp] then tab[vp] = { name = vp, defID = UnitDefNames[vp].id, cost = UnitDefNames[vp].metalCost or 0, units = {} } end
            forcedVp = true
        elseif k >= #FL and not S.firstLabsDone then
            S.firstLabsDone = S.frame
            Log("first labs: all %d stand (%s)", #FL, table.concat(FL, ", "))
        end
    elseif (K.FIRST_VP or 0) > 0 and S.frame < K.EARLY_CONS_UNTIL then
        -- labs that physically stand or are being placed (Standing() also counts the expected vehicle plant until EXPECT_UNTIL, even after it
        -- stands, which would count it twice); the expected plant counts only while no vehicle plant has been adopted yet
        local vp = K.FIRST_VP_NAME
        local total, haveVp = 0, 0
        for uid, L in pairs(S.labs) do
            if Alive(uid) and not L.leaving then
                total = total + 1
                if L.name == vp then haveVp = haveVp + 1 end
            end
        end
        for _, slot in ipairs(S.slots) do
            if slot.state == "build" then
                total = total + 1
                if slot.labName == vp then haveVp = haveVp + 1 end
            end
        end
        if haveVp == 0 and (S.expect[vp] or 0) > 0 then total = total + 1; haveVp = 1 end
        if total < K.FIRST_VP and UnitDefNames[vp] then
            forcedNeed = (have[vp] or 0) + (building[vp] or 0) + (K.FIRST_VP - total)
            need[vp] = math.max(need[vp] or 0, forcedNeed)
            plan[vp] = plan[vp] or 1
            if not tab[vp] then tab[vp] = { name = vp, defID = UnitDefNames[vp].id, cost = UnitDefNames[vp].metalCost or 0, units = {} } end
            forcedVp = true
        end
    end
    S.firstLabsForcing = forcedVp and type(FL) == "table" or nil
    -- slots are limited: keep the labs with the most comp share first when there are more wanted than places
    local order = {}
    for name in pairs(need) do order[#order + 1] = name end
    local fv = forcedVp and forcedName or nil
    table.sort(order, function(a, b)
        if fv and a ~= b and (a == fv or b == fv) then return a == fv end     -- FIRST_VP: the forced plant is placed first
        if plan[a] ~= plan[b] then return plan[a] > plan[b] end return a < b
    end)
    local room = #S.slots
    for _, name in ipairs(order) do
        local c = math.min(need[name], math.max(1, room - (#order - 1)))
        need[name] = c
        room = room - c
    end
    if forcedVp then need[forcedName] = math.max(need[forcedName] or 0, forcedNeed) end    -- the slot-room cap above must not trim the forced plant
    -- BLOCK_LAB_NANOS: a block puts a lab in a slot for every BLOCK_LAB_NANOS of its nanos that stand (at most one per slot), whatever the plan counts already (the host's
    -- adopted plants fill the plan; without this the first slot lab came after two full blocks of nanos, mirror 2026-10-27)
    if (K.BLOCK_LAB_NANOS or 0) > 0 and #order > 0 then
        local per, want, cur = {}, 0, 0
        for uid, n in pairs(S.nanos) do
            if Alive(uid) and not n.adopted and not Spring.GetUnitIsBeingBuilt(uid) then per[n.block] = (per[n.block] or 0) + 1 end
        end
        for bi, c in pairs(per) do
            local cap = 2
            if GCfg() then                   -- GRID: one t1 slot per block, none once a swap merged it
                local bb = S.blocks[bi]
                cap = (bb and bb.slotsIdx[1] and not bb.slotsIdx[1].merged) and 1 or 0
            end
            want = want + math.min(cap, math.floor(c / K.BLOCK_LAB_NANOS))
        end
        for _, slot in ipairs(S.slots) do if slot.state == "build" or slot.state == "lab" then cur = cur + 1 end end
        if want > cur then
            for _, name in ipairs(order) do
                if HasConSource(name) then
                    need[name] = math.max(need[name] or 0, (have[name] or 0) + (building[name] or 0) + (want - cur))
                    break
                end
            end
        end
    end
    S.plan, S.need = plan, need

    -- mark surplus: a standing lab beyond need (or not in the plan at all) has been unneeded since...
    -- REQUIRED (2026-11-23, KIDNAP_BOT: the spy lab was reclaimed as soon as the spy request was met for a moment): the first standing lab that
    -- builds a unit a live lab_orders request names (S.required, a tool's want) is never surplus
    local reqKept = {}
    local function KeepForRequired(labName)
        local L = UnitDefNames[labName]
        if not (L and S.required and K.KEEP_REQUIRED) then return false end
        for name in pairs(S.required) do
            local ud = UnitDefNames[name]
            if ud and not reqKept[name] and BT.Options(L.id)[ud.id] then reqKept[name] = true; return true end
        end
        return false
    end
    for uid, L in pairs(S.labs) do                    -- (adopted labs first: they stand already)
        if L.adopted and not L.leaving and Alive(uid) then KeepForRequired(L.name) end
    end
    local seen = {}
    local nSur = 0
    -- KEEP_UNTIL_BUILT (2026-11-26, CORE_NEEDS; eco_sim: the plan went from 21 labs to 9 as the comp moved to Tigers / Demons, the T1 plants that were
    -- spending were reclaimed in seconds while the T2 / T3 ones and their nanos took minutes, army spend 0.45x the baseline at 16:00): MAKE BEFORE
    -- BREAK -- while any lab the plan wants is still missing, a standing lab that can build something in the comp is not surplus.
    local keepProducers = false
    if K.KEEP_UNTIL_BUILT then
        for name, n in pairs(need) do if (have[name] or 0) < n then keepProducers = true; break end end
    end
    local function Produces(labName)
        local ld = UnitDefNames[labName]
        if not ld then return false end
        local opts = BT.Options(ld.id)
        for _, u in ipairs(S.units or {}) do if (u.share or 0) > 0.02 and opts[u.defID] then return true end end
        return false
    end
    for _, slot in ipairs(S.slots) do
        if slot.state == "lab" or slot.state == "clear" then
            if slot.state == "lab" then
                seen[slot.labName] = (seen[slot.labName] or 0) + 1
                local surplus = seen[slot.labName] > (need[slot.labName] or 0) and not slot.keep and not KeepForRequired(slot.labName)
                    and not (keepProducers and Produces(slot.labName))
                if surplus then slot.surplusSince = slot.surplusSince or S.frame else slot.surplusSince = nil end
            end
            if slot.surplusSince or slot.state == "clear" then nSur = nSur + 1 end
        end
    end
    -- SURPLUS LAB-SECONDS (2026-11-26, tracking_log #8): labs standing that the plan does not need (surplus or being cleared), x seconds -- the
    -- strategy-switch lag in metal terms (a T1 lab is ~630 metal).  One [SLOT] row a minute.
    S.surLast = S.surLast or S.frame
    S.surLabS = (S.surLabS or 0) + nSur * (S.frame - S.surLast) / 30
    S.surLast = S.frame
    if S.frame >= (S.surLogF or 0) then
        S.surLogF = S.frame + 1800
        Log("surplus labs: %d standing now, %.0f lab-seconds so far; reclaimed %d (mean lag %.0f s, worst %.0f s)", nSur, S.surLabS,
            S.lagN or 0, (S.lagN or 0) > 0 and S.lagSum / S.lagN or 0, S.lagMax or 0)
    end

    if K.RECLAIM_UNNEEDED then ReclaimUnneeded(need, plan, have) end
    if K.IDLE_LAB_T2 then IdleLabs() end
    if K.WAVE_SWAP and not GCfg() then SwapWaves(need, have, building) end     -- (GRID: new labs have their own slots; old ones keep producing)
    FillWanted()
    local maxJobs = S.freeRun and K.MAX_JOBS_FLOAT or K.MAX_JOBS
    if K.WAVE_SWAP then maxJobs = math.max(maxJobs, #S.slots) end

    -- WANT_TEMP (user 2026-11-23): another system holds n slots as a lab type for a while (the defence interrupts: air labs for Shurikens while a
    -- raid the ground cannot reach is on the nano columns).  Standing labs of that type are taken first, then free slots; when the want expires the
    -- slots are the plan's again (a surplus lab goes the normal way)
    for key, w in pairs(S.temp or {}) do
        if S.frame > w.untilF then
            for _, sl in ipairs(S.slots) do if sl.temp == key then sl.temp, sl.keep = nil, nil end end
            S.temp[key] = nil
            Log("temp %s over: its %s labs go back to the plan", key, w.lab)
        else
            local have = 0
            for _, sl in ipairs(S.slots) do if sl.temp == key and sl.state ~= "free" then have = have + 1 end end
            for _, sl in ipairs(S.slots) do
                if have >= w.n then break end
                if not sl.temp and sl.labName == w.lab and (sl.state == "lab" or sl.state == "build") then sl.temp, sl.keep = key, true; have = have + 1 end
            end
            while have < w.n and JobCount() < maxJobs + w.n do
                local slot = FreeSlot(IsWide(w.lab), w.lab)
                if not slot then
                    if GCfg() then S.slotWant, S.slotWantName = S.frame, w.lab end
                    break
                end
                StartBuild(slot, w.lab)
                slot.temp, slot.keep = key, true
                have = have + 1
                Log("temp %s: slot %d builds a %s (%d of %d)", key, slot.id, w.lab, have, w.n)
            end
        end
    end

    -- missing labs go into free slots; if there is none, a surplus lab that has stood unneeded long enough goes
    for _, name in ipairs(order) do
        local missing = need[name] - (have[name] or 0) - (building[name] or 0)
        -- a lab nothing can place yet waits for its enabler (the T1 lab that makes the con): never park a slot on it
        local d0 = UnitDefNames[name]
        if missing > 0 and d0 and (d0.metalCost or 0) >= K.GATE_COST and not HasConSource(name) then missing = 0 end
        -- RECLAIM_ON_STALL (tracking_log #8 caveat: the stall rule churned -- labs eaten on a stall were re-planned at once): no new lab while metal
        -- stalls, and none of a type eaten on a stall in the last EAT_HOLD_S
        if missing > 0 and (K.RECLAIM_ON_STALL or K.FAST_CLEAR) and ((K.RECLAIM_ON_STALL and S.stallNow) or (S.eatenF and S.eatenF[name] and S.frame - S.eatenF[name] < (K.EAT_HOLD_S or 60) * 30)) then missing = 0 end
        if missing > 0 and S.frame - (S.wantLogF or -1e9) >= 1800 then
            S.wantLogF = S.frame
            local fr = 0
            for _, sl in ipairs(S.slots) do if sl.state == "free" then fr = fr + 1 end end
            Log("wants %d more %s: free slots %d, jobs %d/%d, wide %s, con source %s", missing, name, fr, JobCount(), maxJobs, tostring(IsWide(name)),
                tostring(HasConSource(name)))
        end
        -- FIRST_VP: until the first labs stand, only the vehicle plant is started (the other labs wait for it)
        if forcedVp and name ~= forcedName then missing = 0 end
        -- FIRST_VP: the forced plant waits until FIRST_LAB_NANOS spine nanos stand (nanos before the lab), and skips the nano-use gate below
        local forcedHere = forcedVp and name == forcedName
        -- FIRST_LABS: one first lab at a time (the one con and the bank go to it; four plants started together took 30-60 s each)
        if forcedHere and type(FL) == "table" and missing > 0 then
            local inBuild = false
            for _, sl in ipairs(S.slots) do if sl.state == "build" and not sl.off then inBuild = true; break end end
            missing = inBuild and 0 or 1
        end
        if forcedHere and missing > 0 then
            local built = 0
            for uid in pairs(S.nanos) do if Alive(uid) and not Spring.GetUnitIsBeingBuilt(uid) then built = built + 1 end end
            if built < (K.FIRST_LAB_NANOS or 0) then
                if S.frame - (S.firstVpLogF or -1e9) >= 900 then
                    S.firstVpLogF = S.frame
                    Log("first vehicle plant waits for nanos: %d of %d stand", built, K.FIRST_LAB_NANOS)
                end
                missing = 0
            end
        end
        -- LAB_MIN_NANOS: nanos before labs -- a new spine lab waits until LAB_MIN_NANOS nanos stand for each lab (placed ones + this one)
        if (K.LAB_MIN_NANOS or 0) > 0 and missing > 0 then
            local built, placed = 0, 0
            for uid in pairs(S.nanos) do if Alive(uid) and not Spring.GetUnitIsBeingBuilt(uid) then built = built + 1 end end
            for _, slot in ipairs(S.slots) do if slot.state == "build" or slot.state == "lab" then placed = placed + 1 end end
            if built < K.LAB_MIN_NANOS * (1 + placed) then
                if S.frame - (S.labNanoLogF or -1e9) >= 900 then
                    S.labNanoLogF = S.frame
                    Log("lab %s waits for nanos: %d stand, %d wanted (%d per lab, %d placed)", name, built, K.LAB_MIN_NANOS * (1 + placed), K.LAB_MIN_NANOS, placed)
                end
                missing = 0
            end
        end
        -- NANO_UTIL_GATE: a lab beyond the first of its type waits while the standing nanos are mostly idle
        if not forcedHere and missing > 0 and (have[name] or 0) + (building[name] or 0) > 0 and not UtilOpen() then
            if S.frame - (S.utilLogF or -1e9) >= 1800 then
                S.utilLogF = S.frame
                Log("lab gate: %d more %s wait, nano use %.0f%% < %.0f%%", missing, name, (S.util or 0) * 100, K.NANO_UTIL_GATE * 100)
            end
            missing = 0
        end
        -- LAB_UTIL_GATE: a T2 / T3 lab beyond the first waits until every standing one of its type is utilized (the nanos go to them instead)
        if missing > 0 and LabUtilHold and LabUtilHold(name, have, building) then missing = 0 end
        while missing > 0 and JobCount() < maxJobs do
            local slot = FreeSlot(IsWide(name), name)
            if not slot and GCfg() then S.slotWant, S.slotWantName = S.frame, name end      -- GRID: no slot of this tier: GridGrow opens a block
            if not slot then
                local victim
                for _, s in ipairs(S.slots) do
                    if s.state == "lab" and s.surplusSince and S.frame - s.surplusSince >= K.RECLAIM_DELAY
                       and (not victim or s.surplusSince < victim.surplusSince)
                       and (not GCfg() or (s.kind == LabTier(name) and not s.merged)) then     -- GRID: only a slot of the new lab's tier helps
                        local sx, sz = SlotPos(s)
                        if ConInRange(sx, sz, name) then victim = s end     -- CLEAR_NEEDS_CON: a con for `name` must be near
                    end
                end
                if victim and not K.WAVE_SWAP then StartClear(victim) end
                break
            end
            StartBuild(slot, name)
            missing = missing - 1
        end
    end
    -- FIRST_LABS: what the next first lab waits for, every 15 s while one is missing (so "waits forever" shows)
    if forcedVp and type(FL) == "table" and S.frame - (S.firstLabsLogF or -1e9) >= 450 then
        S.firstLabsLogF = S.frame
        local what = nil
        for _, slot in ipairs(S.slots) do
            if slot.state == "build" and slot.labName == forcedName and not slot.off then
                local nb = 0
                for _, b in ipairs((slot.ses and slot.ses.state.builders) or {}) do if Alive(b) then nb = nb + 1 end end
                what = string.format("building in slot %d, %d con(s) on it", slot.id, nb)
            end
        end
        if not what then
            local built = 0
            for uid in pairs(S.nanos) do if Alive(uid) and not Spring.GetUnitIsBeingBuilt(uid) then built = built + 1 end end
            local free = 0
            for _, sl in ipairs(S.slots) do if sl.state == "free" and not sl.off then free = free + 1 end end
            local cons = 0
            for uid in pairs(S.cons) do if Alive(uid) then cons = cons + 1 end end
            what = string.format("waits: %d spine nanos stand, %d free slots, %d spine cons", built, free, cons)
        end
        Log("first labs: %d of %d stand; next %s %s", S.firstLabsOwn or 0, #FL, forcedName, what)
    end
end

-- ── Nano control ─────────────────────────────────────────────────────────────

local function NanoLabs()
    -- standing labs: { uid, x, z, reach-half, weight }
    local out = {}
    for uid, L in pairs(S.labs) do
        if Alive(uid) and not L.leaving and not Spring.GetUnitIsBeingBuilt(uid) then
            local x, _, z = Spring.GetUnitPosition(uid)
            local d = UnitDefs[Spring.GetUnitDefID(uid)]
            if x and d then out[#out + 1] = { uid = uid, x = x, z = z, half = HalfExtent(d), w = L.absorb or 1, n = 0 } end
        end
    end
    table.sort(out, function(a, b) return a.uid < b.uid end)
    return out
end

local function UpdateNanos()
    local K, NANO = Cfg(), S.env.NANO
    if not NANO then return end
    local list = {}
    for uid, n in pairs(S.nanos) do
        if Alive(uid) and not Spring.GetUnitIsBeingBuilt(uid) then list[#list + 1] = uid else S.nanos[uid] = nil end
    end
    table.sort(list)
    -- PARK_FRONT (user 2026-11-23): the nanos kept working are the ones nearest where the units are needed (env.ReinforcePoint: a raid at home
    -- while we defend, else the front our army fights at, else the enemy); the ones furthest from it are parked first.  (256-elmo distance
    -- bands, uid inside a band: a small move of the point does not reshuffle every nano.)
    if K.PARK_FRONT and S.env.ReinforcePoint then
        local rx, rz, why = S.env.ReinforcePoint()
        if rx then
            local key = {}
            for _, uid in ipairs(list) do
                local x, _, z = Spring.GetUnitPosition(uid)
                key[uid] = x and math.floor(math.sqrt(Dist2(x, z, rx, rz)) / 256) or 1e9
            end
            table.sort(list, function(a, b) if key[a] ~= key[b] then return key[a] < key[b] end; return a < b end)
            if why ~= S.parkWhy then
                S.parkWhy = why
                Log("nanos: the ones nearest the %s (%d, %d) work, the furthest are parked first", tostring(why), rx, rz)
            end
        end
    end
    if S.freeRun then
        -- banking both: hand every nano back to the engine's own assist behaviour
        local n = 0
        for _, uid in ipairs(list) do
            local nn = S.nanos[uid]
            if nn.guard or nn.parked then
                NANO.Release(uid)
                nn.guard, nn.parked = nil, nil
                n = n + 1
            end
        end
        S.active, S.parked = 0, 0
        if n > 0 then Log("free run: %d nanos released (metal and energy banking)", n) end
        return
    end
    local labs = NanoLabs()
    local activeWant = math.min(#list, math.max(0, S.nanoNeed))
    if S.floating then activeWant = #list end
    local rush = RushOn()
    if rush then activeWant = #list end
    local gp = rush and NANO.PRIO.RUSH or NANO.PRIO.SPINE
    if rush ~= S.rushLogged then
        S.rushLogged = rush
        if not rush then                                   -- rush over: the guards go back to the normal spine priority
            for _, uid in ipairs(list) do
                local a = NANO.Assignment(uid)
                if a and a.prio == NANO.PRIO.RUSH then a.prio = NANO.PRIO.SPINE end
            end
        end
        Log("%s: %d spine nanos %s", rush and "RUSH on" or "rush over", #list, rush and "all guard a lab at high priority" or "back to the spend-sized set")
    end
    local nd = NanoDef()
    local reachBase = nd and nd.buildDistance or 128
    local moves = 0
    local noGuard = K.GUARD_NANOS == false
    -- WAVE_SWAP: nanos near a slot that is being cleared or built are never parked; they assist the builder of that job
    local swapSites = {}
    if K.WAVE_SWAP then
        for _, slot in ipairs(S.slots) do
            if slot.state == "clear" or slot.state == "build" then
                local bl = slot.ses and slot.ses.state and slot.ses.state.builders and slot.ses.state.builders[1]
                swapSites[#swapSites + 1] = { x = slot.wx, z = slot.wz, builder = bl and Alive(bl) and bl or nil }
            end
        end
    end
    local function SwapSite(x, z)
        local r = reachBase + 64
        for _, w in ipairs(swapSites) do if Dist2(x, z, w.x, w.z) <= r * r then return w end end
        return nil
    end
    -- count what is assigned already
    for i, uid in ipairs(list) do
        local n = S.nanos[uid]
        if n.guard then
            for _, l in ipairs(labs) do if l.uid == n.guard then l.n = l.n + 1 end end
        end
    end
    for i, uid in ipairs(list) do
        local n = S.nanos[uid]
        local x, _, z = Spring.GetUnitPosition(uid)
        if x and moves < K.MOVES_MAX then
            local a = NANO.Assignment(uid)
            if a and a.prio < gp then
                -- a hand-off or reclaim owns it right now
            elseif noGuard and i <= activeWant then
                -- GUARD_NANOS off: an active nano is left to the engine's own assist (no guard order); only the surplus is parked below
                if n.parked or n.guard or n.assist then
                    NANO.Release(uid)
                    n.parked, n.guard, n.assist = nil, nil, nil
                    moves = moves + 1
                end
            elseif not noGuard and SwapSite(x, z) then
                local w = SwapSite(x, z)
                if w.builder then
                    if n.assist ~= w.builder then
                        for _, l in ipairs(labs) do if l.uid == n.guard then l.n = l.n - 1 end end
                        NANO.Release(uid)
                        if NANO.Guard(NANO.PRIO.SPINE, uid, w.builder) then n.assist, n.guard, n.parked = w.builder, nil, nil; moves = moves + 1 end
                    end
                elseif n.parked or n.assist then
                    NANO.Release(uid)               -- no builder yet: the engine's own assist behaviour, not parked
                    n.parked, n.assist = nil, nil
                    moves = moves + 1
                end
            elseif i <= activeWant then
                -- best lab in reach: lowest nanos per absorb weight
                local best, bs
                for _, l in ipairs(labs) do
                    local reach = reachBase + l.half
                    if Dist2(x, z, l.x, l.z) <= reach * reach then
                        local score = (l.n + (n.guard == l.uid and 0 or 1)) / l.w
                        if not bs or score < bs then best, bs = l, score end
                    end
                end
                if best and rush and n.guard == best.uid then
                    NANO.Guard(gp, uid, best.uid)            -- already guarding it: raise the claim to the rush priority
                elseif best and n.guard ~= best.uid then
                    NANO.Release(uid)
                    if NANO.Guard(gp, uid, best.uid) then
                        for _, l in ipairs(labs) do if l.uid == n.guard then l.n = l.n - 1 end end
                        n.guard, n.parked, n.assist = best.uid, nil, nil
                        best.n = best.n + 1
                        moves = moves + 1
                    end
                elseif not best and not n.parked and K.PARK_NANOS then
                    NANO.Release(uid)
                    if NANO.Park(NANO.PRIO.SPINE, uid) then n.parked, n.guard, n.assist = true, nil, nil; moves = moves + 1 end
                end
            elseif K.PARK_NANOS and not n.parked then
                for _, l in ipairs(labs) do if l.uid == n.guard then l.n = l.n - 1 end end
                NANO.Release(uid)
                if NANO.Park(NANO.PRIO.SPINE, uid) then n.parked, n.guard, n.assist = true, nil, nil; moves = moves + 1 end
            end
        end
    end
    S.active = 0
    for _, uid in ipairs(list) do
        local nn = S.nanos[uid]
        if nn and (nn.guard or (noGuard and not nn.parked)) then S.active = S.active + 1 end
    end
    S.parked = #list - S.active
end

-- ── Start / Update ───────────────────────────────────────────────────────────

-- REBUILD_NANOS: re-open the queue item of a lost nano once REBUILD_DELAY has passed and nothing threatens the spot.
local function UpdateRebuild()
    if not S.rebuild or #S.rebuild == 0 then return end
    local K, keep = Cfg(), {}
    for _, r in ipairs(S.rebuild) do
        local it, b = r.item, r.block
        local rses = r.ses or (b and b.ses)          -- (GRID: a fill nano belongs to its fill session, not the block's own)
        if not (b and rses) or it.sacrificed or it.status ~= "pending" and it.status ~= "built" then
            -- the item moved on (rebuilt, skipped, or the block is gone)
        elseif S.frame - r.since < K.REBUILD_DELAY or (S.env.Safe and not S.env.Safe(it.wx, it.wz, K.REBUILD_SAFE_R)) then
            keep[#keep + 1] = r
        elseif it.status == "built" then
            it.status, it.built, it.frameID, it.claimedBy, it.retries, it.deferUntil = "pending", false, nil, nil, 0, nil
            rses.done, rses.state.done = false, false
            local present = false
            for _, ses in ipairs(S.sessions) do if ses == rses then present = true; break end end
            if not present then S.sessions[#S.sessions + 1] = rses end
            S.rebuilt = (S.rebuilt or 0) + 1
            Log("block %d: nano at (%d, %d) lost, built again (%d so far)", b.index, it.wx, it.wz, S.rebuilt)
        end
    end
    S.rebuild = keep
end

-- GRID: blocks also open for LABS (eco_sim 2026-11-23: a T2 lab goes only in a lane, one per row of 2 blocks, a gantry only in a quad's crossing;
-- with blocks opened by the nano throttle alone the planner sat on "wants 2 more coravp / 3 more corgant" for 8 minutes while the nano-use gate
-- held every block back).  A lab that found no slot of its tier in the last tick opens the next block -- one at a time (the open blocks' nanos
-- mostly built), at most one per GROW_GAP_S, whatever the nano gate says.
-- GRID: the frames of a block going up get up to BUILD_HELP of the nearest nanos in reach (the spine's, parked ones too, and the line's) at
-- NANO.PRIO.HANDOFF -- above parking (user 2026-11-23, game 3: ~1 block a minute while metal floated; the blocks waited on one con's build power)
local function GridHelpBuild()
    local G, NANO = GCfg(), S.env.NANO
    if not (G and NANO and NANO.Assist and (G.BUILD_HELP or 0) > 0) then return end
    local nd = UnitDefNames.cornanotc
    if not nd then return end
    local reach = (nd.buildDistance or 400) - 16
    local pool
    for _, ses in ipairs(S.sessions) do
        if (ses.kind == "block" or ses.kind == "lab") and not ses.done then
            -- a T2 / T3 lab frame gets every nano in reach up to BUILD_HELP_LAB (user 2026-11-23: a gantry should be up in ~30 s, not 3 min)
            local helpN = (ses.kind == "lab" and ses.slot and ses.slot.kind ~= "t1") and G.BUILD_HELP_LAB or G.BUILD_HELP
            for _, it in ipairs(ses.state.queue) do
                local fid = it.frameID
                if fid and Alive(fid) and Spring.GetUnitIsBeingBuilt(fid) then
                    if not pool then
                        pool = {}
                        for _, uid in ipairs(Spring.GetTeamUnits(Spring.GetMyTeamID()) or {}) do
                            if Spring.GetUnitDefID(uid) == nd.id and not Spring.GetUnitIsBeingBuilt(uid) then
                                local x, _, z = Spring.GetUnitPosition(uid)
                                if x then pool[#pool + 1] = { uid = uid, x = x, z = z } end
                            end
                        end
                    end
                    local fx, _, fz = Spring.GetUnitPosition(fid)
                    local near = {}
                    for _, p in ipairs(pool) do
                        if not p.used and fx and Dist2(p.x, p.z, fx, fz) <= reach * reach then near[#near + 1] = p end
                    end
                    table.sort(near, function(a, b) return Dist2(a.x, a.z, fx, fz) < Dist2(b.x, b.z, fx, fz) end)
                    for k = 1, math.min(helpN, #near) do
                        local p = near[k]
                        p.used = true
                        local a = NANO.Assignment(p.uid)
                        if not (a and a.target == fid) then NANO.Assist(NANO.PRIO.HANDOFF, p.uid, fid) end
                    end
                end
            end
        end
    end
end

-- HOLD_T3_CON through the con broker (line_transition's "spinet3" job): how many it wants, a con it offers, a con it lost
local T3Wanted = GridT3Wanted
function M.T3ConWant()
    local G = S and GCfg()
    if not (G and G.HOLD_T3_CON) then return 0 end
    if S.t3con and Alive(S.t3con) then return 0 end
    return T3Wanted() and 1 or 0
end
function M.OfferT3Con(uid)
    if not S or (S.t3con and Alive(S.t3con)) then return false end
    S.t3con = uid
    Log("grid: con %d (%s) held for the gantry jobs (broker)", uid, UnitDefs[Spring.GetUnitDefID(uid)].name)
    local x, z = SG.ToWorld(S.grid, SG.BlockUV(S.grid, 0, 0))
    Spring.GiveOrderToUnit(uid, 10, { x, Spring.GetGroundHeight(x, z) or 0, z }, {})
    return true
end
function M.LostT3Con(uid) if S and S.t3con == uid then S.t3con = nil end end

-- HOLD_T3_CON: keep a con that can place the gantry while the plan wants one; it goes on the first gantry job with no such builder
local function GridHoldT3Con()
    local G, env = GCfg(), S.env
    local gd = UnitDefNames[ROLES.Get("lab_t3")]
    if not (G and G.HOLD_T3_CON and gd and env.TakeConHard) then return end
    local wanted = T3Wanted()
    if wanted then S.t3WantF = S.frame end
    local uid = S.t3con
    if uid and not Alive(uid) then S.t3con, uid = nil, nil end
    if not uid and wanted and S.frame - (S.t3TryF or -1e9) >= 150 then
        S.t3TryF = S.frame
        uid = env.TakeConHard(gd.id)
        if uid then
            S.t3con = uid
            Log("grid: con %d (%s) held for the gantry jobs", uid, UnitDefs[Spring.GetUnitDefID(uid)].name)
            local x, z = SG.ToWorld(S.grid, SG.BlockUV(S.grid, 0, 0))
            Spring.GiveOrderToUnit(uid, 10, { x, Spring.GetGroundHeight(x, z) or 0, z }, {})
        end
    end
    if uid and not wanted and S.frame - (S.t3WantF or -1e9) >= 1800 then
        S.t3con = nil
        if env.ReturnCon then env.ReturnCon(uid) end
        Log("grid: held gantry con %d released (no gantry wanted for 60 s)", uid)
        return
    end
    -- give it to a gantry job that has no builder that can place the gantry
    if uid then
        local busy = false
        for _, ses in ipairs(S.sessions) do
            if not ses.done then for _, b in ipairs(ses.state.builders) do if b == uid then busy = true end end end
        end
        if not busy then
            for _, ses in ipairs(S.sessions) do
                if ses.kind == "lab" and not ses.done and ses.slot and ses.slot.kind == "t3" then
                    local it = LabItem(ses)
                    if it and it.status ~= "built" and not BuilderCan(ses.state, it.defID) then
                        S.env.BP_PLACER.AddBuilder(ses.state, uid)
                        Log("grid: held con %d takes the gantry job in slot %d", uid, ses.slot.id)
                        break
                    end
                end
            end
        end
    end
end

-- ── GRID OFFSHOOTS (2026-11-25, CORE_v5) ────────────────────────────────────
-- User: "add spine offshoots, to try and lower reinforce time over the base ... it is hard to protect the periphery of the base since there are
-- never any labs there ... you would only need two off shoots ... expand them slowly and as needed ... if it is constantly being raided from a
-- side you would want to expand so that it can put units on the field there faster.  It expands where units are most needed most often."
-- Two small lattices (T1 blocks only: a lab + 4 nanos, no lanes / swaps) seeded at the base's far edge from the main spine (env.BaseOutline: the
-- line box + the nano-column strip at its predicted full length), doors facing out of the base.  Each grows on CREDIT: BASE_PER_MIN blocks a minute,
-- plus PRESSURE_PER_MIN x its side's share of the main area's approach traffic (area_defence's decaying 16-bin map, mb.defence.approach); a raid
-- that its labs answer first (area_defence OFFSHOOTS) opens one at once if it has no lab standing.  Their labs are the plan's T1 ground lab, kept
-- (never surplus), rebuilt when lost; they make stance units like any spine lab and, while their side is raided, area_defence's defenders.
M.OFFSHOOT_DEFAULTS = {
    N              = 2,              -- offshoot lattices
    FROM           = 8 * 60 * 30,    -- seeded once the nano-column block is placed, from this frame (CON_CAP ends at 8:00) ...
    AIR_CON        = false,          -- true: its block / lab jobs take air cons from the broker first.  OFF (user 2026-11-25, "way behind on eco after ~7 min"):
                                     -- 2 offshoots x 2 builders took 4 of the nano-column block's T1 air cons at 8:00 (ncbuild 1-5 vs 5-12), the
                                     -- block stalled; the spine's idle ground cons (15+ in its pool) build them instead
    WAIT_NC_S      = 120,            -- ... or this long after FROM without it (the line box alone)
    BASE_PER_MIN   = 0.25,           -- blocks a minute with no raids on its side
    PRESSURE_PER_MIN = 2.0,          -- more blocks a minute at a 100% share of the approach traffic
    ARC_DEG        = 50,             -- a side = the approach bins within this of the offshoot's bearing from the base centre
    MAX_BLOCKS     = 8,              -- blocks per offshoot
    START_CREDIT   = 1,              -- the first block opens when it is seeded
    URGENT_GAP_S   = 60,             -- a raid on a side with no standing offshoot lab opens a block at most this often
    MIN_SEP        = 2500,           -- the second offshoot this far from the first at least
    STEP           = 256,            -- outline sampling step
    OUT            = 260,            -- origin this far out of the outline (then outward by 96 until the first row fits)
    OUT_TRIES      = 8,
    SIDE           = 1,              -- columns past the first 2 the offshoot may bend toward its pull
    SAFE_R         = 600,
    REBUILD_GAP_S  = 30,
    LAB            = nil,            -- nil: the plan's T1 ground lab with the largest share (else FIRST_VP_NAME)
    -- AIR_DROP (2026-11-27, user: "Having the spine grids be very mobile would be good.  You could just take 5 air trans and drop a grid wherever.  4
    -- for nanos and 1 for a con, the idea of trying to minimize reinforce time to all sides of the base"): when an offshoot block opens, AIR_DROP of
    -- the main spine's nanos (the farthest from it; the spine forgets them and rebuilds their spots, as for the nano-column crews) are flown in round
    -- the block -- its sides and behind, never in front of its lab's door -- and help build it; the con comes by air too (CON_PLAN lifts a con far
    -- from its job).  0 = off.
    AIR_DROP       = 0,
    -- ROWS / BUILD_WAIT_S (2026-11-27, user: "the spine should grow 1 layer around the base, one grid deep and towards where the fighting is ... The
    -- offshoot grid also never seemed to grow"): ROWS = the last row an offshoot may open (0 = one block deep: it grows ALONG its base edge, SIDE
    -- columns each way); a block whose nanos are not all up after BUILD_WAIT_S no longer holds the next one (game 5: both offshoots sat at full
    -- credit from 11:00 to the end -- one nano that could not be built held them).
    ROWS           = nil,
    BUILD_WAIT_S   = 90,
    LOG_EVERY      = 60 * 30,
}

local function OLog(fmtStr, ...)
    local f = S and S.frame or 0
    Spring.Echo(string.format("[OFF] %d:%02d " .. fmtStr, math.floor(f / 1800), math.floor(f / 30) % 60, ...))
end

local function OCfg()
    local G = GCfg()
    if not (G and G.OFFSHOOTS) then return nil end
    if S.ocfg then return S.ocfg end
    local out = {}
    for k, v in pairs(M.OFFSHOOT_DEFAULTS) do out[k] = v end
    if type(G.OFFSHOOTS) == "table" then
        for k, v in pairs(G.OFFSHOOTS) do
            if M.OFFSHOOT_DEFAULTS[k] == nil and k ~= "LAB" then OLog("offshoots: option '%s' unknown (typo?)", tostring(k)) end
            out[k] = v
        end
    end
    S.ocfg = out
    return out
end

local function Offshoots()
    local out = {}
    for _, L in ipairs(S.lats or {}) do if L.off then out[#out + 1] = L end end
    return out
end

-- the main area's approach map (area_defence publishes it): { cx, cz, bins = { ... } }
local function Approach()
    local env = S.env
    return env.Approach and env.Approach() or nil
end

-- share of the approach traffic within ARC_DEG of bearing `ang` from the map's centre point (cx, cz); 0 with no traffic
local function SideShare(ang, ap, O)
    if not (ap and ap.bins) then return 0, nil end
    local n, total, mine, bestA, bestV = #ap.bins, 0, 0, nil, -1
    local arc = math.rad(O.ARC_DEG)
    for i = 1, n do
        local v = ap.bins[i] or 0
        total = total + v
        local a = (i - 0.5) / n * 2 * math.pi - math.pi
        local d = math.abs(math.atan2(math.sin(a - ang), math.cos(a - ang)))
        if d <= arc then
            mine = mine + v
            if v > bestV then bestA, bestV = a, v end
        end
    end
    if total <= 0 then return 0, nil end
    return mine / total, (bestV > 0) and bestA or nil
end

-- the T1 ground lab an offshoot block takes
local function OffshootLabName(O)
    if O.LAB then return O.LAB end
    local K = Cfg()
    local best, bs
    for name, share in pairs(S.plan or {}) do
        -- (a ground lab: its units can walk to the raid; air labs answer through the air squad already)
        if UnitDefNames[name] and LabTier(name) == "t1" and not SG.CFG.AIR[name] and not (K.AIR_LABS or {})[name] and not AirOnly(name)
           and (not bs or share > bs or (share == bs and name < best)) then best, bs = name, share end
    end
    return best or K.FIRST_VP_NAME or "corvp"
end

-- Seeding: the predicted outline's edge points, the two farthest from the main spine (the second also far from the first), an origin just
-- outside the outline there with its axis pointing out (the outline's sides are axis-aligned: the line's rotations are multiples of 90).
local function OffshootSeed(O)
    local env = S.env
    local rects = env.BaseOutline and env.BaseOutline() or nil
    if not rects or #rects == 0 then OLog("offshoots: no base outline; none seeded"); S.offSeeded = true; return end
    for _, r in ipairs(rects) do OLog("offshoots: base outline %s (%d, %d) - (%d, %d)", tostring(r.name), r.x0, r.z0, r.x1, r.z1) end
    local mx, mz = SG.ToWorld(S.grid, SG.BlockUV(S.grid, 0, 0))
    do      -- the main spine's labs' centre, when it has blocks
        local sx, sz, n = 0, 0, 0
        for _, b in ipairs(S.blocks) do if LatOf(b) == S.lat0 then sx, sz, n = sx + b.ax, sz + b.az, n + 1 end end
        if n > 0 then mx, mz = sx / n, sz / n end
    end
    local function Inside(x, z, except, pad)
        for k, r in ipairs(rects) do
            if k ~= except and x > r.x0 - pad and x < r.x1 + pad and z > r.z0 - pad and z < r.z1 + pad then return true end
        end
        return false
    end
    local pts = {}
    for k, r in ipairs(rects) do
        local sides = {
            { r.x0, r.z0, r.x0, r.z1, -1, 0 }, { r.x1, r.z0, r.x1, r.z1, 1, 0 },
            { r.x0, r.z0, r.x1, r.z0, 0, -1 }, { r.x0, r.z1, r.x1, r.z1, 0, 1 },
        }
        for _, sd in ipairs(sides) do
            local len = math.sqrt((sd[3] - sd[1]) ^ 2 + (sd[4] - sd[2]) ^ 2)
            local n = math.max(1, math.floor(len / O.STEP))
            for t = 0, n do
                local x, z = sd[1] + (sd[3] - sd[1]) * t / n, sd[2] + (sd[4] - sd[2]) * t / n
                -- (a point another rect covers is inside the base, not on its edge)
                if not Inside(x + sd[5] * 64, z + sd[6] * 64, nil, 0) then
                    pts[#pts + 1] = { x = x, z = z, nx = sd[5], nz = sd[6], d = math.sqrt(Dist2(x, z, mx, mz)) }
                end
            end
        end
    end
    -- an origin outside the outline at point p that fits a first row (2 blocks), or nil
    local function Fit(p, id)
        local geo = SP.GeometryFor(p.nx, p.nz)
        local pxr, pzr = RotateOffset(0, 1, geo.rot)
        geo.px, geo.pz = pxr, pzr
        for k = 0, O.OUT_TRIES - 1 do
            local ox = math.floor((p.x + p.nx * (O.OUT + 96 * k)) / 16 + 0.5) * 16
            local oz = math.floor((p.z + p.nz * (O.OUT + 96 * k)) / 16 + 0.5) * 16
            local L = { id = id, off = true, grid = SG.New { ox = ox, oz = oz, dx = p.nx, dz = p.nz, px = pxr, pz = pzr, cols = GCfg().COLS },
                        cells = {}, gslots = {}, badCells = {}, geo = geo, side = O.SIDE, safeR = O.SAFE_R, maxRow = O.ROWS }
            local ok = true
            for j = 0, GCfg().COLS - 1 do
                local x, z = GridCellOK(0, j, nil, L)
                if not x then ok = false; break end
                local bx, bz = SG.ToWorld(L.grid, SG.BlockUV(L.grid, 0, j))
                if Inside(bx, bz, nil, 120) then ok = false; break end
            end
            if ok then return L end
        end
        return nil
    end
    table.sort(pts, function(a, b) if a.d ~= b.d then return a.d > b.d end; if a.x ~= b.x then return a.x < b.x end; return a.z < b.z end)
    local chosen = {}
    for id = 1, O.N do
        local best, bestS
        for _, p in ipairs(pts) do
            local s = p.d
            local farEnough = true
            for _, c in ipairs(chosen) do
                local dc = math.sqrt(Dist2(p.x, p.z, c.p.x, c.p.z))
                if dc < O.MIN_SEP then farEnough = false end
                s = math.min(s, dc)
            end
            if farEnough and (not bestS or s > bestS) then
                local L = Fit(p, id)
                if L then best, bestS = { p = p, L = L }, s end
            end
        end
        if not best then OLog("offshoots: no room for offshoot %d (%d edge points)", id, #pts); break end
        chosen[#chosen + 1] = best
        local L = best.L
        L.ox0, L.oz0 = L.grid.ox, L.grid.oz
        L.credit, L.lastF = O.START_CREDIT, S.frame
        -- the side's bearing from the base's centre (the outline's middle)
        local cx, cz, n = 0, 0, 0
        for _, r in ipairs(rects) do cx, cz, n = cx + (r.x0 + r.x1) / 2, cz + (r.z0 + r.z1) / 2, n + 1 end
        cx, cz = cx / n, cz / n
        L.cx, L.cz = cx, cz
        L.bearing = math.atan2(L.oz0 - cz, L.ox0 - cx)
        L.Pull = function()
            -- a raid on this side pulls it (the threat its labs answer); else the busiest approach on its side; else straight out
            if L.threatX and S.frame - (L.threatF or -1e9) <= 60 * 30 then return L.threatX, L.threatZ, "raid" end
            local share, a = SideShare(L.bearing, Approach(), O)
            L.share = share
            if a then
                local r = math.sqrt(Dist2(L.ox0, L.oz0, L.cx, L.cz)) + 3000
                return L.cx + math.cos(a) * r, L.cz + math.sin(a) * r, "approach"
            end
            return L.grid.ox + L.grid.dx * 1e4, L.grid.oz + L.grid.dz * 1e4, "out"
        end
        S.lats[#S.lats + 1] = L
        OLog("offshoot %d at (%d, %d) axis (%d, %d) lab facing %d: %.0f from the main spine, edge point (%d, %d)", id, L.ox0, L.oz0, L.grid.dx, L.grid.dz,
            L.geo.facing, best.p.d, best.p.x, best.p.z)
    end
    S.offSeeded = true
end

local function OffshootStep()
    local O = OCfg()
    if not O or not S.lat0 then return end
    local env = S.env
    if not S.offSeeded then
        if S.frame < O.FROM then return end
        local ncReady = env.BaseOutline and select(2, env.BaseOutline())
        if not ncReady and S.frame < O.FROM + O.WAIT_NC_S * 30 then return end
        OffshootSeed(O)
    end
    local ap = Approach()
    local threats = env.DefenceThreats and env.DefenceThreats() or nil
    for _, L in ipairs(Offshoots()) do
        local dt = (S.frame - (L.lastF or S.frame)) / 30
        L.lastF = S.frame
        local share = SideShare(L.bearing, ap, O)
        L.share = share
        L.credit = math.min(2, (L.credit or 0) + dt / 60 * (O.BASE_PER_MIN + O.PRESSURE_PER_MIN * share))
        -- its blocks and labs
        local nb, building, labs, freeSlots = 0, false, 0, {}
        for _, b in ipairs(S.blocks) do
            if b.lat == L then
                nb = nb + 1
                if S.frame - (b.openF or 0) < (O.BUILD_WAIT_S or 90) * 30 then
                    for _, it in ipairs(b.ses.state.queue) do if it.cls == "nano" and it.status ~= "built" and not IsHeld(it) then building = true end end
                end
            end
        end
        for _, s in ipairs(S.slots) do
            if s.lat == L then
                if s.state == "lab" or s.state == "build" then
                    s.keep = true
                    if s.state == "lab" then labs = labs + 1 end
                elseif s.state == "free" and not s.merged then freeSlots[#freeSlots + 1] = s end
            end
        end
        L.nBlocks, L.nLabs = nb, labs
        -- a raid its labs answer (area_defence marks the threat's offshoot): pull toward it; no standing lab -> a block at once
        L.threatX = nil
        for _, t in ipairs(threats or {}) do
            if t.off == L.id then L.threatX, L.threatZ, L.threatF = t.px or t.x, t.pz or t.z, S.frame; break end
        end
        if L.threatX and labs == 0 and #freeSlots == 0 and S.frame - (L.urgentF or -1e9) >= O.URGENT_GAP_S * 30 then
            L.urgentF = S.frame
            L.credit = math.max(L.credit, 1)
            OLog("offshoot %d: a raid on its side and no lab standing: a block now", L.id)
        end
        -- lost labs come back
        for _, s in ipairs(freeSlots) do
            if S.frame - (s.offRebuildF or -1e9) >= O.REBUILD_GAP_S * 30 and (not env.Safe or env.Safe(s.wx, s.wz, O.SAFE_R)) then
                s.offRebuildF = S.frame
                StartBuild(s, OffshootLabName(O))
                s.keep = true
                OLog("offshoot %d: slot %d builds its lab (%s)", L.id, s.id, s.labName or "?")
            end
        end
        -- (a lost lab that cannot be rebuilt yet -- a raid on it -- does not hold the growth: games 2026-11-25 sat at credit 2 with 1 block)
        if L.credit >= 1 and not building and nb < O.MAX_BLOCKS then
            local b = OpenBlock(L)
            if b and (O.AIR_DROP or 0) > 0 and env.Lift then
                -- AIR_DROP: the main spine's nanos farthest from the new block fly in (sides and behind: (u, v) in the offshoot's frame)
                local pool = {}
                for uid, N in pairs(S.nanos) do
                    local nb = N.block and S.blocks[N.block]
                    if not N.adopted and Alive(uid) and not Spring.GetUnitIsBeingBuilt(uid) and not (nb and nb.lat and nb.lat.off)
                       and not (env.LiftBusy and env.LiftBusy(uid)) then
                        local x, _, z = Spring.GetUnitPosition(uid)
                        if x then pool[#pool + 1] = { uid = uid, d = Dist2(x, z, b.ax, b.az) } end
                    end
                end
                table.sort(pool, function(p, q) if p.d ~= q.d then return p.d > q.d end return p.uid < q.uid end)
                local spots = { { 0, 190 }, { 0, -190 }, { -190, 120 }, { -190, -120 }, { -190, 0 }, { 0, 250 } }
                local g = L.grid
                local sent = 0
                for k = 1, math.min(O.AIR_DROP, #pool, #spots) do
                    local u, v = spots[k][1], spots[k][2]
                    local lx, lz = b.ax + g.dx * u + g.px * v, b.az + g.dz * u + g.pz * v
                    if env.Lift(pool[k].uid, lx, lz, "offshoot " .. L.id) then
                        M.TakeNano(pool[k].uid)            -- (the spine forgets it: its old spot is built again)
                        sent = sent + 1
                    end
                end
                OLog("offshoot %d: block %d -- %d nano(s) flown in", L.id, b.index, sent)
            end
            if b then
                L.credit = L.credit - 1
                local s = b.slotsIdx[1]
                if s then StartBuild(s, OffshootLabName(O)); s.keep = true; s.offRebuildF = S.frame end
                OLog("offshoot %d: block %d opened (%d of %d; side share %.0f%%, credit %.2f)", L.id, b.index, nb + 1, O.MAX_BLOCKS, share * 100, L.credit)
            else
                L.credit = math.min(L.credit, 0.9)      -- (no cell: try again as the credit refills)
            end
        end
        if S.frame - (L.logF or -1e9) >= O.LOG_EVERY then
            L.logF = S.frame
            Spring.Echo(string.format("[OFF] %d:%02d offshoot %d: blocks %d, labs %d, credit %.2f, side share %.0f%%%s", math.floor(S.frame / 1800),
                math.floor(S.frame / 30) % 60, L.id, nb, labs, L.credit, share * 100, L.threatX and ", RAID on its side" or ""))
        end
    end
end

-- OFFSHOOTS: { { id, x, z (origin), dx, dz (axis), labs = { uid ... }, blocks, share } } (area_defence: which labs answer a raid)
function M.Offshoots()
    local out = {}
    if not (S and S.lats) then return out end
    for _, L in ipairs(S.lats) do
        if L.off then
            local labs = {}
            for _, s in ipairs(S.slots) do if s.lat == L and s.state == "lab" and s.uid and Alive(s.uid) then labs[#labs + 1] = s.uid end end
            out[#out + 1] = { id = L.id, x = L.ox0, z = L.oz0, dx = L.grid.dx, dz = L.grid.dz, labs = labs, blocks = L.nBlocks or 0, share = L.share or 0 }
        end
    end
    return out
end

local function GridGrow()
    local G = GCfg()
    if not G or not S.started or (S.openAfter and S.frame < S.openAfter) then return end
    OffshootStep()
    GridHelpBuild()
    GridHoldT3Con()
    -- a gantry going up: its own row's lane fills with nanos now, released past the throttle, so they stand when the frame does
    for _, sl in ipairs(S.slots) do
        if sl.kind == "t3" and sl.state == "build" and not sl.preFilled then
            sl.preFilled = true
            local lane = S.gslots["t2" .. sl.gi .. ":" .. sl.gj]
            if lane and lane.state == "free" then
                GridFillLane(lane, sl.wx, sl.wz)
                local b = lane.block
                if b then ReleaseHeld(b, #b.held) end
            end
        end
    end
    local forLab = S.slotWant and S.frame - S.slotWant <= 2 * Cfg().UPDATE_EVERY
    local float = S.gridFloat
    local short = S.gridShort and not float          -- SHORT_GROW: grow like a float (gap, parallel), but no fill release
    -- FIRST_LABS: while the first labs go up, the next block opens as soon as every main block's lab slot has its lab started (no grow gap, no
    -- wait for the block's last nanos: the con left them for the lab) -- the con goes on to its nanos, chained to the standing ones
    if S.firstLabsForcing and #S.blocks > 0 and S.frame - (S.growF or -1e9) >= 90 then
        local freeT1 = false
        for _, sl in ipairs(S.slots) do if sl.kind == "t1" and not sl.off and sl.state == "free" then freeT1 = true; break end end
        if not freeT1 then
            S.growF = S.frame
            local b = OpenBlock()
            if b then Log("grid: block %d opened (first labs: every block's lab is started)", b.index) end
            return
        end
    end
    if #S.blocks > 0 and #S.blocks < (G.EARLY_BLOCKS or 0) then          -- the opening: the first blocks together
        S.growF = S.frame
        local b = OpenBlock()
        if b then Log("grid: block %d opened (the first %d go up together)", b.index, G.EARLY_BLOCKS) end
        return
    end
    if not forLab and not float and not short then return end
    local gap = (float or short) and G.FLOAT_GAP_S or G.GROW_GAP_S
    if S.frame - (S.growF or -1e9) < gap * 30 then return end
    local building = 0
    for _, ses in ipairs(S.sessions) do
        if ses.kind == "block" and not ses.done and not ses.fill then
            local n, built = 0, 0
            for _, it in ipairs(ses.state.queue) do
                if it.cls == "nano" and not IsHeld(it) then n = n + 1; if it.status == "built" then built = built + 1 end end
            end
            if n == 0 or built < Cfg().BLOCK_OPEN_FRAC * n then building = building + 1 end
        end
    end
    if building >= ((float or short) and G.PARALLEL or 1) then return end
    -- floating: held fill nanos go first (they stand next to a T2 / T3 lab), then a new block
    if float then
        local k = 0
        for _, b in ipairs(S.blocks) do if #b.held > 0 then k = k + ReleaseHeld(b, Cfg().NANO_BATCH - k) end; if k >= Cfg().NANO_BATCH then break end end
        if k > 0 then S.growF = S.frame; return end
    end
    S.growF = S.frame
    local b = OpenBlock()
    if b then Log("grid: block %d opened %s", b.index, forLab and ("for a " .. tostring(S.slotWantName) .. " (no free slot of its tier)") or (short and "(short of nanos)" or "(metal floats)")) end
end

function M.Start(frame, opts)
    if not S or S.started then return end
    local env = S.env
    if not SP then Spring.Echo("[SLOT] spine.lua geometry unavailable"); return end
    S.geo = env.geo or SP.Geometry(env.baseX, env.baseZ, env.mapX, env.mapZ)
    S.started, S.frame = true, frame or 0
    if GCfg() then
        GridSetup()
        if not (opts and opts.deferOpen) then OpenBlock() end
        return
    end
    -- reserve every block spot and its lane so mex grids stay off them
    for i = 1, 2 * Cfg().STACK_HALF + 1 do
        local ax, az = M.BlockAnchor(S.geo, env.baseX, env.baseZ, i)
        env.Reserve(env.AnchorKey(ax, az))
        env.Reserve(env.AnchorKey(ax + S.geo.dx * 240, az + S.geo.dz * 240))
    end
    Log("start: enemy direction (%d, %d), rotation %d, lab facing %d", S.geo.dx, S.geo.dz, S.geo.rot, S.geo.facing)
    if not (opts and opts.deferOpen) then OpenBlock() end
end

-- FIRST_LABS: true once the spine's first labs stand (or when the option is off) -- the host holds its other early labs until then
function M.FirstLabsDone()
    local G = GCfg and GCfg()
    if not (G and type(G.FIRST_LABS) == "table" and #G.FIRST_LABS > 0) then return true end
    return S ~= nil and S.firstLabsDone ~= nil
end

function M.OpenFirst()
    if not S or not S.started or #S.blocks > 0 then return false end
    return OpenBlock() ~= nil
end

function M.Update(frame, res)
    if not S or not S.started then return end
    S.frame = frame
    local raw = res and res.metalIncome
    if raw then
        S.income = S.incomeSeen and (S.income + 0.1 * (raw - S.income)) or raw
        S.incomeSeen = true
    end
    if res and res.metal and res.metalStorage and res.metalStorage > 0 then S.bankFrac = res.metal / res.metalStorage end
    -- FREE RUN (user, 2026-10-12): while metal AND energy both bank, the nanos are left alone (nothing guarded, nothing parked)
    if res and res.metal and res.metalStorage and res.metalStorage > 0 and res.energy and res.energyStorage and res.energyStorage > 0 then
        local m, e = res.metal / res.metalStorage, res.energy / res.energyStorage
        local K = Cfg()
        if S.freeRun then S.freeRun = m >= K.FREE_OFF and e >= K.FREE_OFF
        else S.freeRun = m >= K.FREE_ON and e >= K.FREE_ON end
    end
    S.floating = ((S.env.Floating and S.env.Floating()) or S.freeRun) or false
    do
        local G = GCfg()
        if G and res and res.metal and res.metalStorage and res.metalStorage > 0 then
            local was = S.gridFloat
            S.gridFloat = res.metal >= G.FLOAT_BANK * res.metalStorage or res.metal >= G.FLOAT_S * math.max(S.income or 0, 1)
            if S.gridFloat and not was then Log("grid: metal floats (%.0f banked, income %.0f): the lattice grows fast", res.metal, S.income or 0) end
        else
            S.gridFloat = false
        end
    end
    for _, ses in ipairs(S.sessions) do
        if not ses.done then S.env.BP_PLACER.Update(ses.state, frame, res or {}) end
    end
    if frame % Cfg().UPDATE_EVERY ~= 0 then return end
    if BPR and GCfg() then BPR.Tick(frame) end
    if Cfg().CON_PLAN then local cp = CP(); if cp then cp.Tick(frame) end end   -- (it throttles itself: LOG_EVERY)
    if GCfg() and GCfg().LAB_UTIL_GATE and frame - (S.luStepF or -1e9) >= 30 then S.luStepF = frame; LabUtilStep() end

    if not S.mexReady and S.env.MexGridsReady and S.env.MexGridsReady() then S.mexReady = true end

    -- finished sessions: a clear frees its slot, a build is recorded when the lab finishes (OnUnitFinished)
    local keep = {}
    for _, ses in ipairs(S.sessions) do
        if ses.done then
            ReleaseBuilders(ses)
            local slot = ses.slot
            if ses.kind == "clear" and slot then
                if slot.uid then S.labs[slot.uid] = nil end
                -- STRATEGY LAG (2026-11-26, user: "What is the lag time between the bot making a strategic choice and it being realized in game"): how
                -- long the lab stood after the plan stopped needing it, and how long the clear itself took
                if slot.lagFrom then
                    local lag, clr = (frame - slot.lagFrom) / 30, (frame - (slot.clearF or frame)) / 30
                    S.lagN, S.lagSum, S.lagMax = (S.lagN or 0) + 1, (S.lagSum or 0) + lag, math.max(S.lagMax or 0, lag)
                    Log("slot %d: %s reclaimed %.0f s after it became surplus (clear took %.0f s); so far %d, mean %.0f s, worst %.0f s",
                        slot.id, tostring(slot.labName), lag, clr, S.lagN, S.lagSum / S.lagN, S.lagMax)
                end
                slot.state, slot.uid, slot.labName, slot.ses, slot.surplusSince, slot.keep, slot.lagFrom, slot.clearF = "free", nil, nil, nil, nil, nil, nil, nil
                if slot.wide then
                    slot.wide = nil
                    local p = Partner(slot)
                    if p and p.owner == slot then p.state, p.owner = "free", nil end
                end
                Log("slot %d: free", slot.id)
                if slot.merged and slot.kind == "t1" then GridFillBlock(slot.block) end     -- GRID: a T2 swap's T1 lab is gone: nanos fill its block
            elseif ses.kind == "clear" and ses.adoptedUid then
                S.labs[ses.adoptedUid] = nil
                Log("adopted lab %d: cleared", ses.adoptedUid)
            elseif ses.kind == "lab" and slot and slot.state == "build" then
                if slot.uid then
                    slot.state = "lab"
                else
                    -- the placer finished the session without a lab standing (it skipped the item after its retries: ground blocked,
                    -- no builder could reach it).  The slot stayed "build" for the rest of the game (CORE_STD game 6: three slots, 5+ min).
                    local it = LabItem(ses) or {}
                    Log("slot %d: %s not built (placer item %s after %ds); the slot rests %ds", slot.id, tostring(slot.labName), tostring(it.status),
                        (frame - ses.since) / 30, Cfg().SLOT_BAD_FRAMES / 30)
                    slot.state, slot.labName, slot.ses, slot.wide = "free", nil, nil, nil
                    slot.badUntil = frame + Cfg().SLOT_BAD_FRAMES
                    local p = Partner(slot)
                    if p and p.owner == slot then p.state, p.owner = "free", nil end
                end
            end
        else
            keep[#keep + 1] = ses
        end
    end
    S.sessions = keep

    -- lab jobs take cons before the block's nanos do: a lab with no nanos is the lesser problem (the block already has
    -- its core), a slot with no lab is idle build power
    for _, ses in ipairs(S.sessions) do if ses.kind ~= "block" then ServiceBuilders(ses) end end
    for _, ses in ipairs(S.sessions) do if ses.kind == "block" then ServiceBuilders(ses) end end
    -- a clear session's builders keep reclaiming the lab: the placer gives the order once and, when something else moved the con (a step-out,
    -- another job, the engine dropping it), nothing gave it again (simulated swaps: five labs "clearing" for 5+ minutes)
    for _, ses in ipairs(S.sessions) do
        if ses.kind == "clear" and not ses.done then
            local target = (ses.slot and ses.slot.uid) or ses.adoptedUid
            -- FAST_CLEAR: the nanos ate it -- the session is done without waiting for a builder to run its reclaim item
            if Cfg().FAST_CLEAR and target and not Alive(target) then ses.done = true end
            if target and Alive(target) then
                for _, b in ipairs(ses.state.builders) do
                    if Alive(b) and frame - (ses.reclaimF or -1e9) >= 90 then
                        local cmds = Spring.GetUnitCommands(b, 1)
                        local c1 = type(cmds) == "table" and cmds[1] or nil
                        if not (c1 and c1.id == 90) then Spring.GiveOrderToUnit(b, 90, { target }, {}) end
                    end
                end
                if frame - (ses.reclaimF or -1e9) >= 90 then ses.reclaimF = frame end
            end
        end
    end
    -- GRID: a gantry job that no air con has taken after GANTRY_WAIT_S is cancelled (the slot is free again, its lanes no longer kept)
    local Gw = GCfg()
    if Gw then
        for _, ses in ipairs(S.sessions) do
            local sl = ses.slot
            if ses.kind == "lab" and not ses.done and sl and sl.kind == "t3" and frame - ses.since >= Gw.GANTRY_WAIT_S * 30 then
                local it = LabItem(ses)
                if it and it.status ~= "built" and not BuilderCan(ses.state, it.defID) then
                    ReleaseBuilders(ses)
                    ses.done = true
                    sl.state, sl.labName, sl.ses = "free", nil, nil
                    sl.badUntil = frame + Cfg().SLOT_BAD_FRAMES
                    Log("grid: gantry job in slot %d cancelled: no air con after %ds", sl.id, Gw.GANTRY_WAIT_S)
                end
            end
        end
    end
    -- WATCHDOG: a lab / clear job that has run 90 s with its builder far from the site (something else pulled it away) loses that builder;
    -- ServiceBuilders then gives it the nearest free con (stress runs: clears of 250-580 s with the con 400 elmos off)
    for _, ses in ipairs(S.sessions) do
        if (ses.kind == "lab" or ses.kind == "clear") and not ses.done and ses.slot and frame - ses.since >= 2700 then
            local list = {}
            for i, b in ipairs(ses.state.builders) do list[i] = b end
            for _, b in ipairs(list) do
                local bx, _, bz = Spring.GetUnitPosition(b)
                local d = Alive(b) and (S.geo and (S.frame) and bx) and math.sqrt((bx - ses.slot.wx) ^ 2 + (bz - ses.slot.wz) ^ 2) or 0
                local bd = Spring.GetUnitDefID(b)
                if d > 250 and bd and not UnitDefs[bd].canFly and frame - (ses.dogF or -1e9) >= 900 then
                    ses.dogF = frame
                    S.env.BP_PLACER.RemoveBuilder(ses.state, b)
                    S.cons[b] = (S.cons[b] == "resbusy") and "res" or true
                    Spring.GiveOrderToUnit(b, CMD_STOP, {}, {})
                    Log("watchdog: con %d is %d elmos from slot %d's %s job after %ds; it is replaced", b, d, ses.slot.id, ses.kind, (frame - ses.since) / 30)
                end
            end
        end
    end
    local pending = {}
    for _, ses in ipairs(S.sessions) do for d in pairs((PendingDefs(ses.state))) do pending[d] = true end end
    for d in pairs(S.conWanted) do if not pending[d] then S.conWanted[d] = nil end end
    for d, t in pairs(S.conPending) do if frame - t > Cfg().CON_ORDER_TTL then S.conPending[d] = nil end end
    -- labs on their way out take no more orders
    for _, slot in ipairs(S.slots) do
        if slot.state == "clear" and slot.uid and Alive(slot.uid) then Spring.GiveOrderToUnit(slot.uid, CMD_STOP, {}, {}) end
    end

    UpdateRebuild()
    ThrottleNanos()
    ThrottleStorage(res)
    PlanLabs()
    GridGrow()
    UpdateNanos()

    -- a lab job that has run a minute: who builds it and what the placer says (diagnosing builds that never finish)
    if frame - (S.lastJobLog or -1e9) >= 900 then
        S.lastJobLog = frame
        for _, ses in ipairs(S.sessions) do
            if ses.kind ~= "block" and not ses.done and frame - ses.since >= 1800 then
                local it = LabItem(ses) or {}
                local bs = {}
                for _, b in ipairs(ses.state.builders) do
                    local bx, _, bz = Spring.GetUnitPosition(b)
                    local bd = Spring.GetUnitDefID(b)
                    bs[#bs + 1] = string.format("%d(%s %s @%d,%d)", b, bd and UnitDefs[bd].name or "dead", tostring(S.cons[b]), bx or -1, bz or -1)
                end
                Log("job %s slot %s %s running %ds: item %s uid %s builders %d [%s] conWanted %s", ses.kind, ses.slot and ses.slot.id or "-",
                    tostring(it.n), (frame - ses.since) / 30, tostring(it.status), tostring(it.frameID or it.uid), #ses.state.builders,
                    table.concat(bs, " "), tostring(next(S.conWanted) ~= nil))
            end
        end
    end
    if frame - S.lastLog >= Cfg().LOG_EVERY then
        S.lastLog = frame
        local labs = {}
        for _, slot in ipairs(S.slots) do
            labs[#labs + 1] = string.format("%d:%s%s", slot.id, slot.state, slot.labName and ("/" .. slot.labName) or "")
        end
        local pl = {}
        for name, n in pairs(S.need or {}) do pl[#pl + 1] = string.format("%s=%d", name, n) end
        table.sort(pl)
        Log("plan %s", table.concat(pl, " "))
        Log("blocks %d (spare %d), nanos allowed %d need %d build %d (active %d parked %d), income %.0f share %.2f, estor allowed %d need %d target %.0f; slots %s",
            #S.blocks, S.spare or 0, S.nanoAllowed, S.nanoNeed, S.nanoBuildNeed or S.nanoNeed, S.active or 0, S.parked or 0,
            S.income, S.share, S.storeAllowed or 0, S.storeNeed or 0, S.storeTarget or 0, table.concat(labs, " "))
    end
end

-- ── Unit callbacks ───────────────────────────────────────────────────────────

local function SlotAt(x, z, name)
    local best, bd
    for _, s in ipairs(S.slots) do
        local d = Dist2(x, z, s.wx, s.wz)
        -- a slot waiting for exactly this lab takes it from 200 elmos (the placer may nudge a lab onto valid ground)
        local reach = (name and s.state == "build" and s.labName == name) and 200 or 70
        if d <= reach * reach and (not bd or d < bd) then best, bd = s, d end
    end
    return best
end

-- The block whose layout has a nano at (x, z): a nano of a mex grid next door is not one of ours.
local function BlockAt(x, z)
    for _, b in ipairs(S.blocks) do
        for _, q in ipairs(BlockQueues(b)) do
            for _, it in ipairs(q) do
                if it.cls == "nano" and math.abs(x - it.wx) <= 24 and math.abs(z - it.wz) <= 24 then return b end
            end
        end
    end
    return nil
end

function M.OnUnitCreated(uid, defID, builderID)
    if not S then return end
    for _, ses in ipairs(S.sessions) do
        if not ses.done then S.env.BP_PLACER.OnUnitCreated(ses.state, uid, defID, builderID) end
    end
end

function M.OnUnitFinished(uid, defID, x, z)
    if not S then return end
    S.slotLabNames = S.slotLabNames or { corlab = true, corvp = true, coralab = true, coravp = true, corgant = true }
    for _, ses in ipairs(S.sessions) do
        if not ses.done then S.env.BP_PLACER.OnUnitFinished(ses.state, uid, defID, x, z) end
    end
    local d = UnitDefs[defID]
    if not d or not x then return end
    if d.isFactory then
        local slot = SlotAt(x, z, d.name)
        if slot then
            local absorb = (d.metalCost or 0) / Cfg().ABSORB_SECONDS
            local L = { slot = slot, name = d.name, conMade = 0, absorb = 1 }
            -- what the lab can absorb: the share-weighted unit cost of the comp units it builds
            local opt = {}
            for _, o in ipairs(d.buildOptions or {}) do opt[o] = true end
            local sm, ss = 0, 0
            for _, u in ipairs(S.units) do if opt[u.defID] then sm, ss = sm + u.share * Metal(u.defID), ss + u.share end end
            if ss > 0 then absorb = sm / ss / Cfg().ABSORB_SECONDS end
            L.absorb = math.max(absorb, 1)
            S.labs[uid] = L
            slot.uid, slot.labName, slot.state = uid, d.name, "lab"
            Log("slot %d: %s stands", slot.id, d.name)
            local G = GCfg()
            if G then
                if G.HIGH and BPR then BPR.SetHigh(uid, S.frame) end
                GridOnLab(slot)
            end
        elseif BlockAt(x, z) or S.slotLabNames[d.name] then
            Log("%s finished at (%d, %d) and matches no slot", d.name, x, z)
        end
    elseif d.isBuilder and (d.speed == nil or d.speed == 0) and not d.canFly then
        local b = BlockAt(x, z)
        if b then
            local item, ises
            local sess = { b.ses }
            for _, fs in ipairs(b.fillSes or {}) do sess[#sess + 1] = fs end
            for _, ses in ipairs(sess) do
                for _, it in ipairs(ses.state.queue) do
                    if it.cls == "nano" and it.status == "built" and math.abs(x - it.wx) <= 24 and math.abs(z - it.wz) <= 24 then item, ises = it, ses; break end
                end
                if item then break end
            end
            S.nanos[uid] = { block = b.index, item = item, ses = ises }
            local G = GCfg()
            if G and G.HIGH and BPR then BPR.SetHigh(uid, S.frame) end
        end
    end
end

function M.OnUnitFromFactory(uid, defID, factID)
    -- CON_PLAN: the con another lab made for us (env.RequestCon) joins the spine's pool
    local cl = S and S.cpLab and S.cpLab[factID]
    if cl and cl.con == defID then
        S.cpLab[factID] = nil
        S.cons[uid] = true
        S.conPending[defID] = nil
        Spring.GiveOrderToUnit(uid, CMD_STOP, {}, {})
        Log("con %d (%s) from lab %d joins the spine (CON_PLAN)", uid, (UnitDefs[defID] or {}).name or "?", factID)
        return
    end
    if not S or not S.labs[factID] then return end
    local d = UnitDefs[defID]
    if d and d.isBuilder and not d.isFactory and (d.speed or 0) > 0 and not d.canFly
       and not (#(d.buildOptions or {}) == 0 and not d.canResurrect) then        -- (a spy bot builds nothing: not a con)
        if Cfg().BLOCK_CONS then
            for _, b in ipairs(S.blocks) do
                local t = b.conOrdered and b.conOrdered[d.name]
                if t and not (b.cons[d.name] and Alive(b.cons[d.name])) then
                    b.cons[d.name], b.conOrdered[d.name] = uid, nil
                    S.cons[uid] = "res"
                    Spring.GiveOrderToUnit(uid, 10, { b.ax, 0, b.az }, {})     -- CMD.MOVE to its block
                    Log("block %d: resident %s", b.index, d.name)
                    return
                end
            end
        end
        S.cons[uid] = true
        S.conOut = S.conOut + 1
        S.conPending[defID] = nil
        Spring.GiveOrderToUnit(uid, CMD_STOP, {}, {})
        if S.env.DeferStop then S.env.DeferStop(uid) end
    end
end

-- A lab the host built itself (LINE_BOT's vehicle plant on the line): not in a slot, but it counts as standing, its
-- nanos come from the nearest block, it makes `cons` ground cons first, and its units follow the stance.
-- opts.keep (line_transition/lane_air_lab.lua): the lab is never cleared as "no longer in the plan" (the host wants it whatever the stance says).
function M.AdoptLab(uid, defID, cons, conName, opts)
    if not S then return false end
    local d = UnitDefs[defID or Spring.GetUnitDefID(uid) or -1]
    if not d then return false end
    local L = { slot = nil, name = d.name, conMade = 0, conWant = cons, conName = conName, absorb = 1, adopted = true,
                keep = (opts and opts.keep) and true or nil }
    local opt = {}
    for _, o in ipairs(d.buildOptions or {}) do opt[o] = true end
    local sm, ss = 0, 0
    for _, u in ipairs(S.units) do if opt[u.defID] then sm, ss = sm + u.share * Metal(u.defID), ss + u.share end end
    L.absorb = ss > 0 and math.max(sm / ss / Cfg().ABSORB_SECONDS, 1) or 1
    S.labs[uid] = L
    if S.expect[d.name] and S.expect[d.name] > 0 then S.expect[d.name] = S.expect[d.name] - 1 end
    return true
end

-- (spine.lua's air cons offered to a cell: this spine uses the host's pool through env.TakeCon.)
-- AIR LABS: lab sessions that wait for an air con (the T2 air plant), so the host's con broker can hand the spine one (the "spine" job's want)
function M.AirConWant()
    if not S then return 0 end
    local n = 0
    for _, ses in ipairs(S.sessions) do
        if ses.kind == "lab" and not ses.done and #ses.state.builders == 0 then
            local it = LabItem(ses)
            if it and AirOnly(it.n) and it.status ~= "built" then n = n + 1 end
        end
    end
    return n
end
-- ...and an air con the broker offers: it goes to the first air-lab session that has none and that it can place.
function M.OfferCon(uid)
    if not S or not Alive(uid) then return false end
    local bd = Spring.GetUnitDefID(uid)
    local d = bd and UnitDefs[bd]
    if not (d and d.canFly) then return false end
    for _, ses in ipairs(S.sessions) do
        if ses.kind == "lab" and not ses.done and #ses.state.builders == 0 then
            local it = LabItem(ses)
            if it and AirOnly(it.n) and it.status ~= "built" and S.env.BP_PLACER.CanBuild(bd, it.defID) then
                S.env.BP_PLACER.AddBuilder(ses.state, uid)
                S.conWanted[it.defID] = nil
                Log("air con %d takes the %s job", uid, it.n)
                return true
            end
        end
    end
    return false
end

-- A nano the host built next to a lab it handed over (AdoptLab): it joins the spine's nanos, so it is parked / released with the army share
-- like the block nanos.  It belongs to no block (never counted for BLOCK_LAB_NANOS) and is not rebuilt by the spine.
function M.AdoptNano(uid)
    if not S or not Alive(uid) or S.nanos[uid] then return false end
    S.nanos[uid] = { block = "adopted", adopted = true }
    return true
end

-- The con types a job waits for (no con of ours can place it): { [defID] = true }.  line_transition/lane_air_lab.lua (LANE_CON_TO_SPINE) hands
-- the spine a line con that finished its lane when it can place one.
function M.ConWanted() return (S and S.conWanted) or {} end

-- GRID: the spine wants more builders (metal floats, or a block / lab job has none): line_transition's LANE_CON_TO_SPINE hands it done line cons
-- (user 2026-11-23: "the vech nanos need to expand much faster.  You can use bot cons from the line if they are idle")
function M.WantsBuilders()
    if not (S and GCfg()) then return false end
    if S.gridFloat then return true end
    for _, ses in ipairs(S.sessions) do
        if not ses.done and #ses.state.builders == 0 and ses.kind ~= "clear" then
            local defs = PendingDefs(ses.state)
            if next(defs) then return true end
        end
    end
    return false
end

-- A ground con from the host's build order joins the idle cons.
function M.AdoptCon(uid)
    if not S or not uid or not Alive(uid) then return false end
    S.cons[uid] = true
    Spring.GiveOrderToUnit(uid, CMD_STOP, {}, {})
    return true
end

-- NC_LEAP (user 2026-11-21, nano_cols/crews.lua): the nano-column crews borrow finished spine nanos by air transport ("pull nanos from the line /
-- spine, they replace quickly").  NanoIDs: the spine's finished nanos.  TakeNano: the spine forgets one and builds it again at its spot (the
-- REBUILD_NANOS queue, after REBUILD_DELAY -- the transport has lifted it by then), whatever REBUILD_NANOS says.
function M.NanoIDs()
    local out = {}
    if not S then return out end
    for uid in pairs(S.nanos) do
        if Alive(uid) and not Spring.GetUnitIsBeingBuilt(uid) then out[#out + 1] = uid end
    end
    return out
end

function M.TakeNano(uid)
    if not S then return false end
    local N = S.nanos[uid]
    if not N then return false end
    if N.item and not N.item.sacrificed then
        S.rebuild = S.rebuild or {}
        S.rebuild[#S.rebuild + 1] = { item = N.item, block = S.blocks[N.block], since = S.frame, ses = N.ses }
    end
    for _, ses in ipairs(S.sessions) do
        if not ses.done then S.env.BP_PLACER.OnUnitDestroyed(ses.state, uid) end
    end
    S.nanos[uid] = nil
    Log("nano %d taken by the nano-column crews: built again at its spot", uid)
    return true
end

function M.OnUnitDestroyed(uid, attackerID)
    if not S then return end
    -- REBUILD_NANOS: a nano the enemy killed (an attacker; our own reclaims have none) is queued to be built again
    local N = S.nanos[uid]
    if N and N.item and attackerID and Cfg().REBUILD_NANOS and not N.item.sacrificed then
        S.rebuild = S.rebuild or {}
        S.rebuild[#S.rebuild + 1] = { item = N.item, block = S.blocks[N.block], since = S.frame, ses = N.ses }
    end
    for _, ses in ipairs(S.sessions) do
        if not ses.done then S.env.BP_PLACER.OnUnitDestroyed(ses.state, uid) end
    end
    local L = S.labs[uid]
    if L and L.slot then
        local slot = L.slot
        if slot.state == "lab" or slot.state == "clear" then
            if slot.state == "lab" then slot.state, slot.labName = "free", nil end
            slot.uid, slot.surplusSince, slot.keep, slot.wantLab = nil, nil, nil, nil
            if slot.wide and slot.state == "free" then
                slot.wide = nil
                local p = Partner(slot)
                if p and p.owner == slot then p.state, p.owner = "free", nil end
            end
        end
    end
    S.labs[uid], S.nanos[uid], S.cons[uid] = nil, nil, nil
    if S.borrowed then S.borrowed[uid] = nil end
end

-- ── Lab hook ─────────────────────────────────────────────────────────────────

function M.IsLab(labID) return S ~= nil and S.labs[labID] ~= nil end
-- A T1 lab (also runs the lab controller's normal picks: scouts, defenders, rez bots) or the host's adopted plant.
function M.IsT1Lab(labID)
    local L = S and S.labs[labID]
    return L ~= nil and Cfg().T1_LABS[L.name] == true      -- (the host's adopted plant is a corvp; an adopted T2 lab is not a T1 lab)
end
function M.IsLeaving(labID) local L = S and S.labs[labID]; return L ~= nil and L.leaving == true end

-- A con this lab could make that a pending job is waiting for (nil if none).  The lab controller queues the rest of the
-- lab's units from the strategy's picks.
function M.NextOrder(labID, labDefID)
    local L = S and S.labs[labID]
    if not L or L.leaving then return nil end
    local ld = UnitDefs[labDefID]
    if not ld or not ld.buildOptions then return nil end
    -- keep making ground cons while there is something to place: blocks and lab slots wait on them
    local work = false
    for _, ses in ipairs(S.sessions) do if not ses.done then work = true; break end end
    if work then
        local alive = 0
        for uid, st in pairs(S.cons) do
            if not Alive(uid) then S.cons[uid] = nil elseif st ~= "res" and st ~= "resbusy" then alive = alive + 1 end
        end
        local target = math.min(Cfg().CONS_MAX, Cfg().CONS_MIN + math.floor(S.income / Cfg().CONS_PER_INCOME))
        if S.gridFloat or S.gridShort then target = math.max(target, GCfg().FLOAT_CONS) end
        if EarlyConCap() then target = math.min(target, Cfg().EARLY_CONS) end
        if alive + math.max(0, S.conOrders - S.conOut) < target and not ConCapReached() then
            -- the con that can place the most wanted job; else any ground con this lab makes
            local best
            for _, od in ipairs(BT.ConsMadeBy(ld)) do
                local score = 0
                for wanted in pairs(S.conWanted) do if BT.CanBuild(od.id, wanted) then score = score + 1 end end
                if not best or score > best.score then best = { id = od.id, score = score } end
            end
            if best then S.conOrders = S.conOrders + 1; return best.id end
        end
    end
    if L.conWant and L.conMade < L.conWant and not ConCapReached() then          -- the cons the host asked this lab for first
        local od = BT.ConMadeBy(ld, { name = L.conName })
        if od then
            L.conMade = L.conMade + 1
            if (Cfg().CON_CAP or 0) > 0 then S.conOrders = S.conOrders + 1 end
            return od.id
        end
    end
    for wanted in pairs(S.conWanted) do
        -- (user 2026-11-23: a job waiting for a con type none of the spine's cons is -- the gantry needs a T2 con, the spine had 5 T1 ones and the
        -- caps counted them -- orders it past CON_CAP / EARLY_CONS)
        local nobody = true
        for uid in pairs(S.cons) do
            local bd = Alive(uid) and Spring.GetUnitDefID(uid)
            if bd and BT.CanBuild(bd, wanted) then nobody = false; break end
        end
        for _, od in ipairs(BT.ConsMadeBy(ld)) do
            if ConCapReached() and not nobody then break end
            if not nobody and EarlyConCap() and AliveGroundCons() + math.max(0, S.conOrders - S.conOut) >= Cfg().EARLY_CONS then break end
            if BT.CanBuild(od.id, wanted) then
                if S.conPending[od.id] then break end        -- the cheapest able con is on its way: never fall through to a dearer type (Muskrats)
                S.conPending[od.id] = S.frame
                return od.id
            end
        end
    end
    -- BLOCK_CONS: the blocks' resident cons are the lowest priority (they only make a swap quick); a job above waited for none of them
    local rid, rb, rrole = ResidentWanted(ld)
    if rid then rb.conOrdered[rrole] = S.frame; return rid end
    return nil
end

-- WANT_TEMP: hold n slots as `lab` until ttl frames from now (renew it every tick it is still wanted); TempLabs(key): their standing labs
function M.WantTemp(key, lab, n, ttl)
    if not S or not UnitDefNames[lab or ""] then return end
    S.temp = S.temp or {}
    local w = S.temp[key]
    if not w then Log("temp %s: %d x %s wanted", key, n, lab) end
    S.temp[key] = { lab = lab, n = n, untilF = S.frame + (ttl or 900) }
end
function M.TempLabs(key)
    local out = {}
    for _, sl in ipairs((S and S.slots) or {}) do if sl.temp == key and sl.state == "lab" and sl.uid then out[sl.uid] = true end end
    return out
end

-- The spine's own buildings (its slot labs and block / fill nanos): area_defence's "spine" area (SPINE_AREA)
-- The spine's standing labs within r of (x, z), nearest first: { { uid, name, x, z, d }, ... } (needs.lua guard needs: the block a threat heads for)
function M.LabsNear(x, z, r)
    local out = {}
    if not S or not x then return out end
    local r2 = r * r
    for uid, L in pairs(S.labs) do
        if not L.leaving and Alive(uid) then
            local _, _, _, _, bp = Spring.GetUnitHealth(uid)
            local lx, _, lz = Spring.GetUnitPosition(uid)
            if lx and (bp or 1) >= 1 then
                local d2 = (lx - x) ^ 2 + (lz - z) ^ 2
                if d2 <= r2 then out[#out + 1] = { uid = uid, name = (UnitDefs[Spring.GetUnitDefID(uid)] or {}).name, x = lx, z = lz, d = math.sqrt(d2) } end
            end
        end
    end
    table.sort(out, function(a, b) if a.d ~= b.d then return a.d < b.d end; return a.uid < b.uid end)
    return out
end

function M.MemberIDs()
    local out = {}
    if not S then return out end
    -- (OFFSHOOTS: an offshoot's lab and nanos are not the "spine" area's -- they sit at the far edge of the base, the main area covers them)
    local function Off(L) return type(L) == "table" and L.slot and type(L.slot) == "table" and L.slot.off ~= nil end
    for uid, L in pairs(S.labs) do if L.slot and Alive(uid) and not Off(L) then out[#out + 1] = uid end end
    for uid, N in pairs(S.nanos) do
        local b = N.block and S.blocks[N.block]
        if not N.adopted and Alive(uid) and not (b and b.lat and b.lat.off) then out[#out + 1] = uid end
    end
    table.sort(out)
    return out
end

-- The spine's facing and block anchors (DRAGON_ECO places its Dragon lab in front of them): geo = { dx, dz, px, pz, ... }, blocks = { {x, z}, ... }
function M.Front()
    if not S or not S.geo then return nil end
    local out = {}
    for _, b in ipairs(S.blocks) do out[#out + 1] = { x = b.ax, z = b.az } end
    return S.geo, out
end

function M.Status()
    if not S then return nil end
    local labs = {}
    for _, slot in ipairs(S.slots) do labs[#labs + 1] = { id = slot.id, state = slot.state, lab = slot.labName } end
    return { blocks = #S.blocks, slots = labs, nanoAllowed = S.nanoAllowed, nanoNeed = S.nanoNeed,
             spare = S.spare, buildNeed = S.nanoBuildNeed,
             active = S.active, parked = S.parked, share = S.share, need = S.need, plan = S.plan,
             capacity = M.SpendCapacity() }
end

return M
