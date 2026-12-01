-- bar_framework/click_army.lua
-- LINE_CLICK's army: a human-style "BP hunter".  The goal of these units is to kill the enemy's
-- build power (nanos, constructors, labs) and eco, while the home guard keeps the same from
-- happening to us.  An attack is judged on what it destroyed, NOT on the trade ratio: a 600-800 m
-- group that kills a 220 m nano still pays, because the enemy loses the rebuild cost plus
-- everything the nano would have built until it is back.
--
-- Derived from two human games on Full Metal Plate (human_control_logger.lua / human_control_report.py)
-- and the user's notes: several attacks AT ONCE on different parts of the enemy base, so that an
-- enemy who answers one has to pull units away from defending another.
--
-- GROUPS  up to MAX_GROUPS attack groups run at the same time.  Each has its own target.
--   stage      ground units that belong to no group gather on a tight ring at STAGE (MOVE).
--   launch     a new group leaves when the army value at the stage (stage av) is at least
--              LAUNCH_MIN_AV AND at least LAUNCH_RATIO x the value still walking to the stage
--              (reinforce av): with a lot on its way, wait and send one bigger group; with 2.5x
--              as much standing there as arriving, go.  (LAUNCH_FORCE_AV launches regardless, so a
--              steady trickle of reinforcements cannot hold the army back for ever.)
--   attack     the group goes for TARGETS, best damage value first (build power and constructors,
--              then eco; labs far down, they are tough and not what starves the enemy).  The enemy
--              COMMANDER outranks all of them when it is out in the open (few guards around it): every
--              group goes for it, since killing it wins.  A target close to another group's target is heavily
--              discounted, so the groups hit different points of the base.  Short MOVE legs steer
--              round enemy armed value; within ATTACK_SWITCH the order becomes ATTACK on the
--              building.  Not recalled for a bad value ratio -- only when the group is spent
--              (FALL_FRAC of its peak) or nothing is left in reach.
--   reinforce  once all MAX_GROUPS exist, a new unit goes straight to the weakest attacking group.
--   fall       survivors of a spent group MOVE back to the stage and become stage units again.
-- Hurt squads (<= SQUAD_MAX units, in no group, enemies near and outvaluing them) retreat.
-- Fighters escort the biggest group; bombers (>= BOMBER_MIN) strike the best target together.
--
-- The caller owns the unit tables; this module only reads them and claims units through
-- army_broker with role "BLOB" at the lowest priority, so retreat/respond/home guard still win.
--
-- Log rows, all "[CK]": launches, target picks, KILLs of build power / eco, group ends, the
-- stage/reinforce values while waiting, bomber runs, and a once-a-minute total.

local M = {}
local unseenFn, holdHomeFn          -- Init hooks (UNSEEN_FIRST, holdHome)
local launchGateFn                  -- Init hook launchGate(frame, nStaged): true holds the next raid group's launch (unit_runtime: AA support), reinforcements still go
local airP = { active = false, near = 0, lastF = -1e9, checkF = -1e9 }   -- AIR_PRESSURE state, see M.AirPressure
local onlySet                       -- SetOnly: when set, only these units are commanded (the small raid squad that raids while the army holds)
local BC = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/bot_config.lua")   -- Apply(): merge overrides + one [CFG] log row

local CFG = {
    STAGE_FRAC      = 0.45,   -- stage this far along home->foe (human: ~(6000-6400, 2400-3100) of ~8000)
    STAGE_SPACING   = 55,     -- elmos between units on the staging ring (tight blob)
    STAGE_JOIN_R    = 1200,   -- a unit is "at the stage" this close to it; farther = still reinforcing
    BLIND_DIVE_FRAME = 12 * 60 * 30,  -- attack on the mirror guess only after this long without a sighting
    MAX_GROUPS      = 3,      -- user: "you want 3 different attacks in general"
    -- SPREAD_GROUPS (2026-11-25, KPF 20 "spread orders over frames", user: lag): an attack group's update (targets, focus fire, commit orders)
    -- does not run in the planning frame; the groups are queued and run SPREAD_STRIDE frames apart after it (M.Step, every frame).  0 = off.
    SPREAD_STRIDE   = 4,
    LAUNCH_MIN_AV   = 1800,   -- smallest group worth sending (~15 gators; human's first push had 25)
    LAUNCH_RATIO    = 2.5,    -- stage av must be this x the av still walking to the stage (user: 2.5)
    -- Production-based mass (AIR_TIMING, user 2026-10-25: "an attack should at least be as large as what can be made in 20 seconds ...
    -- most alive units were reinforcing"): with M.SetProduction(army metal/s), the smallest fast group is LAUNCH_PROD_S x that (the
    -- slow group SLOW_PROD_FRAC of it), and BATCH_REINFORCE makes new units gather at the stage and join the weakest group together,
    -- in batches worth the same, instead of walking out one by one.  nil / false = off.
    LAUNCH_PROD_S   = nil,
    SLOW_PROD_FRAC  = 0.5,
    BATCH_REINFORCE = false,
    LAUNCH_FORCE_AV = 5400,   -- ...or this much, whatever is walking in
    FALL_FRAC       = 0.30,   -- a group is spent when this share of its peak size is left
    FALL_MAX_FRAMES = 1200,   -- ...and survivors give up waiting for the return after this long
    FALL_ARRIVE     = 700,    -- back at stage when the centroid is this close
    LEG             = 1000,   -- steering leg length (human legs: median 900-1900)
    -- LEG_LEAD (nil = off; user 2026-10-29, the BM_akumar6 game: the 11:00 push crawled -- units turn and accelerate, so a move that ends just
    -- ahead of a unit makes it slow down at the point and speed up again for the next one): the leg point is at least LEG_LEAD past the
    -- FRONT-most unit of the core along the way (not LEG from the centroid), so no unit nears its goal before the next order (every 3-5 s)
    LEG_LEAD        = nil,
    ATTACK_SWITCH   = 800,    -- closer than this to the target: ATTACK it
    NO_TARGET_R     = 1500,   -- at the enemy start with nothing to hit this close: give up
    LOOK_FRAMES     = 180,    -- ...after looking this long (intel scans every 90 frames)
    TARGET_REPICK   = 450,    -- frames before a target is re-evaluated even if alive
    MOBILE_FACTOR   = 0.5,    -- a mobile target (a con) is worth half: its remembered spot goes stale
    KILL_R          = 1800,   -- an enemy death counts toward an attack only this close to a group
    BP_WEIGHT       = 4,      -- damage value of 1 build power (a 200 BP nano -> +800)
    ECO_BONUS       = 150,    -- damage value of an income building
    LAB_FACTOR      = 0.15,   -- a factory is worth this share of cost + build power: tough, and not what
                              -- starves the enemy (nanos, cons and eco are).  A T2 vehicle plant at
                              -- ~5,200 dropped to ~780, under one nano (~1,075), so labs go last.
    -- The enemy commander: killing it wins, so when it is out in the open every group goes for it.
    CMDR_OPEN_FRAC  = 0.3,    -- "open" = armed enemy value around it (not counting itself) <= this x the group
    CMDR_MIN_AV     = 1200,   -- ...and the group is at least this big (~10 gators), no suicide runs
    CMDR_FRESH      = 900,    -- ...and it was seen this recently (it walks)
    DIST_SCALE      = 4000,   -- a target this far away is worth half
    DIFF_R          = 1200,   -- targets this close to another group's target are "the same point"...
    DIFF_PENALTY    = 0.2,    -- ...and score this share (groups hit different points of the base)
    LANE_SPACING    = 900,    -- with no target known, groups approach the enemy start this far apart
    TARGET_DEF_MAX  = 1.5,    -- armed value at a target above this x the group: deprioritised
    DEF_PENALTY     = 0.25,   -- ...to this share of its score
    FLANK_PENALTY   = 0.15,   -- cost of a turned leg, in shares of the group's value
    STRAGGLER_R     = 2500,   -- a unit this far from its group's core walks to the core instead
    SQUAD_MAX       = 6,      -- human pulled back squads of 3-5 at 40-60% hp
    SQUAD_HP        = 0.60,
    SQUAD_RELEASE   = 0.85,
    SQUAD_R         = 600,    -- units this close are one squad
    ENEMY_NEAR_R    = 900,
    BOMBER_MIN      = 8,
    BOMB_COOLDOWN   = 2700,   -- frames between bomber runs
    BOMB_AIR_MAX    = 0.5,    -- skip targets with more than this x the group's value in AA
    WAIT_LOG_EVERY  = 450,
    MARGIN          = 200,
    -- The slow group: Mammoths (speed 23) next to gators (85) made every group crawl, so the slow
    -- units get a group of their own and the fast groups keep probing.  Tigers (69) stay fast.
    SLOW_SPEED      = 0,      -- a unit slower than this belongs to the slow group; 0 = none (slow_front.lua runs Lashers/Pounders)
    SLOW_MIN_AV     = 2000,   -- the slow group leaves once this much slow value is at the stage
    SLOW_ESCORT_SHARE = 0.35, -- fast units in the slow group: this share of the slow value, no more
    SLOW_ESCORT_WAIT  = 0.5,  -- launch once this share of the wanted escorts is there...
    SLOW_FORCE_MULT   = 2.0,  -- ...or the slow value is this x SLOW_MIN_AV
    SLOW_DIST_SCALE   = 2500, -- the slow group prefers nearer targets (it cannot cross the map twice)
    SLOW_DEF_MAX      = 3.0,  -- ...and takes on defended targets (TARGET_DEF_MAX x this)
    -- The slow group TRADES: it fights the enemy army cost-effectively instead of hunting build power.
    --   T1: Lashers (cormist, long-range support) behind Pounders (corlevlr, the screen);
    --   T2: Sheldons (cormort, long-range support) behind Mammoths (corsumo, the screen).
    -- Fast units that escort it count as screen (mass).  Everything is a plain FIGHT order; the
    -- support kites by staying behind the screen and letting its range do the work.
    SLOW_SUPPORT      = { cormist = true, cormort = true },
    SLOW_SUPPORT_RANGE = 650,   -- a slow unit not listed above with at least this range is support too
    SLOW_SCREEN_AHEAD = 250,    -- the screen stands this far in front of the support's spot
    SLOW_SUPPORT_BACK = 250,    -- ...and the support holds this far behind the screen's centre
    SLOW_THREAT_R     = 450,    -- an enemy armed unit this close to a support is on top of it: the screen steps out
                                -- (no further: stray units further off are not chased)
    SLOW_LEG          = 600,    -- advance this far at a time (the screen must keep up)
    SLOW_ENGAGE_R     = 1600,   -- enemy armed value within this of the screen counts toward "a fight"
    -- The slow group ATTACKS THE OTHER SIDE: it always marches on the enemy's eco / main base and only
    -- stops for a real fight (enemy value near >= SLOW_FIGHT_FRAC x its own).  A few stray units are not a
    -- fight: it does not chase them (its FIGHT orders still shoot whatever is in range on the way).
    SLOW_FIGHT_FRAC   = 0.5,
    SLOW_BASE_R       = 1500,   -- structures this close together are one base; the densest cluster is the target
    SLOW_OBJ_EVERY    = 300,    -- frames between re-picking the base (keeps it from flip-flopping)
    SLOW_ARRIVE       = 250,    -- marches to within this of the base's centre
    SLOW_PULL_RATIO   = 1.5,    -- enemy value near / ours above this: pull back (trade well, don't die)
    SLOW_RESUME_RATIO = 1.0,    -- ...and go back in once it is under this
    -- The slow group moves as LINES, not one ball.  The support stands SLOW_SPOT_DEPTH deep in each spot and
    -- the line widens one spot at a time only once a spot is full (4 Lashers deep, then a second spot, ...);
    -- the screen is a thinner line in front spanning the same width.
    SLOW_SPOT_DEPTH   = 4,      -- support units per spot, deep
    SLOW_SCREEN_DEPTH = 2,      -- screen units per spot (the screen is a thin front line)
    SLOW_SPOT_SPACING = 110,    -- elmos between spots across the line
    SLOW_DEPTH_SPACING = 55,    -- elmos between units standing deep in a spot
    -- The support's default is a FIGHT order toward the base: it fires as much as it can.  It gives ground
    -- only when it is at risk of dying:
    SLOW_DANGER_FRAC  = 0.6,    -- ...outvalued AND the nearest enemy is inside this share of its range
    SLOW_RISK_HP      = 0.4,    -- ...or a single unit is under this health with the enemy within 1.3 x range
    -- Range kiting.  The support is only worth anything while it fires, so it keeps the enemy IN range:
    SLOW_IN_RANGE     = 0.95,   -- the enemy is "in range" inside this share of the support's range
    SLOW_ADVANCE_TO   = 0.8,    -- out of range: close in to this share of range, then stand and shoot
    SLOW_RANGE_KEEP   = 0.9,    -- outvalued: back off only while the enemy is nearer than this share
    SLOW_PULL_STEP    = 300,    -- ...and by at most this much per pass (it fires while it moves)
    SLOW_STAND_OFF    = 2.0,    -- hold at the edge of STATIC defences worth more than this x the group (it was 1.0
                                -- and counted mobile units too, which stopped it short of the base)
    -- Scout calls: each attacking group asks for scouts to look ahead of where it wants to go.
    SCOUT_AHEAD     = 2200,   -- elmos ahead of the group, along its path to the target
    SCOUT_SIDE      = 900,    -- the second scout looks this far to the side
    CALL_SCOUTS_PER_GROUP = 2,
    CALL_SCOUT_MAX  = 6,
    -- FORWARD_CORE (2026-10-08): a group's core is its FORWARD cluster --
    -- the unit nearest its target (or furthest along home->foe) that has company, and everyone within
    -- CORE_R of it -- not the units around the centroid of everyone.  With 3 groups out every new unit joins
    -- the weakest group from the factory, so the centroid slid back toward home (a group "attacking" a nano
    -- at the enemy base had its centre 11,000 elmos away) and the units at the front were sent back to it:
    -- vs BARb at 20:00, 112k of army stood at mid-map with the enemy commander in sight and 633 value guarding it.
    -- The core's value (not the whole group's, half of which is still walking) decides fights and targets.
    FORWARD_CORE    = true,
    CORE_R          = 1500,
    CORE_CLUSTER_R  = 500,    -- the forward unit needs CORE_COMPANY others this close
    CORE_COMPANY    = 2,
    -- Once a group is on the commander it keeps going while the guard is under this share of the core
    -- (CMDR_OPEN_FRAC only decides when it starts).  The guard estimate swings, and every drop-out sent three
    -- groups back across the map (flip-flopped 14:59-15:28 in that game).
    CMDR_KEEP_FRAC  = 0.8,    -- nil = CMDR_OPEN_FRAC
    -- FORWARD_CORE: a core holding less than this share of the group's value waits (FIGHT where it stands) for
    -- the rest to catch up, unless it is already at its target.  nil = never waits.
    CORE_WAIT_FRAC  = 0.35,
    CORE_WAIT_R     = 4000,   -- ...counting only the units this close to the core
    -- FLANK (2026-10-08): go round the enemy's main army instead of through it.  In the mirror
    -- both stages sit ~45% of the way across, ~1300 elmos apart, and every group walked into the other side's staged
    -- army: 70-80% of a group lost in ~2 min for 450-2100 value killed by 16:30.  User: "gators are fast: group
    -- quickly, flank the enemy army, reach eco".  When the path to the target passes within FLANK_CLEAR of the
    -- biggest recently seen enemy army cluster (worth >= FLANK_MIN_FRAC of the core), the group heads for a waypoint
    -- FLANK_OFFSET to one side of it (the side is kept per group) until it is past the cluster.
    FLANK           = true,
    -- SIDE_R (AIR_TIMING's push, user 2026-10-25: "a main push ... the slow cost effective units pull attention to let the raids get
    -- in"): a fast group's targets within SIDE_R of the slow group's target score x SIDE_PENALTY, so the raids hit the sides while
    -- the main push draws the enemy army.  nil = off.
    SIDE_R          = nil,
    SIDE_PENALTY    = 0.25,
    FLANK_CLEAR     = 1800,
    FLANK_OFFSET    = 2800,
    FLANK_MIN_FRAC  = 0.5,
    FLANK_CLUSTER_R = 1200,
    FLANK_MAX_AGE   = 600,    -- frames: a cluster seen longer ago than this is not steered round
    -- DIRECT (PAINTKID_BOT, user 2026-10-12): no stage, no groups, no squads, no steering.  The ground army is run by a STACK
    -- of plug-in behaviours (bar_framework/behaviors/, run by behavior_host.lua), first claim wins:
    --   pick_target -> commander_strike -> flank -> spread -> run_by -> attack_target
    -- The bot chooses the stack and its tunables (unit_controller passes cfg = { DIRECT = true, ARMY_BEHAVIORS = ..., ARMY_BEHAVIOR_CFG = ... });
    -- remove a name to switch that behaviour off.  What uses what: `python behavior_usage.py`.
    LAB_BP_R        = 650,    -- build power (nanos, cons) within this of an enemy factory is the TOP target, above everything else
    -- SET_TARGET (STANCE_BOT, user 2026-10-12): an attack group does NOT stop to ATTACK its target.  It keeps MOVEing through
    -- and past the enemy base while every unit is given SET_TARGET (BAR's target-on-the-move command) on the most damaging
    -- enemy building inside its own weapon range, so it does eco damage while running.  A defender that stops to catch it
    -- is outrun; one that keeps following is pulled off the base.  Needs BAR's unit_target_on_the_move gadget.
    SET_TARGET        = false,
    -- ESCORT / RESERVE / AA_PACE (user 2026-11-01; army_groups feeds each group's support with M.SetSupport every tick; all off by default):
    --   ESCORT: a group with >= ESCORT_MIN landed Quakers (support/arty.lua) does not raid -- its core stands as a screen ESCORT_SCREEN_AHEAD in front
    --     of the Quakers' line, FIGHTs what comes within ESCORT_COVER_R of the screen (never past ESCORT_LEASH from the Quakers), falls back onto
    --     them when the threat near them is > ESCORT_PULL x the core; its target is the nearest worthwhile one (ESCORT_DIST_SCALE in PickTarget);
    --     g.screenOk (the screen is in front of the Quakers, within ESCORT_OK_R) lets the Quakers advance.  "The goal of a group with arty support is
    --     not to raid but to always keep the quakers alive and shooting."
    --   RESERVE: a group whose support is on the way (Quakers in the air, AA short under air pressure) stays out on the map but never dives: the
    --     SURVIVE skirmish / orbit at its target, whatever its defence ("units at home when we don't need to defend are a waste").
    --   AA_PACE: under air pressure, a raid group whose AA is more than PACE_GAP behind its core holds PACE_HOLD ahead of the AA until it closes up.
    ESCORT = false, ESCORT_MIN = 2, ESCORT_SCREEN_AHEAD = 350, ESCORT_COVER_R = 500, ESCORT_LEASH = 800, ESCORT_OK_R = 600, ESCORT_PULL = 1.3,
    ESCORT_DIST_SCALE = 1200, ESCORT_REACH = 3500, ESCORT_SPACING = 70,
    ESCORT_JOIN_R = 1500,     -- escort mode once the Quakers have caught up (this close to the group's core); until then the group moves on as a reserve
                              -- (no dives) and its Quakers are flown / walk after it (game 3, 2026-11-01: a target-distance rule never let a group escort)
    RESERVE = false,
    AA_PACE = false, PACE_GAP = 500, PACE_HOLD = 250,
    -- pacing (user 2026-11-01, replay: "flip flopping in direction and not moving continually"): a paced goal leads the slow units by their velocity x
    -- PACE_LEAD_S and is re-sent once it moved PACE_EPS (army_broker spec.eps, urgent 1 Hz), so the front units keep moving at the slow units' speed;
    -- units far behind (reinforcements) walk to the core at full speed.  ESCORT_LEAVE_R: escort mode ends only past this (it starts at ESCORT_JOIN_R).
    PACE_LEAD_S = 3, PACE_EPS = 60, ESCORT_LEAVE_R = 3000,
    -- one retreat decision per escorting group (user 2026-11-02: "the screen was pulling all the way back but the aa and quaker were still trying to
    -- fight ... take steps back to avoid fights instead of completely disengaging"): g.posture "back" from threat > ESCORT_PULL x core, "advance" again
    -- under ESCORT_PULL_OFF x core; the screen, the escorted units (rec.posture) and the AA all step back BACK_STEP at a time.  A group that escorts
    -- landed units is not ended as "spent" (its units step back with them and reinforcements join it) unless its core is gone.
    ESCORT_PULL_OFF = 1.0, BACK_STEP = 300,
    -- ESCORT_DIVE (user 2026-11-09, off by default: "groups with stopping power support ... never dive.  They can be stopped effectively by a trickle of
    -- units since they never try to push past them.  Make sure that some of the screen can dive if there is not much in front of the group ... only
    -- move command while diving.  It would just be splitting off some of the screen to go act as a raid group"): while the armed value within DIVE_R
    -- of the screen's line is under DIVE_ON x the core (off again over DIVE_OFF), g.push is on (support/arty.lua PUSH: the escorted units MOVE ahead
    -- instead of FIGHTing each step, so a trickle does not stop them) and, at most once per DIVE_COOLDOWN_S, DIVE_SHARE of the screen (the fastest,
    -- healthiest; DIVE_KEEP stay) splits off as a raid group of its own (g.dive: MOVE orders only, no commit, no support, not counted in MAX_GROUPS).
    ESCORT_DIVE = false, DIVE_R = 1200, DIVE_ON = 0.35, DIVE_OFF = 0.6, DIVE_SHARE = 0.5, DIVE_KEEP = 3, DIVE_COOLDOWN_S = 45,
    -- SCREEN_SKIP (user 2026-11-09: Demons "should not be used as a screen"): { [unit name] = true } that never screen escorted units; they march on the target
    SCREEN_SKIP = nil,
    -- LINE (stance plan.line, M.SetLine; user 2026-11-09: "the demons also need to move in a line next to each other ... if a demon is behind another
    -- demon I believe it cannot shoot through it"): a group whose core is at least LINE_FRAC of LINE_UNITS marches as a line abreast across its leg
    -- (LINE_SPACING apart, kept in their side order), and near the target the line stands LINE_STANDOFF x LINE_RANGE short of it (MOVE; the units'
    -- behaviour -- demon_press -- does the close fighting).
    LINE_UNITS = { cordemon = true }, LINE_FRAC = 0.5, LINE_SPACING = 140, LINE_STANDOFF = 0.75, LINE_RANGE = 500,
    SET_TARGET_BEYOND = 900,   -- elmos the MOVE runs past the target
    SET_TARGET_EVERY  = 30,    -- frames between target refreshes per group
    SET_TARGET_SCAN   = 1600,  -- candidate buildings this close to the group
    SET_TARGET_RANGE  = 1.0,   -- x weapon range: a building farther than this is not set as the target
    SET_TARGET_NO_ECO = false, -- true: only buildings that carry build power / income / value (skip walls etc.)
    DIRECT          = false,
    ARMY_BEHAVIORS  = { "pick_target", "commander_strike", "flank", "spread", "run_by", "attack_target" },
    ARMY_BEHAVIOR_CFG = {},   -- { flank = { every = 4 }, ... } tunables per behaviour (see each file's cfg)
    -- Bombers as behaviours too: { "bomber_run" } replaces the built-in UpdateBombers (empty = the built-in one).
    BOMBER_BEHAVIORS  = {},
    BOMBER_BEHAVIOR_CFG = {},
    -- RAID_BOT (game review 2026-10-13: the army idled at the stage until 8:00, then 7 groups lost 33k for 0 kills).
    -- Every key below defaults to the old behaviour.
    -- Early launch: the smallest group ramps linearly from av0 at frame f0 to av1 at f1 (LAUNCH_MIN_AV before/after
    -- is replaced by av0/av1); nil = flat LAUNCH_MIN_AV.  LAUNCH_RATIO_EARLY replaces LAUNCH_RATIO before f1.
    EARLY_LAUNCH       = nil,     -- e.g. { f0 = 5400, av0 = 350, f1 = 18000, av1 = 1800 }
    LAUNCH_RATIO_EARLY = nil,
    BLIND_LAUNCH       = false,   -- launch while the foe is still the mirror guess (the no-target branch scouts it)
    MIN_GROUP_UNITS    = 1,       -- a group needs this many units (3: no lone-Demon groups)
    -- Air pressure (user 2026-10-31; M.AirPressure, published as mb.raidAir): an attacking group is "air threatened" while the remembered enemy air units that
    -- can hit the ground (Shurikens, Wasps, bombers: EI.AirGroundNear) within AIR_NEAR_R of it, seen in the last AIR_NEAR_AGE frames, are worth at least
    -- max(AIR_NEAR_MIN, AIR_NEAR_FRAC x the group's value).  Active while one is and AIR_HOLD_S seconds after (the group may be gone by then).
    -- Kills are not the signal: a Shuriken stuns, a Wasp may not get the kill.
    AIR_PRESSURE       = false,
    AIR_NEAR_R         = 900,
    AIR_NEAR_AGE       = 150,
    AIR_NEAR_MIN       = 400,
    AIR_NEAR_FRAC      = 0.15,
    AIR_HOLD_S         = 240,
    -- Fresh enemy units leaving a factory do not steer the legs: armed mobile enemies within LAB_EXIT_R of a known
    -- enemy factory count LAB_EXIT_W of their value in LegPoint (they still count for ENGAGE).
    LAB_EXIT_R         = 0,
    LAB_EXIT_W         = 1,
    -- ENGAGE: per group, advance / commit / escape.  Dancing while surrounded is the worst option: either commit to the
    -- enemy build power next to the group, or run all the way back to our line front.
    ENGAGE             = false,
    ENGAGE_R           = 900,     -- local threat = armed enemy value this close to the core (mobile seen <= 300 frames)
    SECTOR_MIN_FRAC    = 0.10,    -- a sector (of 6) is "occupied" when its threat is >= this x the core value
    SURROUND_SECTORS   = 3,       -- occupied sectors that make the group surrounded
    SURROUND_MIN_FRAC  = 0.6,     -- ...and surrounded only matters when the total threat is >= this x the core
    COMMIT_RATIO       = 1.2,     -- threat >= this x the core is danger
    ESCAPE_RATIO       = 2.0,     -- danger with no build power near: escape when threat >= this x (or surrounded/losing)
    ESCAPE_LOSS_FRAC   = 0.25,    -- lost this share of the group's value within ENGAGE_LOSS_WINDOW = danger
    ENGAGE_LOSS_WINDOW = 300,
    COMMIT_R           = 700,     -- enemy build power (lab, nano, con, commander) this close = something to commit to
    COMMIT_KEEP_R      = 1000,    -- a commit continues while build power is this close
    ESCAPE_FRAC        = 0.25,    -- escape to this share of home->foe (our line front), not the stage
    ESCAPE_ARRIVE      = 900,
    ESCAPE_MAX_FRAMES  = 2700,
    -- HOLE_FIND: from HOLE_MIN_D..HOLE_MAX_D off the target, go to the least defended of HOLE_N points on a ring of HOLE_R
    -- around it and strike in from there, instead of walking the straight line (replaces FLANK while it applies).
    -- Ring points nobody has seen are sent to the scouts.
    HOLE_FIND          = false,
    HOLE_R             = 1400,
    HOLE_N             = 12,
    HOLE_MIN_D         = 1200,
    HOLE_MAX_D         = 4500,
    HOLE_ARRIVE        = 450,
    HOLE_REPICK_FRAC   = 0.5,     -- re-pick when the chosen point's threat rises above this x the core
    HOLE_SCOUTS        = 2,       -- unseen ring points added to the group's scout requests
    -- Game plan (M.SetMode): "hold" launches nothing, recalls the groups and moves the stage back to HOLD_STAGE_FRAC.
    HOLD_STAGE_FRAC    = 0.25,
    -- STAGE_DYNAMIC (false = off; user 2026-10-30: "if the bot is winning it is fine to have it that far forward but if it is losing it needs to
    -- move it back so units don't try to gather in enemy area"): { MIN, MAX, R_LOW, R_HIGH, STEP, EVERY, THREAT_R, THREAT_AGE, THREAT_FRAC }.
    -- Every EVERY frames the stage fraction slides from MIN (our ground army <= R_LOW x the enemy's scouted ground value) to MAX
    -- (>= R_HIGH x), in STEP steps; then, while an enemy group seen in the last THREAT_AGE frames with armed value > THREAT_FRAC x our
    -- ground army stands within THREAT_R of the stage spot, it steps back by STEP (to MIN at most).  Replaces STAGE_FRAC (not HOLD_STAGE_FRAC).
    STAGE_DYNAMIC      = false,
    TRADE_WINDOW       = 5400,    -- frames M.TradeSummary looks back
    -- FIGHTER_POST (user 2026-10-13: "stage the fighters closer to the front, still far enough back that enemy ground AA
    -- cannot hit them"): the dedicated fighters click_army holds wait FIGHT-ing at M.FighterPost() -- FIGHTER_POST_BACK
    -- elmos behind the biggest attacking group (else the stage) toward home, pulled further back in FIGHTER_POST_STEP steps
    -- while the known enemy AA there is above FIGHTER_POST_AA -- instead of flying over the group (into its AA).
    FIGHTER_POST       = false,
    FIGHTER_POST_BACK  = 900,
    FIGHTER_POST_STEP  = 300,
    FIGHTER_POST_STEPS = 15,
    FIGHTER_POST_AA    = 150,     -- air threat value (enemy_intel.ThreatAt "air") allowed at the post
    -- user 2026-10-31 (fighters sat at home and flew across the map to answer enemy air):
    -- FIGHTER_IDLE_FRAC: with no group out the post is this share of the way to the foe (nil = the stage, 12% out), still stepped back out of enemy AA;
    -- FIGHTER_RESPOND: fighters FIGHT at the centre of an attacking group that AIR_PRESSURE finds air-threatened (split over them, worst first)
    FIGHTER_IDLE_FRAC  = nil,
    FIGHTER_RESPOND    = false,
    -- SCOUT_ROUTE (user 2026-10-13: raid groups call scouts "to go down the path they want to attack"): a group's scout
    -- requests are a point SCOUT_AHEAD along the way it is actually going (toward its hole / flank waypoint, not straight
    -- at the target), the target itself, and the unseen ring points round it (HOLE_FIND).
    SCOUT_ROUTE        = false,
    -- SURVIVE (user 2026-10-27, "raids should still move in and attack but steer away more aggressively and not dive unless there is a big hole"): switched on per stance
    -- (plan.survive, M.SetSurvive).  While on, SURVIVE_SET overrides the values it names (earlier escape, wider steering, harsher defended-target penalty, a group is spent at half
    -- its peak), and inside ATTACK_SWITCH of the target the group dives only if the armed value round the target is <= SURVIVE_HOLE_FRAC x the core (and no big enemy army
    -- cluster stands by it); otherwise it skirmishes: it stands off SURVIVE_STANDOFF from the target (SET_TARGET fires in range) and steps back SURVIVE_STEP away from the
    -- nearest armed enemy when the threat round the core passes SURVIVE_THREAT_FRAC x the core (resuming under half of that), holding SURVIVE_HOLD frames per step.
    -- Units under SURVIVE_UNIT_HP with an armed enemy near leave the group for the hurt-squad retreat.
    SURVIVE            = false,
    SURVIVE_SET        = { ESCAPE_RATIO = 1.0, COMMIT_RATIO = 0.8, ESCAPE_LOSS_FRAC = 0.15, SURROUND_SECTORS = 2, ENGAGE_R = 1100, FALL_FRAC = 0,
                           DEF_PENALTY = 0.05, TARGET_DEF_MAX = 0.6, FLANK_PENALTY = 0.05, HOLE_N = 16, HOLE_R = 1800, HOLE_REPICK_FRAC = 0.25,
                           FLANK_MIN_FRAC = 0.25, FLANK_CLEAR = 2400, CMDR_OPEN_FRAC = 0.15, ENEMY_NEAR_R = 1500, EVADE_FOE_PULL = 0.3, LOSS_MIN_THREAT = 0.25 },
    LOSS_MIN_THREAT    = 0,        -- EngageSurvive: a recent loss (ESCAPE_LOSS_FRAC) is danger only when the armed enemy value near the group is at least this x the core's; 0 = any loss
    EVADE_FOE_PULL     = 0,        -- EngageSurvive: how much cheaper a heading toward the enemy base is (x the core's value per evade distance); 0 = pure threat avoidance
    SURVIVE_R          = 1200,
    SURVIVE_STEP       = 500,
    SURVIVE_HOLE_FRAC  = 0.10,     -- dive only when the armed value round the target is under this x the core (0.35 dived into 2-3 defenders)
    SURVIVE_EVADE_D    = 900,      -- an evade picks the least-threat heading of 12 at this distance
    SURVIVE_ORBIT_STEP = 0.6,      -- radians the standoff point moves round the target per tick (a raider never stands still)
    SURVIVE_AVOID_S    = 60,       -- seconds a target the group evaded from is shunned
    SURVIVE_THREAT_FRAC = 0.5,
    SURVIVE_STANDOFF   = 250,
    SURVIVE_HOLD       = 120,
    SURVIVE_UNIT_HP    = 0.45,
    -- HURT_STAY_DEEP (2026-11-19, death ledger: ~70-100 units a game died in RETREAT, most > 7k from home -- hurt raiders walking the whole map back
    -- through the enemy, not shooting): a hurt unit farther than this x the home-foe distance from our eco does not leave for the hurt-squad
    -- retreat; it stays in its group and keeps fighting.  nil = off.
    HURT_STAY_DEEP     = nil,
    FOCUS_FIRE         = nil,      -- { SCAN = 900, RANGE = 0.9, OVERKILL_S = 2 }: see ESC.Focus
    SLOW_MEMORY        = nil,
    EVADE_ALLY         = nil,      -- { PULL = 0.5, R = 3000 }: see EngageSurvive
    STATIC_W           = nil,      -- 2026-11-19: armed enemy static counts this x its value in the threat measures (LLT / HLLT are ~2.5x an Incisor per metal); nil = 1      -- { SPEED = 60, AGE = 1800 }: see MobileWeight
    -- PROXY (user 2026-11-08, the proxy base: "When the proxy signal comes in 2 of the army groups should stop raiding and be pulled in as defenders for the
    -- area where the base will be.  That lets them clear scouts and create a buffer"): M.Retask turns the biggest raid groups into proxy groups (state
    -- "proxy"): they walk to the spot, attack every enemy ground unit or building seen within PROXY_CLEAR_R of it, then stand a MOVE line across the
    -- spot -> enemy axis PROXY_LINE_OUT out.  They are not raid groups any more (FastCount skips them, so new raid groups launch).
    PROXY_ARRIVE       = 700,     -- the group's centre this close to the spot: arrived
    PROXY_CLEAR_R      = 900,     -- enemies this close to the spot are cleared ...
    PROXY_SEEN_AGE     = 150,     -- ... (mobile ones seen this recently, frames)
    PROXY_LINE_OUT     = 400,     -- the line stands this far out from the spot toward the enemy
    PROXY_SPACING      = 70,      -- between units on the line
    PROXY_ROW          = 16,      -- units per row of the line (more stand in rows behind)
    PROXY_RETASK_S     = 90,      -- groups are taken for this long after the request (a group launched in that time can be taken)
    -- ... and for PROXY_REINFORCE_S new fast units join the weakest proxy group until the proxy groups are worth PROXY_WANT_AV (game 1, 2026-11-08:
    -- the raid groups at 8:00 were 14 and 6 units; one was gone before it got there)
    PROXY_REINFORCE_S  = 150,
    PROXY_WANT_AV      = 6000,
    -- PROXY_FROM_NEW (user 2026-11-09, off by default: "it pulls active raid groups in as the beach head ... it should pull in reinforcements ... against
    -- weak opponents it can kill them in 9-10 minutes just in the raiding phase but the bot is effectively skipping that phase"): no raid group out is
    -- taken; the proxy group is made of new units -- PROXY_NEW_SHARE of the free units (the rest reinforce the raids as before), launched once they
    -- are worth PROXY_NEW_MIN_AV, topped up to PROXY_NEW_AV (or what ProxyMore asks for when the proxy's threats are not covered).
    PROXY_FROM_NEW = false, PROXY_NEW_MIN_AV = 1500, PROXY_NEW_AV = 3000, PROXY_NEW_SHARE = 0.5,
    -- PROXY_DIVERT (off by default): while a proxy is asked for, raid groups' targets are weighted by their distance from the proxy spot -- x0.2 next to
    -- it, x1 at PROXY_DIVERT_R, up to x2 -- so the raids pull the enemy to the other side of its base
    PROXY_DIVERT = false, PROXY_DIVERT_R = 4000,
    UNSEEN_FIRST       = false,   -- blind groups (the enemy not located: the mirror guess) head for the nearest never-seen enemy-half sector (Init o.unseen) instead of the mirror lane point
    -- FOCUS_AIR (2026-11-23, user: "gators set target on shuriken -- they can do a decent job killing them"): with FOCUS_FIRE on, enemy air that
    -- hits the ground and has at most HP_MAX hp (Shurikens 83, Whirlwinds 680) is a focus target too, for the group's units that can hit air,
    -- scored BONUS x a ground target of the same value per hp.  nil = off (air is skipped, as before).  { HP_MAX = 700, BONUS = 3 }
    FOCUS_AIR          = nil,
    -- LAUNCH_MAX_WAIT_S (2026-11-23, CORE_T1G, user: "never waiting more than 20 seconds to group up units"): fast units that have stood at the stage
    -- this long go -- a new group (with fewer than MAX_GROUPS out) whatever its value, else they join the weakest group out.  nil = off (the value /
    -- ratio rules alone, as before).
    LAUNCH_MAX_WAIT_S  = nil,
    LAUNCH_MAX_WAIT_MIN_AV = nil,   -- with LAUNCH_MAX_WAIT_S: a NEW group needs at least this value (else the units join a group out; with none out they wait)
    MAX_WAIT_JOIN_R    = nil,   -- with LAUNCH_MAX_WAIT_S: a batch joins only a group whose centre is within this of the stage; else it stays and becomes the next
                                -- wave (game E1, 2026-11-24: batches of 6-12 walked 8k alone to groups in the enemy base -- the stream).  nil = any group
    WAVE_OVER_MAX      = nil,   -- with LAUNCH_MAX_WAIT_S: a full wave (>= LAUNCH_MAX_WAIT_MIN_AV) with no group near enough to join launches even with MAX_GROUPS
                                -- out, up to this many more (game G, 2026-11-24: 18-36k stood at the home stage with 3 groups out -- "way too many units at home")
    -- JOIN_SAFE (2026-11-24, user: "Units are not staged, they just safely join existing groups.  If there is not a path only then do they try and stage
    -- ... the gas pedal is always as far down as it can be ... If they can't get to a group safely they make a new group to push through whatever is
    -- preventing them from crossing the map"): free fast units (bucketed by CELL) join the nearest attack group at once when the way there is safe:
    -- the enemy armed value near the straight line (sampled every STEP, within R of each sample, the last END_SKIP before the group skipped -- the
    -- group fights there; Pounders / Tzars heavier with TIME_DEF) is at most SAFE_FRAC x the bucket's value + ABS.  The rest go to the stage as before,
    -- where they become a new group (LAUNCH_MAX_WAIT_S / WAVE_OVER_MAX).  nil = off.
    --   { CELL = 800, STEP = 600, R = 900, END_SKIP = 900, SAFE_FRAC = 0.5, ABS = 150 }
    -- Blocked units never walk to a group through the blocker (the batch / max-wait joins are skipped while a block is recent); they push as a new
    -- group as soon as the gathered value is PUSH_RATIO x the worst blocker seen in the last BLOCK_MEMORY frames (at least PUSH_MIN_AV), with up to
    -- WAVE_OVER_MAX groups over MAX_GROUPS (game I2, 2026-11-24: 18 blocked units waited ~90 s for LAUNCH_MAX_WAIT_MIN_AV).
    --   { ..., PUSH_RATIO = 1.3, PUSH_MIN_AV = 600, BLOCK_MEMORY = 300 }
    --   MIN_GROUPS (2026-11-24, user after the DRAGON_ECO games: "only seems to be one group ... you want at least two groups to try and pick them
    --   apart"): while fewer fast attack groups than this are out, free units do not join -- they gather and launch the next group (Launch puts it
    --   on the side with fewer groups).  BALANCE: a unit joins the WEAKEST group it can reach safely (not the nearest), so the groups stay even.
    --   MAX_TRY: at most this many groups (in that order) have their way checked per bucket of free units (nil = all).
    --   MAX_GROUP_AV (2026-11-24, the user's game vs DRAGON_ECO: squads of 6-11, new production sent out as new squads): a group whose core is
    --   worth this much takes no joins while there is room for another group (MAX_GROUPS + WAVE_OVER_MAX) -- the free units make a new squad.
    JOIN_SAFE          = nil,
    -- NO_FIGHT (2026-11-24, user: "units are fight commanding some times.  They should never do that while raiding.  They should only ever pull back
    -- or go in ... it does measurably help them trade vs the army but that does not actually progress the game"): every FIGHT click_army would give a
    -- unit of a fast attack group (an unseen target, a commit with no live target, the core wait) is a MOVE to the same point.  Slow groups keep FIGHT.
    NO_FIGHT           = false,
    -- NO_ATTACK (2026-11-24, user, game vs DRAGON_ECO: "something is giving attack orders don't do that just set target and keep moving.  gators got
    -- past pounders ... but then they used attack orders and pounders were able to catch up"): every ATTACK click_army would give a unit of a fast
    -- attack group (the commit) is a SET_TARGET on that unit plus a MOVE NO_ATTACK_BEYOND past it, from where the unit stands.  Bombers keep ATTACK.
    NO_ATTACK          = false,
    -- GROUP_SCOUT (2026-11-24, user: "putting one scout in the group so there is further vision range.  That way you can see pounders before they can
    -- ever hit anything.  Scouts have los 600 and pounders have range 315"): every fast attack group takes the nearest free scout of UNITS (within
    -- TAKE_R of it) at RAID priority and keeps it AHEAD elmos in front of the group's core, the way it is moving (toward its target when it
    -- stands).  Its sight feeds enemy_intel, which the target pick / turn-aways / steering read.  Released when the group ends.
    --   { UNITS = { "corfav", "armfav" }, AHEAD = 350, TAKE_R = 6000 }.  nil = off.
    GROUP_SCOUT        = nil,
    NO_ATTACK_BEYOND   = 400,
    COMMIT_NO_MOBILE   = false,
    -- DIRECT_DIVE (2026-11-23, CORE_T1G, user: "When a raid goes out to attack it needs to commit into whatever target it is going for.  The longer
    -- it dances around the worse it gets ... They need to just go in, either they get damage or they are done"): a group keeps its target until
    -- it is destroyed (no TARGET_REPICK re-pick), and walks straight at it -- no core wait for stragglers, no HOLE_FIND / FLANK detour, no
    -- SAFE_ROUTE corner, no LegPoint steering (MOVE: the units fire on the move); inside ATTACK_SWITCH the normal attack orders.  false = as before.
    DIRECT_DIVE        = false,
    -- ECO_SWEEP (2026-11-24, CORE_T1G; replay analysis knowledge/sessions/t1_goals_2026-11-23.md "How the people use their units": on our eco the
    -- people's units only MOVE -- 98-100% of their orders there -- running through and shooting fragile buildings in passing; the bot's raids
    -- stopped at the first defender, ATTACKed it and died in 5 s with 0.02 eco kills a raid): a group whose core is within SWEEP_R of enemy eco
    -- (static unarmed buildings: mex, wind, solar, nano, lab ...) SWEEPS it -- MOVE only, to a waypoint on an eco building SWEEP_PAST beyond it
    -- (re-picked every SWEEP_REPICK frames or when reached), never FIGHT / ATTACK / ENGAGE commits there; with SWEEP_FOCUS each unit
    -- SET_TARGETs the eco building in its reach with the best value per hp (it keeps moving and shoots it).  Stun kills and crush leave its units
    -- alone (M.IsSweeping).  When no eco is left in reach the normal target pick resumes (the next cluster).  false = as before.
    ECO_SWEEP          = false,
    SWEEP_R            = 900,
    SWEEP_PAST         = 250,
    SWEEP_REPICK       = 90,
    SWEEP_FOCUS        = true,
    -- NO_FALL (2026-11-24): a spent group's survivors do not walk back to the stage: the group ends and they are stage units where they stand
    -- (the next launch / max-wait picks them up there, on the enemy side).  false = as before.
    NO_FALL            = false,
    -- FLANK_DIVE (2026-11-24, user: "they try to run the blitz as far as they can along the side of the enemy base and then dive in ... attacking at
    -- the two furthest reinforcements from enemy labs.  Just split the units and have them run along the sides of the enemy base and then dive";
    -- replay measure, knowledge/sessions/t1_goals_2026-11-23.md: 30-60 s before reaching our eco the people's units were 0.25-0.44 of the
    -- home -> labs axis off to the side, they cut in for the last ~15 s and entered 660-780 from our labs; the bot came straight down the axis,
    -- 0.02-0.05): each attack group gets a SIDE (left / right of the axis our home -> the enemy labs' centroid, alternating at launch); its target
    -- is the eco / build power on that side farthest from any enemy lab (value x (1 + distance / LAB_SCALE)); it MOVEs to a flank point LAT x the
    -- axis length out on its side and ALONG of the way to the target, then dives straight in (DIRECT_DIVE / ECO_SWEEP take over).  nil = off.
    --   { LAT = 0.35, ALONG = 0.45, LAT_MIN = 1200, LAT_MAX = 2600, ARRIVE = 500, LAB_SCALE = 1500, BESIDE_R = 1500 }
    --   NEAR_SCALE (2026-11-25, user: "some units just walk right past exposed eco to go to eco that is also mostly exposed but further away. Make
    --   sure to score targets that are closer to the group higher, but still keep them moving"): a target's score x 1 / (1 + its distance from the
    --   group / NEAR_SCALE) (nil = no distance term, as before); NEAR_DIVE: a target this close skips the flank run and is dived at once.
    FLANK_DIVE         = nil,
    -- TIME_DEF (2026-11-24, user, after game F2: "It is about dynamically picking the best target based on defence, or picking them apart ... it
    -- should always first go for the target with the least defence ... the travel time of ground units from the labs is too much ... light tanks
    -- effectively cannot push through Pounders, maybe with 2-3x local army value but definitely not even"): with FLANK_DIVE, a target's DEFENCE IN
    -- TIME = the enemy armed ground value that can be there before the group arrives + KILL_S (static in range + STATIC_PAD; mobile units seen within
    -- MEMORY frames whose travel time dist / speed fits), slow heavy units (speed < HEAVY_SPEED: Pounders, Tzars) x HEAVY_W.  Targets are scored
    -- value / (1 + defence / group), x LOW when the group is not RATIO x the defence, x NEAR_OTHER near another group's target (pull them apart),
    -- x AVOID_W near a spot the group turned away from in the last AVOID_S.  Every RECHECK frames on the way in (outside COMMIT_R of the target)
    -- the defence is measured again: defenders converging past the ratio -> the spot is avoided and the group turns to the best other target (the
    -- defenders that chase it open a target for the other group).  The leg steering weighs heavy units HEAVY_W too.  FIGHTER_ESCORT: fighters FIGHT
    -- over the attacking group nearest the enemy where the enemy air-hitting threat is under ESCORT_AA_MAX (Shurikens are the only thing that reaches
    -- a deep dive in time).  nil = off.
    --   { RATIO = 1.3, KILL_S = 15, MEMORY = 2700, HEAVY_W = 2.5, HEAVY_SPEED = 55, STATIC_PAD = 250, COMMIT_R = 700, RECHECK = 90, LOW = 0.05,
    --     NEAR_OTHER = 0.3, OTHER_R = 1500, AVOID_S = 60, AVOID_R = 1200, AVOID_W = 0.1, FIGHTER_ESCORT = true, ESCORT_AA_MAX = 300, MAX_EVAL = 80 }
    --   (MAX_EVAL: at most this many targets have their defence measured per pick, the most valuable first)
    --   COMMIT_WIN (2026-11-24, game vs DRAGON_ECO: groups of 1-6k committed again and again on one nano beside ~24 Pounders, 85k of Incisors lost
    --     there 10:00-15:00): ENGAGE commits only when the core is RATIO x the defence where it stands; else the spot is avoided and the group
    --     turns away (no commit, no escape home).
    --   HOLD_LOW (same game: "it would have been much better to just kill the enemy units that were defending ... there were not that many"; the
    --     safe joins reached the fight 1-4 units at a time): when even the best target's defence in time is over core / RATIO, the group masses
    --     at a hold point (from its core back toward home, the first spot with armed enemy value within HOLD_R under HOLD_SAFE x core) and goes
    --     once the joins make it RATIO x that defence (checked every RECHECK).  { HOLD_R = 1200, HOLD_SAFE = 0.3, HOLD_STEPS = 8 (x 600 back) }
    --     The hold point's safety counts the remembered defenders (MEMORY, as the defence does), not just what is in sight: game DRAGON_ECO 5,
    --     Pounders out of sight shelled the massing Incisors 1.4k from the hold.
    --   REACT_DIST (2026-11-24, same games: from 6-7k away every target's "defence in time" was the whole enemy army -- 20-100k -- so nothing was
    --     ever soft and the groups only massed): the defenders' window is the time the group needs for its last REACT_DIST to the target (the run
    --     in from beside it, when they see it) + KILL_S, not its whole trip.  nil = the whole trip (as before).
    TIME_DEF           = nil,   -- true: ENGAGE commits only on static build power / labs / the commander, or mobile builders at a lab (see BPNear)
}
M.CFG = CFG

-- GOAL FOCUS + MASS (2026-11-23, goal_system ACT / CORE_T1G).  Off unless the goal system sets them.
--   M.SetFocus{ x, z, r, kind, why } | nil: every attack group's targets are only those within r of (x, z); a group that sees none there heads for
--     (x, z) itself.  The open enemy commander still beats it (CommanderTarget is checked first).
--   M.SetMassHold(on, why): while on, no new group launches and nothing reinforces the groups out: new units gather at the stage (the goal launches
--     them together by turning it off once the stage is worth its need).
local focus, massHold, massWhy = nil, false, nil
local stageWaitF = nil      -- LAUNCH_MAX_WAIT_S: since when fast units have stood at the stage without leaving
function M.SetFocus(f) focus = f end
function M.Focus() return focus end
function M.SetMassHold(on, why) massHold, massWhy = on and true or false, why end
local sweepUntil = {}       -- ECO_SWEEP: uid -> frame its group's sweep claim lasts to (stun kills / crush leave it alone)
function M.IsSweeping(uid) return CFG.ECO_SWEEP and (sweepUntil[uid] or -1) >= Spring.GetGameFrame() or false end
function M.MassHold() return massHold end
-- The slow group's speed line at run time (unit_runtime: the plan army "defend" turns the slow group on while it pushes, so
-- Mammoths / Pounders screen and Sheldons support instead of trailing the fast raid groups).  0 = no slow group.
local prodRate = 0
function M.SetProduction(rate) prodRate = math.max(0, rate or 0) end
local function ProdMin(frac) return CFG.LAUNCH_PROD_S and prodRate * CFG.LAUNCH_PROD_S * (frac or 1) or 0 end
local slowCache
function M.SetSlowSpeed(v)
    v = v or 0
    if CFG.SLOW_SPEED ~= v then CFG.SLOW_SPEED = v; slowCache = {} end
end

local CMD_MOVE, CMD_FIGHT, CMD_ATTACK = 10, 16, 20
-- BAR gadget unit_target_on_the_move: 34923 set target (unit id, or x y z), 34924 cancel.  Resolved from the engine's
-- custom command table when it has them (the ids moved between BAR releases), else the numbers above.
local CMD_SET_TARGET, CMD_CANCEL_TARGET = 34923, 34924
do
    local gc = Game and Game.CustomCommands and Game.CustomCommands.GameCMD
    if gc then
        CMD_SET_TARGET    = gc.UNIT_SET_TARGET or CMD_SET_TARGET
        CMD_CANCEL_TARGET = gc.UNIT_CANCEL_TARGET or CMD_CANCEL_TARGET
    end
end

local MM, UQ, EI, ARMY
local combat, guards, muster, scouts, responding, bombers
local isHunting = function() return false end
local NotHeld = function() return false end
local isHeld = NotHeld      -- o.isHeld(uid, frame): a behaviour (range_kite, kite) is moving the unit on purpose

local groups      = {}      -- array of attack groups
local byId        = {}      -- [id] = group
local unitGroup   = {}      -- [uid] = group id
local nextId      = 1
local squad       = {}      -- [uid] = frame it began a squad retreat
local stageX, stageZ
local foeSeenX, foeSeenZ, foeSeenSrc = 0, 0, nil
local lastBombF   = -99999
local lastWaitLog = -99999
local joinLogF = -99999      -- JOIN_SAFE log throttle
local noAtkSet = {}          -- NO_ATTACK: uid -> the target its SET_TARGET was given on
local blockV, blockF = 0, -99999   -- JOIN_SAFE: the worst blocker on the way to a group, and when it was last seen
local stageAV, reinforceAV = 0, 0
local totals      = { launches = 0, kills = 0, killBP = 0, killValue = 0, lostUnits = 0, lostValue = 0 }
local mode        = "raid"  -- M.SetMode: "raid" | "hold"
local stageFrac   = nil     -- the STAGE_FRAC the stage point was computed with
local dynStage    = { f = -1e9 }   -- STAGE_DYNAMIC: the fraction it last chose (.frac), when (.f), and why (.why)
local tradeLog    = {}      -- { f, killed, lost }: every enemy death near a group / every group loss (TradeSummary)
local groupEnds   = {}      -- { f, killed, lost, reason } per ended group, oldest first
local lastPruneF  = -99999

local function Alive(uid) return Spring.GetUnitDefID(uid) ~= nil end
local function Dist(ax, az, bx, bz) local dx, dz = ax - bx, az - bz; return math.sqrt(dx * dx + dz * dz) end

local function Value(defID)
    local d = defID and UnitDefs[defID]
    return d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
end

slowCache = {}          -- (declared above M.SetSlowSpeed)
local function IsSlow(defID)
    local v = slowCache[defID]
    if v == nil then
        v = (UQ.max_speed(defID) or 0) < CFG.SLOW_SPEED
        slowCache[defID] = v
    end
    return v
end

-- (2026-11-25, log diet) the rows a group repeats while it flip-flops (pick a target / turn away from it / walk the side) are folded: one per
-- group per FOLD_FRAMES, the next one says how many were skipped.  KILL, launch, commit, dive and end rows are never folded.
local FOLD = {}          -- [fmtStr] = true: filled below, next to the rows
local foldLast, foldN = {}, {}   -- [fmtStr][groupID] = frame of the last row written / rows skipped since
local FOLD_FRAMES = 900
local function Log(frame, fmtStr, ...)
    if FOLD[fmtStr] then
        local gid = ...
        local last = foldLast[fmtStr]
        if not last then last = {}; foldLast[fmtStr] = last; foldN[fmtStr] = {} end
        local nTab = foldN[fmtStr]
        if gid and last[gid] and frame - last[gid] < FOLD_FRAMES then
            nTab[gid] = (nTab[gid] or 0) + 1
            return
        end
        if gid then last[gid] = frame end
        local skipped = gid and nTab[gid] or 0
        if gid then nTab[gid] = 0 end
        local sec = math.floor(frame / 30)
        local row = string.format("[CK] %d:%02d " .. fmtStr, math.floor(sec / 60), sec % 60, ...)
        if skipped > 0 then row = row .. string.format(" (+%d like this in %ds)", skipped, FOLD_FRAMES / 30) end
        Spring.Echo(row)
        return
    end
    local sec = math.floor(frame / 30)
    Spring.Echo(string.format("[CK] %d:%02d " .. fmtStr, math.floor(sec / 60), sec % 60, ...))
end
-- the folded rows (in a 19-minute real game: target 977, turns away 972, at the side 519, runs the flank 150, focus fire 68 rows)
for _, f in ipairs({
    "group #%d turns away from (%d,%d): defence in time %d vs core %d (%dm out) -- a softer target",
    "group #%d target %s bp=%d value=%d at (%d,%d) %dm away, score=%d",
    "group #%d at the side (side %d), now along it to beside the target (%d,%d)",
    "group #%d runs the flank (side %d, stage %d) to (%d,%d) for target (%d,%d), %dm from it, core av=%d",
    "group #%d focus fire: %d of %d core unit(s) on %d enemies in reach",
}) do FOLD[f] = true end

M.NIL_OPTIONS = { "GROUP_SCOUT", "JOIN_SAFE", "WAVE_OVER_MAX", "TIME_DEF", "MAX_WAIT_JOIN_R", "LAUNCH_MAX_WAIT_MIN_AV", "FLANK_DIVE", "LAUNCH_MAX_WAIT_S", "FOCUS_AIR", "RETREAT_AWAY", "EVADE_ALLY", "STATIC_W", "FOCUS_FIRE", "SLOW_MEMORY", "HURT_STAY_DEEP", "EARLY_LAUNCH", "LAUNCH_RATIO_EARLY", "LAUNCH_PROD_S", "SIDE_R", "LEG_LEAD", "FIGHTER_IDLE_FRAC", "SCREEN_SKIP" }   -- options whose default is nil on purpose (bot_config.lua does not warn about them)
function M.Init(o)
    if M.prof and M.profFn and M.ProfWrap then M.ProfWrap() end      -- (profiling with "fn" only: the "ca/fn/..." timers)
    MM, UQ, EI, ARMY = o.MM, o.UQ, o.EI, o.ARMY
    BC.Apply("click_army", CFG, o.cfg, o.label, M.NIL_OPTIONS)    -- caller overrides (LINE_CLICK: no automatic slow group)
    combat, guards, muster = o.combat, o.guards, o.muster
    scouts, responding, bombers = o.scouts, o.responding, o.bombers
    if o.isHunting then isHunting = o.isHunting end
    unseenFn, holdHomeFn = o.unseen, o.holdHome      -- scout_lanes' NextUnseen(x, z, frame); unit_runtime's 'a ground raid is on the base' test
    launchGateFn = o.launchGate
    airP = { active = false, near = 0, lastF = -1e9, checkF = -1e9 }
    isHeld = o.isHeld or NotHeld
    groups, byId, unitGroup, squad, slowCache = {}, {}, {}, {}, {}
    nextId, lastBombF, lastWaitLog = 1, -99999, -99999
    stageX, stageZ, foeSeenSrc = nil, nil, nil
    stageAV, reinforceAV = 0, 0
    totals = { launches = 0, kills = 0, killBP = 0, killValue = 0, lostUnits = 0, lostValue = 0 }
    mode, stageFrac, tradeLog, groupEnds, lastPruneF = "raid", nil, {}, {}, -99999
    dynStage = { f = -1e9 }
end

-- Game plan: "raid" (default) or "hold".  Hold launches nothing, sends every attacking group back (they fall to the
-- stage, which moves to HOLD_STAGE_FRAC of home->foe) and leaves the stage units for the base defence to pick up.
function M.SetMode(m, frame)
    if m ~= "raid" and m ~= "hold" then return false end
    if m == mode then return false end
    mode = m
    local f = frame or 0
    local sec = math.floor(f / 30)
    Spring.Echo(string.format("[CK] %d:%02d mode -> %s", math.floor(sec / 60), sec % 60, m))
    return true
end
function M.Mode() return mode end

-- A table { [uid] = true }: click_army commands only these units (RAID_SQUAD: five gators keep raiding while the army defends).  nil = every free unit.
function M.SetOnly(t) onlySet = t end

-- SURVIVE on / off (plan.survive of the current stance): swaps the values of CFG.SURVIVE_SET in and out, once per change.
local surviveBase
function M.SetSurvive(on)
    on = on and true or false
    if on == (surviveBase ~= nil) then return false end
    if on then
        surviveBase = {}
        for k, v in pairs(CFG.SURVIVE_SET) do surviveBase[k] = CFG[k]; CFG[k] = v end
    else
        for k, v in pairs(surviveBase) do CFG[k] = v end
        surviveBase = nil
    end
    CFG.SURVIVE = on
    Spring.Echo("[CK] survive mode " .. (on and "ON" or "off"))
    return true
end

-- What the attack groups traded over the last `window` frames (default TRADE_WINDOW): value killed near a group (any
-- enemy unit, army included), value lost from groups, and how many of the most recent ended groups in a row were
-- spent while killing under a quarter of what they lost (badEnds).
function M.TradeSummary(frame, window)
    window = window or CFG.TRADE_WINDOW
    local killed, lost = 0, 0
    for _, e in ipairs(tradeLog) do
        if frame - e.f <= window then killed, lost = killed + e.killed, lost + e.lost end
    end
    local bad = 0
    for i = #groupEnds, 1, -1 do
        local e = groupEnds[i]
        if frame - e.f > window then break end
        if e.reason == "group spent" and e.killed < 0.25 * e.lost then bad = bad + 1 else break end
    end
    return { killed = killed, lost = lost, ratio = lost > 0 and killed / lost or (killed > 0 and 99 or 1),
             badEnds = bad, ends = #groupEnds }
end

-- ── Queries other widgets use ─────────────────────────────────────────────────

-- On an attack: no per-unit retreat (the attack is a commitment, like a raider).
function M.IsRaiding(uid)
    local g = byId[unitGroup[uid]]
    return g ~= nil and (g.state == "attack" or g.state == "proxy")     -- (a proxy group holds its spot: no per-unit retreat either)
end
function M.IsSquadRetreating(uid) return squad[uid] ~= nil end
function M.StagePoint() return stageX, stageZ end
function M.Totals() return totals end
function M.Groups() return groups end

-- AIR_PRESSURE: { active, near (value of the air near the worst group at the last sighting), lastF (frame of that sighting) }
function M.AirPressure() return airP end

local function UpdateAirPressure(frame)
    if not CFG.AIR_PRESSURE or not EI.AirGroundNear or frame - airP.checkF < 30 then return end
    airP.checkF = frame
    local best, bestG = 0, nil
    for _, g in ipairs(groups) do
        if g.state == "attack" and g.cx then
            local near = EI.AirGroundNear(frame, g.cx, g.cz, CFG.AIR_NEAR_R, CFG.AIR_NEAR_AGE)
            g.airNear = near
            g.airThreat = near >= math.max(CFG.AIR_NEAR_MIN, CFG.AIR_NEAR_FRAC * (g.value or 0))     -- FIGHTER_RESPOND
            if g.airThreat and near > best then best, bestG = near, g end
        end
    end
    if bestG then
        airP.lastF, airP.near = frame, best
        if not airP.active then
            Spring.Echo(string.format("[RAIDAIR] %d:%02d ON: enemy air-to-ground worth %.0f near group %d (%s, value %.0f)",
                math.floor(frame / 1800), math.floor(frame / 30) % 60, best, bestG.id, bestG.slow and "slow" or "raid", bestG.value or 0))
        end
    end
    local active = frame - airP.lastF <= CFG.AIR_HOLD_S * 30
    if not active and airP.active then
        Spring.Echo(string.format("[RAIDAIR] %d:%02d off (no enemy air near a raid for %ds)", math.floor(frame / 1800), math.floor(frame / 30) % 60, CFG.AIR_HOLD_S))
    end
    airP.active = active
end
function M.StageValues() return stageAV, reinforceAV end
function M.GroupOf(uid) return byId[unitGroup[uid]] end
-- Is this unit committed to an attack group?  Units that are not (new units, reinforcements waiting at the
-- stage, fighters) may be pulled off to defend the base; units that are never are.
function M.InGroup(uid) return byId[unitGroup[uid]] ~= nil end
-- REINFORCE_PULL (raid_response): take a unit out of its group (a reinforcement still near home) so the home response can use it; returns the group's centroid
function M.Detach(uid)
    local g = byId[unitGroup[uid]]
    if not g then return nil end
    unitGroup[uid] = nil
    return g.cx, g.cz
end

-- The centre of the group a unit is in (nil if none), without taking it out (Detach does that).
function M.GroupCentre(uid)
    local g = byId[unitGroup[uid]]
    if not g then return nil end
    return g.cx, g.cz
end

-- Points where the attacking groups want a scout, as {x, z, gid}: ahead of each group along its
-- path (and a second one to the side), refreshed every tick the group is attacking.  The unit
-- controller sends scout aircraft there so the group moves on fresh information.
function M.ScoutRequests()
    local out = {}
    for _, g in ipairs(groups) do
        if g.state == "attack" and g.scoutPts then
            for _, p in ipairs(g.scoutPts) do
                if #out < CFG.CALL_SCOUT_MAX then out[#out + 1] = { p[1], p[2], g.id } end
            end
        end
    end
    return out
end

-- FIGHTER_POST: where fighters wait -- behind the front (the biggest attacking group while raiding, else the stage),
-- toward home, out of the known enemy AA.  Returns x, z (nil before the stage exists).
local postF, postX, postZ = -1, nil, nil
function M.FighterPost(frame)
    if postF == frame then return postX, postZ end
    postF = frame
    if not stageX then postX, postZ = nil, nil; return nil end
    local fx, fz = stageX, stageZ
    if mode ~= "hold" then
        local best
        for _, g in ipairs(groups) do
            if g.state == "attack" and g.cx and (not best or g.value > best.value) then best = g end
        end
        if best then fx, fz = best.cx, best.cz
        elseif CFG.FIGHTER_IDLE_FRAC and MM.PointAt then     -- no group out: wait on the enemy's side of the map, not at the stage
            fx, fz = MM.PointAt(CFG.FIGHTER_IDLE_FRAC * MM.Dist(), 0)
            fx, fz = MM.Clamp(fx, fz, CFG.MARGIN)
        end
    end
    local hx, hz = MM.Home()
    local dx, dz = hx - fx, hz - fz
    local d = math.sqrt(dx * dx + dz * dz)
    if d < 1 then postX, postZ = MM.Clamp(fx, fz, CFG.MARGIN); return postX, postZ end
    dx, dz = dx / d, dz / d
    local px, pz
    for i = 0, CFG.FIGHTER_POST_STEPS do
        local back = math.min(d, CFG.FIGHTER_POST_BACK + i * CFG.FIGHTER_POST_STEP)
        px, pz = MM.Clamp(fx + dx * back, fz + dz * back, CFG.MARGIN)
        if EI.ThreatAt(frame, px, pz, "air") <= CFG.FIGHTER_POST_AA or back >= d then break end
    end
    postX, postZ = px, pz
    return px, pz
end

-- How many scouts the labs should keep for the groups out now.
function M.ScoutDemand()
    local n = 0
    for _, g in ipairs(groups) do if g.state == "attack" then n = n + CFG.CALL_SCOUTS_PER_GROUP end end
    return math.min(n, CFG.CALL_SCOUT_MAX)
end

-- "attack" while any group attacks, "fall" while only retreating groups remain, else "stage".
function M.State()
    local fall = false
    for _, g in ipairs(groups) do
        if g.state == "attack" then return "attack" end
        fall = true
    end
    return fall and "fall" or "stage"
end

-- Centre of the biggest attacking group (the army's "front").
function M.Centroid()
    local best
    for _, g in ipairs(groups) do
        if g.state == "attack" and g.cx and (not best or g.value > best.value) then best = g end
    end
    if best then return best.cx, best.cz end
    return nil, nil
end

-- ── Enemy knowledge ───────────────────────────────────────────────────────────

-- Armed enemy value near a point: static defences within their reach, mobile units only if seen
-- recently.
-- SLOW_MEMORY (2026-11-19, death ledger: 62% of the raid groups' losses were within 3.5k of the enemy base, to its Pounder / Tzar walls, which
-- stand on posts and were forgotten 10 s after they left our sight): a slow mobile unit (speed < SLOW_MEMORY.SPEED) seen AGE frames ago
-- still counts, fading linearly from 300 frames to AGE.  Returns the weight 0..1 of a mobile record of this age.  nil = off (the 300-frame cut).
local slowSpeed = {}
local function MobileWeight(rec, age, maxAge)
    maxAge = maxAge or 300
    if age <= maxAge then return 1 end
    local SM = CFG.SLOW_MEMORY
    if not SM or maxAge > 300 or age >= SM.AGE then return 0 end
    local defID = rec.defID
    local sp = defID and slowSpeed[defID]
    if defID and sp == nil then sp = (UnitDefs[defID] and UnitDefs[defID].speed) or 0; slowSpeed[defID] = sp end
    if not sp or sp >= SM.SPEED then return 0 end
    return 1 - (age - maxAge) / (SM.AGE - maxAge)
end

-- (the armed records with their weights, listed once per frame and max age: the same sum in the same order, without walking every enemy
--  building on each call -- game vs CORE_1121 2026-11-24, 8 raid groups: JOIN_SAFE's path checks called this thousands of times a tick, 0.1x)
local avCache = { f = nil }
local function ArmedList(frame, mobileMaxAge)
    local key = mobileMaxAge or 300
    if avCache.f ~= frame then avCache = { f = frame } end
    local list = avCache[key]
    if list then return list end
    list = {}
    local recList = EI.ArmedRecords()          -- (armed / factory records only, same order: speed refactor 2026-11-25)
    for ri = 1, #recList do local rec = recList[ri]
        local c = rec.c
        if c.armed and not c.scout then
            local w = c.mobile and MobileWeight(rec, frame - rec.frame, mobileMaxAge) or (CFG.STATIC_W or 1)
            if w > 0 then list[#list + 1] = { x = rec.x, z = rec.z, ex = c.mobile and 0 or (c.range or 0), v = c.value * w, uid = rec.uid } end
        end
    end
    avCache[key] = list
    return list
end
local function ArmedValueNear(frame, x, z, r, mobileMaxAge, skipUid)
    local v = 0
    for _, e in ipairs(ArmedList(frame, mobileMaxAge)) do
        if e.uid ~= skipUid and Dist(e.x, e.z, x, z) <= r + e.ex then v = v + e.v end
    end
    return v
end

-- Known enemy factory positions, once per frame (LAB_EXIT).
local labsF, labsList = -1, {}
local function EnemyLabs(frame)
    if labsF == frame then return labsList end
    labsF, labsList = frame, {}
    local recList = EI.FactoryRecords()          -- (armed / factory records only, same order: speed refactor 2026-11-25)
    for ri = 1, #recList do local rec = recList[ri]
        if rec.c.factory then labsList[#labsList + 1] = rec end
    end
    return labsList
end

-- TIME_DEF: a slow heavy unit (Pounder, Tzar) counts HEAVY_W against light raiders
local heavyMemo = {}
local function HeavyW(defID)
    local T = CFG.TIME_DEF
    if not (T and defID) then return 1 end
    local w = heavyMemo[defID]
    if w == nil then
        local d = UnitDefs[defID]
        local sp = d and d.speed or 0
        w = (sp > 0 and sp < (T.HEAVY_SPEED or 55)) and (T.HEAVY_W or 2.5) or 1
        heavyMemo[defID] = w
    end
    return w
end
-- ArmedValueNear for steering: fresh units at an enemy factory's exit count LAB_EXIT_W of their value (there will
-- always be units coming off the labs; turning away from each one made the groups dance).  Same as ArmedValueNear
-- while LAB_EXIT_R is 0.
local svCacheF, svCache = nil, nil
local svGrid, svMaxEx = {}, 0                 -- (SteerList's bucket grid, built with the list)
local function SteerList(frame)
    if svCacheF == frame and svCache then return svCache end
    local labs = EnemyLabs(frame)
    local list = {}
    local recList = EI.ArmedRecords()          -- (armed / factory records only, same order: speed refactor 2026-11-25)
    for ri = 1, #recList do local rec = recList[ri]
        local c = rec.c
        if c.armed and not c.scout then
            local w = c.mobile and MobileWeight(rec, frame - rec.frame) or (CFG.STATIC_W or 1)
            if w > 0 then
                if c.mobile then
                    for _, l in ipairs(labs) do
                        if Dist(rec.x, rec.z, l.x, l.z) <= CFG.LAB_EXIT_R then w = CFG.LAB_EXIT_W; break end
                    end
                    w = w * HeavyW(rec.defID)                                 -- (TIME_DEF: Pounders / Tzars count heavier; 1 without it)
                end
                list[#list + 1] = { x = rec.x, z = rec.z, ex = c.mobile and 0 or (c.range or 0), v = c.value * w, uid = rec.uid }
            end
        end
    end
    svCacheF, svCache = frame, list
    -- (speed refactor 2026-11-25) a bucket grid over the list for SteerValueNear (called ~10k times a minute): the entries a query can reach,
    -- summed in list order, so the value is the same as the walk over the whole list
    local cell, maxEx = {}, 0
    for i, e in ipairs(list) do
        local k = math.floor(e.x / 1024) * 65536 + math.floor(e.z / 1024)
        local l = cell[k]
        if not l then l = {}; cell[k] = l end
        l[#l + 1] = i
        if e.ex > maxEx then maxEx = e.ex end
    end
    svGrid, svMaxEx = cell, maxEx
    return list
end
local svIdx = {}
local function SteerValueNear(frame, x, z, r, skipUid)
    if (CFG.LAB_EXIT_R or 0) <= 0 then return ArmedValueNear(frame, x, z, r, nil, skipUid) end
    local list = SteerList(frame)
    local R = r + svMaxEx
    local n = 0
    for ix = math.floor((x - R) / 1024), math.floor((x + R) / 1024) do
        for iz = math.floor((z - R) / 1024), math.floor((z + R) / 1024) do
            local l = svGrid[ix * 65536 + iz]
            if l then
                for q = 1, #l do
                    local i = l[q]
                    local e = list[i]
                    if e.uid ~= skipUid and Dist(e.x, e.z, x, z) <= r + e.ex then n = n + 1; svIdx[n] = i end
                end
            end
        end
    end
    for q = #svIdx, n + 1, -1 do svIdx[q] = nil end
    if n > 1 then table.sort(svIdx) end
    local v = 0
    for q = 1, n do v = v + list[svIdx[q]].v end
    return v
end

-- ENGAGE: armed enemy ground value within r of (x, z) and how many of 6 sectors around it hold at least minV of it.
local function LocalThreat(frame, x, z, r, minV)
    local sect = { 0, 0, 0, 0, 0, 0 }
    local total = 0
    local recList = EI.ArmedRecords()          -- (armed / factory records only, same order: speed refactor 2026-11-25)
    for ri = 1, #recList do local rec = recList[ri]
        local c = rec.c
        if c.armed and not c.scout and not c.air and c.hitsGnd ~= false then
            local reach = r + (c.mobile and 0 or (c.range or 0))
            local d = Dist(rec.x, rec.z, x, z)
            local w = c.mobile and MobileWeight(rec, frame - rec.frame) or (CFG.STATIC_W or 1)
            if w > 0 and d <= reach then
                total = total + c.value * w
                local a = math.atan2(rec.z - z, rec.x - x)          -- -pi..pi
                local i = math.floor((a + math.pi) / (2 * math.pi) * 6) + 1
                if i > 6 then i = 6 elseif i < 1 then i = 1 end
                sect[i] = sect[i] + c.value * w
            end
        end
    end
    local n = 0
    for i = 1, 6 do if sect[i] > 0 and sect[i] >= minV then n = n + 1 end end
    return total, n
end

-- Damage value of killing a target: what it cost, the build power it carries, the income it makes.
local function DamageValue(t)
    local v = (t.value or 0) + CFG.BP_WEIGHT * (t.bp or 0) + (t.eco and CFG.ECO_BONUS or 0)
    if t.factory then v = v * CFG.LAB_FACTOR end
    return v
end

-- The enemy commander as a target, but only when it is open: seen recently, and little armed enemy
-- value around it besides itself (EI.ThreatAt counts the commander too, so its own value is taken
-- off).  Returns a target record like EI.RaidTargets' entries, or nil.
local function CommanderTarget(frame, groupValue, keeping)
    if groupValue < CFG.CMDR_MIN_AV then return nil end
    local x, z, seen, uid = EI.Commander()
    if not x or frame - seen > CFG.CMDR_FRESH then return nil end
    local rec = EI.Records()[uid]
    local c = rec and rec.c
    local own = (c and c.armed and c.hitsGnd) and c.value or 0
    local guard = math.max(0, EI.ThreatAt(frame, x, z, "ground") - own)
    local frac = (keeping and CFG.CMDR_KEEP_FRAC) or CFG.CMDR_OPEN_FRAC
    if guard > frac * groupValue then return nil end
    return { uid = uid, x = x, z = z, defID = rec and rec.defID, value = c and c.value or 0,
             bp = c and c.bp or 0, commander = true, guard = guard }
end

-- PROXY_DIVERT: the proxy spot raid groups pull away from ({ x, z } or nil; set by M.Retask / ProxyGo, cleared by ReleaseProxy)
local divert = nil

-- Best target for group g.  A target near another group's target is discounted so the groups
-- spread over the base instead of piling onto the same nano.
-- TIME_DEF: enemy armed ground value that can be at (tx, tz) within eta + KILL_S seconds
-- (the armed ground defenders, listed once per frame: game L2 2026-11-24 slowed to ~0x at 9-10 min -- every target pick walked every enemy
--  record for every candidate target, 4-8 s per pick)
local defCacheF, defCache = nil, nil
local function Defenders(frame)
    if defCacheF == frame and defCache then return defCache end
    local T = CFG.TIME_DEF
    local list = {}
    local recList = EI.ArmedRecords()          -- (armed / factory records only, same order: speed refactor 2026-11-25)
    for ri = 1, #recList do local rec = recList[ri]
        local c = rec.c
        if c.armed and not c.scout and not c.air and c.hitsGnd ~= false then
            if c.mobile then
                if frame - rec.frame <= (T.MEMORY or 2700) then
                    local ud = rec.defID and UnitDefs[rec.defID]
                    list[#list + 1] = { x = rec.x, z = rec.z, mobile = true, r = c.range or 0, sp = math.max(1, (ud and ud.speed) or 40),
                                        v = c.value * HeavyW(rec.defID) }
                end
            else
                list[#list + 1] = { x = rec.x, z = rec.z, mobile = false, r = (c.range or 0) + (T.STATIC_PAD or 250), v = c.value * (CFG.STATIC_W or 1) }
            end
        end
    end
    defCacheF, defCache = frame, list
    return list
end
local function DefenceInTime(frame, tx, tz, eta)
    local T = CFG.TIME_DEF
    local d = 0
    local win = eta + (T.KILL_S or 15)
    for _, e in ipairs(Defenders(frame)) do
        local dd = Dist(e.x, e.z, tx, tz)
        if e.mobile then
            if (dd - e.r) / e.sp <= win then d = d + e.v end
        elseif dd <= e.r then
            d = d + e.v
        end
    end
    return d
end
-- JOIN_SAFE: the worst enemy armed value near the straight way (ax, az) -> (bx, bz), sampled every STEP (the last END_SKIP skipped)
local function PathThreat(frame, ax, az, bx, bz)
    local J = CFG.JOIN_SAFE
    local d = Dist(ax, az, bx, bz)
    local step, skip = J.STEP or 600, J.END_SKIP or 900
    local worst = 0
    local n = math.floor(math.max(0, d - skip) / step)
    for i = 0, n do
        local f = (d > 1) and (i * step / d) or 0
        local v = SteerValueNear(frame, ax + (bx - ax) * f, az + (bz - az) * f, J.R or 900)
        if v > worst then worst = v end
    end
    return worst
end
local function GroupSpeed(g)
    return math.max(30, g.speed or 80)
end

-- FLANK_DIVE geometry: our home -> the enemy labs' centroid (else the foe); returns hx, hz, ux, uz, D
local function FlankAxis(frame)
    local hx, hz = MM.Home()
    local labs = EnemyLabs(frame)
    local lx, lz, n = 0, 0, 0
    for _, rec in ipairs(labs) do lx, lz, n = lx + rec.x, lz + rec.z, n + 1 end
    if n > 0 then lx, lz = lx / n, lz / n else lx, lz = MM.Foe() end
    local dx, dz = lx - hx, lz - hz
    local D = math.max(1, math.sqrt(dx * dx + dz * dz))
    return hx, hz, dx / D, dz / D, D
end
local function AxisCoords(ax, x, z)               -- along (0..1), lat (signed, share of the axis length)
    local hx, hz, ux, uz, D = ax[1], ax[2], ax[3], ax[4], ax[5]
    local vx, vz = x - hx, z - hz
    return (vx * ux + vz * uz) / D, (-vx * uz + vz * ux) / D
end
-- (speed refactor 2026-11-25) FlankTarget's static part per EI version: the eco / build-power / lab targets and their score before the group's
-- own terms (value x distance from the enemy labs).  Only enemy records feed it (and the foe guess while no lab is seen), so it is computed
-- once per version, not per group per pick (P x labs distances each time); the winner is handed out as a fresh copy, as RaidTargets did.
local flankBase = { v = -1 }
local function FlankBase(frame, F)
    local labs = EnemyLabs(frame)
    local fx, fz
    if #labs == 0 then fx, fz = MM.Foe() end
    local fb = flankBase
    if fb.v == EI.Version() and fb.fx == fx and fb.fz == fz and fb.cap == F.LAB_CAP and fb.scale == F.LAB_SCALE then return fb.list end
    local list = {}
    for _, t in ipairs(EI.RaidTargets(frame)) do
        if not t.mobile and (t.eco or (t.bp or 0) > 0 or t.factory) then
            local dl = 1e5
            for _, rec in ipairs(labs) do dl = math.min(dl, Dist(t.x, t.z, rec.x, rec.z)) end
            if dl >= 1e5 then dl = fx and Dist(t.x, t.z, fx, fz) or 0 end      -- no lab seen yet: its start
            list[#list + 1] = { t = t, base = math.max(1, DamageValue(t)) * (1 + math.min(dl, F.LAB_CAP or 3000) / (F.LAB_SCALE or 1500)) }
        end
    end
    flankBase = { v = EI.Version(), fx = fx, fz = fz, cap = F.LAB_CAP, scale = F.LAB_SCALE, list = list }
    return list
end
local function CopyTarget(t)
    return { uid = t.uid, x = t.x, z = t.z, value = t.value, factory = t.factory, builder = t.builder,
             bp = t.bp, eco = t.eco, mobile = t.mobile, defID = t.defID }
end
-- best-first without a full sort: a binary heap with the old sort's order (score high first, then uid), popped while the loop needs more
local function CandBefore(a, b) if a.s ~= b.s then return a.s > b.s end return (a.t.uid or 0) < (b.t.uid or 0) end
local function HeapPop(h)
    local n = #h
    if n == 0 then return nil end
    local top = h[1]
    h[1] = h[n]; h[n] = nil; n = n - 1
    local i = 1
    while true do
        local l, r, m = 2 * i, 2 * i + 1, i
        if l <= n and CandBefore(h[l], h[m]) then m = l end
        if r <= n and CandBefore(h[r], h[m]) then m = r end
        if m == i then break end
        h[i], h[m] = h[m], h[i]
        i = m
    end
    return top
end
local function Heapify(h)
    local n = #h
    for s = math.floor(n / 2), 1, -1 do
        local i = s
        while true do
            local l, r, m = 2 * i, 2 * i + 1, i
            if l <= n and CandBefore(h[l], h[m]) then m = l end
            if r <= n and CandBefore(h[r], h[m]) then m = r end
            if m == i then break end
            h[i], h[m] = h[m], h[i]
            i = m
        end
    end
end
-- the target on the group's side farthest from the enemy's labs (they reinforce from there), weighted by value
local function FlankTarget(frame, g, groupValue)
    local F = CFG.FLANK_DIVE
    local T = CFG.TIME_DEF
    local ax = { FlankAxis(frame) }
    local best, bs, bestAny, bsAny
    local V = math.max(1, groupValue or g.coreValue or g.value or 1)
    -- the score before defence is an upper bound (every TIME_DEF factor is <= 1): best first, and stop once nothing left can win
    local cands = {}
    for _, b in ipairs(FlankBase(frame, F)) do
        local t = b.t
        local s = b.base
        if F.NEAR_SCALE and g.cx then s = s / (1 + Dist(g.cx, g.cz, t.x, t.z) / F.NEAR_SCALE) end      -- (NEAR_SCALE: the nearer, the better)
        local _, lat = AxisCoords(ax, t.x, t.z)
        cands[#cands + 1] = { t = t, s = s, side = (not g.side or (lat >= 0) == (g.side > 0)) }
    end
    Heapify(cands)
    local nEval, maxEval = 0, (T and T.MAX_EVAL) or 80
    while true do
        local cd = HeapPop(cands)
        if not cd then break end
        local t, s = cd.t, cd.s
        if bsAny and s <= bsAny and bs and s <= bs then break end
        if nEval >= maxEval and bsAny then break end                     -- (the MAX_EVAL most valuable are enough)
        if not (bsAny and s <= bsAny and (not cd.side or (bs and s <= bs))) then
            nEval = nEval + 1
            if T and g.cx then
                local eta = math.min(Dist(g.cx, g.cz, t.x, t.z) * 1.3, T.REACT_DIST or 1e9) / GroupSpeed(g)   -- (x1.3: the flank detour)
                local def = DefenceInTime(frame, t.x, t.z, eta)
                s = s / (1 + def / V)
                if V < (T.RATIO or 1.3) * def then s = s * (T.LOW or 0.05) end
                for _, o in ipairs(groups) do
                    if o ~= g and o.target and Dist(t.x, t.z, o.target.x, o.target.z) < (T.OTHER_R or 1500) then s = s * (T.NEAR_OTHER or 0.3); break end
                end
                for _, a in ipairs(g.avoidPts or {}) do
                    if frame < a.untilF and Dist(t.x, t.z, a.x, a.z) < (T.AVOID_R or 1200) then s = s * (T.AVOID_W or 0.1); break end
                end
            end
            if cd.side then
                if not bs or s > bs then best, bs = t, s end
            end
            if not bsAny or s > bsAny then bestAny, bsAny = t, s end
        end
    end
    local pick = best or bestAny
    return pick and CopyTarget(pick), bs or bsAny
end

local function PickTarget(frame, g, groupValue)
    if CFG.FLANK_DIVE and not g.slow and not focus then return FlankTarget(frame, g, groupValue) end
    local best, bestScore
    local scale = g.escortScale or (g.slow and CFG.SLOW_DIST_SCALE or CFG.DIST_SCALE)     -- ESCORT: the nearest worthwhile target
    local defMax = CFG.TARGET_DEF_MAX * (g.slow and CFG.SLOW_DEF_MAX or 1)
    -- SLOW_MEMORY: slow armed units out of sight (walls on posts) still guard their targets (EI.ThreatAt counts fresh sightings only)
    local mem = nil
    if CFG.SLOW_MEMORY then
        mem = {}
        local recList = EI.ArmedRecords()          -- (armed / factory records only, same order: speed refactor 2026-11-25)
        for ri = 1, #recList do local rec = recList[ri]
            local c = rec.c
            if c.mobile and c.armed and not c.scout and not c.air and c.hitsGnd ~= false and frame - rec.frame > 300 then
                local w = MobileWeight(rec, frame - rec.frame)
                if w > 0 then mem[#mem + 1] = { x = rec.x, z = rec.z, v = c.value * w, r = (c.range or 0) + 300 } end
            end
        end
    end
    for _, t in ipairs(EI.RaidTargets(frame)) do
      if not focus or Dist(t.x, t.z, focus.x, focus.z) <= (focus.r or 1200) then      -- goal focus: only targets in its area
        local score = DamageValue(t) / (1 + Dist(g.cx, g.cz, t.x, t.z) / scale)
        if t.mobile then score = score * CFG.MOBILE_FACTOR end
        if g.avoid and g.avoid[t.uid] and frame < g.avoid[t.uid] then score = score * 0.02 end      -- SURVIVE: a target the group just evaded from
        if divert and not g.slow then                                  -- PROXY_DIVERT: raid the far side from the proxy spot
            score = score * math.max(0.2, math.min(2.0, Dist(t.x, t.z, divert.x, divert.z) / CFG.PROXY_DIVERT_R))
        end
        local def = EI.ThreatAt(frame, t.x, t.z, "ground")
        if mem and def <= defMax * groupValue and (not bestScore or score > bestScore) then
            for _, m in ipairs(mem) do
                if (m.x - t.x) ^ 2 + (m.z - t.z) ^ 2 <= m.r * m.r then def = def + m.v end
            end
        end
        if def > defMax * groupValue then
            score = score * CFG.DEF_PENALTY
        end
        for _, o in ipairs(groups) do
            if o ~= g and o.state == "attack" and o.target
               and Dist(t.x, t.z, o.target.x, o.target.z) < CFG.DIFF_R then
                score = score * CFG.DIFF_PENALTY
                break
            end
        end
        if CFG.SIDE_R and not g.slow then                  -- the raids go for the sides, away from the main push
            for _, o in ipairs(groups) do
                if o.slow and o.target and Dist(t.x, t.z, o.target.x, o.target.z) < CFG.SIDE_R then
                    score = score * CFG.SIDE_PENALTY
                    break
                end
            end
        end
        if not bestScore or score > bestScore then best, bestScore = t, score end
      end
    end
    return best, bestScore
end

-- ── Orders ────────────────────────────────────────────────────────────────────

-- A unit a behaviour holds (o.isHeld: kite's step back) is left alone, except by `force` (commit / escape orders).
local claimSpec, claimSpecF = {}, 0
local CLAIM_SKIP_F, CLAIM_SKIP_EPS = 45, 100
local function Claim(frame, uid, cmd, x, z, targetID, force)
    if not force and isHeld(uid, frame) then return end
    if cmd == CMD_FIGHT and CFG.NO_FIGHT then                     -- NO_FIGHT: a fast attack group's units only go in or pull back
        local g = byId[unitGroup[uid]]
        if g and not g.slow and g.state == "attack" then cmd = CMD_MOVE end
    end
    if cmd == CMD_ATTACK and CFG.NO_ATTACK then                   -- NO_ATTACK: SET_TARGET it and keep moving past it
        local g = byId[unitGroup[uid]]
        if g and not g.slow and g.state == "attack" then
            if targetID and noAtkSet[uid] ~= targetID then
                Spring.GiveOrderToUnit(uid, CMD_SET_TARGET, { targetID }, {})
                noAtkSet[uid] = targetID
            end
            local ux, _, uz = Spring.GetUnitPosition(uid)
            if ux and x then
                local dx, dz = x - ux, z - uz
                local d = math.sqrt(dx * dx + dz * dz)
                if d > 1 then x, z = MM.Clamp(x + dx / d * CFG.NO_ATTACK_BEYOND, z + dz / d * CFG.NO_ATTACK_BEYOND, CFG.MARGIN) end
            end
            cmd, targetID = CMD_MOVE, nil
        end
    end
    -- (one spec table per unit, refilled: a fresh table per claim was most of click_army's garbage -- 2026-11-25 speed pass.  A spec the broker
    -- still holds for the unit's frame is never refilled: a new table then.)
    -- (2026-11-25 speed pass, user: "you can change some behaviour ... making it faster is more important"): a claim that repeats this unit's last
    -- one -- same command and target, under CLAIM_SKIP_EPS off, under CLAIM_SKIP_F old -- is not passed on while the unit is still ours (BLOB): the
    -- broker would only redo its bookkeeping (~20% of click_army's time in eco_sim).  Its heartbeat / stuck check then come at most one tick later.
    local spec = claimSpec[uid]
    if spec and spec.cmd == cmd and spec.targetID == targetID and spec.lastF and frame - spec.lastF < CLAIM_SKIP_F and x and spec.x
       and (x - spec.x) * (x - spec.x) + (z - spec.z) * (z - spec.z) < CLAIM_SKIP_EPS * CLAIM_SKIP_EPS and ARMY.RoleOf(uid) == "BLOB" then
        return
    end
    if not spec or (ARMY.IsPending and ARMY.IsPending(uid)) then spec = {}; claimSpec[uid] = spec end
    spec.lastF = frame
    spec.role, spec.cmd, spec.x, spec.z, spec.targetID = "BLOB", cmd, x, z, targetID
    ARMY.Claim(ARMY.PRIO.LINE, uid, spec, frame)
    if frame - claimSpecF >= 1800 then                     -- dead units' tables go
        claimSpecF = frame
        for id in pairs(claimSpec) do if not Spring.GetUnitDefID(id) then claimSpec[id] = nil end end
    end
end

local GOLDEN = 2.399963
local function RingPos(i, cx, cz)
    local a, r = i * GOLDEN, CFG.STAGE_SPACING * math.sqrt(i)
    local x, z = cx + math.cos(a) * r, cz + math.sin(a) * r
    return MM.Clamp(x, z, CFG.MARGIN)
end

local function SendToStage(frame, list, base)
    table.sort(list, function(a, b) return a.uid < b.uid end)
    for i, u in ipairs(list) do
        local x, z = RingPos((base or 0) + i - 1, stageX, stageZ)
        Claim(frame, u.uid, CMD_MOVE, x, z)
    end
end

-- GROUP_SCOUT: one scout per fast attack group, kept ahead of it
local gsDefs, gsOwner = nil, {}     -- scout defIDs; scout uid -> group id
local function GroupScouts(frame)
    local GS = CFG.GROUP_SCOUT
    if not GS then return end
    if not gsDefs then
        gsDefs = {}
        for _, n in ipairs(GS.UNITS or { "corfav", "armfav" }) do local d = UnitDefNames[n]; if d then gsDefs[#gsDefs + 1] = d.id end end
    end
    if #gsDefs == 0 then return end
    local HT = HUMAN_TAKEOVER
    for uid, gid in pairs(gsOwner) do                       -- a scout whose group ended (or that died) goes back
        local g = byId[gid]
        if not (g and g.scoutUid == uid and g.state == "attack") or not Alive(uid) then
            gsOwner[uid] = nil
            if Alive(uid) then ARMY.Release(uid) end
        end
    end
    local pool
    for _, g in ipairs(groups) do
        if g.state == "attack" and not g.slow and g.cx then
            if g.scoutUid and not Alive(g.scoutUid) then g.scoutUid = nil end
            if not g.scoutUid then
                pool = pool or (Spring.GetTeamUnitsByDefs(Spring.GetMyTeamID(), gsDefs) or {})
                local best, bd
                for _, uid in ipairs(pool) do
                    if not gsOwner[uid] and not Spring.GetUnitIsBeingBuilt(uid) and not (HT and HT.owned[uid]) then
                        local x, _, z = Spring.GetUnitPosition(uid)
                        if x then
                            local d = Dist(x, z, g.cx, g.cz)
                            if d <= (GS.TAKE_R or 6000) and (not bd or d < bd) then best, bd = uid, d end
                        end
                    end
                end
                if best then
                    g.scoutUid, gsOwner[best] = best, g.id
                    Log(frame, "group #%d takes scout %d (%dm away) to see ahead of it", g.id, best, bd)
                end
            end
            if g.scoutUid then
                -- the way the core is moving (else toward its target / the foe)
                local ux, uz
                if g.gsPx and Dist(g.gsPx, g.gsPz, g.cx, g.cz) > 60 then ux, uz = g.cx - g.gsPx, g.cz - g.gsPz end
                if not ux then
                    local tx, tz = MM.Foe()
                    if g.target then tx, tz = g.target.x, g.target.z end
                    ux, uz = tx - g.cx, tz - g.cz
                end
                if frame - (g.gsPF or -99999) >= 60 then g.gsPx, g.gsPz, g.gsPF = g.cx, g.cz, frame end
                local d = math.sqrt(ux * ux + uz * uz)
                if d > 1 then ux, uz = ux / d, uz / d else ux, uz = 0, 0 end
                local px, pz = MM.Clamp(g.cx + ux * (GS.AHEAD or 350), g.cz + uz * (GS.AHEAD or 350), CFG.MARGIN)
                ARMY.Claim(ARMY.PRIO.RAID, g.scoutUid, { role = "GROUP_SCOUT", cmd = CMD_MOVE, x = px, z = pz }, frame)
            end
        end
    end
end

-- ── Members ───────────────────────────────────────────────────────────────────

-- Units this module commands: armed combat units nobody else has claimed.
local function Members()
    local ground, air = {}, {}
    local HT = HUMAN_TAKEOVER                                            -- (the person's units are not ours to group; nil = no takeover)
    local htOwned = HT and HT.owned or {}
    for uid, defID in pairs(combat) do
        if Alive(uid) and not htOwned[uid] and not guards[uid] and not muster[uid] and not scouts[uid] and (not onlySet or onlySet[uid])
           and not responding[uid] and (CFG.DIRECT or not squad[uid]) then
            local role = ARMY.RoleOf(uid)
            -- DIRECT: a hurt squad (role RETREAT, squad[uid]) stays in the list so the squad_retreat behaviour can release it
            if role == nil or role == "BLOB" or role == "LINE" or (CFG.DIRECT and role == "RETREAT" and squad[uid]) then
                local x, _, z = Spring.GetUnitPosition(uid)
                if x then
                    local hp, mhp = Spring.GetUnitHealth(uid)
                    local u = { uid = uid, defID = defID, x = x, z = z,
                                hp = (hp and mhp and mhp > 0) and hp / mhp or 1, v = Value(defID) }
                    if UQ.is_air(defID) then air[#air + 1] = u
                    else
                        u.slow = IsSlow(defID)
                        ground[#ground + 1] = u
                    end
                end
            end
        end
    end
    return ground, air
end

local function Centroid(list)
    local sx, sz, sv = 0, 0, 0
    for _, u in ipairs(list) do sx, sz, sv = sx + u.x * u.v, sz + u.z * u.v, sv + u.v end
    if sv <= 0 then return nil end
    return sx / sv, sz / sv, sv
end

local function SumValue(list)
    local v = 0
    for _, u in ipairs(list) do v = v + u.v end
    return v
end

local function NearValue(list, x, z, r)
    local v = 0
    for _, u in ipairs(list) do
        if Dist(u.x, u.z, x, z) <= r then v = v + u.v end
    end
    return v
end

-- ── Hurt squads ───────────────────────────────────────────────────────────────

local function UpdateSquads(frame, ground)
    -- release finished retreats
    for uid, since in pairs(squad) do
        if not Alive(uid) then squad[uid] = nil
        else
            local hp, mhp = Spring.GetUnitHealth(uid)
            local ux, _, uz = Spring.GetUnitPosition(uid)
            local calm = ux and ArmedValueNear(frame, ux, uz, CFG.ENEMY_NEAR_R) <= 0
            if (hp and mhp and mhp > 0 and hp / mhp >= CFG.SQUAD_RELEASE)
               or (calm and frame - since > 450) then
                if ARMY.RoleOf(uid) == "RETREAT" then ARMY.Release(uid) end
                squad[uid] = nil
            else
                local hx, hz = MM.PointAt(0.10 * MM.Dist(), 0)
                if CFG.RETREAT_AWAY and ux then hx, hz = CFG.RETREAT_AWAY(ux, uz, hx, hz) end   -- (unit_runtime's NET.AwayPoint)
                ARMY.Claim(ARMY.PRIO.RETREAT, uid, { role = "RETREAT", cmd = CMD_MOVE, x = hx, z = hz }, frame)
            end
        end
    end
    -- find new ones among units that are in no group
    local free, taken = {}, {}
    for _, u in ipairs(ground) do if not unitGroup[u.uid] then free[#free + 1] = u end end
    for _, a in ipairs(free) do
        if not taken[a.uid] then
            local group, sumHp, val = {}, 0, 0
            for _, b in ipairs(free) do
                if not taken[b.uid] and Dist(a.x, a.z, b.x, b.z) <= CFG.SQUAD_R then
                    group[#group + 1] = b; sumHp = sumHp + b.hp; val = val + b.v
                end
            end
            for _, b in ipairs(group) do taken[b.uid] = true end
            if #group <= CFG.SQUAD_MAX and sumHp / #group < CFG.SQUAD_HP
               and ArmedValueNear(frame, a.x, a.z, CFG.ENEMY_NEAR_R) > val
               and not (CFG.HURT_STAY_DEEP and MM.BaseDist(a.x, a.z) > CFG.HURT_STAY_DEEP * MM.Dist()) then
                for _, b in ipairs(group) do squad[b.uid] = frame end
                Log(frame, "squad retreat n=%d hp=%.2f", #group, sumHp / #group)
            end
        end
    end
end

-- ── Attack groups ─────────────────────────────────────────────────────────────

-- Fast groups are the MAX_GROUPS; the slow group is the one more, so at most MAX_GROUPS + 1 are out.
local function FastCount()
    local n = 0
    for _, g in ipairs(groups) do if not g.slow and g.state ~= "proxy" and not g.dive then n = n + 1 end end
    return n
end

local function SlowGroup()
    for _, g in ipairs(groups) do if g.slow and g.state == "attack" then return g end end
    return nil
end

local function HasSlowGroup()
    for _, g in ipairs(groups) do if g.slow then return true end end
    return false
end

local function FreeLane()
    local used = {}
    for _, g in ipairs(groups) do if not g.slow then used[g.lane] = true end end
    for l = 1, CFG.MAX_GROUPS do if not used[l] then return l end end
    return 1
end

local function Launch(frame, staged, slow)
    local side = nil
    if CFG.FLANK_DIVE and not slow then                  -- FLANK_DIVE: the side with fewer groups on it
        local l, r = 0, 0
        for _, o in ipairs(groups) do if o.side == -1 then l = l + 1 elseif o.side == 1 then r = r + 1 end end
        side = (l <= r) and -1 or 1
    end
    local g = { id = nextId, lane = slow and 2 or FreeLane(), state = "attack", peakN = #staged, side = side,
                startN = #staged, startF = frame, target = nil, arrivedF = nil, value = SumValue(staged),
                slow = slow or nil }
    nextId = nextId + 1
    for _, u in ipairs(staged) do unitGroup[u.uid] = g.id end
    groups[#groups + 1] = g
    byId[g.id] = g
    totals.launches = totals.launches + 1
    if slow then
        local heavy, escort, nh = 0, 0, 0
        for _, u in ipairs(staged) do
            if u.slow then heavy = heavy + u.v; nh = nh + 1 else escort = escort + u.v end
        end
        Log(frame, "SLOW group #%d launch: %d slow units av=%d + %d fast escorts av=%d (%.0f%% of the slow value) | %d groups out",
            g.id, nh, heavy, #staged - nh, escort, heavy > 0 and 100 * escort / heavy or 0, #groups)
    else
        Log(frame, "group #%d launch: %d units av=%d | stage av=%d vs reinforcing av=%d (%s) | %d groups out",
            g.id, #staged, g.value, stageAV, reinforceAV,
            reinforceAV > 0 and string.format("%.1fx", stageAV / reinforceAV) or "none walking", #groups)
    end
    return g
end

local function RemoveGroup(g)
    for uid, id in pairs(unitGroup) do if id == g.id then unitGroup[uid] = nil end end
    byId[g.id] = nil
    for i, o in ipairs(groups) do if o == g then table.remove(groups, i); break end end
end

local function EndGroup(frame, g, reason, n)
    Log(frame, "group #%d end (%s): %d of peak %d left after %ds | totals kills=%d bp=%d value=%d lost=%d units/%d",
        g.id, reason, n, g.peakN, math.floor((frame - g.startF) / 30),
        totals.kills, totals.killBP, totals.killValue, totals.lostUnits, totals.lostValue)
    g.state, g.fallFrame, g.target = "fall", frame, nil
    groupEnds[#groupEnds + 1] = { f = frame, killed = g.killV or 0, lost = g.lostV or 0, reason = reason }
    if #groupEnds > 50 then table.remove(groupEnds, 1) end
    -- NO_FALL: no walk back to the stage -- the survivors are free units where they stand (the max-wait / next launch takes them from there)
    if CFG.NO_FALL then RemoveGroup(g) end
end

-- FLANK: the biggest cluster of enemy ground army seen in the last FLANK_MAX_AGE frames (value within
-- FLANK_CLUSTER_R of its densest unit), as x, z, value.  Computed once per frame for all groups.
local clusterF, clusterX, clusterZ, clusterV = -1, nil, nil, 0
local function EnemyArmyCluster(frame)
    if clusterF == frame then return clusterX, clusterZ, clusterV end
    clusterF, clusterX, clusterZ, clusterV = frame, nil, nil, 0
    local pts = {}
    local recList = EI.ArmedRecords()          -- (armed / factory records only, same order: speed refactor 2026-11-25)
    for ri = 1, #recList do local rec = recList[ri]
        local c = rec.c
        if c.armed and c.mobile and not c.scout and not c.commander and not c.air
           and frame - rec.frame <= CFG.FLANK_MAX_AGE then
            pts[#pts + 1] = rec
        end
    end
    local R2 = CFG.FLANK_CLUSTER_R * CFG.FLANK_CLUSTER_R
    -- (speed refactor 2026-11-25) neighbours from a FLANK_CLUSTER_R bucket grid, summed in index order (the same sums as every pair)
    local R = CFG.FLANK_CLUSTER_R
    local cell = {}
    for i, b in ipairs(pts) do
        local k = math.floor(b.x / R) * 65536 + math.floor(b.z / R)
        local l = cell[k]
        if not l then l = {}; cell[k] = l end
        l[#l + 1] = i
    end
    local near = {}
    local best, bestV
    for _, a in ipairs(pts) do
        local n = 0
        local gx, gz = math.floor(a.x / R), math.floor(a.z / R)
        for ix = gx - 1, gx + 1 do
            for iz = gz - 1, gz + 1 do
                local l = cell[ix * 65536 + iz]
                if l then
                    for q = 1, #l do
                        local b = pts[l[q]]
                        local dx, dz = a.x - b.x, a.z - b.z
                        if dx * dx + dz * dz <= R2 then n = n + 1; near[n] = l[q] end
                    end
                end
            end
        end
        for q = #near, n + 1, -1 do near[q] = nil end
        table.sort(near)
        local v = 0
        for q = 1, n do v = v + pts[near[q]].c.value end
        if not bestV or v > bestV then best, bestV = a, v end
    end
    if not best then return nil, nil, 0 end
    local sx, sz, sv = 0, 0, 0
    for _, b in ipairs(pts) do
        local dx, dz = best.x - b.x, best.z - b.z
        if dx * dx + dz * dz <= R2 then sx, sz, sv = sx + b.x * b.c.value, sz + b.z * b.c.value, sv + b.c.value end
    end
    clusterX, clusterZ, clusterV = sx / sv, sz / sv, sv
    return clusterX, clusterZ, clusterV
end

-- FLANK: a waypoint beside the enemy army when the straight path to (tx,tz) runs into it, else nil.  The side is
-- the far side from where the cluster sits relative to the path, and is kept for the group (g.flankSide).
local function FlankPoint(frame, g, cx, cz, tx, tz, groupValue)
    local ax, az, av = EnemyArmyCluster(frame)
    if not ax or av < CFG.FLANK_MIN_FRAC * groupValue then g.flankSide = nil; return nil end
    if Dist(ax, az, tx, tz) < CFG.FLANK_CLEAR then return nil end     -- it guards the target itself: no way round
    local dx, dz = tx - cx, tz - cz
    local L = math.sqrt(dx * dx + dz * dz)
    if L < 1 then return nil end
    local ux, uz = dx / L, dz / L
    local px, pz = ax - cx, az - cz
    local along = px * ux + pz * uz
    if along <= 0 or along >= L then g.flankSide = nil; return nil end  -- behind us, or beyond the target
    local lat = -px * uz + pz * ux                                     -- its offset across our path
    if math.abs(lat) >= CFG.FLANK_CLEAR then return nil end            -- the path already clears it
    local side = g.flankSide or ((lat >= 0) and -1 or 1)
    local wx, wz = ax - uz * side * CFG.FLANK_OFFSET, az + ux * side * CFG.FLANK_OFFSET
    local cwx, cwz = MM.Clamp(wx, wz, CFG.MARGIN)
    if not g.flankSide and Dist(cwx, cwz, wx, wz) > CFG.FLANK_OFFSET * 0.5 then
        side = -side                                                   -- that side is off the map: the other one
        wx, wz = ax - uz * side * CFG.FLANK_OFFSET, az + ux * side * CFG.FLANK_OFFSET
        cwx, cwz = MM.Clamp(wx, wz, CFG.MARGIN)
    end
    g.flankSide = side
    return cwx, cwz, av
end

-- Next leg: toward (tx,tz), turned up to ~70 degrees if that avoids enemy armed value.
-- The unit being attacked (skipUid) is not something to steer round: an armed target such as the
-- enemy commander would otherwise push every leg sideways and the group would circle it.
M._leg = { ang = { 0, 0.6, -0.6, 1.2, -1.2 }, cos = {}, sin = {} }   -- (the headings LegPoint tries, with cos / sin computed once; on M: the file is at Lua's 200-locals limit)
for i, a in ipairs(M._leg.ang) do M._leg.cos[i], M._leg.sin[i] = math.cos(a), math.sin(a) end
local function LegPoint(frame, cx, cz, tx, tz, groupValue, skipUid, units)
    local dx, dz = tx - cx, tz - cz
    local d = math.sqrt(dx * dx + dz * dz)
    if d < 1 then return tx, tz end
    local step = math.min(CFG.LEG, d)
    dx, dz = dx / d, dz / d
    if CFG.LEG_LEAD and units then                 -- LEG_LEAD: past the front-most unit, not just LEG from the centroid
        local front = 0
        for _, u in ipairs(units) do
            local a = (u.x - cx) * dx + (u.z - cz) * dz
            if a > front then front = a end
        end
        step = math.min(d, math.max(step, front + CFG.LEG_LEAD))
    end
    local bx, bz, bestCost
    local LG = M._leg
    for i = 1, #LG.ang do
        local ang, c, s = LG.ang[i], LG.cos[i], LG.sin[i]
        local rx, rz = dx * c - dz * s, dx * s + dz * c
        local px, pz = MM.Clamp(cx + rx * step, cz + rz * step, CFG.MARGIN)
        local cost = SteerValueNear(frame, px, pz, CFG.ENEMY_NEAR_R, skipUid)
                     + math.abs(ang) * CFG.FLANK_PENALTY * groupValue
        if not bestCost or cost < bestCost then bx, bz, bestCost = px, pz, cost end
    end
    return bx, bz
end

-- HOLE_FIND: a point on a ring of HOLE_R round the target to strike in from -- the one with the least known armed value
-- (and away from the enemy army cluster), paying for the detour.  Kept in g.approach until reached (then the group strikes
-- in) or until it gets defended.  Returns x, z or nil (go straight).  Unseen ring points go to g.holeScout.
local function ApproachPoint(frame, g, cx, cz, tx, tz, groupValue)
    local d = Dist(cx, cz, tx, tz)
    local key = g.target and g.target.uid or nil
    local a = g.approach
    if a and (a.key ~= key or Dist(a.tx, a.tz, tx, tz) > CFG.HOLE_R * 0.5) then a = nil; g.approach = nil end
    if d < CFG.HOLE_MIN_D or (not a and d > CFG.HOLE_MAX_D) then g.holeScout = nil; return nil end
    if a then
        if a.done then g.holeScout = nil; return nil end
        if Dist(cx, cz, a.x, a.z) <= CFG.HOLE_ARRIVE then a.done = true; g.holeScout = nil; return nil end
        if ArmedValueNear(frame, a.x, a.z, CFG.ENEMY_NEAR_R) <= CFG.HOLE_REPICK_FRAC * groupValue then
            return a.x, a.z
        end
    end
    local ax, az, av = EnemyArmyCluster(frame)
    local los = Spring.IsPosInLos
    local ally = Spring.GetMyAllyTeamID and Spring.GetMyAllyTeamID()
    local best, bestCost
    local unseen = {}
    for i = 0, CFG.HOLE_N - 1 do
        local ang = 2 * math.pi * i / CFG.HOLE_N
        local rx, rz = tx + math.cos(ang) * CFG.HOLE_R, tz + math.sin(ang) * CFG.HOLE_R
        local px, pz = MM.Clamp(rx, rz, CFG.MARGIN)
        if Dist(px, pz, rx, rz) <= CFG.HOLE_R * 0.5 then           -- mostly on the map
            local cost = ArmedValueNear(frame, px, pz, CFG.ENEMY_NEAR_R)
            if ax and av > 0 then
                local dc = Dist(px, pz, ax, az)
                if dc < CFG.FLANK_CLEAR then cost = cost + av * (1 - dc / CFG.FLANK_CLEAR) end
            end
            local detour = Dist(cx, cz, px, pz) + Dist(px, pz, tx, tz) - d
            cost = cost + math.max(0, detour) / 1000 * CFG.FLANK_PENALTY * groupValue
            if not bestCost or cost < bestCost then best, bestCost = { x = px, z = pz }, cost end
            if los and ally and not los(px, 0, pz, ally) then unseen[#unseen + 1] = { px, pz, cost } end
        end
    end
    table.sort(unseen, function(p, q) return p[3] < q[3] end)
    g.holeScout = {}
    for i = 1, math.min(CFG.HOLE_SCOUTS, #unseen) do g.holeScout[i] = { unseen[i][1], unseen[i][2] } end
    if not best then return nil end
    g.approach = { x = best.x, z = best.z, key = key, tx = tx, tz = tz }
    if frame - (g.holeLogF or -99999) >= 450 then
        g.holeLogF = frame
        Log(frame, "group #%d approach via (%d,%d): threat there %d (core %d), %d unseen ring points",
            g.id, best.x, best.z, bestCost, groupValue, #unseen)
    end
    return best.x, best.z
end

local supportCache = {}
local function IsSupport(defID)
    local v = supportCache[defID]
    if v == nil then
        local d = UnitDefs[defID]
        v = (d ~= nil and CFG.SLOW_SUPPORT[d.name] == true)
            or (IsSlow(defID) and (UQ.max_weapon_range(defID) or 0) >= CFG.SLOW_SUPPORT_RANGE)
        supportCache[defID] = v
    end
    return v
end

-- Enemy armed MOBILE units seen recently within r of the support units: the nearest one's position.
local function NearestThreat(frame, support, r)
    local best, bestD
    local recList = EI.ArmedRecords()          -- (armed / factory records only, same order: speed refactor 2026-11-25)
    for ri = 1, #recList do local rec = recList[ri]
        local c = rec.c
        if c.armed and c.mobile and not c.scout and frame - rec.frame <= 300 then
            for _, s in ipairs(support) do
                local d = Dist(rec.x, rec.z, s.x, s.z)
                if d <= r and (not bestD or d < bestD) then best, bestD = rec, d end
            end
        end
    end
    return best
end

-- The shortest weapon range among the support units: every one of them must be able to fire.
local rangeCache = {}
local function SupportRange(support)
    local r
    for _, u in ipairs(support) do
        local x = rangeCache[u.defID]
        if x == nil then x = UQ.max_weapon_range(u.defID) or 0; rangeCache[u.defID] = x end
        if x > 0 and (not r or x < r) then r = x end
    end
    return r or CFG.SLOW_SUPPORT_RANGE
end

-- The nearest enemy armed unit (a mobile one seen lately, or a standing defence) within r of a point.
local function NearestEnemy(frame, x, z, r)
    local best, bestD
    local recList = EI.ArmedRecords()          -- (armed / factory records only, same order: speed refactor 2026-11-25)
    for ri = 1, #recList do local rec = recList[ri]
        local c = rec.c
        if c.armed and not c.scout and (not c.mobile or frame - rec.frame <= 300) then
            local d = Dist(rec.x, rec.z, x, z)
            if d <= r and (not bestD or d < bestD) then best, bestD = rec, d end
        end
    end
    return best, bestD
end

-- The enemy's eco / main base: the densest cluster of standing enemy structures we know of (weighted by
-- how much it hurts to lose them), as its centre.  Before any structure is known, the enemy's start.
local function MainBase(frame)
    local pts = {}
    for _, t in ipairs(EI.RaidTargets(frame)) do
        if not t.mobile then pts[#pts + 1] = { t.x, t.z, math.max(1, DamageValue(t)) } end
    end
    local bestI, bestDens = nil, 0
    for i, p in ipairs(pts) do
        local dens = 0
        for _, q in ipairs(pts) do
            if Dist(p[1], p[2], q[1], q[2]) <= CFG.SLOW_BASE_R then dens = dens + q[3] end
        end
        if dens > bestDens then bestI, bestDens = i, dens end
    end
    if not bestI then
        local fx, fz = MM.Foe()
        return fx, fz, "foe"
    end
    local sx, sz, sv = 0, 0, 0
    for _, q in ipairs(pts) do
        if Dist(pts[bestI][1], pts[bestI][2], q[1], q[2]) <= CFG.SLOW_BASE_R then
            sx, sz, sv = sx + q[1] * q[3], sz + q[2] * q[3], sv + q[3]
        end
    end
    return sx / sv, sz / sv, "base"
end

-- Positions for a LINE of units.  `perSpot` units stand deep in each spot, and the line gets one more spot
-- across for every `perSpot` units, so it only widens once every spot is full (4 Lashers deep, then a
-- second spot, ...).  The line faces (ux,uz) and is centred on (cx,cz); the front rank of each spot is on
-- the line, the rest stand behind it.  Units are sorted by where they already stand across the line, so
-- neighbours stay neighbours and the group does not reshuffle every pass.  `width` (optional) makes the
-- line at least that wide (the screen spans the support's width).  Returns {[uid] = {x, z}}.
local function FormationSlots(units, perSpot, ux, uz, cx, cz, width)
    local out = {}
    local n = #units
    if n == 0 then return out end
    local px, pz = -uz, ux
    local spots = math.ceil(n / perSpot)
    width = math.max(width or 0, (spots - 1) * CFG.SLOW_SPOT_SPACING)
    -- (c is the CENTRE of the formation, not its front rank: shift the front forward by half the depth so the
    -- units' average stays on c.  Otherwise a group told to hold slides back half a depth every pass.)
    local frontShift = (math.min(perSpot, n) - 1) * 0.5 * CFG.SLOW_DEPTH_SPACING
    cx, cz = cx + ux * frontShift, cz + uz * frontShift
    for _, u in ipairs(units) do
        u.lat = (u.x - cx) * px + (u.z - cz) * pz
        u.fwd = (u.x - cx) * ux + (u.z - cz) * uz
    end
    table.sort(units, function(a, b)
        if a.lat ~= b.lat then return a.lat < b.lat end
        return a.uid < b.uid
    end)
    for s = 0, spots - 1 do
        local chunk = {}
        for i = s * perSpot + 1, math.min(n, (s + 1) * perSpot) do chunk[#chunk + 1] = units[i] end
        table.sort(chunk, function(a, b)
            if a.fwd ~= b.fwd then return a.fwd > b.fwd end
            return a.uid < b.uid
        end)
        local lat = (spots == 1) and 0 or ((s / (spots - 1)) - 0.5) * width
        for k, u in ipairs(chunk) do
            local back = (k - 1) * CFG.SLOW_DEPTH_SPACING
            local x, z = MM.Clamp(cx + px * lat - ux * back, cz + pz * lat - uz * back, CFG.MARGIN)
            out[u.uid] = { x, z }
        end
    end
    return out
end

local function Away(fromX, fromZ, x, z, fallbackX, fallbackZ)
    local ax, az = x - fromX, z - fromZ
    local al = math.sqrt(ax * ax + az * az)
    if al > 1 then return ax / al, az / al end
    return fallbackX, fallbackZ
end

-- The slow group: a line of Pounders (screen) in front of a line of Lashers/Sheldons (support), marching on
-- the enemy's main base.  The support is only worth anything while it FIRES, so its default is a FIGHT
-- order toward the base, and it gives ground only when it is at risk of dying (outvalued with the enemy
-- on top of it, or low on health with the enemy near) -- in short steps that keep the enemy in range.
local function UpdateSlow(frame, g, list)
    local screen, support = {}, {}
    for _, u in ipairs(list) do
        if IsSupport(u.defID) then support[#support + 1] = u else screen[#screen + 1] = u end
    end
    local lead = (#screen > 0) and screen or support
    local cx, cz = Centroid(lead)
    g.cx, g.cz, g.value, g.n = cx, cz, SumValue(list), #list
    g.heavy, g.escort = 0, 0
    for _, u in ipairs(list) do
        if u.slow then g.heavy = g.heavy + u.v else g.escort = g.escort + u.v end
    end

    local near = ArmedValueNear(frame, cx, cz, CFG.SLOW_ENGAGE_R)
    local ratio = near / math.max(1, g.value)

    -- where to: always the enemy's eco / main base, never a unit
    if not g.objX or frame - (g.objF or -99999) >= CFG.SLOW_OBJ_EVERY then
        g.objX, g.objZ, g.objKind = MainBase(frame)
        g.objF = frame
    end
    local ox, oz, objective = g.objX, g.objZ, g.objKind
    local dx, dz = ox - cx, oz - cz
    local d = math.sqrt(dx * dx + dz * dz)
    local ux, uz = 1, 0
    if d > 1 then ux, uz = dx / d, dz / d end

    -- scouts look ahead of the group, along its way and to one side
    do
        local k = math.min(CFG.SCOUT_AHEAD, d + 400)
        local ax, az = cx + ux * k, cz + uz * k
        local side = (g.id % 2 == 0) and 1 or -1
        local p1x, p1z = MM.Clamp(ax, az, CFG.MARGIN)
        local p2x, p2z = MM.Clamp(ax - uz * CFG.SCOUT_SIDE * side, az + ux * CFG.SCOUT_SIDE * side, CFG.MARGIN)
        g.scoutPts = { { p1x, p1z }, { p2x, p2z } }
    end

    -- Where the support is, how far it shoots, and the nearest enemy (the direction of a real fight).
    local spx, spz = cx, cz
    if #support > 0 then spx, spz = Centroid(support) end
    local R = SupportRange(support)
    local foe, dn = NearestEnemy(frame, spx, spz, CFG.SLOW_ENGAGE_R)
    local eux, euz = ux, uz
    if foe then
        local ex, ez = foe.x - cx, foe.z - cz
        local el = math.sqrt(ex * ex + ez * ez)
        if el > 1 then eux, euz = ex / el, ez / el end
    end
    local fight = foe ~= nil and near >= CFG.SLOW_FIGHT_FRAC * g.value     -- strays are not a fight
    local threat = NearestThreat(frame, support, CFG.SLOW_THREAT_R)

    -- AT RISK OF DYING is the only reason to give ground: outvalued AND the enemy right on top of the
    -- support (inside SLOW_DANGER_FRAC of its range).  Short of that the support keeps firing.
    local close = foe ~= nil and dn < R * CFG.SLOW_DANGER_FRAC
    if not g.pulled and ratio > CFG.SLOW_PULL_RATIO and close then
        g.pulled = true
        Log(frame, "SLOW group #%d pulls back (at risk): enemy av=%d vs ours %d (%.1fx), nearest %dm", g.id, near, g.value, ratio, dn)
    elseif g.pulled and (ratio < CFG.SLOW_RESUME_RATIO or not foe or dn > R * CFG.SLOW_RANGE_KEEP) then
        g.pulled = false
        Log(frame, "SLOW group #%d goes back in: enemy av=%d vs ours %d (%.1fx)", g.id, near, g.value, ratio)
    end

    -- Individual supports low on health with the enemy near back off on their own, a short step.
    local depthExtent = (math.min(CFG.SLOW_SPOT_DEPTH, #support) - 1) * CFG.SLOW_DEPTH_SPACING
    local keep = math.max(R * 0.4, R * CFG.SLOW_RANGE_KEEP - depthExtent)   -- the whole depth stays in range
    local fragile, sturdy = {}, {}
    for _, u in ipairs(support) do
        if foe and u.hp < CFG.SLOW_RISK_HP and Dist(u.x, u.z, foe.x, foe.z) < R * 1.3 then
            fragile[#fragile + 1] = u
        else
            sturdy[#sturdy + 1] = u
        end
    end

    if g.pulled and foe then
        -- the screen holds the line in front while the whole support line gives ground, still in range
        local sc = FormationSlots(screen, CFG.SLOW_SCREEN_DEPTH, eux, euz, cx, cz)     -- hold exactly where it stands
        for _, u in ipairs(screen) do
            local p = sc[u.uid]
            if threat then Claim(frame, u.uid, CMD_FIGHT, threat.x, threat.z)
            else Claim(frame, u.uid, CMD_FIGHT, p[1], p[2]) end
        end
        local back = (dn >= keep) and 0 or math.min(CFG.SLOW_PULL_STEP, keep - dn)     -- short, still in range
        local ax, az = Away(foe.x, foe.z, spx, spz, -eux, -euz)
        local sp = FormationSlots(support, CFG.SLOW_SPOT_DEPTH, eux, euz, spx + ax * back, spz + az * back)
        for _, u in ipairs(support) do
            local p = sp[u.uid]
            Claim(frame, u.uid, back > 0 and CMD_MOVE or CMD_FIGHT, p[1], p[2])      -- it fires while it moves
        end
        return
    end

    -- How far to advance this pass.  In a REAL fight (enemy value near >= half ours): close in until the
    -- enemy is in the support's range, then stand and shoot.  Otherwise -- nothing in sight, or just a few
    -- strays -- march on the main base; the FIGHT orders shoot whatever is in range on the way, and the
    -- strays are not chased.  Never into STATIC defences worth far more than the group.
    local step = 0
    if fight then
        ux, uz = eux, euz
        if dn > R * CFG.SLOW_IN_RANGE then
            step = math.min(CFG.SLOW_LEG, dn - R * CFG.SLOW_ADVANCE_TO)
        end
    elseif d > CFG.SLOW_ARRIVE then
        step = math.min(CFG.SLOW_LEG, d - CFG.SLOW_ARRIVE)
    end
    if step > 0 then
        local px, pz = cx + ux * (step + CFG.SLOW_SCREEN_AHEAD), cz + uz * (step + CFG.SLOW_SCREEN_AHEAD)
        if ArmedValueNear(frame, px, pz, CFG.SLOW_ENGAGE_R / 2, -1) > CFG.SLOW_STAND_OFF * g.value then
            step = 0                                   -- defences ahead worth far more than us: hold at their edge
        end
    end

    -- The lines.  Supports: spots of SLOW_SPOT_DEPTH units deep, widening only when a spot is full.  The
    -- screen spans the same width, a thin line in front.
    -- Where each line is centred.  Moving every unit relative to where the line already stands (never
    -- "centre + a fixed lead" while holding) is what stops a holding line creeping forward or sliding back:
    --   marching          : the screen leads by SCREEN_AHEAD, the support follows SUPPORT_BACK behind it;
    --   closing in (fight): both lines move up by `step`, the support staying at least SUPPORT_BACK behind the screen;
    --   in range (fight)  : both hold exactly where they are, the support FIRING from the spot it is in.
    local fCx, fCz, sCx, sCz
    if not fight then
        local leadDist = (step > 0) and (step + CFG.SLOW_SCREEN_AHEAD) or 0
        fCx, fCz = cx + ux * leadDist, cz + uz * leadDist
        sCx, sCz = cx + ux * (step - CFG.SLOW_SUPPORT_BACK), cz + uz * (step - CFG.SLOW_SUPPORT_BACK)
    elseif step > 0 then
        fCx, fCz = cx + ux * step, cz + uz * step
        sCx, sCz = spx + ux * step, spz + uz * step
        local over = (sCx - fCx) * ux + (sCz - fCz) * uz + CFG.SLOW_SUPPORT_BACK     -- > 0: nearer than BACK behind
        if over > 0 then sCx, sCz = sCx - ux * over, sCz - uz * over end
    else
        fCx, fCz = cx, cz
        sCx, sCz = spx, spz
    end
    local supportWidth = (math.ceil(#sturdy / CFG.SLOW_SPOT_DEPTH) - 1) * CFG.SLOW_SPOT_SPACING
    local sp = FormationSlots(sturdy, CFG.SLOW_SPOT_DEPTH, ux, uz, sCx, sCz)
    local sc = FormationSlots(screen, CFG.SLOW_SCREEN_DEPTH, ux, uz, fCx, fCz, supportWidth)

    -- the screen steps out only for something right on top of the support, otherwise it leads the march
    for _, u in ipairs(screen) do
        if threat then Claim(frame, u.uid, CMD_FIGHT, threat.x, threat.z)
        else Claim(frame, u.uid, CMD_FIGHT, sc[u.uid][1], sc[u.uid][2]) end
    end
    for _, u in ipairs(sturdy) do Claim(frame, u.uid, CMD_FIGHT, sp[u.uid][1], sp[u.uid][2]) end
    for _, u in ipairs(fragile) do
        local dd = Dist(u.x, u.z, foe.x, foe.z)
        if dd < keep then
            local ax, az = Away(foe.x, foe.z, u.x, u.z, -eux, -euz)
            local back = math.min(CFG.SLOW_PULL_STEP, keep - dd)
            local bx, bz = MM.Clamp(u.x + ax * back, u.z + az * back, CFG.MARGIN)
            Claim(frame, u.uid, CMD_MOVE, bx, bz)               -- still in range, still firing
        else
            Claim(frame, u.uid, CMD_FIGHT, u.x, u.z)
        end
    end

    if frame - (g.logF or -9999) >= 900 then
        g.logF = frame
        Log(frame, "SLOW group #%d (%s): %d screen + %d support (range %d, %d spots wide), enemy av near=%d (%.1fx ours), nearest %s%s",
            g.id, objective, #screen, #support, R, math.ceil(#sturdy / CFG.SLOW_SPOT_DEPTH), near, ratio,
            dn and string.format("%dm", dn) or "none",
            threat and ", screen answers a threat to the support" or "")
    end
end

-- FORWARD_CORE: the forward cluster of a group.  "Forward" is nearness to the group's target when it has one,
-- else distance along home->foe.  The forward unit must have CORE_COMPANY others within CORE_CLUSTER_R, so one
-- unit that ran ahead is not the core.  Returns core, far, cx, cz.
local function ForwardCore(list, g)
    local tx, tz = nil, nil
    if g.target then tx, tz = g.target.x, g.target.z end
    local need = math.min(CFG.CORE_COMPANY, #list - 1)
    local best, bestF
    for _, a in ipairs(list) do
        local n = 0
        for _, b in ipairs(list) do
            if a ~= b and Dist(a.x, a.z, b.x, b.z) <= CFG.CORE_CLUSTER_R then
                n = n + 1
                if n >= need then break end
            end
        end
        if n >= need then
            local f = tx and -Dist(a.x, a.z, tx, tz) or MM.Forward(a.x, a.z)
            if not bestF or f > bestF then best, bestF = a, f end
        end
    end
    local core, far = {}, {}
    if best then
        for _, u in ipairs(list) do
            if Dist(u.x, u.z, best.x, best.z) <= CFG.CORE_R then core[#core + 1] = u else far[#far + 1] = u end
        end
    end
    if #core == 0 then core, far = list, {} end
    local cx, cz = Centroid(core)
    return core, far, cx, cz
end

local FocusOf = nil    -- FOCUS_FIRE: set below (ESC.ff), uid -> focused?
-- SET_TARGET: give each unit of the core the most damaging enemy building inside its weapon range, without stopping it.
-- g.st[uid] = {id|pos key, frame}; a unit with nothing in range has its target cancelled.  Returns the count set.
-- (speed refactor 2026-11-25) the static raid targets with their damage value, once per EI version and read-only: SetTargets built a
-- fresh RaidTargets list (a table per enemy building) for every group every tick -- a third of the unit controller's garbage
local stV, stList = nil, nil
local function StaticTargets()
    local v = EI.Version and EI.Version() or nil
    if v == nil or not EI.EcoRecords then
        local out = {}
        for _, t in ipairs(EI.RaidTargets(Spring.GetGameFrame())) do if not t.mobile then out[#out + 1] = { t = t, dv = DamageValue(t) } end end
        return out
    end
    if stV ~= v then
        stV, stList = v, {}
        for _, rec in ipairs(EI.EcoRecords()) do
            local c = rec.c
            if not c.mobile then
                local t = { uid = rec.uid, x = rec.x, z = rec.z, value = c.value, factory = c.factory, builder = c.builder,
                            bp = c.bp, eco = c.eco, mobile = c.mobile, defID = rec.defID }
                stList[#stList + 1] = { t = t, dv = DamageValue(t) }
            end
        end
    end
    return stList
end
local function SetTargets(frame, g, core, cx, cz)
    if frame - (g.stF or -1e9) < CFG.SET_TARGET_EVERY then return 0 end
    g.stF = frame
    g.st = g.st or {}
    local cands = {}
    for _, e in ipairs(StaticTargets()) do
        local t = e.t
        if Dist(cx, cz, t.x, t.z) <= CFG.SET_TARGET_SCAN then
            if e.dv > 0 or not CFG.SET_TARGET_NO_ECO then cands[#cands + 1] = e end
        end
    end
    local set = 0
    local ff = CFG.FOCUS_FIRE and FocusOf or nil
    for _, u in ipairs(core) do
      if not (ff and ff(u.uid)) then
        local range = (UQ.max_weapon_range(u.defID) or 0) * CFG.SET_TARGET_RANGE
        local best, bd
        for _, c in ipairs(cands) do
            local d = Dist(u.x, u.z, c.t.x, c.t.z)
            if d <= range and (not best or c.dv > best.dv or (c.dv == best.dv and d < bd)) then best, bd = c, d end
        end
        local key = best and (best.t.uid or (math.floor(best.t.x) .. "," .. math.floor(best.t.z))) or nil
        local cur = g.st[u.uid]
        if best then
            if not cur or cur.key ~= key or frame - cur.f > 300 then
                local t = best.t
                if t.uid and Alive(t.uid) then
                    Spring.GiveOrderToUnit(u.uid, CMD_SET_TARGET, { t.uid }, {})
                else
                    Spring.GiveOrderToUnit(u.uid, CMD_SET_TARGET, { t.x, Spring.GetGroundHeight(t.x, t.z) or 0, t.z }, {})
                end
                g.st[u.uid] = { key = key, f = frame }
                set = set + 1
            end
        elseif cur then
            Spring.GiveOrderToUnit(u.uid, CMD_CANCEL_TARGET, {}, {})
            g.st[u.uid] = nil
        end
      end
    end
    return set
end

-- ── ENGAGE: advance / commit / escape ─────────────────────────────────────────

-- Enemy build power within r of (x, z), best first: the commander (when fresh), then builders/nanos next to a factory,
-- then any builder, nano or factory -- by damage value over distance.  Returns a target record or nil.
-- the build-power targets BPNear looks through, built once per frame and enemy-record version (2026-11-25 speed pass: BPNear rebuilt the whole
-- EI.RaidTargets list -- every known enemy eco building -- for EVERY unit CommitOrders handled; ~6% of the bot's Lua in eco_sim)
local bpTF, bpTV, bpT
local bpAllV, bpAll = nil, nil      -- (speed refactor 2026-11-25) every build-power target of this EI version, read-only, with its record
local function BPTargets(frame)
    local v = EI.Version and EI.Version() or nil
    if bpT and bpTF == frame and v ~= nil and bpTV == v then return bpT end
    local out = {}
    if v ~= nil and EI.EcoRecords then
        -- the RaidTargets filter (a mobile one only while its position is fresh) over the version's list: the same entries in the same order
        if bpAllV ~= v then
            bpAllV, bpAll = v, {}
            for _, rec in ipairs(EI.EcoRecords()) do
                local c = rec.c
                if (c.bp or 0) > 0 or c.factory or c.builder then
                    bpAll[#bpAll + 1] = { rec = rec, t = { uid = rec.uid, x = rec.x, z = rec.z, value = c.value, factory = c.factory, builder = c.builder,
                                                          bp = c.bp, eco = c.eco, mobile = c.mobile, defID = rec.defID } }
                end
            end
        end
        local fresh = EI.POSITION_FRESH or 900
        for _, e in ipairs(bpAll) do
            if not e.t.mobile or frame - e.rec.frame <= fresh then out[#out + 1] = e.t end
        end
    else
        for _, t in ipairs(EI.RaidTargets(frame)) do
            if (t.bp or 0) > 0 or t.factory or t.builder then out[#out + 1] = t end
        end
    end
    bpTF, bpTV, bpT = frame, v, out
    return out
end

local function BPNear(frame, x, z, r)
    local best, bestS
    local cxx, czz, seen, cuid = EI.Commander()
    if cxx and frame - seen <= CFG.CMDR_FRESH and Dist(x, z, cxx, czz) <= r then
        return { uid = cuid, x = cxx, z = czz, commander = true }
    end
    local labs = EnemyLabs(frame)
    for _, t in ipairs(BPTargets(frame)) do
        do
            local d = Dist(x, z, t.x, t.z)
            if d <= r then
                local s = DamageValue(t)
                local nearLab = false
                if not t.factory then
                    for _, l in ipairs(labs) do
                        if Dist(t.x, t.z, l.x, l.z) <= CFG.LAB_BP_R then s = s * 3; nearLab = true; break end
                    end
                end
                s = s / (1 + d / 400)
                -- COMMIT_NO_MOBILE: a mobile builder (a rez bot or con walking with the enemy army) is not worth committing into a fight for,
                -- unless it is at one of their labs (game 4, 2026-11-23: 39 commits, nearly all on cornecro in mid-map)
                local skip = CFG.COMMIT_NO_MOBILE and t.mobile and not t.factory and not nearLab
                if not skip and (not bestS or s > bestS) then best, bestS = t, s end
            end
        end
    end
    return best and CopyTarget(best)        -- (the list is shared within an EI version: hand out a copy, as the fresh RaidTargets tables were)
end

local function CancelSetTargets(g)
    if not g.st then return end
    for uid in pairs(g.st) do Spring.GiveOrderToUnit(uid, CMD_CANCEL_TARGET, {}, {}) end
    g.st = {}
end

local function RecentLoss(g, frame)
    local v = 0
    local keep = {}
    for _, e in ipairs(g.losses or {}) do
        if frame - e.f <= CFG.ENGAGE_LOSS_WINDOW then v = v + e.v; keep[#keep + 1] = e end
    end
    g.losses = keep
    return v
end

-- Commit: every unit of the group attacks the best build power in reach (the unit's own weapon range + 200), else the
-- group's commit target.  No steering, no dodging.
local function CommitOrders(frame, g, list, t)
    for _, u in ipairs(list) do
        local reach = (UQ.max_weapon_range(u.defID) or 0) + 200
        local own = BPNear(frame, u.x, u.z, reach) or t
        if own.uid and Alive(own.uid) then Claim(frame, u.uid, CMD_ATTACK, own.x, own.z, own.uid, true)
        else Claim(frame, u.uid, CMD_FIGHT, own.x, own.z, nil, true) end
    end
end

-- SURVIVE (user 2026-10-27: "the escape logic does not take into account where enemy units are, they just got a move order away"; "raiding units should never fight / command, they always
-- stay moving"): danger no longer commits (no attack order) and no longer ends the group or sends it to a fixed point.  It EVADES: the least-threat heading of 12 round the core
-- (armed enemy value near each point), a mild pull toward the target so the raid goes on, shuns the target for SURVIVE_AVOID_S, and holds that heading SURVIVE_HOLD frames.
local function EngageSurvive(frame, g, list, cx, cz, fightV)
    g.engage = nil
    if g.evadeUntil and frame < g.evadeUntil then return true end
    local T, sectors = LocalThreat(frame, cx, cz, CFG.ENGAGE_R, CFG.SECTOR_MIN_FRAC * fightV)
    local loss = RecentLoss(g, frame)
    local lossFrac = loss / math.max(1, fightV + loss)
    -- LOSS_MIN_THREAT (user 2026-10-28, "they pulled back when there was nothing there"): losing a unit only counts as danger while armed enemy value
    -- is actually known near the group.  Without it one dead Incisor of a small group (16% of its value) with 0 threat in view sent the whole
    -- group 900 elmos away, shunned its target for 60 s and cancelled its set-targets -- over and over (7:40, 7:44, 7:48 in the test game).
    local lossDanger = lossFrac >= CFG.ESCAPE_LOSS_FRAC and T >= (CFG.LOSS_MIN_THREAT or 0) * fightV
    local danger = (sectors >= CFG.SURROUND_SECTORS and T >= CFG.SURROUND_MIN_FRAC * fightV) or lossDanger or T >= CFG.COMMIT_RATIO * fightV
    if not danger then return nil end
    local tx, tz = g.target and g.target.x, g.target and g.target.z
    local bx, bz, bc
    local fx, fz = MM.Foe()
    -- EVADE_ALLY (2026-11-19): the nearest other attack group within R (worth at least a third of ours): headings toward it are cheaper by up to
    -- PULL x the core's value, so a threatened group falls back on friends instead of only away from the threat
    local EA, ax, az = CFG.EVADE_ALLY, nil, nil
    if EA then
        local bd
        for _, o in ipairs(groups) do
            if o ~= g and o.state == "attack" and o.cx and (o.value or 0) >= fightV / 3 then
                local d = Dist(cx, cz, o.cx, o.cz)
                if d <= (EA.R or 3000) and (not bd or d < bd) then ax, az, bd = o.cx, o.cz, d end
            end
        end
    end
    for i = 0, 11 do
        local a = i * math.pi / 6
        local px, pz = MM.Clamp(cx + math.cos(a) * CFG.SURVIVE_EVADE_D, cz + math.sin(a) * CFG.SURVIVE_EVADE_D, CFG.MARGIN)
        local c = SteerValueNear(frame, px, pz, CFG.ENEMY_NEAR_R)
        if tx then c = c + 0.1 * fightV * Dist(px, pz, tx, tz) / 3000 end
        -- EVADE_FOE_PULL (user 2026-10-28: "when they retreat they are just trying to leave instead of getting closer to the enemy base"):
        -- a heading toward the enemy base is cheaper by up to 2 x pull x the core's value than one away from it, so the group steers AROUND
        -- the threat on the side that keeps it going toward the enemy, and only turns back when every way forward is that much worse
        if fx and (CFG.EVADE_FOE_PULL or 0) > 0 then c = c + CFG.EVADE_FOE_PULL * fightV * Dist(px, pz, fx, fz) / math.max(1, CFG.SURVIVE_EVADE_D) end
        if ax then c = c - (EA.PULL or 0.5) * fightV * math.max(0, 1 - Dist(px, pz, ax, az) / (EA.R or 3000)) end
        if not bc or c < bc then bx, bz, bc = px, pz, c end
    end
    if ax and frame - (g.eaLogF or -99999) >= 450 then
        g.eaLogF = frame
        Log(frame, "group #%d evades toward a friendly group at (%d,%d)", g.id, ax, az)
    end
    g.evadeUntil = frame + CFG.SURVIVE_HOLD
    if g.target then
        g.avoid = g.avoid or {}
        g.avoid[g.target.uid] = frame + 30 * CFG.SURVIVE_AVOID_S
        g.target = nil
    end
    CancelSetTargets(g)
    Log(frame, "group #%d EVADES to (%d,%d): threat %d vs core %d, %d sectors, lost %d%% (heading threat %d)", g.id, bx, bz, T, fightV, sectors, math.floor(lossFrac * 100), bc)
    for i, u in ipairs(list) do
        local x, z = RingPos(40 * g.id + i - 1, bx, bz)
        Claim(frame, u.uid, CMD_MOVE, x, z, nil, true)
    end
    return true
end

-- Returns "done" (escape finished: end the group), true (orders given this tick), or nil (advance as usual).
local function Engage(frame, g, list, cx, cz, fightV)
    if CFG.SURVIVE then return EngageSurvive(frame, g, list, cx, cz, fightV) end
    if g.engage == "escape" then
        local ex, ez = MM.PointAt(CFG.ESCAPE_FRAC * MM.Dist(), 0)
        ex, ez = MM.Clamp(ex, ez, CFG.MARGIN)
        local ax, az = Centroid(list)
        if not ax or Dist(ax, az, ex, ez) <= CFG.ESCAPE_ARRIVE or frame - g.engageF > CFG.ESCAPE_MAX_FRAMES then
            return "done"
        end
        for i, u in ipairs(list) do
            local x, z = RingPos(40 * g.id + i - 1, ex, ez)
            Claim(frame, u.uid, CMD_MOVE, x, z, nil, true)
        end
        return true
    end
    if g.engage == "commit" then
        local t = BPNear(frame, cx, cz, CFG.COMMIT_KEEP_R)
        if t then CommitOrders(frame, g, list, t); return true end
        g.engage = nil
        Log(frame, "group #%d commit over: no build power within %d", g.id, CFG.COMMIT_KEEP_R)
        return nil
    end
    local T, sectors = LocalThreat(frame, cx, cz, CFG.ENGAGE_R, CFG.SECTOR_MIN_FRAC * fightV)
    local loss = RecentLoss(g, frame)
    local lossFrac = loss / math.max(1, fightV + loss)
    local surrounded = sectors >= CFG.SURROUND_SECTORS and T >= CFG.SURROUND_MIN_FRAC * fightV
    local losing = lossFrac >= CFG.ESCAPE_LOSS_FRAC
    if not (surrounded or losing or T >= CFG.COMMIT_RATIO * fightV) then return nil end
    local t = BPNear(frame, cx, cz, CFG.COMMIT_R)
    if t and CFG.TIME_DEF and CFG.TIME_DEF.COMMIT_WIN then
        local TD = CFG.TIME_DEF
        local def = DefenceInTime(frame, cx, cz, 0)
        if fightV < (TD.RATIO or 1.3) * def then
            -- it cannot win here: no commit -- the spot is avoided and the group turns away (the target pick / HOLD_LOW take it from here)
            g.avoidPts = g.avoidPts or {}
            g.avoidPts[#g.avoidPts + 1] = { x = t.x, z = t.z, untilF = frame + (TD.AVOID_S or 60) * 30 }
            if g.target and Dist(g.target.x, g.target.z, t.x, t.z) < (TD.AVOID_R or 1200) then g.target, g.flankFor, g.flankTgt = nil, nil, nil end
            if frame - (g.noCommitLogF or -99999) >= 300 then
                g.noCommitLogF = frame
                Log(frame, "group #%d does NOT commit at (%d,%d): defence %d vs core %d (needs %.1fx) -- turns away", g.id, t.x, t.z, def, fightV,
                    TD.RATIO or 1.3)
            end
            return nil
        end
    end
    if t then
        g.engage, g.engageF = "commit", frame
        local d = t.defID and UnitDefs[t.defID]
        Log(frame, "group #%d COMMIT on %s at (%d,%d): threat %d vs core %d, %d sectors, lost %d%% in %ds",
            g.id, t.commander and "commander" or (d and d.name or "?"), t.x, t.z, T, fightV, sectors,
            math.floor(lossFrac * 100), math.floor(CFG.ENGAGE_LOSS_WINDOW / 30))
        CommitOrders(frame, g, list, t)
        return true
    end
    if surrounded or losing or T >= CFG.ESCAPE_RATIO * fightV then
        g.engage, g.engageF, g.target = "escape", frame, nil
        CancelSetTargets(g)
        Log(frame, "group #%d ESCAPE to the line front: threat %d vs core %d, %d sectors, lost %d%% in %ds, no build power within %d",
            g.id, T, fightV, sectors, math.floor(lossFrac * 100), math.floor(CFG.ENGAGE_LOSS_WINDOW / 30), CFG.COMMIT_R)
        return Engage(frame, g, list, cx, cz, fightV)
    end
    return nil
end

-- ESCORT / RESERVE / AA_PACE (CFG): army_groups' per-group support, and the escort mode.  In a table (UpdateAttack has few upvalue slots left).
local ESC = { sup = {} }

-- FOCUS_FIRE (2026-11-19): the core's units SET_TARGET armed enemy ground units / defences in reach, the best value per remaining hp first,
-- no more units on one than kill it in ~OVERKILL_S (weapon dps).  Units with nothing in reach keep SetTargets' building targets.  Every
-- target is refreshed each tick and dropped when out of reach (a set target out of reach would stop the unit firing at anything else).
ESC.ff = {}            -- [uid] = { eid, f }
FocusOf = function(uid) return ESC.ff[uid] ~= nil end
ESC.dps = {}
function ESC.Dps(defID)
    local v = ESC.dps[defID]
    if v then return v end
    v = 0
    local d = UnitDefs[defID]
    for _, w in ipairs((d and d.weapons) or {}) do
        local wd = w.weaponDef and WeaponDefs and WeaponDefs[w.weaponDef]
        if wd and not (w.onlyTargets and w.onlyTargets.vtol and not w.onlyTargets.surface and not w.onlyTargets.notair) then
            local dmg = wd.damages and (wd.damages[0] or wd.damages.default or wd.damages[1]) or 0
            local rl = math.max(0.1, wd.reload or 1)
            v = v + dmg * (wd.salvoSize or 1) * (wd.projectiles or 1) / rl
        end
    end
    if v <= 0 then v = 50 end
    ESC.dps[defID] = v
    return v
end
-- (2026-11-25 speed pass: Focus was ~3.5 GB of click_army's ~4.6 GB of garbage over a 20-min eco_sim game -- an enemy record, a lookup, a to-do
-- record per unit and two closures per group per tick.  The tables are pooled and refilled now; the logic and its order are unchanged.)
local ffPool, ffEn, ffById, ffTodoU, ffTodoR = {}, {}, {}, {}, {}
local function ffBySDesc(a, b) return a.s > b.s end
local function ffInReach(u, e, r)
    if e.air and not UQ.can_hit_air(u.defID) then return false end     -- FOCUS_AIR: only units that can shoot it
    local dx, dz = u.x - e.x, u.z - e.z                                -- (x * x: Lua 5.1's ^ is a pow() call)
    return dx * dx + dz * dz <= r * r
end
function ESC.Focus(frame, g, core)
    local FF = CFG.FOCUS_FIRE
    local cx, cz = g.cx, g.cz
    if not cx then return end
    local scan = FF.SCAN or 900
    local en, byId = ffEn, ffById
    for i = #en, 1, -1 do byId[en[i].id] = nil; en[i] = nil end
    local nEn = 0
    local FA = CFG.FOCUS_AIR
    for _, eid in ipairs(Spring.GetUnitsInCylinder(cx, cz, scan, Spring.ENEMY_UNITS or -4) or {}) do
        local ed = Spring.GetUnitDefID(eid)
        local d = ed and UnitDefs[ed]
        if d and d.weapons and #d.weapons > 0 and (not d.canFly or (FA and (d.health or 1e9) <= (FA.HP_MAX or 700) and UQ.can_hit_ground(ed))) then
            local ex, _, ez = Spring.GetUnitPosition(eid)
            local hp = Spring.GetUnitHealth(eid)
            if ex and hp and hp > 0 then
                local air = d.canFly or nil
                nEn = nEn + 1
                local e = ffPool[nEn]
                if not e then e = {}; ffPool[nEn] = e end
                e.id, e.x, e.z, e.hp, e.got, e.air = eid, ex, ez, hp, 0, air
                e.s = Value(ed) / math.max(50, hp) * (air and (FA.BONUS or 3) or 1)
                en[nEn] = e
            end
        end
    end
    local n = 0
    if nEn > 0 then
        table.sort(en, ffBySDesc)
        for i = 1, nEn do byId[en[i].id] = en[i] end
        local frac = FF.RANGE or 0.9
        local over = FF.OVERKILL_S or 2
        -- units that keep their current target first (sticky), then the rest
        local tu, tr, nt = ffTodoU, ffTodoR, 0
        for _, u in ipairs(core) do
            local r = (UQ.max_weapon_range(u.defID) or 0) * frac
            local cur = ESC.ff[u.uid]
            local e = cur and byId[cur.eid]
            if e and ffInReach(u, e, r) and e.got < e.hp / over then
                e.got = e.got + ESC.Dps(u.defID); cur.f = frame
                n = n + 1
            else
                nt = nt + 1; tu[nt], tr[nt] = u, r
            end
        end
        for k = 1, nt do
            local u, r, best = tu[k], tr[k], nil
            for i = 1, nEn do
                local e = en[i]
                if ffInReach(u, e, r) and e.got < e.hp / over then best = e; break end
            end
            if best then
                best.got = best.got + ESC.Dps(u.defID)
                Spring.GiveOrderToUnit(u.uid, CMD_SET_TARGET, { best.id }, {})
                ESC.ff[u.uid] = { eid = best.id, f = frame }
                if g.st then g.st[u.uid] = nil end
                n = n + 1
            elseif ESC.ff[u.uid] then
                Spring.GiveOrderToUnit(u.uid, CMD_CANCEL_TARGET, {}, {})
                ESC.ff[u.uid] = nil
            end
            tu[k] = nil
        end
    else
        for _, u in ipairs(core) do
            if ESC.ff[u.uid] then Spring.GiveOrderToUnit(u.uid, CMD_CANCEL_TARGET, {}, {}); ESC.ff[u.uid] = nil end
        end
    end
    if n > 0 and frame - (g.ffLogF or -99999) >= 900 then
        g.ffLogF = frame
        Log(frame, "group #%d focus fire: %d of %d core unit(s) on %d enemies in reach", g.id, n, #core, nEn)
    end
end
-- ECO_SWEEP: the enemy eco (static, unarmed) in reach of the core -> MOVE through it, SET_TARGET eco in each unit's reach.  true = it swept.
local function IsEcoDef(d) return d and (d.speed or 0) == 0 and not (d.weapons and #d.weapons > 0) end
function ESC.Sweep(frame, g, core, cx, cz)
    local R = CFG.SWEEP_R
    local eco = {}
    for _, eid in ipairs(Spring.GetUnitsInCylinder(cx, cz, R, Spring.ENEMY_UNITS or -4) or {}) do
        local d = UnitDefs[Spring.GetUnitDefID(eid) or -1]
        if IsEcoDef(d) then
            local ex, _, ez = Spring.GetUnitPosition(eid)
            local hp = Spring.GetUnitHealth(eid)
            if ex and hp and hp > 0 then eco[#eco + 1] = { id = eid, x = ex, z = ez, hp = hp, s = Value(Spring.GetUnitDefID(eid)) / math.max(50, hp), got = 0 } end
        end
    end
    if #eco == 0 then
        if g.sweep then Log(frame, "group #%d sweep over: no eco left within %d (%d s)", g.id, R, math.floor((frame - g.sweep.f0) / 30)) end
        g.sweep = nil
        return false
    end
    local sw = g.sweep
    if not sw then
        sw = { f0 = frame, n = 0 }; g.sweep = sw
        Log(frame, "group #%d SWEEP: %d eco buildings within %d, core av=%d", g.id, #eco, R, g.coreValue or 0)
    end
    -- the waypoint: an eco building ahead (not under the core), best value per distance; kept until reached / dead / stale
    local wp = sw.wp
    local alive = wp and wp.id and Spring.GetUnitDefID(wp.id) ~= nil
    if not wp or not alive or Dist(cx, cz, wp.x, wp.z) < 150 or frame - (sw.wpF or 0) >= CFG.SWEEP_REPICK then
        local best, bs
        for _, e in ipairs(eco) do
            local d = Dist(cx, cz, e.x, e.z)
            if d >= 180 then
                local s = e.s / (1 + d / 400)
                if not bs or s > bs then best, bs = e, s end
            end
        end
        best = best or eco[1]
        local dx, dz = best.x - cx, best.z - cz
        local dd = math.max(1, math.sqrt(dx * dx + dz * dz))
        local px, pz = MM.Clamp(best.x + dx / dd * CFG.SWEEP_PAST, best.z + dz / dd * CFG.SWEEP_PAST, CFG.MARGIN)
        wp = { id = best.id, x = best.x, z = best.z, px = px, pz = pz }
        sw.wp, sw.wpF, sw.n = wp, frame, sw.n + 1
    end
    -- MOVE through, and shoot eco on the way
    local until_ = frame + 60
    table.sort(eco, function(a, b) return a.s > b.s end)
    for _, u in ipairs(core) do
        Claim(frame, u.uid, CMD_MOVE, wp.px, wp.pz, nil, true)
        sweepUntil[u.uid] = until_
        if CFG.SWEEP_FOCUS then
            local r = (UQ.max_weapon_range(u.defID) or 0) * 0.95
            local pick
            for _, e in ipairs(eco) do
                if (u.x - e.x) ^ 2 + (u.z - e.z) ^ 2 <= r * r and e.got < e.hp then pick = e; break end
            end
            if pick then
                pick.got = pick.got + ESC.Dps(u.defID) * 2
                local cur = ESC.ff[u.uid]
                if not cur or cur.eid ~= pick.id then Spring.GiveOrderToUnit(u.uid, CMD_SET_TARGET, { pick.id }, {}) end
                ESC.ff[u.uid] = { eid = pick.id, f = frame }
            end
        end
    end
    if frame - (sw.logF or -99999) >= 450 then
        sw.logF = frame
        Log(frame, "group #%d sweeping: %d eco within %d, waypoint (%d,%d) #%d, core %d units av=%d", g.id, #eco, R, wp.x, wp.z, sw.n, #core, g.coreValue or 0)
    end
    return true
end

-- a focused unit no group refreshed for 45 frames (left its group, the group ended) drops its target
function ESC.FocusSweep(frame)
    for uid, t in pairs(ESC.ff) do
        if frame - t.f > 45 then
            if Spring.GetUnitDefID(uid) then Spring.GiveOrderToUnit(uid, CMD_CANCEL_TARGET, {}, {}) end
            ESC.ff[uid] = nil
        end
    end
end
function M.SetSupport(id, info)
    if info then info.f = Spring.GetGameFrame() end
    ESC.sup[id] = info
end
function ESC.Of(g, frame)
    local s = ESC.sup[g.id]
    if s and frame - (s.f or -1e9) <= 90 then return s end
    return nil
end
-- SAFE_ROUTE (unit_runtime): bar_framework/safe_route.lua; long marches head for its next corner
function M.SetRouter(sr) ESC.router = sr end
function ESC.Route(frame, key, cx, cz, tx, tz, v)
    local sr = ESC.router
    if sr and Dist(cx, cz, tx, tz) > sr.CFG.ROUTE_MIN then return sr.Next(frame, cx, cz, tx, tz, "ground", v, key) end
    return tx, tz
end
-- LINE (stance plan.line)
function M.SetLine(on)
    on = on and true or false
    if on == (ESC.lineOn == true) then return false end
    ESC.lineOn = on
    Spring.Echo("[CK] line mode " .. (on and "ON" or "off"))
    return true
end
function ESC.NameOf(u) local d = u.defID and UnitDefs[u.defID]; return d and d.name or "" end
function ESC.IsLine(core)
    local n = 0
    for _, u in ipairs(core) do if CFG.LINE_UNITS[ESC.NameOf(u)] then n = n + 1 end end
    return #core > 0 and n >= CFG.LINE_FRAC * #core
end
-- the core as a line abreast: marching (a routed leg) or, near the target, standing LINE_STANDOFF x LINE_RANGE short of it
function ESC.Line(frame, g, core, cx, cz, tx, tz, fightV)
    local d = Dist(cx, cz, tx, tz)
    local R = CFG.LINE_RANGE
    local gx, gz, close
    if g.target and d <= CFG.ATTACK_SWITCH + R then
        close = true
        local ux, uz = (tx - cx) / math.max(1, d), (tz - cz) / math.max(1, d)
        gx, gz = MM.Clamp(tx - ux * R * CFG.LINE_STANDOFF, tz - uz * R * CFG.LINE_STANDOFF, CFG.MARGIN)
    else
        local ltx, ltz = ESC.Route(frame, "g" .. g.id, cx, cz, tx, tz, fightV)
        gx, gz = LegPoint(frame, cx, cz, ltx, ltz, fightV, g.target and g.target.uid, core)
    end
    local dx, dz = (close and tx or gx) - cx, (close and tz or gz) - cz
    local l = math.sqrt(dx * dx + dz * dz)
    if l < 1 then dx, dz = MM.Axis() else dx, dz = dx / l, dz / l end
    local px, pz = -dz, dx
    local sorted = {}
    for i, u in ipairs(core) do sorted[i] = u end
    table.sort(sorted, function(a, b)
        local la, lb = (a.x - cx) * px + (a.z - cz) * pz, (b.x - cx) * px + (b.z - cz) * pz
        if la ~= lb then return la < lb end
        return a.uid < b.uid
    end)
    local n = #sorted
    for i, u in ipairs(sorted) do
        local off = (i - (n + 1) / 2) * CFG.LINE_SPACING
        local x, z = MM.Clamp(gx + px * off, gz + pz * off, CFG.MARGIN)
        Claim(frame, u.uid, CMD_MOVE, x, z)
    end
    if frame - (g.lineLogF or -99999) >= 450 then
        g.lineLogF = frame
        Log(frame, "group #%d line of %d %s at (%d,%d), target %dm away", g.id, n, close and "stands short of the target" or "marches", gx, gz, d)
    end
end
-- ESCORT_DIVE: split DIVE_SHARE of the screen off as a raid group with the parent's target; returns the screen that stays
function ESC.Dive(frame, g, core, front, fightV)
    local n = math.min(#core - CFG.DIVE_KEEP, math.floor(#core * CFG.DIVE_SHARE))
    if n < 1 then return core end
    local sorted = {}
    for i, u in ipairs(core) do sorted[i] = u end
    local function Sp(u) local d = u.defID and UnitDefs[u.defID]; return (d and d.speed) or 0 end
    table.sort(sorted, function(a, b)
        local sa, sb = Sp(a), Sp(b)
        if sa ~= sb then return sa > sb end
        if a.hp ~= b.hp then return a.hp > b.hp end
        return a.uid < b.uid
    end)
    local go, stay = {}, {}
    for i, u in ipairs(sorted) do if i <= n then go[#go + 1] = u else stay[#stay + 1] = u end end
    local d = Launch(frame, go, false)
    d.dive, d.parent = true, g.id
    d.target = g.target
    g.diveF = frame
    g.peakN = math.max(#stay, g.peakN - #go)
    Log(frame, "group #%d splits %d of %d screen units into raid group #%d: front %d vs core %d (MOVE only)", g.id, #go, #core, d.id, front, fightV)
    return stay
end
function ESC.Claim(frame, uid, cmd, x, z)
    if isHeld(uid, frame) then return end
    ARMY.Claim(ARMY.PRIO.LINE, uid, { role = "BLOB", cmd = cmd, x = x, z = z, eps = CFG.PACE_EPS, urgent = true }, frame)
end
-- the core screens the landed Quakers (a = { cx, cz, vx, vz, n }); returns nothing (the group's orders are given)
function ESC.Update(frame, g, core, cx, cz, tx, tz, fightV, a)
    local dx, dz = tx - a.cx, tz - a.cz
    local d = math.sqrt(dx * dx + dz * dz)
    if d < 1 then dx, dz = MM.Axis() else dx, dz = dx / d, dz / d end
    local px, pz = -dz, dx
    local ahead = CFG.ESCORT_SCREEN_AHEAD
    local threat = ArmedValueNear(frame, a.cx, a.cz, CFG.ESCORT_LEASH)
    -- the group's one decision, with hysteresis: back above ESCORT_PULL x the core, advance again under ESCORT_PULL_OFF x
    local was = g.posture == "back"
    local pulled = threat > (was and CFG.ESCORT_PULL_OFF or CFG.ESCORT_PULL) * math.max(1, fightV)
    g.posture = pulled and "back" or "advance"
    if pulled ~= was then Log(frame, "group #%d %s: threat %d vs core %d", g.id, pulled and "steps BACK with its support" or "advances again", threat, fightV) end
    -- stepping back: the screen stays in front of the escorted units, BACK_STEP behind where they stand (they step back the same each tick)
    if pulled then ahead = 100 - CFG.BACK_STEP end
    -- the screen line leads the Quakers by their velocity: the screen moves at their pace and never stops while they move
    local lead = CFG.PACE_LEAD_S
    local sx, sz = MM.Clamp(a.cx + dx * ahead + (a.vx or 0) * lead, a.cz + dz * ahead + (a.vz or 0) * lead, CFG.MARGIN)
    local along = (cx - a.cx) * dx + (cz - a.cz) * dz
    g.screenOk = not pulled and along > 0 and Dist(cx, cz, a.cx, a.cz) <= CFG.ESCORT_OK_R
    if CFG.SCREEN_SKIP then              -- these never screen: they march on the target
        local keep = {}
        local lx, lz
        for _, u in ipairs(core) do
            if CFG.SCREEN_SKIP[ESC.NameOf(u)] then
                if not lx then lx, lz = LegPoint(frame, cx, cz, tx, tz, fightV, g.target and g.target.uid, core) end
                Claim(frame, u.uid, CMD_MOVE, lx, lz)
            else
                keep[#keep + 1] = u
            end
        end
        core = keep
    end
    if CFG.ESCORT_DIVE then
        local front = ArmedValueNear(frame, sx, sz, CFG.DIVE_R)
        local light = not pulled and front <= (g.push and CFG.DIVE_OFF or CFG.DIVE_ON) * math.max(1, fightV)
        if light ~= (g.push == true) then
            Log(frame, "group #%d %s: front %d vs core %d", g.id, light and "PUSHES (light front: the support moves through)" or "push over", front, fightV)
        end
        g.push = light or nil
        if light and #core > CFG.DIVE_KEEP and frame - (g.diveF or -1e9) >= CFG.DIVE_COOLDOWN_S * 30 then
            core = ESC.Dive(frame, g, core, front, fightV)
        end
    end
    local foe = not pulled and NearestEnemy(frame, sx, sz, CFG.ESCORT_COVER_R)
    local n = #core
    for i, u in ipairs(core) do
        if foe then
            local fx, fz = foe.x, foe.z
            local fd = Dist(fx, fz, a.cx, a.cz)
            if fd > CFG.ESCORT_LEASH then fx, fz = a.cx + (fx - a.cx) / fd * CFG.ESCORT_LEASH, a.cz + (fz - a.cz) / fd * CFG.ESCORT_LEASH end
            Claim(frame, u.uid, CMD_FIGHT, fx, fz)
        else
            local off = (i - (n + 1) / 2) * CFG.ESCORT_SPACING
            local x, z = MM.Clamp(sx + px * off, sz + pz * off, CFG.MARGIN)
            ESC.Claim(frame, u.uid, CMD_MOVE, x, z)
        end
    end
    if frame - (g.escLogF or -99999) >= 450 then
        g.escLogF = frame
        Log(frame, "group #%d escorts %d Quaker(s) at (%d,%d): screen %s, threat %d vs core %d%s", g.id, a.n, a.cx, a.cz,
            g.screenOk and "in front" or "forming", threat, fightV, pulled and " -- falls back on them" or (foe and " -- covers" or ""))
    end
end

local function UpdateAttackBody(frame, g, list)
    -- SURVIVE: a badly hurt unit with an armed enemy near leaves for the hurt-squad retreat (UpdateSquads moves it home and releases it at SQUAD_RELEASE hp / calm)
    if CFG.SURVIVE and not g.slow then
        local keep, hurt = {}, 0
        for _, u in ipairs(list) do
            if u.hp < CFG.SURVIVE_UNIT_HP and ArmedValueNear(frame, u.x, u.z, CFG.ENEMY_NEAR_R) > 0
               and not (CFG.HURT_STAY_DEEP and MM.BaseDist(u.x, u.z) > CFG.HURT_STAY_DEEP * MM.Dist()) then
                squad[u.uid] = frame; unitGroup[u.uid] = nil; hurt = hurt + 1
            else
                keep[#keep + 1] = u
            end
        end
        if hurt > 0 then
            list = keep
            Log(frame, "group #%d: %d hurt unit(s) retreat (hp < %.2f)", g.id, hurt, CFG.SURVIVE_UNIT_HP)
        end
    end
    local n = #list
    if n > g.peakN then g.peakN = n end
    -- ESCORT: a group with landed escorted units steps back with them instead of going home (it is reinforced where it stands)
    local escorting = g.escortOn and ESC.Of(g, frame) and ESC.Of(g, frame).arty and (ESC.Of(g, frame).arty.n or 0) > 0
    if n == 0 or (not escorting and n < math.max(1, math.floor(g.peakN * CFG.FALL_FRAC))) then
        return EndGroup(frame, g, "group spent", n)
    end
    if g.slow then return UpdateSlow(frame, g, list) end

    -- the core: units near the group's centre.  Units far behind (reinforcements, stragglers) walk
    -- to the core instead of running ahead on their own.
    local cx, cz, core, far
    if CFG.FORWARD_CORE then
        core, far, cx, cz = ForwardCore(list, g)
    else
        cx, cz = Centroid(list)
        core, far = {}, {}
        for _, u in ipairs(list) do
            if Dist(u.x, u.z, cx, cz) <= CFG.STRAGGLER_R then core[#core + 1] = u else far[#far + 1] = u end
        end
        if #core > 0 and #far > 0 then cx, cz = Centroid(core) end
        if #core == 0 then core, far = list, {} end
    end
    g.cx, g.cz, g.value, g.n = cx, cz, SumValue(list), n
    -- what the group can fight with right now (FORWARD_CORE: the core, not units still walking in)
    local fightV = CFG.FORWARD_CORE and SumValue(core) or g.value
    g.coreValue = fightV
    if g.slow then
        g.heavy, g.escort = 0, 0
        for _, u in ipairs(list) do
            if u.slow then g.heavy = g.heavy + u.v else g.escort = g.escort + u.v end
        end
    end
    for _, u in ipairs(far) do Claim(frame, u.uid, CMD_MOVE, cx, cz) end

    -- the enemy commander, when it is out in the open, beats everything and pulls every group
    local cmdr = CommanderTarget(frame, fightV, g.target and g.target.commander)
    if cmdr then
        if g.target and g.target.commander then
            g.target.x, g.target.z, g.target.picked = cmdr.x, cmdr.z, frame     -- it walks: follow it
        else
            g.target = cmdr; cmdr.picked = frame
            Log(frame, "group #%d: enemy COMMANDER is open (guard av=%d vs group av=%d) at (%d,%d), %dm away",
                g.id, cmdr.guard, g.value, cmdr.x, cmdr.z, Dist(cx, cz, cmdr.x, cmdr.z))
        end
    elseif g.target and g.target.commander then
        g.target = nil
        Log(frame, "group #%d: the commander is no longer open, picking another target", g.id)
    end

    -- ESCORT / RESERVE / AA_PACE: what army_groups says about this group's support
    local sup = (CFG.ESCORT or CFG.RESERVE or CFG.AA_PACE) and ESC.Of(g, frame) or nil
    local esc = CFG.ESCORT and sup and sup.arty and (sup.arty.n or 0) >= CFG.ESCORT_MIN and not sup.arty.home and sup.arty or nil
    local reserve = CFG.RESERVE and sup and sup.reserve and not esc
    g.escortScale = esc and CFG.ESCORT_DIST_SCALE or nil
    if not esc then g.screenOk = nil end
    if esc and g.target and not g.target.commander and Dist(esc.cx, esc.cz, g.target.x, g.target.z) > CFG.ESCORT_REACH then g.target = nil end
    if reserve and frame - (g.resLogF or -99999) >= 900 then
        g.resLogF = frame
        Log(frame, "group #%d is a reserve (waits for its %s): out on the map, no dives", g.id, tostring(sup.reserve))
    end

    -- TIME_DEF: the group's speed (its slowest core unit), and the defence of its target measured again on the way in
    if CFG.TIME_DEF then
        local sp
        for _, u in ipairs(core) do
            local d = UnitDefs[u.defID]
            if d and (d.speed or 0) > 0 and (not sp or d.speed < sp) then sp = d.speed end
        end
        g.speed = sp or g.speed
        local T = CFG.TIME_DEF
        if g.target and not g.target.commander and not g.hold and frame - (g.tdCheckF or -99999) >= (T.RECHECK or 90) then
            g.tdCheckF = frame
            local dT = Dist(cx, cz, g.target.x, g.target.z)
            if dT > (T.COMMIT_R or 700) then
                local def = DefenceInTime(frame, g.target.x, g.target.z, math.min(dT, T.REACT_DIST or 1e9) / GroupSpeed(g))
                if fightV < (T.RATIO or 1.3) * def then
                    g.avoidPts = g.avoidPts or {}
                    g.avoidPts[#g.avoidPts + 1] = { x = g.target.x, z = g.target.z, untilF = frame + (T.AVOID_S or 60) * 30 }
                    Log(frame, "group #%d turns away from (%d,%d): defence in time %d vs core %d (%dm out) -- a softer target", g.id,
                        g.target.x, g.target.z, def, fightV, dT)
                    g.target, g.flankFor, g.flankTgt = nil, nil, nil
                end
            end
        end
    end

    -- keep or pick a target
    local recs = EI.Records()
    if g.target and (not recs[g.target.uid] or (frame - g.target.picked > CFG.TARGET_REPICK and not (CFG.DIRECT_DIVE and not g.target.commander))) then
        g.target = nil
    end
    if g.target and focus and not g.target.commander and Dist(g.target.x, g.target.z, focus.x, focus.z) > (focus.r or 1200) then
        g.target = nil                                                   -- a new goal focus: re-pick inside it
    end
    if not g.target then
        local t, score = PickTarget(frame, g, fightV)
        if t then
            g.target = t; t.picked = frame
            local d = t.defID and UnitDefs[t.defID]
            Log(frame, "group #%d target %s bp=%d value=%d at (%d,%d) %dm away, score=%d", g.id,
                d and d.name or "?", t.bp or 0, t.value or 0, t.x, t.z, Dist(cx, cz, t.x, t.z), score or 0)
        end
    end

    -- TIME_DEF HOLD_LOW: even the best target is too well defended -- mass at a safe hold point until the joins make the core big enough
    -- (a hold lasts until a target passes the check: a target dropped while holding does not release it -- game DRAGON_ECO 3: the hold was
    --  dropped with the target, the group walked toward the next one and the next hold point was measured from there, a ratchet into the Pounders)
    if CFG.TIME_DEF and CFG.TIME_DEF.HOLD_LOW and not g.slow and (g.target or g.hold) and not (g.target and g.target.commander) then
        local T = CFG.TIME_DEF
        if g.target and frame - (g.holdCheckF or -99999) >= (T.RECHECK or 90) then
            g.holdCheckF = frame
            local dT = Dist(cx, cz, g.target.x, g.target.z)
            local def = DefenceInTime(frame, g.target.x, g.target.z, math.min(dT * 1.3, T.REACT_DIST or 1e9) / GroupSpeed(g))
            local need = (T.RATIO or 1.3) * def
            if fightV < need then
                if not g.hold then
                    local hx, hz = MM.Home()
                    local dh = math.max(1, Dist(cx, cz, hx, hz))
                    local px, pz = cx, cz
                    for k = 0, (T.HOLD_STEPS or 8) do
                        local f = math.min(1, k * 600 / dh)
                        px, pz = cx + (hx - cx) * f, cz + (hz - cz) * f
                        local near = 0
                        local R = T.HOLD_R or 1200
                        for _, e in ipairs(Defenders(frame)) do
                            if Dist(e.x, e.z, px, pz) <= R + (e.mobile and e.r or 0) then near = near + e.v end
                        end
                        if near <= (T.HOLD_SAFE or 0.3) * fightV then break end
                    end
                    g.hold = { x = px, z = pz, f = frame }
                    Log(frame, "group #%d MASSES at (%d,%d): best target (%d,%d) defence in time %d vs core %d (needs %d)", g.id, px, pz,
                        g.target.x, g.target.z, def, fightV, need)
                end
            elseif g.hold then
                Log(frame, "group #%d GOES after %ds of massing: core %d vs %d needed at (%d,%d)", g.id, math.floor((frame - g.hold.f) / 30), fightV,
                    need, g.target.x, g.target.z)
                g.hold = nil
            end
        end
        if g.hold then
            for i, u in ipairs(core) do local x, z = RingPos(i - 1, g.hold.x, g.hold.z); Claim(frame, u.uid, CMD_MOVE, x, z) end
            return
        end
    elseif g.hold then
        g.hold = nil
    end

    local tx, tz
    if g.target then
        tx, tz = g.target.x, g.target.z
        g.arrivedF = nil
    else
        -- nothing known: head for where the enemy started (each group along its own lane) and
        -- look.  Give the intel scan (every 90 frames) time to show what is there.
        local fx, fz = MM.Foe()
        if focus then fx, fz = focus.x, focus.z end                      -- goal focus: go and look there
        local px, pz = MM.Perp()
        local off = focus and 0 or (g.lane - 2) * CFG.LANE_SPACING
        tx, tz = MM.Clamp(fx + px * off, fz + pz * off, CFG.MARGIN)
        -- UNSEEN_FIRST: the enemy is not located yet (the foe is the mirror guess): go where nobody has looked, the likeliest place for it
        local usx, usz
        -- (also when the sighted base is gone and nothing is known: search the whole map, not the dead base)
        local foeLost = MM.FoeLost and MM.FoeLost()
        if CFG.UNSEEN_FIRST and unseenFn and MM.FoeSource and (MM.FoeSource() == "mirror" or foeLost) then
            usx, usz = unseenFn(cx, cz, frame, foeLost)
            if usx then tx, tz = MM.Clamp(usx, usz, CFG.MARGIN) end
        end
        if not usx and Dist(cx, cz, tx, tz) < CFG.NO_TARGET_R then
            g.arrivedF = g.arrivedF or frame
            if frame - g.arrivedF >= CFG.LOOK_FRAMES then return EndGroup(frame, g, "nothing to hit", n) end
        end
    end

    -- where scouts should look: ahead along the path (not past the target), and to one side
    do
        local dx, dz = tx - cx, tz - cz
        local d = math.sqrt(dx * dx + dz * dz)
        if d > 1 then
            local k = math.min(CFG.SCOUT_AHEAD, d + 400)
            local ax, az = cx + dx / d * k, cz + dz / d * k
            local side = (g.id % 2 == 0) and 1 or -1
            local bx, bz = ax - dz / d * CFG.SCOUT_SIDE * side, az + dx / d * CFG.SCOUT_SIDE * side
            local p1x, p1z = MM.Clamp(ax, az, CFG.MARGIN)
            local p2x, p2z = MM.Clamp(bx, bz, CFG.MARGIN)
            g.scoutPts = { { p1x, p1z }, { p2x, p2z } }
        end
    end

    -- escort on once the Quakers caught up (JOIN_R), off only when they are LEAVE_R away (no flip-flop between going to the target and back to them)
    if esc and Dist(esc.cx, esc.cz, cx, cz) > (g.escortOn and CFG.ESCORT_LEAVE_R or CFG.ESCORT_JOIN_R) then esc, reserve = nil, CFG.RESERVE end
    if (esc ~= nil) ~= (g.escortOn == true) then
        g.escortOn = esc ~= nil
        Log(frame, "group #%d escort %s", g.id, g.escortOn and "ON" or "off")
    end
    if not esc then g.screenOk = nil end
    if CFG.ECO_SWEEP and not (g.target and g.target.commander) and ESC.Sweep(frame, g, core, cx, cz) then return end   -- (an open commander beats the eco)
    if CFG.FOCUS_FIRE then ESC.Focus(frame, g, core) end
    if esc then return ESC.Update(frame, g, core, cx, cz, tx, tz, fightV, esc) end

    if not esc then g.push = nil end
    if CFG.ENGAGE and not g.dive then            -- (a dive group never commits: MOVE orders only)
        local e = Engage(frame, g, list, cx, cz, fightV)
        if e == "done" then return EndGroup(frame, g, "escaped", n) end
        if e then return end
    end

    if CFG.SET_TARGET then
        -- keep moving: the shooting is done by SET_TARGET on whatever is in range (see SetTargets)
        local nset = SetTargets(frame, g, core, cx, cz)
        if nset > 0 and frame - (g.stLogF or -99999) >= 450 then
            g.stLogF = frame
            Log(frame, "group #%d set-target on %d unit(s) while moving (%d in the core)", g.id, nset, #core)
        end
    end
    -- AA_PACE: under air pressure the core does not outrun its AA
    if CFG.AA_PACE and sup and sup.air and sup.aa and Dist(cx, cz, sup.aa.cx, sup.aa.cz) > CFG.PACE_GAP then
        local adx, adz = tx - sup.aa.cx, tz - sup.aa.cz
        local ad = math.max(1, math.sqrt(adx * adx + adz * adz))
        local lead = CFG.PACE_LEAD_S
        local hx, hz = MM.Clamp(sup.aa.cx + adx / ad * CFG.PACE_HOLD + (sup.aa.vx or 0) * lead,
                                sup.aa.cz + adz / ad * CFG.PACE_HOLD + (sup.aa.vz or 0) * lead, CFG.MARGIN)
        for _, u in ipairs(core) do ESC.Claim(frame, u.uid, CMD_MOVE, hx, hz) end
        if frame - (g.paceLogF or -99999) >= 450 then
            g.paceLogF = frame
            Log(frame, "group #%d waits for its AA (%d unit(s) %dm behind)", g.id, sup.aa.n or 0, Dist(cx, cz, sup.aa.cx, sup.aa.cz))
        end
        return
    end
    -- SURVIVE: inside ATTACK_SWITCH dive only into a big hole, otherwise skirmish (see CFG.SURVIVE); RESERVE: never a dive
    if (CFG.SURVIVE or reserve) and g.target and Dist(cx, cz, tx, tz) <= CFG.ATTACK_SWITCH then
        local defNear = ArmedValueNear(frame, tx, tz, CFG.ENGAGE_R, nil, g.target.uid)
        local ecx, ecz, ecv = EnemyArmyCluster(frame)
        local hole = not reserve and defNear <= CFG.SURVIVE_HOLE_FRAC * fightV
                     and not (ecx and ecv >= 0.5 * fightV and Dist(ecx, ecz, tx, tz) <= CFG.FLANK_CLEAR)
        if not hole then
            if g.holdUntil and frame < g.holdUntil then return end         -- a step back is under way
            local threat = SteerValueNear(frame, cx, cz, CFG.SURVIVE_R, g.target.uid)
            local lim = CFG.SURVIVE_THREAT_FRAC * fightV
            if threat > (g.skirmishBack and 0.5 * lim or lim) then
                local foe = NearestEnemy(frame, cx, cz, CFG.SURVIVE_R)
                local ax, az = cx - (foe and foe.x or tx), cz - (foe and foe.z or tz)
                local d = math.sqrt(ax * ax + az * az)
                if d < 1 then ax, az, d = cx - tx, cz - tz, math.max(1, Dist(cx, cz, tx, tz)) end
                local bx, bz = MM.Clamp(cx + ax / d * CFG.SURVIVE_STEP, cz + az / d * CFG.SURVIVE_STEP, CFG.MARGIN)
                for _, u in ipairs(core) do Claim(frame, u.uid, CMD_MOVE, bx, bz, nil, true) end
                g.holdUntil, g.skirmishBack = frame + CFG.SURVIVE_HOLD, true
                if frame - (g.svLogF or -99999) >= 450 then
                    g.svLogF = frame
                    Log(frame, "group #%d steps back %dm: threat %d vs core %d at the target (defence there %d)", g.id, CFG.SURVIVE_STEP, threat, fightV, defNear)
                end
                return
            end
            g.skirmishBack = nil
            -- orbit the target at SURVIVE_STANDOFF, ALWAYS MOVING (never a FIGHT / ATTACK order: SetTargets above shoots what is in weapon range while the units keep going)
            local dT = math.max(1, Dist(cx, cz, tx, tz))
            local ang = math.atan2(cz - tz, cx - tx)
            if dT > CFG.SURVIVE_STANDOFF + 150 then
                local sx, sz = MM.Clamp(tx + math.cos(ang) * CFG.SURVIVE_STANDOFF, tz + math.sin(ang) * CFG.SURVIVE_STANDOFF, CFG.MARGIN)
                for i, u in ipairs(core) do local x, z = RingPos(i - 1, sx, sz); Claim(frame, u.uid, CMD_MOVE, x, z) end
            else
                g.orbitDir = g.orbitDir or 1
                local function Pt(dir)
                    local a = ang + dir * CFG.SURVIVE_ORBIT_STEP
                    return MM.Clamp(tx + math.cos(a) * CFG.SURVIVE_STANDOFF, tz + math.sin(a) * CFG.SURVIVE_STANDOFF, CFG.MARGIN)
                end
                local p1x, p1z = Pt(g.orbitDir)
                local p2x, p2z = Pt(-g.orbitDir)
                if SteerValueNear(frame, p1x, p1z, CFG.SURVIVE_R, g.target.uid) > 1.5 * SteerValueNear(frame, p2x, p2z, CFG.SURVIVE_R, g.target.uid) + 1 then
                    g.orbitDir, p1x, p1z = -g.orbitDir, p2x, p2z
                end
                for i, u in ipairs(core) do local x, z = RingPos(i - 1, p1x, p1z); Claim(frame, u.uid, CMD_MOVE, x, z) end
            end
            return
        end
        if frame - (g.svLogF or -99999) >= 450 then
            g.svLogF = frame
            Log(frame, "group #%d dives: a hole at the target (defence %d vs core %d)", g.id, defNear, fightV)
        end
    end
    if ESC.lineOn and ESC.IsLine(core) then return ESC.Line(frame, g, core, cx, cz, tx, tz, fightV) end
    if g.target and Dist(cx, cz, tx, tz) <= CFG.ATTACK_SWITCH and (CFG.SET_TARGET or g.dive) then
        -- run through and past the target instead of stopping to ATTACK it
        local dx, dz = tx - cx, tz - cz
        local d = math.sqrt(dx * dx + dz * dz)
        local ux, uz = 0, 0
        if d > 1 then ux, uz = dx / d, dz / d end
        local bx, bz = MM.Clamp(tx + ux * CFG.SET_TARGET_BEYOND, tz + uz * CFG.SET_TARGET_BEYOND, CFG.MARGIN)
        for _, u in ipairs(core) do Claim(frame, u.uid, CMD_MOVE, bx, bz) end
    elseif g.target and Dist(cx, cz, tx, tz) <= CFG.ATTACK_SWITCH then
        local visible = Alive(g.target.uid)
        for _, u in ipairs(core) do
            if visible then Claim(frame, u.uid, CMD_ATTACK, tx, tz, g.target.uid)
            else Claim(frame, u.uid, CMD_FIGHT, tx, tz) end
        end
    elseif CFG.FLANK_DIVE and g.side and g.target and not g.target.commander and g.flankFor ~= g.target.uid then
        -- FLANK_DIVE (two stages, 2026-11-24 after game D2: one flank point 45% along left a 5-7k straight "dive" through the middle):
        --   1. out to the side: LAT x the axis off it, ALONG of the way in;
        --   2. along the side to a point BESIDE the target, BESIDE_R from it on its outer side (away from the enemy labs, toward this group's side);
        --   3. the dive from there (DIRECT_DIVE / ECO_SWEEP).  Both runs use the raid's own steering (LegPoint).
        local F = CFG.FLANK_DIVE
        local ax = { FlankAxis(frame) }
        local alongT, latT = AxisCoords(ax, tx, tz)
        local alongG = AxisCoords(ax, cx, cz)
        if g.flankTgt ~= g.target.uid then g.flankTgt, g.flankStage = g.target.uid, 1 end
        if F.NEAR_DIVE and g.flankStage == 1 and Dist(cx, cz, tx, tz) <= F.NEAR_DIVE then g.flankStage = 2 end     -- (NEAR_DIVE: close -- no run out to the side)
        local wx, wz
        if g.flankStage == 1 then
            local latD = math.max(F.LAT_MIN or 1200, math.min(F.LAT_MAX or 2600, (F.LAT or 0.35) * ax[5]))
            local along = math.min(alongT, F.ALONG or 0.45) * ax[5]
            wx, wz = ax[1] + ax[3] * along + (-ax[4]) * latD * g.side, ax[2] + ax[4] * along + ax[3] * latD * g.side
            wx, wz = MM.Clamp(wx, wz, CFG.MARGIN)
            if Dist(cx, cz, wx, wz) <= (F.ARRIVE or 500) or alongG >= math.min(alongT, F.ALONG or 0.45) + 0.05 then
                g.flankStage = 2
                Log(frame, "group #%d at the side (side %d), now along it to beside the target (%d,%d)", g.id, g.side, tx, tz)
            end
        end
        local edgeX, edgeZ
        if g.flankStage == 2 then
            local mx, mz = Game and Game.mapSizeX or 12288, Game and Game.mapSizeZ or 12288
            edgeX = (tx < 800 or tx > mx - 800)
            edgeZ = (tz < 800 or tz > mz - 800)
            -- (by the map edge: the beside point slides along the edge, away from the labs -- a straight dive from where the group stood ran it through
            --  the enemy's defenders: game DRAGON_ECO 3, DIVEs from 3-5k past the labs; F.EDGE_DIVE restores the old straight dive)
            if (edgeX or edgeZ) and F.EDGE_DIVE then g.flankStage = 3 end
        end
        if g.flankStage == 3 then
            g.flankFor = g.target.uid
            Log(frame, "group #%d: target (%d,%d) by the map edge -- dive from the side, %dm", g.id, tx, tz, Dist(cx, cz, tx, tz))
        end
        if g.flankStage == 2 then
            -- outward from the enemy labs' centroid through the target, bent toward this group's side
            local lx0, lz0 = ax[1] + ax[3] * ax[5], ax[2] + ax[4] * ax[5]
            local ox, oz = tx - lx0, tz - lz0
            local od = math.sqrt(ox * ox + oz * oz)
            if od > 1 then ox, oz = ox / od, oz / od else ox, oz = 0, 0 end
            local sx, sz = -ax[4] * g.side, ax[3] * g.side                      -- this group's side, perpendicular to the axis
            ox, oz = ox + sx, oz + sz
            if edgeX then ox = 0 end                                             -- by an edge: along it (no part of the way off the map)
            if edgeZ then oz = 0 end
            od = math.sqrt(ox * ox + oz * oz)
            if od > 1e-6 then ox, oz = ox / od, oz / od
            elseif edgeX or edgeZ then                                           -- a corner: along the edge on this group's side
                ox, oz = edgeX and 0 or sx, edgeZ and 0 or sz
                local q = math.sqrt(ox * ox + oz * oz); if q > 1e-6 then ox, oz = ox / q, oz / q end
            end
            local R = F.BESIDE_R or 1500
            wx, wz = MM.Clamp(tx + ox * R, tz + oz * R, CFG.MARGIN)
            if Dist(cx, cz, wx, wz) <= (F.ARRIVE or 500) or Dist(cx, cz, tx, tz) <= R then
                g.flankFor = g.target.uid                                       -- beside it: the dive takes over for this target
                Log(frame, "group #%d beside its target (side %d): DIVE at (%d,%d), %dm", g.id, g.side, tx, tz, Dist(cx, cz, tx, tz))
                wx = nil
            end
        end
        if wx then
            -- the raid's own steering (user 2026-11-24: "you kind of want to do the steering that normal raiding had"): each leg leads past the
            -- front unit and bends round enemy value on the way (LegPoint)
            local lx, lz = LegPoint(frame, cx, cz, wx, wz, fightV, nil, core)
            for _, u in ipairs(core) do Claim(frame, u.uid, CMD_MOVE, lx, lz) end
            if frame - (g.flankLogF or -99999) >= 600 then
                g.flankLogF = frame
                Log(frame, "group #%d runs the flank (side %d, stage %d) to (%d,%d) for target (%d,%d), %dm from it, core av=%d", g.id, g.side,
                    g.flankStage, wx, wz, tx, tz, Dist(cx, cz, tx, tz), fightV)
            end
        else
            for _, u in ipairs(core) do Claim(frame, u.uid, CMD_MOVE, tx, tz) end
        end
    elseif CFG.DIRECT_DIVE and g.target then
        -- DIRECT_DIVE: straight at the target, whatever is on the way
        for _, u in ipairs(core) do Claim(frame, u.uid, CMD_MOVE, tx, tz) end
        if frame - (g.diveLogF or -99999) >= 900 then
            g.diveLogF = frame
            Log(frame, "group #%d DIVE straight at its target (%d,%d), %dm away, core av=%d", g.id, tx, tz, Dist(cx, cz, tx, tz), fightV)
        end
    elseif CFG.FORWARD_CORE and CFG.CORE_WAIT_FRAC and #far > 0 and not CFG.SURVIVE and not g.dive
           and fightV < CFG.CORE_WAIT_FRAC * (fightV + NearValue(far, cx, cz, CFG.CORE_WAIT_R)) then
        -- the front is a small part of what is about to arrive: hold and let it catch up.  Units further
        -- than CORE_WAIT_R (fresh from the factory) do not hold the front back.
        for _, u in ipairs(core) do Claim(frame, u.uid, CMD_FIGHT, cx, cz) end
        if frame - (g.waitLogF or -99999) >= 450 then
            g.waitLogF = frame
            Log(frame, "group #%d core waits for the rest: core av=%d of %d (%d far)", g.id, fightV, g.value, #far)
        end
    else
        local ltx, ltz = tx, tz
        local hx, hz
        if CFG.HOLE_FIND and g.target then
            hx, hz = ApproachPoint(frame, g, cx, cz, tx, tz, fightV)
            if g.scoutPts and g.holeScout then
                for _, p in ipairs(g.holeScout) do g.scoutPts[#g.scoutPts + 1] = p end
            end
        end
        if hx then
            ltx, ltz = hx, hz
        elseif CFG.FLANK then
            local wx, wz, av = FlankPoint(frame, g, cx, cz, tx, tz, fightV)
            if wx then
                ltx, ltz = wx, wz
                if frame - (g.flankLogF or -99999) >= 450 then
                    g.flankLogF = frame
                    Log(frame, "group #%d flanks the enemy army (av=%d vs core %d): via (%d,%d), side %d", g.id, av,
                        fightV, wx, wz, g.flankSide or 0)
                end
            end
        end
        ltx, ltz = ESC.Route(frame, "g" .. g.id, cx, cz, ltx, ltz, fightV)      -- SAFE_ROUTE: a long march heads for the route's next corner
        if CFG.SCOUT_ROUTE then
            local pts = {}
            local rdx, rdz = ltx - cx, ltz - cz
            local rd = math.sqrt(rdx * rdx + rdz * rdz)
            if rd > 1 then
                local k = math.min(CFG.SCOUT_AHEAD, rd)
                local px, pz = MM.Clamp(cx + rdx / rd * k, cz + rdz / rd * k, CFG.MARGIN)
                pts[#pts + 1] = { px, pz }
            end
            if g.target then
                local px, pz = MM.Clamp(tx, tz, CFG.MARGIN)
                pts[#pts + 1] = { px, pz }
            end
            for _, p in ipairs(g.holeScout or {}) do pts[#pts + 1] = p end
            g.scoutPts = pts
        end
        local lx, lz = LegPoint(frame, cx, cz, ltx, ltz, fightV, g.target and g.target.uid, core)
        for _, u in ipairs(core) do Claim(frame, u.uid, CMD_MOVE, lx, lz) end
    end
end
-- (speed refactor 2026-11-25) sub-step timing under unit_runtime's profiler (M.prof, set by unit_runtime when METALBOT_LUAPROF / the flag is on)
local function UpdateAttack(frame, g, list)
    local P = M.prof
    if not P then return UpdateAttackBody(frame, g, list) end
    local t0, m0 = P.Begin()
    UpdateAttackBody(frame, g, list)
    P.End("ca/attack", t0, m0)
end

local function UpdateFall(frame, g, list)
    for i, u in ipairs(list) do
        local x, z = RingPos(40 * g.id + i - 1, stageX, stageZ)
        Claim(frame, u.uid, CMD_MOVE, x, z)
    end
    local cx, cz = Centroid(list)
    if not cx or Dist(cx, cz, stageX, stageZ) <= CFG.FALL_ARRIVE or frame - g.fallFrame > CFG.FALL_MAX_FRAMES then
        RemoveGroup(g)    -- the survivors are stage units again
    end
end

-- PROXY: a proxy group walks to its spot, clears it, then holds a line in front of it (MOVE only).  The line stands proxyLine out (the unit side sets it
-- 300 past the static's front edge: user 2026-11-08, "have the normal units that are pulled in fight a little bit further up ... the grid has trouble
-- expanding since the normal units don't push up with the wall"), and what it clears is round the spot and round the line
local proxyLine
function M.SetProxyLine(d) proxyLine = d end
local function UpdateHold(frame, g, list)
    local n = #list
    if n == 0 then
        Log(frame, "proxy group #%d gone: no units left", g.id)
        return RemoveGroup(g)
    end
    local cx, cz, v = Centroid(list)
    g.cx, g.cz, g.value, g.n = cx, cz, v, n
    if n > g.peakN then g.peakN = n end
    local h = g.hold
    if not g.arrivedF then
        if Dist(cx, cz, h.x, h.z) <= CFG.PROXY_ARRIVE then
            g.arrivedF = frame
            Log(frame, "proxy group #%d at the spot %d,%d: %d units av=%d, %ds after the retask", g.id, h.x, h.z, n, v, math.floor((frame - (g.proxyF or frame)) / 30))
        else
            local rx, rz = ESC.Route(frame, "g" .. g.id, cx, cz, h.x, h.z, v)        -- SAFE_ROUTE
            local lx, lz = LegPoint(frame, cx, cz, rx, rz, v, nil, list)
            for _, u in ipairs(list) do
                if Dist(u.x, u.z, cx, cz) > CFG.STRAGGLER_R then Claim(frame, u.uid, CMD_MOVE, cx, cz) else Claim(frame, u.uid, CMD_MOVE, lx, lz) end
            end
            return
        end
    end
    -- what is on the spot: enemy ground units seen recently, enemy buildings remembered
    local tgts = {}
    local out0 = math.max(CFG.PROXY_LINE_OUT, proxyLine or 0)
    local lx, lz = h.x + (h.ax or 1) * out0, h.z + (h.az or 0) * out0
    for _, rec in pairs(EI.Records()) do
        local c = rec.c
        if not c.air and (not c.mobile or frame - rec.frame <= CFG.PROXY_SEEN_AGE)
           and (Dist(rec.x, rec.z, h.x, h.z) <= CFG.PROXY_CLEAR_R or Dist(rec.x, rec.z, lx, lz) <= CFG.PROXY_CLEAR_R) then
            tgts[#tgts + 1] = rec
        end
    end
    g.foes = #tgts
    if #tgts > 0 then
        g.clearSince = nil
        for _, u in ipairs(list) do
            local best, bd
            for _, rec in ipairs(tgts) do
                local d = Dist(u.x, u.z, rec.x, rec.z)
                if not bd or d < bd then best, bd = rec, d end
            end
            Claim(frame, u.uid, CMD_FIGHT, best.x, best.z)
        end
        return
    end
    g.clearSince = g.clearSince or frame
    -- the line: rows of PROXY_ROW across the spot -> enemy axis, PROXY_LINE_OUT out
    table.sort(list, function(a, b) return a.uid < b.uid end)
    local ax, az = h.ax, h.az
    local px, pz = -az, ax
    for i, u in ipairs(list) do
        local row, col = math.floor((i - 1) / CFG.PROXY_ROW), (i - 1) % CFG.PROXY_ROW
        local inRow = math.min(CFG.PROXY_ROW, n - row * CFG.PROXY_ROW)
        local off = (col - (inRow - 1) / 2) * CFG.PROXY_SPACING
        local out = out0 - row * CFG.PROXY_SPACING
        local x, z = MM.Clamp(h.x + ax * out + px * off, h.z + az * out + pz * off, CFG.MARGIN)
        -- (off the proxy's building spots, WG.ProxyBase.keepOut: pushed out of each circle -- eco_sim 2026-11-09, the line stood on the labs blueprint's
        -- bot lab spot and the lab was never built there; user: "keep the area for buildings clear")
        local PB = WG and WG.ProxyBase
        for _, c in ipairs(PB and PB.keepOut or {}) do
            local dx, dz = x - c.x, z - c.z
            local d = math.sqrt(dx * dx + dz * dz)
            if d < c.r + 40 then
                if d < 1 then dx, dz, d = ax, az, 1 end
                x, z = c.x + dx / d * (c.r + 40), c.z + dz / d * (c.r + 40)
            end
        end
        Claim(frame, u.uid, CMD_MOVE, x, z)
    end
end

-- The attacking FAST group with the least value: where a new fast unit is most useful.
local function WeakestAttacker()
    local best
    for _, g in ipairs(groups) do
        if not g.slow and g.state == "attack" and g.cx and (not best or g.value < best.value) then best = g end
    end
    return best
end

-- Put a free unit straight into a group (it walks to the group's centre).
local function JoinGroup(frame, g, u)
    unitGroup[u.uid] = g.id
    g.value = g.value + u.v
    if g.slow then
        if u.slow then g.heavy = (g.heavy or 0) + u.v else g.escort = (g.escort or 0) + u.v end
    end
    if g.cx then Claim(frame, u.uid, CMD_MOVE, g.cx, g.cz) end
end

-- raid_response CONTACTS (user 2026-10-30): interceptors that met a contact far out are already close to the enemy, so they raid from
-- where they stand -- a new group while one is free, else they join the weakest attacking group -- instead of walking back to the stage.
-- Only fast ground units in no group; returns how many were taken.
function M.Adopt(frame, uids)
    local fast = {}
    for _, uid in ipairs(uids or {}) do
        local defID = combat and combat[uid]
        if defID and Alive(uid) and not unitGroup[uid] and not UQ.is_air(defID) and not IsSlow(defID) then
            local x, _, z = Spring.GetUnitPosition(uid)
            if x then fast[#fast + 1] = { uid = uid, defID = defID, x = x, z = z, hp = 1, v = Value(defID), slow = false } end
        end
    end
    if #fast == 0 then return 0 end
    if FastCount() < CFG.MAX_GROUPS then
        local g = Launch(frame, fast, false)
        Log(frame, "group #%d = %d interceptors that met a contact far out: they raid from there", g.id, #fast)
    else
        local g = WeakestAttacker()
        if not g then return 0 end
        for _, u in ipairs(fast) do JoinGroup(frame, g, u) end
        Log(frame, "%d interceptors that met a contact far out -> group #%d", #fast, g.id or 0)
    end
    return #fast
end

-- PROXY: take the `n` biggest raid groups (or a group of free units, if none is out) for the spot (x, z); (ax, az) = the unit vector from the
-- spot toward the enemy.  Groups are taken as they come for PROXY_RETASK_S; a second call moves the proxy groups to the new spot.
local proxyReq
function M.Retask(frame, n, x, z, ax, az, why)
    proxyReq = { n = n or 2, x = x, z = z, ax = ax or 1, az = az or 0, f = frame, why = why or "proxy" }
    if CFG.PROXY_DIVERT then divert = { x = x, z = z } end
    for _, g in ipairs(groups) do
        if g.state == "proxy" then g.hold, g.arrivedF, g.clearSince = proxyReq, nil, nil end
    end
    Log(frame, "PROXY: %d group(s) wanted at %d,%d (%s)", proxyReq.n, x, z, proxyReq.why)
end
-- GO (user 2026-11-08, "keep the ground units ... further out ... synced up with when the trans come in"): the proxy groups waited at the stage; now they
-- move onto the spot (x, z) itself
function M.ProxyGo(frame, x, z)
    if not proxyReq then return end
    proxyReq = { n = proxyReq.n, x = x, z = z, ax = proxyReq.ax, az = proxyReq.az, f = proxyReq.f, why = "go", wantAV = proxyReq.wantAV }
    if CFG.PROXY_DIVERT then divert = { x = x, z = z } end
    for _, g in ipairs(groups) do if g.state == "proxy" then g.hold, g.arrivedF, g.clearSince = proxyReq, nil, nil end end
    Log(frame, "PROXY GO: the proxy groups move from the stage onto the spot %d,%d", x, z)
end
-- more for the proxy (user 2026-11-08: "keep pulling raid groups in as needed to defend ... it can pull units from the main base to help get it online even
-- after it has landed"): up to n proxy groups and wantAV of value, taken / reinforced for a fresh PROXY_RETASK_S / PROXY_REINFORCE_S
local lastProxy
function M.ProxyMore(frame, n, wantAV, why)
    local r = proxyReq or lastProxy
    if not r then return end
    proxyReq = { n = n, x = r.x, z = r.z, ax = r.ax, az = r.az, f = frame, why = why or "more", wantAV = wantAV }
    for _, g in ipairs(groups) do if g.state == "proxy" then g.hold = proxyReq end end
    Log(frame, "PROXY: more -- up to %d group(s), %d value (%s)", n, wantAV or CFG.PROXY_WANT_AV, proxyReq.why)
end
-- the proxy groups raid again from where they stand (the base is lost, or it holds on its own)
function M.ReleaseProxy(frame, why, keep)
    lastProxy = keep and proxyReq or nil
    proxyReq = nil
    divert = nil
    for _, g in ipairs(groups) do
        if g.state == "proxy" then
            g.state, g.target, g.hold, g.arrivedF, g.clearSince = "attack", nil, nil, nil, nil
            Log(frame, "proxy group #%d released (%s): it raids from %d,%d with %d units", g.id, why or "-", g.cx or 0, g.cz or 0, g.n or 0)
        end
    end
end
-- { { id, n, value, cx, cz, arrivedF, clearSince, foes }, ... }
function M.ProxyGroups()
    local out = {}
    for _, g in ipairs(groups) do
        if g.state == "proxy" then
            out[#out + 1] = { id = g.id, n = g.n or 0, value = g.value or 0, cx = g.cx, cz = g.cz, arrivedF = g.arrivedF, clearSince = g.clearSince, foes = g.foes or 0 }
        end
    end
    return out
end

local function ToProxy(frame, g)
    g.state, g.hold, g.target, g.arrivedF, g.clearSince, g.proxyF = "proxy", proxyReq, nil, nil, nil, frame
    g.engage = nil
    Log(frame, "group #%d (%d units av=%d) stops raiding: proxy group for %d,%d", g.id, g.n or 0, g.value or 0, proxyReq.x, proxyReq.z)
end

-- one group a tick: the biggest raid group, else (none out) the free fast units if they are worth a launch.  Returns the free list without them.
local function FillProxy(frame, free, byGroup)
    if not proxyReq then return free end
    if CFG.PROXY_FROM_NEW then
        -- new units only: a share of the free fast units, never a raid group that is out
        local want = math.max(CFG.PROXY_NEW_AV, proxyReq.wantAV or 0)
        local pg, pv = nil, 0
        for _, g in ipairs(groups) do
            if g.state == "proxy" then
                pv = pv + (g.value or 0)
                if not pg or (g.value or 0) < (pg.value or 0) then pg = g end
            end
        end
        if pv >= want then return free end
        local take, rest, tv = {}, {}, 0
        local cut = math.floor(CFG.PROXY_NEW_SHARE * 100)
        for _, u in ipairs(free) do
            if not u.slow and pv + tv < want and (u.uid % 100) < cut then take[#take + 1] = u; tv = tv + u.v
            else rest[#rest + 1] = u end
        end
        if #take == 0 then return free end
        if pg then
            for _, u in ipairs(take) do JoinGroup(frame, pg, u) end
            Log(frame, "PROXY: %d new unit(s) av=%d -> proxy group #%d (the proxy groups av=%d of %d wanted; the raids keep the rest)", #take, tv, pg.id, pv + tv, want)
            return rest
        end
        -- no proxy group yet: launch one from new units once they are worth PROXY_NEW_MIN_AV (until then they stage as usual)
        if tv < math.min(CFG.PROXY_NEW_MIN_AV, want) then return free end
        local g = Launch(frame, take, false)
        g.n = #take
        ToProxy(frame, g)
        if byGroup then byGroup[g.id] = take end      -- this tick's lists were made before it existed (game 2026-11-09: "gone: no units left" at once)
        Log(frame, "PROXY: group #%d made of %d new unit(s) av=%d -- the raid groups keep raiding", g.id, #take, tv)
        return rest
    end
    local age = frame - proxyReq.f
    local have, pv, weakest = 0, 0, nil
    for _, g in ipairs(groups) do
        if g.state == "proxy" then
            have, pv = have + 1, pv + (g.value or 0)
            if not weakest or (g.value or 0) < (weakest.value or 0) then weakest = g end
        end
    end
    if have >= proxyReq.n or age > CFG.PROXY_RETASK_S * 30 then
        local want = proxyReq.wantAV or CFG.PROXY_WANT_AV
        if weakest and age <= CFG.PROXY_REINFORCE_S * 30 and pv < want then
            local rest, n, v = {}, 0, 0
            for _, u in ipairs(free) do
                if not u.slow and pv < want then JoinGroup(frame, weakest, u); pv, n, v = pv + u.v, n + 1, v + u.v
                else rest[#rest + 1] = u end
            end
            if n > 0 then Log(frame, "PROXY: %d new unit(s) av=%d -> proxy group #%d (the proxy groups av=%d of %d wanted)", n, v, weakest.id, pv, want) end
            return rest
        end
        return free
    end
    local best
    for _, g in ipairs(groups) do
        if g.state == "attack" and not g.slow and g.cx and (not best or (g.value or 0) > (best.value or 0)) then best = g end
    end
    if best then ToProxy(frame, best); return free end
    local fast, rest = {}, {}
    for _, u in ipairs(free) do if not u.slow then fast[#fast + 1] = u else rest[#rest + 1] = u end end
    if #fast == 0 or SumValue(fast) < CFG.LAUNCH_MIN_AV then return free end
    local g = Launch(frame, fast, false)
    g.n = #fast
    ToProxy(frame, g)
    return rest
end

-- ── Bombers ───────────────────────────────────────────────────────────────────

local function UpdateBombers(frame)
    if not bombers or isHunting() then return end
    local list, value = {}, 0
    for uid, _ in pairs(bombers) do
        if Alive(uid) then
            list[#list + 1] = uid; value = value + Value(Spring.GetUnitDefID(uid))
        end
    end
    -- let go of a finished run so the bombers return to their pads
    if frame - lastBombF == 150 then
        for _, uid in ipairs(list) do if ARMY.RoleOf(uid) == "BLOB" then ARMY.Release(uid) end end
    end
    if #list < CFG.BOMBER_MIN or frame - lastBombF < CFG.BOMB_COOLDOWN then return end
    local hx, hz = MM.Home()
    local best, bestScore
    for _, t in ipairs(EI.RaidTargets(frame)) do
        if not t.mobile and EI.ThreatAt(frame, t.x, t.z, "air") <= CFG.BOMB_AIR_MAX * value then
            local score = DamageValue(t) / (1 + Dist(hx, hz, t.x, t.z) / CFG.DIST_SCALE)
            if not bestScore or score > bestScore then best, bestScore = t, score end
        end
    end
    if not best then return end
    for _, uid in ipairs(list) do
        Claim(frame, uid, CMD_ATTACK, best.x, best.z, Alive(best.uid) and best.uid or nil)
    end
    lastBombF = frame
    local d = best.defID and UnitDefs[best.defID]
    Log(frame, "bomber run: %d bombers -> %s at (%d,%d)", #list, d and d.name or "?", best.x, best.z)
end

-- ── Entry points ──────────────────────────────────────────────────────────────

-- Call every 30 frames, after the planners that outrank this one.
-- DIRECT mode: the ground army is a stack of behaviours (CFG.ARMY_BEHAVIORS) on one behavior_host.  Orders go out through
-- army_broker (Claim), so retreat / respond still outrank them; the host's own de-duplication is off for that reason.
local armyHost, armyCtx, armyShared
local hostLogF = -99999

-- The best `k` different targets (at least DIFF_R apart), best first.  Build power NEAR AN ENEMY LAB (a nano, con or other
-- builder within LAB_BP_R of a factory) always outranks everything else: killing it starves the lab, so it is returned first
-- (t.labBP = true) whatever its distance or defence.  `avoid`: a target whose neighbourhood is skipped.  `groupValue`
-- (optional) discounts targets whose armed defence is above TARGET_DEF_MAX x the army (not for lab build power).
local function RankTargets(frame, cx, cz, k, groupValue, avoid)
    local raw = EI.RaidTargets(frame)
    local labs = {}
    for _, t in ipairs(raw) do if t.factory and not t.mobile then labs[#labs + 1] = t end end
    local list = {}
    for _, t in ipairs(raw) do
        local score = DamageValue(t) / (1 + Dist(cx, cz, t.x, t.z) / CFG.DIST_SCALE)
        if t.mobile then score = score * CFG.MOBILE_FACTOR end
        t.labBP = false
        if (t.bp or 0) > 0 and not t.factory then
            for _, l in ipairs(labs) do
                if Dist(t.x, t.z, l.x, l.z) <= CFG.LAB_BP_R then t.labBP = true; break end
            end
        end
        if t.labBP then
            score = score + 1e9
        elseif groupValue and EI.ThreatAt(frame, t.x, t.z, "ground") > CFG.TARGET_DEF_MAX * groupValue then
            score = score * CFG.DEF_PENALTY
        end
        if not (avoid and Dist(t.x, t.z, avoid.x, avoid.z) < CFG.DIFF_R) then list[#list + 1] = { t = t, s = score } end
    end
    table.sort(list, function(a, b) if a.s ~= b.s then return a.s > b.s end return (a.t.uid or 0) < (b.t.uid or 0) end)
    local out = {}
    for _, e in ipairs(list) do
        if #out >= k then break end
        local near = false
        for _, o in ipairs(out) do if Dist(e.t.x, e.t.z, o.x, o.z) < CFG.DIFF_R then near = true; break end end
        if not near then out[#out + 1] = e.t end
    end
    return out
end

local function TopTargets(frame, cx, cz, k, avoid) return RankTargets(frame, cx, cz, k, nil, avoid) end

local function NewArmyHost()
    local okH, BH = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/behavior_host.lua")
    if not (okH and BH) then Spring.Echo("[CK] behavior_host failed to load: " .. tostring(BH)); return end
    local curFrame = 0
    armyShared = {}
    armyHost = BH.New{
        cfg = { HEARTBEAT = 1, REISSUE_EPS = 0, REISSUE_GAP = 0 },     -- Claim() de-duplicates; a unit released by retreat must be re-ordered
        give = function(uid, cmd, params)
            if #params == 1 then Claim(curFrame, uid, cmd, nil, nil, params[1])
            else Claim(curFrame, uid, cmd, params[1], params[3]) end
        end,
    }
    armyCtx = {
        shared = armyShared,
        Foe = function() return MM.Foe() end,
        Clamp = function(x, z) return MM.Clamp(x, z, CFG.MARGIN) end,
        Alive = Alive,
        Log = function(frame, f, ...) Log(frame, "direct: " .. f, ...) end,
        ArmedValueNear = function(frame, x, z, r, skipUid) return ArmedValueNear(frame, x, z, r, nil, skipUid) end,
        Cluster = EnemyArmyCluster,         -- biggest recently seen enemy army cluster: x, z, value
        squad = squad,                      -- [uid] = frame it began retreating (the unit controller reads it too)
        Retreat = function(frame, uid)
            local hx, hz = MM.PointAt(0.10 * MM.Dist(), 0)
            ARMY.Claim(ARMY.PRIO.RETREAT, uid, { role = "RETREAT", cmd = CMD_MOVE, x = hx, z = hz }, frame)
        end,
        EndRetreat = function(uid) if ARMY.RoleOf(uid) == "RETREAT" then ARMY.Release(uid) end end,
        Release = function(uid) if ARMY.RoleOf(uid) == "BLOB" then ARMY.Release(uid) end end,
        Home = function() return MM.Home() end,
        AirThreatAt = function(frame, x, z) return EI.ThreatAt(frame, x, z, "air") end,
        Hunting = function() return isHunting() end,
        Rank = RankTargets,                 -- Rank(frame, cx, cz, k, groupValue, avoid) -> k different targets, lab build power first
        TopTargets = TopTargets,
        Commander = function(frame, value, keeping) return CommanderTarget(frame, value, keeping) end,
        ThreatAt = function(frame, x, z) return EI.ThreatAt(frame, x, z, "ground") end,
    }
    for _, name in ipairs(CFG.ARMY_BEHAVIORS) do armyHost:Use(name) end
    for _, name in ipairs(CFG.BOMBER_BEHAVIORS) do armyHost:Use(name) end
    local parts = {}
    for _, name in ipairs(CFG.ARMY_BEHAVIORS) do
        local b = armyHost.reg[name]
        local cfg = {}
        for k, v in pairs(b and b.cfg or {}) do cfg[k] = v end
        for k, v in pairs(CFG.ARMY_BEHAVIOR_CFG[name] or {}) do cfg[k] = v end
        parts[#parts + 1] = name .. (b and b.Describe and (" (" .. b.Describe(cfg) .. ")") or "")
    end
    Spring.Echo("[CK] army behaviour stack: " .. table.concat(parts, " > "))
    armyHost.setFrame = function(f) curFrame = f end
end

-- Run the army stack over `ground`; units that left the list are dropped from the host.
local function RunArmyBehaviors(frame, ground)
    if not armyHost then NewArmyHost() end
    if not armyHost then return end
    armyHost.setFrame(frame)
    local present = {}
    if CFG.DIRECT then
        for _, u in ipairs(ground) do
            present[u.uid] = true
            if not armyHost:Has(u.uid) then armyHost:Assign(u.uid, CFG.ARMY_BEHAVIORS, CFG.ARMY_BEHAVIOR_CFG) end
        end
    end
    if #CFG.BOMBER_BEHAVIORS > 0 and bombers then
        for uid in pairs(bombers) do
            if Alive(uid) then
                present[uid] = true
                if not armyHost:Has(uid) then armyHost:Assign(uid, CFG.BOMBER_BEHAVIORS, CFG.BOMBER_BEHAVIOR_CFG) end
            end
        end
    end
    for uid in pairs(armyHost.units) do if not present[uid] then armyHost:Remove(uid) end end
    local acted = armyHost:Update(frame, armyCtx)
    if frame - hostLogF >= 900 then
        hostLogF = frame
        local by, n = {}, 0
        for _, name in pairs(acted) do by[name] = (by[name] or 0) + 1; n = n + 1 end
        local parts = {}
        local order = {}
        for _, name in ipairs(CFG.ARMY_BEHAVIORS) do order[#order + 1] = name end
        for _, name in ipairs(CFG.BOMBER_BEHAVIORS) do order[#order + 1] = name end
        for _, name in ipairs(order) do if by[name] then parts[#parts + 1] = name .. " " .. by[name] end end
        local sh = armyShared
        Log(frame, "direct jobs: %d units | %s | army av=%d, enemy av at target=%d", n, table.concat(parts, ", "),
            sh.total or 0, sh.enemyV or 0)
    end
end

-- STAGE_DYNAMIC (CFG): the stage fraction for this tick -- forward while our ground army outvalues the enemy's, back while it does not,
-- and back again while a strong enemy group stands near the stage spot.  Without STAGE_DYNAMIC it is STAGE_FRAC.
local stageDeaths = {}       -- STAGE_DYNAMIC CREEP: our units' deaths { x, z, f } (last minute)
local function StageFrac(frame)
    local D = CFG.STAGE_DYNAMIC
    if not D then return CFG.STAGE_FRAC end
    -- CREEP (2026-11-24, user: "stage them on the enemy side of the map not at home.  You would just dynamically bring it up and back as you can ...
    -- pull the stage back if units are dying in it"): the stage walks toward the enemy STEP every EVERY frames while it is quiet, and steps back
    -- BACK when DEATH_N+ of our units died within DEATH_R of it in the last DEATH_S, or the enemy armed value within THREAT_R is over THREAT_FRAC x
    -- what stands there (at least MIN_V).  Between MIN and MAX of the way.
    if D.CREEP then
        if dynStage.frac and frame - dynStage.f < (D.EVERY or 300) then return dynStage.frac end
        dynStage.f = frame
        local frac = dynStage.frac or (D.MIN or CFG.STAGE_FRAC)
        if not (MM.Ready and MM.Ready()) then dynStage.frac = frac; return frac end
        local sx, sz = MM.PointAt(frac * MM.Dist(), 0)
        local R = D.DEATH_R or 1200
        local dead, keep = 0, {}
        for _, e in ipairs(stageDeaths) do
            if frame - e.f <= 1800 then keep[#keep + 1] = e end
            if frame - e.f <= (D.DEATH_S or 30) * 30 and Dist(e.x, e.z, sx, sz) <= R then dead = dead + 1 end
        end
        stageDeaths = keep
        local threat = SteerValueNear(frame, sx, sz, D.THREAT_R or 1500)
        local standing = math.max(D.MIN_V or 1500, stageAV or 0)
        local why
        local new = frac
        if dead >= (D.DEATH_N or 3) then
            new, why = frac - (D.BACK or 0.1), string.format("%d of our units died within %d of it in %ds", dead, R, D.DEATH_S or 30)
        elseif threat > (D.THREAT_FRAC or 0.5) * standing then
            new, why = frac - (D.BACK or 0.1), string.format("enemy armed value %d near it vs %d standing", threat, standing)
        else
            new, why = frac + (D.STEP or 0.05), "quiet"
        end
        new = math.max(D.MIN or CFG.STAGE_FRAC, math.min(D.MAX or 0.6, new))
        if math.abs(new - frac) > 1e-6 then Log(frame, "stage %.2f -> %.2f of the way to the enemy (%s)", frac, new, why) end
        dynStage.frac, dynStage.why = new, why
        return new
    end
    if dynStage.frac and frame - dynStage.f < (D.EVERY or 300) then return dynStage.frac end
    dynStage.f = frame
    local own = 0
    for uid, defID in pairs(combat or {}) do
        if Alive(uid) and not UQ.is_air(defID) then own = own + Value(defID) end
    end
    local enemy = (EI and EI.GroundValue and EI.GroundValue(frame)) or 0
    local r = enemy > 0 and own / enemy or 10
    local lo, hi, step = D.MIN or 0.15, D.MAX or CFG.STAGE_FRAC, D.STEP or 0.05
    local rl, rh = D.R_LOW or 0.7, D.R_HIGH or 1.5
    local t = math.max(0, math.min(1, (r - rl) / math.max(0.01, rh - rl)))
    local frac = math.floor((lo + (hi - lo) * t) / step + 0.5) * step
    frac = math.max(lo, math.min(hi, frac))
    local why = string.format("ground army %.0f vs enemy %.0f (%.2fx)", own, enemy, r)
    if EI and EI.Groups and MM.Ready() then
        local gs = EI.Groups(frame, 600, D.THREAT_AGE or 1800)
        while frac > lo do
            local sx, sz = MM.PointAt(frac * MM.Dist(), 0)
            local near = 0
            for _, g in ipairs(gs) do
                if (g.armedValue or 0) > 0 and Dist(g.x, g.z, sx, sz) <= (D.THREAT_R or 1500) then near = near + g.armedValue end
            end
            if near <= (D.THREAT_FRAC or 0.5) * own then break end
            why = why .. string.format("; enemy %.0f near the stage at %.2f", near, frac)
            frac = math.max(lo, frac - step)
        end
    end
    if frac ~= dynStage.frac then
        Log(frame, "stage %.2f -> %.2f of the way to the enemy: %s", dynStage.frac or CFG.STAGE_FRAC, frac, why)
    end
    dynStage.frac, dynStage.why = frac, why
    return frac
end

ESC.spreadQ, ESC.spreadN = {}, 0      -- SPREAD_GROUPS state (on ESC: M.Update is at Lua 5.1's 60-upvalue limit)
-- SPREAD_GROUPS: the attack groups queued by the last M.Update, run when due (a group that ended meanwhile is skipped; dead units are left out)
function M.Step(frame)
    if #ESC.spreadQ == 0 then return end
    local i = 1
    while i <= #ESC.spreadQ do
        local e = ESC.spreadQ[i]
        if frame >= e.due then
            table.remove(ESC.spreadQ, i)
            local g = e.g
            if byId[g.id] == g and g.state == "attack" then
                local live = {}
                for _, u in ipairs(e.list) do
                    local x, _, z = Spring.GetUnitPosition(u.uid)
                    if x then u.x, u.z = x, z; live[#live + 1] = u end
                end
                UpdateAttack(frame, g, live)
            end
        else
            i = i + 1
        end
    end
end

function M.Update(frame)
    if not (MM and ARMY and EI and MM.Ready()) then return end
    ESC.spreadN = 0
    for _, e in ipairs(ESC.spreadQ) do                  -- (a group still queued from the last planning frame runs now: never skipped)
        local g = e.g
        if byId[g.id] == g and g.state == "attack" then UpdateAttack(frame, g, e.list) end
    end
    for k = #ESC.spreadQ, 1, -1 do ESC.spreadQ[k] = nil end
    if CFG.FOCUS_FIRE then ESC.FocusSweep(frame) end

    -- The enemy's start is usually unreadable, so the foe is a mirror guess until a scout sights it
    -- (map_model.lua), and on this map the guess is thousands of elmos off.  The stage follows the
    -- foe, and no group leaves on a guess.
    local fx, fz = MM.Foe()
    local src = MM.FoeSource()
    local wantFrac = (mode == "hold") and CFG.HOLD_STAGE_FRAC or StageFrac(frame)
    if not stageX or Dist(fx, fz, foeSeenX, foeSeenZ) > 300 or src ~= foeSeenSrc or wantFrac ~= stageFrac then
        foeSeenX, foeSeenZ, foeSeenSrc, stageFrac = fx, fz, src, wantFrac
        stageX, stageZ = MM.PointAt(wantFrac * MM.Dist(), 0)
        stageX, stageZ = MM.Clamp(stageX, stageZ, CFG.MARGIN)
        Log(frame, "stage point (%d,%d), foe (%d,%d) via %s", stageX, stageZ, fx, fz, tostring(src))
    end
    local foeKnown = src ~= "mirror" or frame >= CFG.BLIND_DIVE_FRAME or CFG.BLIND_LAUNCH
    if frame - lastPruneF >= 900 then
        lastPruneF = frame
        local keep = {}
        for _, e in ipairs(tradeLog) do if frame - e.f <= 2 * CFG.TRADE_WINDOW then keep[#keep + 1] = e end end
        tradeLog = keep
    end

    local P = M.prof
    local pt, pm
    if P then pt, pm = P.Begin() end
    UpdateAirPressure(frame)
    GroupScouts(frame)
    local ground, air = Members()
    if P then P.End("ca/members", pt, pm); pt, pm = P.Begin() end
    if CFG.DIRECT or #CFG.BOMBER_BEHAVIORS > 0 then RunArmyBehaviors(frame, ground) end
    if CFG.DIRECT then ground = {} end       -- nothing is left for the group logic
    UpdateSquads(frame, ground)

    -- who belongs where
    local byGroup, free = {}, {}
    for _, u in ipairs(ground) do
        if not squad[u.uid] then
            local gid = unitGroup[u.uid]
            if gid and byId[gid] then
                local l = byGroup[gid]
                if not l then l = {}; byGroup[gid] = l end
                l[#l + 1] = u
            else
                unitGroup[u.uid] = nil
                free[#free + 1] = u
            end
        end
    end

    free = FillProxy(frame, free, byGroup)
    local snapshot = {}      -- groups can be removed while updating
    for i, g in ipairs(groups) do snapshot[i] = g end
    for _, g in ipairs(snapshot) do
        local list = byGroup[g.id] or {}
        if g.state == "attack" and mode == "hold" then EndGroup(frame, g, "hold", #list) end
        if g.state == "attack" and (CFG.SPREAD_STRIDE or 0) > 0 then
            ESC.spreadN = ESC.spreadN + 1
            ESC.spreadQ[#ESC.spreadQ + 1] = { due = frame + ESC.spreadN * CFG.SPREAD_STRIDE, g = g, list = list }
        elseif g.state == "attack" then UpdateAttack(frame, g, list)
        elseif g.state == "proxy" then UpdateHold(frame, g, list)
        else UpdateFall(frame, g, list) end
    end

    if P then P.End("ca/groups", pt, pm); pt, pm = P.Begin() end
    -- Units in no group.
    --  1. The slow group (if out) takes every free slow unit, and tops itself up with fast units
    --     only until they are SLOW_ESCORT_SHARE of its slow value -- enough mass, no more.
    local rest = {}
    local slowG = SlowGroup()
    if slowG then
        local fast = {}
        for _, u in ipairs(free) do
            if u.slow then JoinGroup(frame, slowG, u) else fast[#fast + 1] = u end
        end
        local want = CFG.SLOW_ESCORT_SHARE * (slowG.heavy or 0)
        table.sort(fast, function(a, b)
            return Dist(a.x, a.z, slowG.cx or stageX, slowG.cz or stageZ)
                 < Dist(b.x, b.z, slowG.cx or stageX, slowG.cz or stageZ)
        end)
        for _, u in ipairs(fast) do
            if (slowG.escort or 0) + u.v <= want + 0.5 * u.v then JoinGroup(frame, slowG, u)
            else rest[#rest + 1] = u end
        end
    else
        rest = free
    end

    --  holdHome (unit_runtime HOLD_HOME): a ground raid is on the base -- new production is not added to the groups or sent to the stage; it stays where it is (role nil), which
    --  raid_response answers with (units inside a group never respond)
    if holdHomeFn and holdHomeFn() then rest = {} end

    --  JOIN_SAFE: free units join the nearest attack group they can reach safely, at once; only the rest go to the stage (a new group)
    if CFG.JOIN_SAFE and #rest > 0 then
        local J = CFG.JOIN_SAFE
        local att = {}
        for _, g in ipairs(groups) do if g.state == "attack" and g.cx and not g.slow then att[#att + 1] = g end end
        if J.MIN_GROUPS and FastCount() < J.MIN_GROUPS then att = {} end          -- MIN_GROUPS: the free units make the next group
        if J.MAX_GROUP_AV and FastCount() < CFG.MAX_GROUPS + (CFG.WAVE_OVER_MAX or 0) then  -- MAX_GROUP_AV: a full squad takes no joins (room for a new one)
            local keepAtt = {}
            for _, g in ipairs(att) do if (g.coreValue or g.value or 0) < J.MAX_GROUP_AV then keepAtt[#keepAtt + 1] = g end end
            att = keepAtt
        end
        if #att > 0 then
            local cell = J.CELL or 800
            local buckets, order, keep = {}, {}, {}
            for _, u in ipairs(rest) do
                if u.slow then keep[#keep + 1] = u
                else
                    local k = math.floor(u.x / cell) .. ":" .. math.floor(u.z / cell)
                    local b = buckets[k]
                    if not b then b = { units = {}, v = 0, x = 0, z = 0 }; buckets[k] = b; order[#order + 1] = k end
                    b.units[#b.units + 1] = u; b.v = b.v + u.v; b.x = b.x + u.x; b.z = b.z + u.z
                end
            end
            table.sort(order)
            local nJoin, nStay, worstBlock = 0, 0, 0
            for _, k in ipairs(order) do
                local b = buckets[k]
                b.x, b.z = b.x / #b.units, b.z / #b.units
                if J.BALANCE then
                    table.sort(att, function(p, q)
                        local vp, vq = p.coreValue or p.value or 0, q.coreValue or q.value or 0
                        if vp ~= vq then return vp < vq end
                        return Dist(b.x, b.z, p.cx, p.cz) < Dist(b.x, b.z, q.cx, q.cz)
                    end)
                else
                    table.sort(att, function(p, q) return Dist(b.x, b.z, p.cx, p.cz) < Dist(b.x, b.z, q.cx, q.cz) end)
                end
                local best, worstSeen
                for gi, g in ipairs(att) do
                    if gi > (J.MAX_TRY or 99) then break end                      -- (MAX_TRY: the first few groups only -- each check is ~17 samples)
                    local th = PathThreat(frame, b.x, b.z, g.cx, g.cz)
                    if th <= (J.SAFE_FRAC or 0.5) * b.v + (J.ABS or 150) then best = g; break end
                    worstSeen = math.max(worstSeen or 0, th)
                end
                if best then
                    for _, u in ipairs(b.units) do JoinGroup(frame, best, u) end
                    nJoin = nJoin + #b.units
                else
                    for _, u in ipairs(b.units) do keep[#keep + 1] = u end
                    nStay = nStay + #b.units
                    worstBlock = math.max(worstBlock, worstSeen or 0)
                end
            end
            if nStay > 0 then blockV, blockF = worstBlock, frame end
            rest = keep
            if (nJoin > 0 or nStay > 0) and frame - (joinLogF or -99999) >= 450 then
                joinLogF = frame
                Log(frame, "join: %d free units joined groups on a safe way, %d have none (they gather for a new group; worst blocker %d)", nJoin, nStay,
                    nStay > 0 and worstBlock or 0)
            end
        end
    end

    --  2. With all MAX_GROUPS fast groups out, a fast unit goes straight to the weakest of them.
    local toStage = rest
    local blockedNow = CFG.JOIN_SAFE and frame - blockF <= (CFG.JOIN_SAFE.BLOCK_MEMORY or 300)
    if massHold then
        -- goal MASS: everything new gathers at the stage for one launch (no trickle into the groups out)
    elseif blockedNow then
        -- JOIN_SAFE: what is left could not reach a group safely -- it gathers and pushes as a new group (below)
    elseif FastCount() >= CFG.MAX_GROUPS and WeakestAttacker() and CFG.BATCH_REINFORCE then
        -- BATCH_REINFORCE: they gather at the stage; once the fast ones there are worth a group, they go together
        local staged, sv = {}, 0
        for _, u in ipairs(rest) do
            if not u.slow and Dist(u.x, u.z, stageX, stageZ) <= CFG.STAGE_JOIN_R then staged[#staged + 1] = u; sv = sv + u.v end
        end
        local bg = WeakestAttacker()
        if bg and CFG.MAX_WAIT_JOIN_R and Dist(bg.cx or stageX, bg.cz or stageZ, stageX, stageZ) > CFG.MAX_WAIT_JOIN_R then bg = nil end   -- (no walk to a far group)
        if #staged > 0 and bg and sv >= math.max(CFG.LAUNCH_MIN_AV, ProdMin(1)) then
            local g = bg
            local joined = {}
            for _, u in ipairs(staged) do JoinGroup(frame, g, u); joined[u.uid] = true end
            toStage = {}
            for _, u in ipairs(rest) do if not joined[u.uid] then toStage[#toStage + 1] = u end end
            Log(frame, "batch of %d reinforcements (%d value) -> group #%d", #staged, sv, g.id or 0)
        end
    elseif FastCount() >= CFG.MAX_GROUPS and WeakestAttacker() then
        toStage = {}
        for _, u in ipairs(rest) do
            local g = (not u.slow) and WeakestAttacker() or nil
            if not g then toStage[#toStage + 1] = u else JoinGroup(frame, g, u) end
        end
    end
    SendToStage(frame, toStage)

    --  3. The rest wait at the stage.  Slow units there start the slow group; fast ones start fast
    --     groups by the stage-av / reinforce-av rule.  Slow units still walking in do not hold the
    --     fast groups back (they crawl; the fast groups would never leave).
    local stagedFast, stagedSlow, slowAV = {}, {}, 0
    stageAV, reinforceAV = 0, 0
    for _, u in ipairs(toStage) do
        local atStage = Dist(u.x, u.z, stageX, stageZ) <= CFG.STAGE_JOIN_R
        if u.slow then
            if atStage then stagedSlow[#stagedSlow + 1] = u; slowAV = slowAV + u.v end
        elseif atStage then
            stagedFast[#stagedFast + 1] = u; stageAV = stageAV + u.v
        else
            reinforceAV = reinforceAV + u.v
        end
    end
    if mode ~= "hold" and not HasSlowGroup() and foeKnown and slowAV >= math.max(CFG.SLOW_MIN_AV, ProdMin(CFG.SLOW_PROD_FRAC)) then
        -- the escorts: the fast units nearest the stage, up to the share of the slow value
        local want = CFG.SLOW_ESCORT_SHARE * slowAV
        local picked, have = {}, 0
        table.sort(stagedFast, function(a, b)
            return Dist(a.x, a.z, stageX, stageZ) < Dist(b.x, b.z, stageX, stageZ)
        end)
        for _, u in ipairs(stagedFast) do
            if have + u.v > want + 0.5 * u.v then break end
            picked[#picked + 1] = u; have = have + u.v
        end
        if have >= CFG.SLOW_ESCORT_WAIT * want or slowAV >= CFG.SLOW_FORCE_MULT * CFG.SLOW_MIN_AV then
            local members = {}
            for _, u in ipairs(stagedSlow) do members[#members + 1] = u end
            local taken = {}
            for _, u in ipairs(picked) do members[#members + 1] = u; taken[u.uid] = true end
            local remain = {}
            for _, u in ipairs(stagedFast) do
                if not taken[u.uid] then remain[#remain + 1] = u else stageAV = stageAV - u.v end
            end
            stagedFast = remain
            Launch(frame, members, true)
        elseif frame - lastWaitLog >= CFG.WAIT_LOG_EVERY then
            lastWaitLog = frame
            Log(frame, "slow group waiting for escorts: slow av=%d, fast escorts av=%d of %d wanted", slowAV, have, want)
        end
    end
    local minAV, ratio = CFG.LAUNCH_MIN_AV, CFG.LAUNCH_RATIO
    local e = CFG.EARLY_LAUNCH
    if e then
        if frame <= e.f0 then minAV = e.av0
        elseif frame >= e.f1 then minAV = e.av1
        else minAV = e.av0 + (e.av1 - e.av0) * (frame - e.f0) / (e.f1 - e.f0) end
        if CFG.LAUNCH_RATIO_EARLY and frame < e.f1 then ratio = CFG.LAUNCH_RATIO_EARLY end
    end
    minAV = math.max(minAV, ProdMin(1))        -- LAUNCH_PROD_S: at least that many seconds of army production
    -- LAUNCH_MAX_WAIT_S: nobody waits at the stage longer than this (not while the goal holds a mass, nor in hold mode)
    if #stagedFast == 0 then stageWaitF = nil elseif not stageWaitF then stageWaitF = frame end
    if CFG.LAUNCH_MAX_WAIT_S and not massHold and mode ~= "hold" and foeKnown and stageWaitF and #stagedFast > 0
       and frame - stageWaitF >= CFG.LAUNCH_MAX_WAIT_S * 30 then
        stageWaitF = nil
        local small = CFG.LAUNCH_MAX_WAIT_MIN_AV and stageAV < CFG.LAUNCH_MAX_WAIT_MIN_AV
        local joinG = (not blockedNow) and WeakestAttacker() or nil
        if joinG and CFG.MAX_WAIT_JOIN_R and Dist(joinG.cx or stageX, joinG.cz or stageZ, stageX, stageZ) > CFG.MAX_WAIT_JOIN_R then joinG = nil end
        if small and not joinG then
            stageWaitF = frame - (CFG.LAUNCH_MAX_WAIT_S - 5) * 30            -- too few for a group and none out to join: look again in 5 s
        elseif not small and (FastCount() < CFG.MAX_GROUPS or (not joinG and CFG.WAVE_OVER_MAX and FastCount() < CFG.MAX_GROUPS + CFG.WAVE_OVER_MAX)) then
            Log(frame, "max wait %ds: %d units (av=%d) launch as a group", CFG.LAUNCH_MAX_WAIT_S, #stagedFast, stageAV)
            Launch(frame, stagedFast, false)
        else
            local g = joinG
            if g then
                for _, u in ipairs(stagedFast) do JoinGroup(frame, g, u) end
                Log(frame, "max wait %ds: %d units (av=%d) join group #%d", CFG.LAUNCH_MAX_WAIT_S, #stagedFast, stageAV, g.id or 0)
            end
        end
        stagedFast, stageAV = {}, 0
    end
    -- JOIN_SAFE: blocked units push through as a new group once they beat the blocker (no 20 s wait)
    if blockedNow and not massHold and mode ~= "hold" and foeKnown and #stagedFast > 0 then
        local J = CFG.JOIN_SAFE
        local need = math.max(J.PUSH_MIN_AV or 600, (J.PUSH_RATIO or 1.3) * blockV)
        if stageAV >= need and FastCount() < CFG.MAX_GROUPS + (CFG.WAVE_OVER_MAX or 0) then
            Log(frame, "blocked units push through: %d units av=%d vs blocker %d -- a new group", #stagedFast, stageAV, blockV)
            Launch(frame, stagedFast, false)
            stagedFast, stageAV, stageWaitF = {}, 0, nil
        end
    end
    if massHold and frame - lastWaitLog >= CFG.WAIT_LOG_EVERY and stageAV > 0 then
        lastWaitLog = frame
        Log(frame, "MASS: holding the launch, stage av=%d, reinforcing av=%d (%s)", stageAV, reinforceAV, tostring(massWhy or "-"))
    end
    -- (goal MASS released: the stage goes as one group even with MAX_GROUPS out)
    if not massHold and massWhy and stageAV >= minAV and #stagedFast >= CFG.MIN_GROUP_UNITS and foeKnown and mode ~= "hold" then
        Log(frame, "MASS: launch of the gathered army, stage av=%d (%s)", stageAV, tostring(massWhy))
        massWhy = nil
        Launch(frame, stagedFast, false)
    elseif not massHold and mode ~= "hold" and FastCount() < CFG.MAX_GROUPS and foeKnown and stageAV >= minAV
       and #stagedFast >= CFG.MIN_GROUP_UNITS and not (launchGateFn and launchGateFn(frame, #stagedFast)) then
        if stageAV >= ratio * reinforceAV or stageAV >= CFG.LAUNCH_FORCE_AV then
            Launch(frame, stagedFast, false)
        elseif frame - lastWaitLog >= CFG.WAIT_LOG_EVERY then
            lastWaitLog = frame
            Log(frame, "waiting for reinforcements: stage av=%d, reinforcing av=%d (needs %.1fx)",
                stageAV, reinforceAV, ratio)
        end
    end

    -- fighters escort the biggest attacking group, else wait at the stage
    local escort
    for _, g in ipairs(groups) do
        if g.state == "attack" and g.cx and (not escort or g.value > escort.value) then escort = g end
    end
    local postX, postZ
    if CFG.FIGHTER_POST then postX, postZ = M.FighterPost(frame) end
    -- FIGHTER_RESPOND: the attacking groups with enemy air-to-ground units near them (AIR_PRESSURE), worst first
    local hot
    if CFG.FIGHTER_RESPOND and CFG.AIR_PRESSURE then
        for _, g in ipairs(groups) do
            if g.state == "attack" and g.cx and g.airThreat and frame - airP.checkF <= 90 then hot = hot or {}; hot[#hot + 1] = g end
        end
        if hot then table.sort(hot, function(a, b) return (a.airNear or 0) > (b.airNear or 0) end) end
    end
    -- TIME_DEF FIGHTER_ESCORT: with no air pressure, fighters FIGHT over the attacking group deepest toward the enemy where the air threat is low
    local deep
    if CFG.TIME_DEF and CFG.TIME_DEF.FIGHTER_ESCORT and not hot then
        local fx2, fz2 = MM.Foe()
        for _, g in ipairs(groups) do
            if g.state == "attack" and g.cx and g.target and EI.ThreatAt(frame, g.cx, g.cz, "air") < (CFG.TIME_DEF.ESCORT_AA_MAX or 300)
               and (not deep or Dist(g.cx, g.cz, fx2, fz2) < Dist(deep.cx, deep.cz, fx2, fz2)) then deep = g end
        end
    end
    local nFight = 0
    for _, u in ipairs(air) do
        if UQ.is_dedicated_aa(u.defID) then
            if deep then
                Claim(frame, u.uid, CMD_FIGHT, deep.cx, deep.cz)
            elseif hot then
                nFight = nFight + 1
                local g = hot[(nFight - 1) % #hot + 1]
                Claim(frame, u.uid, CMD_FIGHT, g.cx, g.cz)
            elseif postX then Claim(frame, u.uid, CMD_FIGHT, postX, postZ)
            elseif escort then Claim(frame, u.uid, CMD_MOVE, escort.cx, escort.cz)
            else Claim(frame, u.uid, CMD_MOVE, stageX, stageZ) end
        end
    end

    if P then P.End("ca/free", pt, pm); pt, pm = P.Begin() end
    if #CFG.BOMBER_BEHAVIORS == 0 then UpdateBombers(frame) end
    if P then P.End("ca/bombers", pt, pm) end

    if frame % 1800 == 900 and (totals.launches > 0 or stageAV > 0) then
        Log(frame, "totals: launches=%d kills=%d bp=%d value=%d | lost %d units/%d value | groups=%d stage av=%d reinforcing av=%d",
            totals.launches, totals.kills, totals.killBP, totals.killValue, totals.lostUnits,
            totals.lostValue, #groups, stageAV, reinforceAV)
    end
end

-- A unit died.  Ours in a group are the cost; an enemy build-power / eco / factory kill near an
-- attacking group is the result.
function M.OnDestroyed(uid, defID, isMine, frame, x, z)
    if isMine and x and CFG.STAGE_DYNAMIC and CFG.STAGE_DYNAMIC.CREEP and not UQ.is_air(defID) then stageDeaths[#stageDeaths + 1] = { x = x, z = z, f = frame } end
    if isMine then
        local g = byId[unitGroup[uid]]
        if g and g.state == "attack" then
            local v = Value(defID)
            totals.lostUnits = totals.lostUnits + 1
            totals.lostValue = totals.lostValue + math.floor(v)
            g.lostV = (g.lostV or 0) + v
            g.losses = g.losses or {}
            g.losses[#g.losses + 1] = { f = frame or 0, v = v }
            tradeLog[#tradeLog + 1] = { f = frame or 0, killed = 0, lost = v }
        end
        unitGroup[uid], squad[uid] = nil, nil
        return
    end
    -- the trade (any enemy unit, army included) goes to the nearest attacking group within KILL_R
    if x then
        local nearG, nd
        for _, g in ipairs(groups) do
            if g.state == "attack" and g.cx then
                local d = Dist(x, z, g.cx, g.cz)
                if d <= CFG.KILL_R and (not nd or d < nd) then nearG, nd = g, d end
            end
        end
        if nearG then
            local v = Value(defID)
            nearG.killV = (nearG.killV or 0) + v
            tradeLog[#tradeLog + 1] = { f = frame or 0, killed = v, lost = 0 }
        end
    end
    -- Only what a group (or a bomber run) was actually near counts: the end-of-match commander
    -- self-destruct chain-kills a whole base and is not a result of the attack.
    local bombing = (frame - lastBombF) <= 600
    if not bombing then
        local near = false
        for _, g in ipairs(groups) do
            if g.state == "attack" and g.cx and (not x or Dist(x, z, g.cx, g.cz) <= CFG.KILL_R) then
                near = true; break
            end
        end
        if not near then return end
    end
    local c = EI and EI.Class and defID and EI.Class(defID)
    if c and (c.bp > 0 or c.factory or c.builder or c.eco) then
        totals.kills = totals.kills + 1
        totals.killBP = totals.killBP + math.floor(c.bp)
        totals.killValue = totals.killValue + math.floor(c.value)
        Log(frame, "KILL %s bp=%d value=%d (running: %d kills, %d bp)", UnitDefs[defID].name,
            c.bp, c.value, totals.kills, totals.killBP)
    end
end

-- (speed refactor 2026-11-25) PROFILING ONLY: with M.prof set (unit_runtime, METALBOT_LUAPROF / the luaprof flag) the hot helpers are
-- re-bound to timed wrappers ("ca/fn/<name>" tags; nested calls count in both).  Nothing changes when the profiler is off.
function M.ProfWrap()
    local P = M.prof
    if not P or M.profWrapped then return end
    M.profWrapped = true
    local function fin(tag, t0, m0, ...) P.End(tag, t0, m0); return ... end
    local function W(tag, f) return function(...) local t0, m0 = P.Begin(); return fin(tag, t0, m0, f(...)) end end
    PickTarget = W("ca/fn/PickTarget", PickTarget)
    DefenceInTime = W("ca/fn/DefenceInTime", DefenceInTime)
    CommanderTarget = W("ca/fn/CommanderTarget", CommanderTarget)
    ForwardCore = W("ca/fn/ForwardCore", ForwardCore)
    Engage = W("ca/fn/Engage", Engage)
    SetTargets = W("ca/fn/SetTargets", SetTargets)
    EnemyArmyCluster = W("ca/fn/EnemyArmyCluster", EnemyArmyCluster)
    LegPoint = W("ca/fn/LegPoint", LegPoint)
    FlankPoint = W("ca/fn/FlankPoint", FlankPoint)
    FlankTarget = W("ca/fn/FlankTarget", FlankTarget)
    ArmedValueNear = W("ca/fn/ArmedValueNear", ArmedValueNear)
    SteerValueNear = W("ca/fn/SteerValueNear", SteerValueNear)
    PathThreat = W("ca/fn/PathThreat", PathThreat)
    LocalThreat = W("ca/fn/LocalThreat", LocalThreat)
    ArmedList = W("ca/fn/ArmedList", ArmedList)
    SteerList = W("ca/fn/SteerList", SteerList)
    Defenders = W("ca/fn/Defenders", Defenders)
    RankTargets = W("ca/fn/RankTargets", RankTargets)
    BPTargets = W("ca/fn/BPTargets", BPTargets)
    UpdateSquads = W("ca/fn/UpdateSquads", UpdateSquads)
    GroupScouts = W("ca/fn/GroupScouts", GroupScouts)
    UpdateAirPressure = W("ca/fn/UpdateAirPressure", UpdateAirPressure)
    if ESC.Sweep then ESC.Sweep = W("ca/esc/Sweep", ESC.Sweep) end
    if ESC.Focus then ESC.Focus = W("ca/esc/Focus", ESC.Focus) end
    if ESC.Update then ESC.Update = W("ca/esc/Update", ESC.Update) end
    if ESC.Route then ESC.Route = W("ca/esc/Route", ESC.Route) end
    if ESC.FocusSweep then ESC.FocusSweep = W("ca/esc/FocusSweep", ESC.FocusSweep) end
end

return M
