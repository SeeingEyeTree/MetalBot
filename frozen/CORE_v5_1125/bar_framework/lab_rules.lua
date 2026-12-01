-- bar_framework/lab_rules.lua
-- The lab controller's rules (RAID_BOT's, moved here unchanged on 2026-10-16): which unit each idle lab makes, in priority order --
-- the spine's own queue, ring radar, saviors, the defence floor (fighters / Shurikens / defenders), a rush answer, scouts, rez
-- bots, the radar plane, bombers, the army the stance picks, Dragons on a floating bank, and the home guard.  The queue mechanics
-- are lab_broker's; this file says WHAT each lab should make.
--
-- A bot's lab_controller.lua is now only the widget's GetInfo plus
--     local LAB = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/lab_rules.lua")
--     LAB.Install(widget, WG, { <overrides> })
-- Install adds the widget callbacks to `widget` and reads the global WG that is passed in (a VFS.Include'd file does not see
-- the widget's own WG, which in --server single is a per-team shim).
--
-- Overrides (K): every scalar listed in M.TUNABLES (the numbers and the three unit names below), plus the tables ARMY_PICKS,
-- BLACKLIST, NOT_SCOUTS, GUARD_NAMES, RAID, RR (see the merge block before widget:Initialize).  An absent key keeps RAID_BOT's
-- value, so Install(widget, WG, {}) is RAID_BOT's lab controller.  `false` is a valid override; `nil` is not (it means absent).
--
-- NOT yet configurable: Cortex unit names written inline in the rules (corbw Shuriken, corape Wasp, corveng fighter, corhurc and
-- corshad bombers, corawac Hawk, cormabm Savior, corcrwh Dragon).  Role names now come from roles.lua (C4).
-- Everything below the merge block is RAID_BOT's lab_controller.lua, edited only where marked.

local M = {}

M.TUNABLES = { "VCHEAP_UNIT", "AA_STANDING", "AA_STANDING_FRAME", "SCOUTS_FIRST", "ARMY_QUEUE_MIN", "AA_FLOOR_BASE", "AIR_SCOUTS_EARLY", "SPINE_CON_FIRST", "SPINE_CON_PRIO", "BUDGET_FREE_BANK", "BUDGET_FREE_FRAC", "AA_FLOOR_MAX", "AA_FLOOR_PER_BOMBER", "AIR_RUSH", "AIR_RUSH_DEPTH", "AIR_RUSH_MULT", "SINK", "SPINE_DECOYS", "SINK_DEPTH", "DECOY_UNIT", "DECOY_SPEND", "DECOY_METAL_RATE", "DECOY_MIN", "DECOY_PER_LAB", "DECOY_ORDER_TTL", "DECOY_FROM_SPINE", "DECOY_LAB_DEPTH", "AA_VALUE_RATIO", "AIRLAB_FIGHTERS", "AIR_ALARM_MIN", "AIR_ALARM_PER_BOMBER", "AIR_PRESSURE_FIGHTERS", "SPINE_AIR_LAB", "BLOCK_AIR_STANCE", "RAMP_AIR_LABS", "SPINE_AIR_FROM", "SPINE_AIR_DEMAND_S", "COVER_AIR_RAID", "AIR_ALARM_TTL", "BOMBER_TARGET", "BUDGET_CAP_SECONDS", "BUDGET_FREE_FILL", "DEFENDER_ENEMY_RATIO", "DEFENDER_MAX", "DEFENDER_TARGET", "DRAGON_FLOAT_OFF", "DRAGON_FLOAT_ON", "FIGHTER_MAX", "FIGHTER_TARGET", "GUARD_BASE", "GUARD_INCOME_SECS", "GUARD_MAX", "GUARD_PER_ENEMY", "GUARD_START_FRAME", "LAB_ORDER_GRACE", "ORDER_TTL", "RADAR_LATE_FRAME", "RADAR_TARGET", "RADAR_TARGET_LATE", "REZ_BASE", "REZ_MAX", "REZ_PER_ARMY", "REZ_START_FRAME", "REZ_DEMAND", "REZ_INCOME_PER_BOT", "REZ_OVERFLOW", "REZ_FLOOR_PAYS", "TICK_PHASE", "REZ_LAB_DEPTH", "SPAM_LAB_DEPTH", "SCOUT_LAB_DEPTH", "REZ_ORDERS", "SUPPORT_FROM_BUDGET", "SUPPORT_ORDERS", "PENDING_FIRST", "SCOUT_AHEAD", "SCOUT_TARGET", "SHURI_EARLY", "SHURI_EARLY_FRAME", "SHURI_LIFT_ALWAYS", "AIR_CONS_FIRST", "SHURI_MAX", "SHURI_RAMP_START", "SHURI_STEP", "SHURI_STEP_FRAMES", "SLOW_SHARE", "SPINE_ORDER_GRACE", "SUPPORT_PER_SCREEN", "T2AIRLAB_FIGHTERS", "T2_SCREEN_NAME", "T2_SLOW_SHARE", "T2_SUPPORT_NAME", "WING_BOMBER_MAX", "WING_BOMBER_SECS", "WING_ENERGY_FRAC", "WING_FIGHTER_MAX", "WING_FIGHTER_SECS", "WING_ON", "WING_START_FRAME" }

-- COMPLEMENT (nil = off; 2026-11-25, CORE_v5, user: "find a spot where you can work in tigers without losing too much tempo.  The lab and nanos
-- that need to be built are the cost.  If it can be paid start adding in a few tigers ... not a full swap, a complement to the t1 units"):
-- once the lab + its nanos cost at most PAY_S seconds of metal income (from FROM; off again under OFF_FRAC of that), UNIT is kept at SHARE of
-- the army's value (at most MAX alive) through a lab_orders request -- which also makes the spine plan one LAB for it (lab_orders Wanted ->
-- slot_spine SetRequired; LAB must be in the spine's LAB_CANDIDATES).  Nothing else of the army changes.  Log rows "[CMP]".
--   COMPLEMENT = { UNIT = "correap", LAB = "coravp", NANOS = 8, PAY_S = 30, OFF_FRAC = 0.6, SHARE = 0.10, MAX = 12, FROM = 6 * 60 * 30, TIER = "normal" }
-- MIN_INCOME (nil = 0; 2026-11-25, the Mammoth variant, user: "the tigers were a little bit too early and mammoths take even longer to pay off ...
-- 600 m/s"): also wait for this metal income (off again under OFF_FRAC of it).
-- PLAN_INCOME (nil = off): from this income (below MIN_INCOME) the lab is planned already, with no units asked (a T2 bot lab took ~3 min to stand).
M.TABLE_OPTIONS = { "PUSH", "COMPLEMENT", "UNIT_ALLOW", "LAB_ORDERS", "AA_PICKS", "AA_FLOOR_PICKS", "ARMY_PICKS", "BLACKLIST", "NOT_SCOUTS", "GUARD_NAMES", "RAID", "RR", "AIR_AA_GATE" }
-- AIR_AA_GATE (nil = off; user 2026-10-29, the BM_akumar6 game: 24% of all metal went into Shurikens and Wasps that flew into 25-84 flak and
-- Hawks -- 232 Shurikens killed, Wasps 84 -> 27): while the enemy's anti-air is large, no want may queue a stunner or an air raider (roles
-- "stunner" / "raider": Shuriken, Wasp); the next want picks instead.  A live ground raid at home lifts it (the home answer keeps its stunners).
--   { MIN = 2000, RATIO = 1.0, STATIC_W = 0.25 }: on when  aa >= MIN  and  aa >= RATIO x our armed air value, where
--   aa = scouted mobile AA + scouted enemy armed air + STATIC_W x scouted static AA (static flak mostly guards the enemy's own base)

function M.Install(widget, WG, K)
K = K or {}
do
    local known = {}
    for _, n in ipairs(M.TUNABLES) do known[n] = true end
    for _, n in ipairs(M.TABLE_OPTIONS) do known[n] = true end
    for k in pairs(K) do
        if not known[k] then Spring.Echo("[CFG] lab_rules: option '" .. tostring(k) .. "' is not a tunable or table option (typo?)") end
    end
end
local function O(name, default)
    local v = K[name]
    if v == nil then return default end
    return v
end
local ROLES = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")   -- unit roles per faction (C4): the decoy, the stunner, the radar plane ...
local LEDGER = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/eco_ledger.lua")   -- spend / energy / unit-cap questions (C3): one decoy-demand formula

-- lab_controller.lua  ─  Factory queue manager
-- Priority per idle lab: an outmatched threat first, then scouts, then the defence
-- floor (fighters, vehicle defenders), then the standing roles (rez bots, a radar
-- plane, bombers while hunting), then army: the spine's vehicle lab keeps making the
-- dive army, and the air labs make home-guard Shurikens/Wasps up to a sized standing
-- force (GUARD_*), not whenever metal looks like it is floating.
-- BLACKLIST units are never built by any lab.
--
-- MECH_BOT: the scout count comes from the unit controller (picket ring + recon), the
-- fighter target scales with the enemy air it has seen (game_mechanics 7.3), and rez
-- bots, radar planes and bombers are new kinds (1.4, 7, 9).

local Spring = Spring
local CMD    = CMD

local spGetUnitDefID       = Spring.GetUnitDefID
local spGiveOrderToUnit    = Spring.GiveOrderToUnit
local spGetMyTeamID        = Spring.GetMyTeamID
local spGetFactoryCommands = Spring.GetFactoryCommands
local spGetUnitCommands    = Spring.GetUnitCommands
local spGetTeamResources   = Spring.GetTeamResources

local DEBUG = false  -- set true to enable verbose logging

-- Floating metal and energy go into Dragons (corcrwh, the Late_game stance's sink) in any lab that can build one.
local DRAGON_FLOAT_ON, DRAGON_FLOAT_OFF = O("DRAGON_FLOAT_ON", 0.6), O("DRAGON_FLOAT_OFF", 0.35)   -- bank fill (both resources) that turns the rule on / off
local dragonFloat = false
local dragonNoted = {}                                -- [labID] = true once echoed

-- The metal sink (bar_framework/metal_sink.lua; the macro places the sink labs, CFG.SINK there).  Off by default.  On: a finished sink lab
-- (WG.SinkLabs) makes only its sink unit, SINK_DEPTH deep, and the spine's T2 bot labs make decoy commanders (DECOY_UNIT) that guard
-- (= assist) a sink lab: wanted = DECOY_SPEND x income / DECOY_METAL_RATE (one decoy's metal rate on a Dragon), at least DECOY_MIN, at most
-- DECOY_PER_LAB per sink lab.  Every other want skips a sink lab.
local SINK_ON          = O("SINK", false)
-- SPINE_DECOYS (2026-11-27, CORE_NEEDS; user: "Can you build the decoy commanders as well for the sink labs" -- the sink's job is the spine's now): the
-- decoy machinery (DecoyWant / registration / each decoy guards a lab) runs without the sink, with the SPINE's Dragon labs (the needs' dragon class:
-- WG.Needs.DragonLabs()) as its labs.  The decoys themselves are the dragon class's own picks (needs/portfolio.lua), made by the spine's T2 bot labs.
-- (no locals here: lab_rules' Install is at Lua's 200-local limit -- read O("SPINE_DECOYS") inline; the Dragon labs' records live on SK.spineDragon)
local SINK_DEPTH       = O("SINK_DEPTH", 3)
local DECOY_UNIT       = O("DECOY_UNIT", ROLES.Get("decoy"))
local DECOY_SPEND      = O("DECOY_SPEND", 0.9)
local DECOY_METAL_RATE = O("DECOY_METAL_RATE", 12.75)
local DECOY_MIN        = O("DECOY_MIN", 8)
local DECOY_PER_LAB    = O("DECOY_PER_LAB", 32)
local DECOY_ORDER_TTL  = O("DECOY_ORDER_TTL", 3600)
-- user 2026-11-04: the sink owns the decoy labs (metal_sink SINK_DECOY_LABS: T2 bot labs at the sink, WG.DecoyLabs with sink = true; the "decoy-lab" want
-- owns their queues).  DECOY_FROM_SPINE false: the spine's T2 labs no longer make decoys; the metal rate and the room come from WG.SinkPlan when published.
local DECOY_FROM_SPINE = O("DECOY_FROM_SPINE", true)
local DECOY_LAB_DEPTH  = O("DECOY_LAB_DEPTH", 2)

local SCOUTS_FIRST      = O("SCOUTS_FIRST", 0)         -- >0: the first N scouts are inserted at the HEAD of a lab's queue (ahead of the army): the ground scouts (corfav) go out first and look for the enemy
local ARMY_QUEUE_MIN   = O("ARMY_QUEUE_MIN", 0)          -- army want keeps at least this many orders queued (0 = the old "refill when empty")
local ARMY_TOPUP_GRACE  = O("ARMY_TOPUP_GRACE", 30)      -- frames between top-ups of the army want (the default grace is 120)
local SQUAD = { ordered = 0, made = 0, moved = 0, lastOrder = 0,   -- raiders ordered / adopted, for the raid-squad want (unit_runtime RAID_SQUAD)
                pk = { ordered = 0, made = 0, moved = 0, lastOrder = 0 },    -- .pk: picket air scouts, the same counts (unit_runtime PICKET)
                sup = {},                                                     -- .sup[el]: the army groups' support elements, the same counts (unit_runtime SUPPORT)
                SPAM_DEPTH = O("SPAM_LAB_DEPTH", 3),                          -- the spam lab (WG.SpamLab, line_transition/spam_lab.lua) keeps this many queued
                SCL_DEPTH = O("SCOUT_LAB_DEPTH", 2),                          -- each scout lab (WG.ScoutLabs, line_transition/scout_lab.lua) keeps this many queued
                -- rez bots sized by the work (user 2026-10-31): WG.MetalBot.rez.want (rez_broker Demand: wreck metal + missing army hp), at most one per
                -- REZ_INCOME_PER_BOT m/s of income (early only a few: the metal is the army's); demand counts before REZ_START_FRAME too (reclaim in front
                -- of the base pays for itself).  REZ_OVERFLOW: more than this past the rez lab's queue, the T1 bot labs make rez bots too.
                REZ_DEMAND = O("REZ_DEMAND", true), REZ_INCOME_PER_BOT = O("REZ_INCOME_PER_BOT", 8), REZ_OVERFLOW = O("REZ_OVERFLOW", 4),
                -- REZ_FLOOR_PAYS (2026-11-22, KPF 16; the floor made REZ_BASE + army / 15 rez bots from 5:00 with no wrecks at all): each floor bot needs
                -- this many x a rez bot's cost of wreck metal in the broker's zone (rez_broker Demand().reclaim).  false = the old unconditional floor.
                REZ_FLOOR_PAYS = O("REZ_FLOOR_PAYS", false),
                sclBorn = {},                                                 -- [unitID] = true: started in a scout lab (the scout wing's, not counted as our scouts)
                SUP_BUDGET = O("SUPPORT_FROM_BUDGET", true),                  -- support orders spend the army budget (never refused by it): support is army, not extra
                -- SUPPORT_ORDERS (2026-11-01, CORE_v4): the support elements are ordered through bar_framework/lab_orders.lua (WG.LabOrders: army_groups
                -- requests them at the high tier) instead of "group-support" / "support-rush", which are then off.  LAB_ORDERS = lab_orders' CFG overrides.
                SUPPORT_ORDERS = O("SUPPORT_ORDERS", false), LO = nil,
                -- REZ_ORDERS (package C, 2026-11-29: the rez lab goes, "rez bots come from the spine through lab-order requests"): the rez room
                -- (floor / rez_broker demand) is a lab_orders request "rez:floor" at this tier ("normal" | "high"; needs SUPPORT_ORDERS), and the "rez" /
                -- "rez-overflow" wants are off (rez-starter stays: the starter lab between its cons).  The spine may plan a bot lab for it only
                -- once LO.FirstLabsReady().  false = off.
                REZ_ORDERS = O("REZ_ORDERS", false) }
local GARRISON = { ordered = 0, made = 0, moved = 0, lastOrder = 0 }   -- pounders ordered / made, for the garrison want
local GARRISON_START = O("GARRISON_START_FRAME", 4 * 60 * 30)   -- SPINE_GARRISON (unit_runtime): the unit controller posts the first N Pounders on the spine's flanks (mb.garrisonWant);
                                                                -- from this frame the labs make them first, ahead of the other picks, until they stand
local SCOUT_AHEAD  = O("SCOUT_AHEAD", true)       -- a busy lab gets a scout inserted ahead of its queue when scouts are short (the empty-queue rule alone never fired)
local AIR_SCOUTS_EARLY = O("AIR_SCOUTS_EARLY", 0)   -- user 2026-10-26: the first 3 scouts are air scouts (much faster), at the highest lab priority; 0 = off
local SCOUT_TARGET = O("SCOUT_TARGET", 2)       -- until the unit controller publishes scoutWant

-- Army composition, kept deliberately simple.  Internal names, checked against the
-- BAR unit defs: human names are ambiguous ("Dragon" also matches Dragonslayer,
-- Dragon's Claw and Archaic Dragon).  Each lab resolves only what IT can build:
--   corap  (T1 air, the hand-off lab) -> Shuriken
--   coraap (T2 air, one per mex grid) -> Wasp
-- LINE_CLICK: these two are the home GUARD, built up to GUARD_* and no further; the Dragon is gone.
-- What resolved is echoed once per lab, so a miss is visible rather than silent.
local ARMY_PICKS = {
    cheap    = {ROLES.Get("stunner")},     -- Shuriken
    main     = {ROLES.Get("raider")},    -- Wasp
    -- The slow "trade" group (click_army.lua).  Costs match the user's: Lasher 155 m / 2400 e,
    -- Pounder 220 m / 2600 e (vehicle plant); Sheldon 400 m / 2800 e (T2 bot lab, see T2_SLOW_*).
    slowSupport = {"cormist"},   -- Lasher: long-range support
    slowScreen  = {"corlevlr"},  -- Pounder: holds the line in front of the Lashers
    -- Dedicated air-to-air.  corveng reads aaOnly=true (hits air, cannot hit ground),
    -- which is the only kind of answer a bomber raid actually respects.
    fighter  = {ROLES.Get("fighter_t1"), ROLES.Get("fighter_t2")},   -- T1 air lab / T2 air lab
    -- corvp.  corgator (speed 85) and corraid (72) are fast enough to RESPOND to a
    -- raid; corwolv/cormist are longer-ranged but too slow to chase anything.
    vcheap   = {O("VCHEAP_UNIT", "corgator")},   -- the vehicle plant's cheap defence / floor unit (CORE_ROWS_ECO: the Brute, user 2026-10-27)
    vmain    = {"corraid"},
    -- Standing roles (game_mechanics 7): a radar plane over the army, and bombers,
    -- which are only built to hunt the commander once the game is won (9).
    radar    = {ROLES.Get("radar_plane")},
    bomber   = {ROLES.Get("bomber_t1"), ROLES.Get("bomber_t2")},
}
-- Units that read as scouts (fast, unarmed) but have their own job.
local NOT_SCOUTS = { [ROLES.Get("radar_plane")] = true, armawac = true }
-- STANCE_BOT (user, 2026-10-12): a slow trickle of ground radar units from T2 labs for the scout rings
-- (unit_controller.lua, scout_rings.lua).  The unit is picked from what the lab can build -- unarmed, ground, radar radius
-- of at least RR.MIN_RADIUS, cheapest first -- and is ordered at most once per RR.GAP frames across ALL labs, up to
-- mb.ringRadarWant (income based, published by the unit controller), so the army still gets the lab.
local RR = {
    MIN_RADIUS = 1400,
    GAP        = 20 * 30,       -- frames between ring radar orders (creep wants several; was 45 s)
    MIN_METAL  = 150,       -- do not order while the bank is below this
    last       = -1e9,      -- frame of the last order
    room       = 0,         -- want - have, refreshed each lab tick
    ok         = false,     -- economy allows one (not stalled, bank above MIN_METAL)
    mine       = {},        -- [unitID] = true: alive ring radar units
}
-- STANCE_BOT raid response (user, 2026-10-12).  The unit controller publishes mb.raid (intruder clusters: value, channel,
-- speed) and mb.airLosses (own air units shot down by enemy fighters, last 30 s).  While a raid is live:
--   * the T1 air lab queues only stunners (Shurikens) -- or fighters when the raid is air / our air units are dying to
--     enemy fighters -- ahead of everything else it was doing;
--   * slow units (Lasher/Pounder...) are swapped for fast ones until the fast value ORDERED since the raid began is
--     NEED_MULT x the raiders' value, then the mix goes back to the stance.
local RAID = {
    TTL        = 300,    -- frames mb.raid stays live after the last intruder sighting
    AIR_LOSSES = 2,      -- air units lost to enemy fighters (30 s) that put the air lab on fighters
    NEED_MULT  = 2.0,    -- fast value to order, in raider value (matches the unit controller's RESPOND_NEED_MULT)
    FAST_SPEED = 60,     -- elmos/s: a unit at least this fast can answer a raid
    STUN_MAX   = 30,     -- Shurikens held/ordered above this: stop adding stunners
    STUN_MAX_AIRSUP = 45,  -- RAID_BOT: ...or this many while we hold air superiority (they are the best defence then)
    live = false, since = -1e9, lastLive = -1e9, fastOrdered = 0, stunOrdered = 0, need = 0, swap = false, airLab = false, fighters = false,
    waspOrdered = 0, airSup = false,
}

-- RAID_BOT (game review 2026-10-13): air superiority, the same rule as game_state.airSuperior -- our armed air worth at least
-- 1.5x the scouted enemy air, and over the last 2 min we killed at least as much air as we lost (published by the unit controller).
function RAID.AirSuperior(mb)
    if not (mb and mb.armyAir) then return false end
    local enemyAir = (mb.intel and mb.intel.airValue) or 0
    return mb.armyAir > 0 and mb.armyAir >= 1.5 * enemyAir and (mb.airKills or 0) >= (mb.airLost or 0)
end
local function IsFastDef(defID)
    local d = defID and UnitDefs[defID]
    return d ~= nil and (d.speed or 0) >= RAID.FAST_SPEED and not d.isBuilder and d.weapons ~= nil and #d.weapons > 0
end

-- LINE_CLICK -- home-guard air (Shuriken corbw, Wasp corape).  They are fast, so they slow a raid
-- down, which is what a guard is for.  The old rule built one whenever metal looked like it was
-- floating, and "floating" included income > pull + 15, which is true all through the build-up:
-- the air labs turned out guards without limit and took metal from the economy.  Now the guard is a
-- standing force with a size, rebuilt as it is lost:
--   want = GUARD_BASE + GUARD_PER_ENEMY x (enemy army value we remember)
--   capped at GUARD_INCOME_SECS seconds of metal income and at GUARD_MAX.
-- (Values are metal + energy/70, game_mechanics 2.3.)  The dive army is the vehicle lab's job
-- (spine), not these.  Surplus beyond this goes to the economy, not to more guards.
local GUARD_START_FRAME = O("GUARD_START_FRAME", 4 * 60 * 30)   -- none before the economy has its first labs and cons
local GUARD_BASE = O("GUARD_BASE", 500)           -- ~4 Shurikens
local GUARD_PER_ENEMY = O("GUARD_PER_ENEMY", 0.35)
local GUARD_INCOME_SECS = O("GUARD_INCOME_SECS", 45)
local GUARD_MAX = O("GUARD_MAX", 3500)
local GUARD_NAMES       = { corbw = true, corape = true }
-- LINE_CLICK_v16 (user): Shurikens are a cheap defence against anything that can attack, and there were too few early.
-- A standing COUNT of them, separate from the guard value above: ramps from SHURI_RAMP_START to SHURI_EARLY at
-- SHURI_EARLY_FRAME (8-10 by 6:00), then SHURI_STEP more every SHURI_STEP_FRAMES, up to SHURI_MAX.
local SHURI_RAMP_START = O("SHURI_RAMP_START", 2 * 60 * 30)
local SHURI_EARLY_FRAME = O("SHURI_EARLY_FRAME", 6 * 60 * 30)
local SHURI_EARLY = O("SHURI_EARLY", 9)
local SHURI_STEP = O("SHURI_STEP", 6)   -- round 3: ~21 by 10:00, capped at 25 (user: 20-25 is enough)
local SHURI_STEP_FRAMES = O("SHURI_STEP_FRAMES", 3 * 60 * 30)
local SHURI_MAX = O("SHURI_MAX", 25)
-- true: the standing Shuriken floor (ShuriWant) may go ahead of the air lab's owed cons all game, not only while a raid is on.  A bot
-- without a unit controller (CORE_HUMAN) never sees a raid (WG.MetalBot is nil), so the air-con hold kept the Shurikens out (2026-10-25 game).
local SHURI_LIFT_ALWAYS = O("SHURI_LIFT_ALWAYS", false)
-- AIR_CONS_FIRST (2026-11-30, user: "give the air cons prio over shurikens"): the T1 air lab's owed air cons are never pushed back -- no raid or
-- Shuriken floor lifts the hold (the hold only lasts while cons are owed; macro TileLabHold).  false = the old lifts.
local AIR_CONS_FIRST = O("AIR_CONS_FIRST", false)
-- Air defence (user 2026-10-25, from a CORE game that saw a bomber at ~11:30 and a 30-bomber wave on its way at ~13:30 and built
-- no AA).  The unit controller publishes mb.airRaid (enemy bombers in our half of the map).
--   AA floor   once any bomber has been seen, keep AA_FLOOR_BASE + AA_FLOOR_PER_BOMBER x (most bombers seen at once) ground AA
--              units (at most AA_FLOOR_MAX), alive or ordered, from whichever lab can make one (AA_FLOOR_PICKS, flak first)
--   AIR RUSH   a large raid (mb.airRaid.rush): EVERY lab that can make AA clears its queue (the unit in progress too) once per
--              raid and fills it AIR_RUSH_DEPTH deep with its best AA (AA_PICKS: flak trucks first; air labs make fighters).  The
--              existing labs only -- no time to swap.  Labs holding owed air cons are left alone.  Only until our AA (ground AA +
--              fighters, alive or ordered) is worth AIR_RUSH_MULT x the raid still in sight; when the raid is over the rush's AA
--              still queued is taken off again (user 2026-10-25: it kept making AA after the bombers were dead).
local AA_FLOOR_BASE       = O("AA_FLOOR_BASE", 4)
local AA_FLOOR_PER_BOMBER = O("AA_FLOOR_PER_BOMBER", 0.15)
local AA_FLOOR_MAX        = O("AA_FLOOR_MAX", 12)
-- AA_STANDING (user 2026-10-30; 0 = off): this many ground AA are kept as the home screen from AA_STANDING_FRAME on, before any bomber is seen (phi's value-at-risk counted 7 of 7 labs without AA at 8:00)
local AA_STANDING       = O("AA_STANDING", 0)
local AA_STANDING_FRAME = O("AA_STANDING_FRAME", 5 * 60 * 30)
local AIR_RUSH            = O("AIR_RUSH", true)
local AIR_RUSH_DEPTH      = O("AIR_RUSH_DEPTH", 4)
local AIR_RUSH_MULT       = O("AIR_RUSH_MULT", 2.0)
local AA_FLOOR_PICKS = K.AA_FLOOR_PICKS or { ROLES.Get("aa_flak_truck"), ROLES.Get("aa_t2_bot"), ROLES.Get("aa_t1_veh"), ROLES.Get("aa_t1_bot") }
local AA_PICKS       = K.AA_PICKS or { ROLES.Get("aa_flak_truck"), ROLES.Get("aa_t2_bot"), ROLES.Get("aa_t1_veh"), ROLES.Get("aa_t1_bot"),
                                       ROLES.Get("fighter_t2"), ROLES.Get("fighter_t1"), ROLES.Get("aa_hover") }
local GROUND_AA_NAMES = {}
for _, n in ipairs(AA_FLOOR_PICKS) do GROUND_AA_NAMES[n] = true end
local function ShuriWant(frame)
    if frame < SHURI_RAMP_START then return 0 end
    if frame < SHURI_EARLY_FRAME then
        return math.ceil(SHURI_EARLY * (frame - SHURI_RAMP_START) / (SHURI_EARLY_FRAME - SHURI_RAMP_START))
    end
    return math.min(SHURI_MAX, SHURI_EARLY + SHURI_STEP * (1 + math.floor((frame - SHURI_EARLY_FRAME) / SHURI_STEP_FRAMES)))
end

-- LINE_CLICK -- the slow "trade" group is built here, in proportion to what the fast groups cost.
--   T1 vehicle plant: Lashers (long-range support) and Pounders (the screen) as SLOW_SHARE of what the
--   plant spends (by metal + energy/70), Lashers and Pounders SUPPORT_PER_SCREEN : 1; the rest is
--   Gators/Raiders for the fast groups.
--   T2 bot lab (the spine's Mammoth lab): Sheldons as T2_SLOW_SHARE of its value, the rest Mammoths.
-- The fast groups want damage done, the slow group wants to trade well, so it is a share of the
-- army, not all of it.
local SLOW_SHARE = O("SLOW_SHARE", 0.35)
local SUPPORT_PER_SCREEN = O("SUPPORT_PER_SCREEN", 2)
local T2_SLOW_SHARE = O("T2_SLOW_SHARE", 0.35)    -- LINE_CLICK_v13d: Sheldons again (slow_front plays them, behind the Mammoths)
local T2_SCREEN_NAME = O("T2_SCREEN_NAME", "corsumo")    -- Mammoth, what the spine orders from the T2 bot lab
local T2_SUPPORT_NAME = O("T2_SUPPORT_NAME", "cormort")    -- Sheldon
local mix = { fastV = 0, slowV = 0, support = 0, screen = 0, mamV = 0, shelV = 0 }
-- The defence floor: built whether or not metal is floating, because it has to
-- exist BEFORE the raid, not in response to it.
local FIGHTER_TARGET = O("FIGHTER_TARGET", 3)      -- baseline, in units of the cheapest fighter
-- "defender" = any ground unit that can fight, from any lab, alive or ordered.  The floor was 4: a human rush of ~14
-- gators (1800 value) met 6 ground units at 5:30 and won the game in 7 minutes.  The floor is now 8 and grows with the
-- enemy ground army we have seen (DEFENDER_ENEMY_RATIO x its value, in units of the defender), up to DEFENDER_MAX.
local DEFENDER_TARGET = O("DEFENDER_TARGET", 8)
local DEFENDER_ENEMY_RATIO = O("DEFENDER_ENEMY_RATIO", 0.5)
local DEFENDER_MAX = O("DEFENDER_MAX", 24)
-- Reactive AA (7.3): "a standing baseline at all times, scaling up reactively once the
-- enemy is seen investing in air".  On top of the baseline, fighters worth
-- AA_VALUE_RATIO x the enemy air we remember, plus a few more the moment an enemy air
-- lab (more for a T2 one) is seen -- before its output shows up.  Values are metal +
-- energy/70, game_mechanics 2.3.  The ratio is a starting guess; the doc says to tune
-- it in test games.
local AA_VALUE_RATIO = O("AA_VALUE_RATIO", 1.0)
local AIRLAB_FIGHTERS = O("AIRLAB_FIGHTERS", 2)
local T2AIRLAB_FIGHTERS = O("T2AIRLAB_FIGHTERS", 4)
local FIGHTER_MAX = O("FIGHTER_MAX", 40)
-- SQUAD.SPINE_AIR_LAB (user 2026-11-08: "the bot cannot meet the demand for air early, its two air labs make cons and scouts"): a T1 air lab joins the SPINE (slot_spine
-- REQUIRED: it comes after the FIRST_VP vehicle plants) once the fighter / Shuriken floor has been short for SQUAD.SPINE_AIR_DEMAND_S seconds after SQUAD.SPINE_AIR_FROM; it stays
SQUAD.SPINE_AIR_LAB = O("SPINE_AIR_LAB", false)
SQUAD.SPINE_AIR_FROM = O("SPINE_AIR_FROM", 3 * 60 * 30)
SQUAD.SPINE_AIR_DEMAND_S = O("SPINE_AIR_DEMAND_S", 20)
-- SQUAD.COVER_AIR_RAID (user 2026-11-08: Shurikens / Wasps were used far less than in DEFENCE_BOT): cover_defence threats that are only pushed out / cut off are not a raid
-- (mb.raid holds the fight-mode ones), so no stunner / Wasp was queued for them.  With this on, the labs read mb.cover.value as a ground raid for the air answer
SQUAD.COVER_AIR_RAID = O("COVER_AIR_RAID", false)
-- SQUAD.BLOCK_AIR_STANCE (2026-11-26, CORE_T1G_AIR, user: "use the nano cols to build air labs for more bp"): while the stance's plan has
-- air_allin, every lab that is NOT the spine's (the nano-column block's T2 air labs) and can build a stance unit tops its queue up with the
-- stance's picks (StancePick: shares and the army budget; only labs that build one of the stance's AIR units), below cons / scouts / floors (prio 62).  false = those labs never build stance units.
SQUAD.BLOCK_AIR_STANCE = O("BLOCK_AIR_STANCE", false)
SQUAD.RAMP_AIR_LABS = O("RAMP_AIR_LABS", false)   -- (2026-11-26) see the raid / defence / floor wants
local AIR_PRESSURE_FIGHTERS = O("AIR_PRESSURE_FIGHTERS", 0)   -- extra fighters while raidAir.active (CORE_v4: 6)
local AIR_ALARM_TTL = O("AIR_ALARM_TTL", 900)   -- LINE_CLICK_v16: frames an air alarm keeps the labs on fighters
local AIR_ALARM_MIN = O("AIR_ALARM_MIN", 6)     -- fighters wanted the moment bombers head for the base
local AIR_ALARM_PER_BOMBER = O("AIR_ALARM_PER_BOMBER", 1.5)
-- Rez bots (1.4): a couple always, more as the army grows.
local REZ_START_FRAME = O("REZ_START_FRAME", 5 * 60 * 30)  -- none before this: the opening lab's queue is the macro's
local REZ_BASE = O("REZ_BASE", 2)
local REZ_PER_ARMY = O("REZ_PER_ARMY", 15)
local REZ_MAX = O("REZ_MAX", 8)
local REZ_LAB_DEPTH = O("REZ_LAB_DEPTH", 2)   -- the line's rez lab (WG.RezLab, line_transition/rez_lab.lua) keeps this many rez bots queued
local RADAR_TARGET = O("RADAR_TARGET", 1)
local RADAR_TARGET_LATE = O("RADAR_TARGET_LATE", 2)
-- RAID_BOT (user 2026-10-13): a standing pool of Hawks (corawac) ready for any scout call; the scout lab puts one AHEAD of
-- its queue while the pool is short (it used to wait for an empty queue, behind cons / guards / bombers).
RAID.RADAR_POOL = 3     -- (in RAID: GameFrame is at Lua 5.1's 60-upvalue limit)
RAID.DRAGON_FIRST_INCOME = 1500 -- metal/s from which floating banks send Dragons ahead of the Wasp raid answer
RAID.SMALL_SHARE = 0.10 -- stance units under this share are picked only while below it (no flak flood)
RAID.SHURI_STANDING = 9-- Shurikens that come before the fighter floor
local RADAR_LATE_FRAME = O("RADAR_LATE_FRAME", 20 * 60 * 30)
local BOMBER_TARGET = O("BOMBER_TARGET", 8)     -- while hunting only
-- LINE_CLICK_v16 AIR WING (bar_framework/air_wing.lua): a standing force of fighters (hunt enemy air cons, escort) and
-- bombers (strike eco).  Sized in seconds of metal income so it scales with the economy but stays a minority, and only
-- built while energy is not the binding resource (a corhurc costs 18,500 E, a corvamp 5,100 E).
local WING_START_FRAME = O("WING_START_FRAME", 8 * 60 * 30)
local WING_BOMBER_SECS = O("WING_BOMBER_SECS", 10)      -- bomber value wanted = this x metal income (m/s), capped...
local WING_BOMBER_MAX = O("WING_BOMBER_MAX", 20000)
local WING_FIGHTER_SECS = O("WING_FIGHTER_SECS", 6)
local WING_FIGHTER_MAX = O("WING_FIGHTER_MAX", 10000)
local WING_ENERGY_FRAC = O("WING_ENERGY_FRAC", 0.20)    -- build wing units only with this share of energy storage banked
local WING_ON = O("WING_ON", true)
local wingEnergyOK        = true
local wingIncome          = 0
local function WingFighterWant(frame)
    if not WING_ON or frame < WING_START_FRAME or not wingEnergyOK then return 0 end
    return math.min(WING_FIGHTER_MAX, WING_FIGHTER_SECS * wingIncome)
end
local function WingBomberWant(frame)
    if not WING_ON or frame < WING_START_FRAME or not wingEnergyOK then return 0 end
    return math.min(WING_BOMBER_MAX, WING_BOMBER_SECS * wingIncome)
end


-- ── Configuration ─────────────────────────────────────────────────────────────

-- Units that should never be built by any lab.
local BLACKLIST = {
    cortitan = true,
    corsala  = true,
    corarrow = true,
    corvroc  = true,
    cortrem  = true,
    corstorm = true,
    corsok   = true,
    corkarg  = true,
}

-- ── State ─────────────────────────────────────────────────────────────────────

local CH = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/wg_channels.lua")   -- typed WG access (bar_framework/wg_channels.lua)
local myTeamID     = nil
local LB, lb       = nil, nil   -- bar_framework/lab_broker.lua and this widget's broker (wants registered in RegisterWants)
local RegisterWants           -- defined with the wants, below FighterWant
local labs         = {}   -- [labID] = labDefID
local scoutCount   = 0
local myScouts     = {}   -- [unitID] = true
local myFighters   = {}   -- [unitID] = true
-- What this widget has asked for, tracked here rather than read back from factory
-- queues.  Counting only finished (or even started) units left a blind window
-- between ORDERING a unit and its production starting -- minutes long during the
-- economy's deliberate stall -- in which every tick saw the shortfall again and
-- ordered another.  Scouts ordered at 5:40 finished at 7:52; five were queued.
local building = {}       -- [unitID] = kind: started in a lab, not finished
local ordered  = {}       -- { {defID, kind, frame}, ... } ordered, not yet started
local ORDER_TTL = O("ORDER_TTL", 3600)    -- frames before an order that never started is written off
-- Frames to leave a lab alone after ordering it.  Reading a factory's queue back
-- (GetFactoryCommands) lags on the CLIENT process -- the documented host/client
-- asymmetry (game_mechanics 2.7) that forced the macro's ORDER_GRACE_FRAMES to 90.
-- Without this, team 1 saw its just-ordered queue as still empty and re-ordered every
-- tick: five scouts in eight seconds, both labs idle at 5:00, and no fighter up
-- before the bombers.  Slightly above the macro's 90 because this gap looked longer.
local LAB_ORDER_GRACE = O("LAB_ORDER_GRACE", 120)
local myDefenders  = {}   -- [unitID] = true
local myRez        = {}   -- [unitID] = true
local myRadar      = {}   -- [unitID] = true
local myBombers    = {}   -- [unitID] = true
local myGuards     = {}   -- [unitID] = true: home-guard air (GUARD_NAMES)
local myShuri      = {}   -- [unitID] = true: Shurikens, counted on their own (SHURI_*)
local myGroundAA   = {}   -- [unitID] = true: ground AA (AA_FLOOR_PICKS), the air-defence floor's count
local SK = { decoys = {}, orders = {}, lab = {}, born = {}, own = {} }   -- born: [decoy] = the lab that made it; own: [labID] = assist record of a decoy-making lab   -- the sink: [decoy unitID] = true, decoy orders not started yet, [decoy] = sink lab id

-- ── Helpers ───────────────────────────────────────────────────────────────────

local function IsScoutDef(d)
    if not d then return false end
    local mc = d.modCategories
    if mc then
        for k in pairs(mc) do
            if string.find(k, "scout") then return true end
        end
    end
    local cat = d.category
    if type(cat) == "string" and string.find(string.lower(cat), "scout") then return true end
    local name  = string.lower(d.name or "")
    local hName = string.lower((d.translatedHumanName or d.humanName) or "")
    if string.find(name,  "scout")   or string.find(hName, "scout")
    or string.find(name,  "peep")    or string.find(name,  "flea")
    or string.find(name,  "fink")    or string.find(name,  "phantom")
    or string.find(name,  "weasel")  or string.find(name,  "wheelie") then
        return true
    end
    -- the fallback (fast and unarmed) also caught the air transports (corvalk / corseah: no radar), so a lab built a transport as its
    -- "cheapest scout" (user 2026-10-30): a scout must carry a real radar (cons have 50)
    return d.speed and d.speed > 150 and (not d.weapons or #d.weapons == 0) and (d.radarDistance or d.radarRadius or 0) >= 500
end

-- Shared classifier, so "is this a fighter" means the same thing here as it does in
-- the unit controller and the stats tracker.  Loaded in Initialize.
local UQ = nil

-- Real air cover: flies, hits air, cannot hit ground.  Anything merely air-capable
-- does not count -- almost every weapon reads as air-capable unless it says otherwise.
local function IsFighterDef(defID)
    return UQ ~= nil and UQ.is_air(defID) and UQ.is_dedicated_aa(defID)
end

-- A ground unit that can fight: what the vehicle plant is for.
local function IsDefenderDef(d)
    return UQ ~= nil and d ~= nil and (d.speed or 0) > 0 and not d.canFly
       and not d.isBuilder and not d.isFactory and UQ.has_weapons(d.id)
       and not UQ.is_commander(d.id)
end

local function KindOf(defID)
    local d = defID and UnitDefs[defID]
    if not d or d.isFactory then return nil end
    if d.canResurrect and (d.speed or 0) > 0 then return "rez" end
    if NOT_SCOUTS[d.name] then return "radar" end
    if (d.speed or 0) > 0 and not d.canFly and not d.isBuilder and (not d.weapons or #d.weapons == 0)
       and (d.radarRadius or d.radarDistance or 0) >= RR.MIN_RADIUS then return "ringradar" end
    if d.name == ROLES.Get("stunner") then return "shuri" end    -- v16: Shurikens have their own standing count (SHURI_*)
    if GUARD_NAMES[d.name] then return "guard" end
    if UQ ~= nil and UQ.is_bomber(defID) then return "bomber" end
    if IsScoutDef(d) then return "scout" end
    if IsFighterDef(defID) then return "fighter" end
    if GROUND_AA_NAMES[d.name] then return "groundaa" end
    if IsDefenderDef(d) then return "defender" end
    return nil
end

local function NoteOrder(defID, frame)
    local kind = KindOf(defID)
    if kind then ordered[#ordered + 1] = { defID = defID, kind = kind, frame = frame } end
    if RAID.live and UnitDefs[defID] and UnitDefs[defID].name == ROLES.Get("stunner") then
        RAID.stunOrdered = RAID.stunOrdered + ((UnitDefs[defID].metalCost or 0) + (UnitDefs[defID].energyCost or 0) / 70)
    end
    if RAID.live and IsFastDef(defID) then
        RAID.fastOrdered = RAID.fastOrdered + ((UnitDefs[defID].metalCost or 0) + (UnitDefs[defID].energyCost or 0) / 70)
    end
    if RAID.live and UnitDefs[defID] and UnitDefs[defID].name == ROLES.Get("raider") then
        RAID.waspOrdered = RAID.waspOrdered + ((UnitDefs[defID].metalCost or 0) + (UnitDefs[defID].energyCost or 0) / 70)
    end
end

local armyCache = {}    -- [labDefID] = {cheap=defID, main=defID, floating=defID} or false
local armyFlip  = {}    -- [labID] = alternates cheap/main

local function MatchesName(od, wanted)
    local internal = string.lower(od.name or "")
    local human    = string.lower(od.translatedHumanName or od.humanName or "")
    for _, w in ipairs(wanted) do
        w = string.lower(w)
        if internal == w then return true end
        -- Fall back to the display name only if the internal name is not an exact
        -- match, so a rename does not silently disarm this.
        if human ~= "" and human == w then return true end
    end
    return false
end

-- Resolve ARMY_PICKS against what this lab can actually build.
local function GetArmyPicks(labDefID)
    if armyCache[labDefID] ~= nil then return armyCache[labDefID] end
    local d = UnitDefs[labDefID]
    local picks, found = {}, false
    if d and d.buildOptions then
        for _, optID in ipairs(d.buildOptions) do
            local od = UnitDefs[optID]
            -- Rez bots are builders, so they are matched by flag before the builder filter.
            if od and od.canResurrect and (od.speed or 0) > 0 and not picks.rez then
                picks.rez = optID
                found = true
            end
            if od and od.speed and od.speed > 0 and not od.isBuilder and not od.isFactory then
                for role, names in pairs(ARMY_PICKS) do
                    if not picks[role] and MatchesName(od, names) then
                        picks[role] = optID
                        found = true
                    end
                end
            end
        end
    end
    if found then
        local parts = {}
        for role, defID in pairs(picks) do
            parts[#parts + 1] = role .. "=" .. (UnitDefs[defID] and UnitDefs[defID].name or "?")
        end
        Spring.Echo("[LabCtrl] " .. (d and d.name or "?") .. " army picks: "
                    .. table.concat(parts, " "))
    end
    armyCache[labDefID] = found and picks or false
    return armyCache[labDefID]
end

local buildCache = {}   -- [labDefID] = { scouts={defID,...}, mobile={defID,...} }

local function GetBuildCache(labDefID)
    if buildCache[labDefID] then return buildCache[labDefID] end
    local d     = UnitDefs[labDefID]
    local cache = { scouts = {}, mobile = {} }
    if d and d.buildOptions then
        for _, optID in ipairs(d.buildOptions) do
            local od = UnitDefs[optID]
            if od and od.speed and od.speed > 0
               and not od.isBuilder and not od.isFactory
               and not BLACKLIST[od.name] then
                if IsScoutDef(od) and not NOT_SCOUTS[od.name] then
                    cache.scouts[#cache.scouts + 1] = optID
                elseif od.weapons and #od.weapons > 0 then
                    cache.mobile[#cache.mobile + 1] = optID
                end
            end
        end
    end
    buildCache[labDefID] = cache
    return cache
end

local function CheapestScout(scouts)
    local best, bestCost = nil, math.huge
    for _, optID in ipairs(scouts) do
        local cost = (UnitDefs[optID] and UnitDefs[optID].metalCost) or 0
        if cost < bestCost then bestCost = cost; best = optID end
    end
    return best
end

local function PickUnit(options, metalCur)
    local CAP = 500
    local totalWeight, affordable = 0, {}
    for _, optID in ipairs(options) do
        local cost = (UnitDefs[optID] and UnitDefs[optID].metalCost) or 0
        if cost <= metalCur then
            affordable[#affordable + 1] = optID
            totalWeight = totalWeight + math.sqrt(math.min(cost, CAP) + 1)
        end
    end
    if #affordable == 0 then
        local cheapest, cheapestCost = nil, math.huge
        for _, optID in ipairs(options) do
            local cost = (UnitDefs[optID] and UnitDefs[optID].metalCost) or 0
            if cost < cheapestCost then cheapestCost = cost; cheapest = optID end
        end
        return cheapest
    end
    local roll = math.random() * totalWeight
    for _, optID in ipairs(affordable) do
        local cost = (UnitDefs[optID] and UnitDefs[optID].metalCost) or 0
        roll = roll - math.sqrt(math.min(cost, CAP) + 1)
        if roll <= 0 then return optID end
    end
    return affordable[#affordable]
end

-- ── Spine labs ────────────────────────────────────────────────────────────────
-- A lab inside a spine cell is run by the spine (WG.Spine, bar_framework/spine.lua).
--   * T2/T3 spine labs (Mammoth / Tiger / Demon): not run by the scout/floor/surplus logic
--     below.  They make cons first and then their army unit continuously, because how much
--     is SPENT on units is decided by how many spine nanos are working, not by whether metal
--     happens to be floating.  ServiceSpineLab keeps the queue QUEUE_DEPTH deep, asking the
--     spine what goes in next.
--   * T1 spine labs (corlab, corvp): the spine queues their hard-coded cons the same way,
--     and everything else they make goes through the normal picks below (scouts, rez bots,
--     defenders, army) -- but only once army_share is above zero.  Before that they make
--     scouts and nothing else.
local SPINE_ORDER_GRACE = O("SPINE_ORDER_GRACE", 90)   -- frames; a factory's queue reads back late (LAB_ORDER_GRACE)

local function UnitValueOf(defID)
    local d = defID and UnitDefs[defID]
    return d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
end

local function LabCanBuild(labDefID, name)
    local ld = UnitDefs[labDefID]
    if not (ld and ld.buildOptions) then return nil end
    for _, optID in ipairs(ld.buildOptions) do
        local od = UnitDefs[optID]
        if od and od.name == name then return optID end
    end
    return nil
end

-- T2 bot lab: the spine asks for a Mammoth; some of the value goes to Sheldons (long-range support
-- behind the Mammoths) instead.  The first order is a Mammoth so the screen exists before the support.
local function T2Mix(labDefID, defID)
    local d = UnitDefs[defID]
    if not (d and d.name == T2_SCREEN_NAME) then return defID end
    local shel = LabCanBuild(labDefID, T2_SUPPORT_NAME)
    local tot = mix.shelV + mix.mamV
    if shel and tot > 0 and mix.shelV / tot < T2_SLOW_SHARE then
        mix.shelV = mix.shelV + UnitValueOf(shel)
        return shel
    end
    mix.mamV = mix.mamV + UnitValueOf(defID)
    return defID
end

-- T1 vehicle plant: fast (Gator/Raider) or slow (Lasher/Pounder)?  Slow while its share of what the
-- plant has ordered is under SLOW_SHARE (after a first fast unit).  Returns the slow pick or nil.
local function SlowPick(picks)
    if not (picks.slowSupport or picks.slowScreen) then return nil end
    if RAID.swap then return nil end
    local tot = mix.fastV + mix.slowV
    if tot <= 0 or mix.slowV / tot >= SLOW_SHARE then return nil end
    if picks.slowSupport and (not picks.slowScreen or mix.support < SUPPORT_PER_SCREEN * (mix.screen + 1)) then
        return picks.slowSupport
    end
    return picks.slowScreen
end

local function NoteMix(picks, defID)
    local v = UnitValueOf(defID)
    if defID == picks.slowSupport then mix.slowV = mix.slowV + v; mix.support = mix.support + 1
    elseif defID == picks.slowScreen then mix.slowV = mix.slowV + v; mix.screen = mix.screen + 1
    else mix.fastV = mix.fastV + v end
end

-- STANCE_BOT: what a lab can build, as a set, for the strategy's picks.
local BT = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/build_tree.lua")   -- the build tree (C1): what a lab can build, cached per defID
local function CanBuildSet(labDefID) return BT.Options(labDefID) end

-- The first unit of `list` (names, best first) this lab can build, or nil: the air-defence picks.
local function AAPick(labDefID, list)
    local opts = CanBuildSet(labDefID)
    for _, n in ipairs(list) do
        local ud = UnitDefNames and UnitDefNames[n]
        if ud and opts[ud.id] then return ud.id end
    end
    return nil
end

-- The next army unit the stance wants from this lab (nil if it can build none of them).  The strategy owns the mix;
-- this only asks and notes the order.
-- ARMY BUDGET: the strategy's share is a ratio, but the labs only see it as on/off (share > 0 -> build army all the time), so a
-- 20% share still put the whole lab capacity on army and starved the mex grids (army 3x v16's at 10:00).  A token bucket fills at
-- income x share per second; every stance pick spends its metal cost and is refused while the bucket is empty.  A banked metal
-- stock (>= BUDGET_FREE_FILL of storage) means metal is not scarce, so the budget is lifted.  Defence floor / rush / guard picks
-- are not stance picks and are not limited.
local BUDGET_FREE_FILL = O("BUDGET_FREE_FILL", 0.5)
local BUDGET_CAP_SECONDS = O("BUDGET_CAP_SECONDS", 20)          -- the bucket never holds more than this many seconds of army income
local budget = { v = 0, frame = nil, free = false }
local BUDGET_FREE_BANK = O("BUDGET_FREE_BANK", 1e12)           -- user 2026-10-26 (a 2k bank with idle labs): a bank this big (and >= BUDGET_FREE_FRAC of storage) also lifts it (CORE: 800; default off)
local SPINE_CON_FIRST = O("SPINE_CON_FIRST", false)     -- the spine's first ground con goes ahead of the defence picks (CORE: true)
local SPINE_CON_PRIO  = O("SPINE_CON_PRIO", 126)        -- its want's priority (needs clean-up package A, CORE_NEEDS: 143 = above scout-first's 142, the 6 Rascals came first)
local BUDGET_FREE_FRAC = O("BUDGET_FREE_FRAC", 0.15)
local PREV_RESERVE_S = O("PREV_RESERVE_S", 8)          -- WAVE_SWAP: a lab on the previous stance's units picks only while the army budget holds this many seconds of income
local function BudgetUpdate(frame, share, income, metalFill, metalCur, metalStorage)
    local last = budget.frame
    budget.frame = frame
    budget.free = metalFill >= BUDGET_FREE_FILL
        or ((metalCur or 0) >= BUDGET_FREE_BANK and metalFill >= BUDGET_FREE_FRAC)
    if (metalCur or 0) >= BUDGET_FREE_BANK and frame - (budget.logF or -1e9) >= 900 then
        budget.logF = frame
        Spring.Echo(string.format("[FLOAT] %d:%02d metal bank %.0f (%.0f%% of storage), share %.2f, army budget %.0f, budget %s, energy fill %.0f%%",
            math.floor(frame / 1800), math.floor(frame / 30) % 60, metalCur, 100 * metalFill, share, budget.v,
            budget.free and "lifted" or "limiting", 100 * (budget.eFill or 0)))
    end
    if not last then return end
    local rate = income * share
    budget.rate = rate
    budget.v = math.min(budget.v + rate * (frame - last) / 30, math.max(400, rate * BUDGET_CAP_SECONDS))
end

local function StancePick(labDefID, labID)
    local ST = WG and WG.Strategy
    if not ST then return nil end
    if budget.frame and not budget.free and budget.v <= 0 then return nil end
    local set = CanBuildSet(labDefID)
    local defID
    if RAID.swap then defID = ST:Pick(function(d) return set[d] and IsFastDef(d) end) end
    if not defID then
        -- Round 3 (the 60-flak flood): a lab whose only stance unit is a small-share one (a T2 vehicle plant in raid_late can
        -- build corsent and nothing else) took it at every order, since the pick is the most under-share unit even when
        -- that is over its share.  Small-share units go only while below their share; the rest pick as before.
        local small = {}
        for _, u in ipairs(ST.current and ST.current.units or {}) do
            if u.defID and u.share < RAID.SMALL_SHARE then small[u.defID] = true end
        end
        defID = ST:Pick(function(d) return set[d] end, nil, true, labID)
        if not defID then defID = ST:Pick(function(d) return set[d] and not small[d] end, nil, nil, labID) end
    end
    -- WAVE_SWAP: a lab the new stance has no use for, waiting to be swapped out, keeps making the previous stance's units
    local SPN = WG and WG.Spine
    -- (user 2026-11-23: only from what the new stance's labs leave -- a previous-stance pick needs PREV_RESERVE_S seconds of army income in the bucket;
    -- with ~18 old vehicle plants on Incisors and 1-3 new T2 plants the old ones took most of the budget and the Tigers came 2 min late)
    local prevOK = budget.free or not budget.frame or budget.v >= PREV_RESERVE_S * (budget.rate or 0)
    if not defID and prevOK and labID and ST.PickPrev and SPN and SPN.IsReplacing and SPN.IsReplacing(labID) then
        local set2 = CanBuildSet(labDefID)
        defID = ST:PickPrev(function(d) return set2[d] end)
    end
    if defID then
        ST:Note(defID)
        budget.v = budget.v - ((UnitDefs[defID] and UnitDefs[defID].metalCost) or 0)
    end
    return defID
end

-- STANCE_BOT: the cheapest ring radar unit a lab can build (nil if none; cached per lab type).
local ringRadarPick = {}   -- [labDefID] = defID | false
local function RingRadarPick(labDefID)
    local c = ringRadarPick[labDefID]
    if c ~= nil then return c or nil end
    local best
    local ld = UnitDefs[labDefID]
    for _, optID in ipairs(ld and ld.buildOptions or {}) do
        if KindOf(optID) == "ringradar" then
            local od, bd = UnitDefs[optID], best and UnitDefs[best]
            if not bd or (od.metalCost or 0) < (bd.metalCost or 0) then best = optID end
        end
    end
    ringRadarPick[labDefID] = best or false
    if best then Spring.Echo("[LabCtrl] " .. (ld.name or "?") .. " ring radar unit: " .. UnitDefs[best].name) end
    return best
end

-- A lab of the slot spine (bar_framework/slot_spine.lua): cons first (the spine asks for them), then, for T2 labs, the
-- stance's units.  T1 labs (and the adopted vehicle plant) take their stance units in the normal picks below, after
-- scouts, the defence floor and the standing roles.
-- Saviors (cormabm, mobile anti-nuke, built by the T2 vehicle plant): how many we want at this income / enemy silos seen.
local function SaviorWant()
    local _, _, _, inc = Spring.GetTeamResources(myTeamID, "metal")
    inc = inc or 0
    local mb = WG and WG.MetalBot
    local silos = mb and mb.intel and mb.intel.silos or 0
    local cover = CH.SaviorWant(WG)   -- defense_crew cover plan
    if cover then return cover end
    local want = 0
    if inc >= 350 or silos > 0 then want = 1 end
    if inc >= 800 or (silos > 0 and inc >= 350) then want = 2 end
    if inc >= 1500 or (silos > 1 and inc >= 800) then want = 3 end
    return want
end
local function SaviorHave(labID)
    local sd = UnitDefNames[ROLES.Get("savior")]
    local id = sd and sd.id
    if not id then return 0 end
    local n = #(Spring.GetTeamUnitsByDefs(myTeamID, { id }) or {})
    for lab in pairs(labs) do
        for _, c in ipairs(spGetFactoryCommands and spGetFactoryCommands(lab, -1) or {}) do
            if c.id == -id then n = n + 1 end
        end
    end
    return n
end

-- ── Widget callbacks ──────────────────────────────────────────────────────────

-- ── Bot configuration (the K table the bot passes to Install) ────────────────────────────────────────────────────────────
-- Scalars were read by O() above.  Tables are merged here, before the first callback:
--   K.ARMY_PICKS  = { role = { "unitname", ... } }  replaces those roles    K.BLACKLIST = { unitname = true }  replaces the list
--   K.NOT_SCOUTS  = { unitname = true }             replaces the list        K.GUARD_NAMES = { unitname = true }  replaces the list
--   K.RAID / K.RR = { FIELD = value }               overrides those fields of the raid-response / ring-radar tables
for role, names in pairs(K.ARMY_PICKS or {}) do ARMY_PICKS[role] = names end
for _, tname in ipairs({ "BLACKLIST", "NOT_SCOUTS", "GUARD_NAMES" }) do
    if K[tname] then
        local t = (tname == "BLACKLIST" and BLACKLIST) or (tname == "NOT_SCOUTS" and NOT_SCOUTS) or GUARD_NAMES
        for k in pairs(t) do t[k] = nil end
        for k, v in pairs(K[tname]) do t[k] = v end
    end
end
for k, v in pairs(K.RAID or {}) do RAID[k] = v end
for k, v in pairs(K.RR or {}) do RR[k] = v end

function widget:Initialize()
    myTeamID = spGetMyTeamID()
    local okU, rU = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_query.lua")
    if okU then UQ = rU
    else Spring.Echo("[LabCtrl] ERROR loading unit_query: " .. tostring(rU)) end
    local okL, rL = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/lab_broker.lua")
    if okL then
        LB = rL
        lb = LB.New{ cfg = { ORDER_GRACE = LAB_ORDER_GRACE, PENDING_FIRST = O("PENDING_FIRST", false), UNIT_ALLOW = K.UNIT_ALLOW } }
        RegisterWants()
        CH.Publish(WG, "LabBroker", { LB = LB, lb = lb })    -- the macro's con orders (line_transition) go through the same broker
    else Spring.Echo("[LabCtrl] ERROR loading lab_broker: " .. tostring(rL)) end
    if DEBUG then Spring.Echo("[LabCtrl] Initialized team=" .. tostring(myTeamID)) end
end

-- A unit starting in a lab means that lab's pending insert has been honoured.  Scouts
-- are counted from here, not only once finished: counting finished scouts alone let
-- every idle lab queue one each tick while the earlier ones were still being built,
-- and one lab turned out six scouts in six seconds during an air alarm.
function widget:UnitCreated(unitID, unitDefID, teamID, builderID)
    if teamID ~= myTeamID then return end
    if lb and builderID then LB.UnitStarted(lb, builderID) end
    if SQUAD.LO then SQUAD.LO.UnitCreated(unitID, unitDefID, builderID) end
    if SINK_ON or O("SPINE_DECOYS", false) then SK.OnCreated(unitID, unitDefID, builderID) end
    if builderID and SQUAD.ScoutLabKind(builderID) then SQUAD.sclBorn[unitID] = true; return end   -- the scout wing counts its own (mb.scoutWing)
    if SQUAD.LO and SQUAD.WING_KEYS[SQUAD.LO.Origin(unitID) or ""] then SQUAD.sclBorn[unitID] = true; return end   -- (scout_wing ORDERS: its requests' scouts)
    local kind = KindOf(unitDefID)
    if kind then
        building[unitID] = kind
        for i = 1, #ordered do
            if ordered[i].defID == unitDefID then table.remove(ordered, i); break end
        end
    end
end

function widget:UnitFinished(unitID, unitDefID, teamID)
    if teamID ~= myTeamID then return end
    local d = UnitDefs[unitDefID]
    if not d then return end
    if (SINK_ON or O("SPINE_DECOYS", false)) and SK.decoys[unitID] then SK.Assign(unitID) end
    if SQUAD.LO then SQUAD.LO.UnitDone(unitID) end

    if d.isFactory then
        labs[unitID] = unitDefID
        local labName = d.name or "?"
        if DEBUG then Spring.Echo("[LabCtrl] Lab registered id=" .. unitID .. " def=" .. labName) end

        return
    end

    building[unitID] = nil
    if SQUAD.sclBorn[unitID] then SQUAD.sclBorn[unitID] = nil; return end     -- the scout wing's, not one of scout_net's scouts
    local kind = KindOf(unitDefID)
    if kind == "rez" then myRez[unitID] = true; return end
    if kind == "ringradar" then RR.mine[unitID] = true; return end
    if kind == "radar" then myRadar[unitID] = true; return end
    if kind == "bomber" then myBombers[unitID] = true; return end
    if kind == "guard" then myGuards[unitID] = true; return end
    if kind == "shuri" then myShuri[unitID] = true; return end
    if kind == "groundaa" then myGroundAA[unitID] = true; return end
    if IsScoutDef(d) and not myScouts[unitID] then
        myScouts[unitID] = true
        scoutCount = scoutCount + 1
    elseif IsFighterDef(unitDefID) then
        myFighters[unitID] = true
    elseif IsDefenderDef(d) then
        myDefenders[unitID] = true
    end
end

function widget:UnitDestroyed(unitID)
    if SINK_ON or O("SPINE_DECOYS", false) then SK.OnDestroyed(unitID) end
    labs[unitID]        = nil
    myFighters[unitID]   = nil
    myDefenders[unitID]  = nil
    myRez[unitID]        = nil
    RR.mine[unitID]      = nil
    myRadar[unitID]      = nil
    myBombers[unitID]    = nil
    myGuards[unitID]     = nil
    myShuri[unitID]      = nil
    myGroundAA[unitID]   = nil
    building[unitID]     = nil
    if lb then LB.Forget(lb, unitID) end
    if SQUAD.LO then SQUAD.LO.UnitDone(unitID); SQUAD.LO.ForgetLab(unitID); SQUAD.LO.UnitGone(unitID) end
    SQUAD.sclBorn[unitID] = nil
    armyFlip[unitID]     = nil
    if myScouts[unitID] then
        myScouts[unitID] = nil
        scoutCount = math.max(0, scoutCount - 1)
    end
end

local function CountAlive(set)
    local n = 0
    for uid in pairs(set) do
        if spGetUnitDefID(uid) then n = n + 1 else set[uid] = nil end
    end
    return n
end

-- Everything of a kind we already have or have asked for: alive, being built, and
-- ordered but not started.  Stale orders expire so a dropped one cannot block forever.
-- metal + energy/70 (game_mechanics 2.3)
local function UnitValue(defID)
    local d = defID and UnitDefs[defID]
    return d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
end

-- With `valued`, the total value (UnitValue) instead of the count.
local firstConAt = {}      -- [labID] = frame of the last spine-con-first order (one at a time, 20 s apart)
local function frame_now_ok(frame, labID)
    if firstConAt[labID] and (frame or 0) - firstConAt[labID] < 600 then return false end
    firstConAt[labID] = frame
    return true
end
local function Have(kind, frame, valued)
    for i = #ordered, 1, -1 do
        if frame - ordered[i].frame > ORDER_TTL then table.remove(ordered, i) end
    end
    local n = 0
    for _, o in ipairs(ordered) do
        if o.kind == kind then n = n + (valued and UnitValue(o.defID) or 1) end
    end
    for uid, k in pairs(building) do
        local defID = spGetUnitDefID(uid)
        if not defID then building[uid] = nil
        elseif k == kind then n = n + (valued and UnitValue(defID) or 1) end
    end
    local sets = { ringradar = RR.mine, scout = myScouts, fighter = myFighters, defender = myDefenders,
                   rez = myRez, radar = myRadar, bomber = myBombers, guard = myGuards, shuri = myShuri, groundaa = myGroundAA }
    local alive = sets[kind] or myDefenders
    if not valued then return n + CountAlive(alive) end
    for uid in pairs(alive) do
        local defID = spGetUnitDefID(uid)
        if defID then n = n + UnitValue(defID) else alive[uid] = nil end
    end
    return n
end

-- How much fighter value we want right now (see AA_VALUE_RATIO).
local FIGHTER_UNIT = nil
local lastFighterWant = nil
local function FighterWant(frame)
    if not FIGHTER_UNIT then
        local ud = UnitDefNames and UnitDefNames[ROLES.Get("fighter_t1")]
        FIGHTER_UNIT = ud and UnitValue(ud.id) or 113
    end
    local intel = WG and WG.MetalBot and WG.MetalBot.intel
    local want = FIGHTER_TARGET * FIGHTER_UNIT
    if intel then
        if (intel.airLabs or 0) > 0 then want = want + AIRLAB_FIGHTERS * FIGHTER_UNIT end
        if (intel.t2AirLabs or 0) > 0 then want = want + T2AIRLAB_FIGHTERS * FIGHTER_UNIT end
        want = want + (intel.airValue or 0) * AA_VALUE_RATIO
    end
    -- user 2026-10-31: enemy air-to-ground units near a raid group (mb.raidAir, click_army AirPressure): that many more fighters
    local ra = WG and WG.MetalBot and WG.MetalBot.raidAir
    if AIR_PRESSURE_FIGHTERS > 0 and ra and ra.active then want = want + AIR_PRESSURE_FIGHTERS * FIGHTER_UNIT end
    want = math.min(want, FIGHTER_MAX * FIGHTER_UNIT)
    -- LINE_CLICK_v16: bombers heading for the base (mb.airAlarm, unit controller): fighters now, ahead of
    -- everything the labs were doing, in proportion to the wing -- AIR_ALARM_PER_BOMBER each, at least AIR_ALARM_MIN.
    local alarm = WG and WG.MetalBot and WG.MetalBot.airAlarm
    if alarm and frame - alarm.frame <= AIR_ALARM_TTL then
        local alarmWant = math.max(AIR_ALARM_MIN, math.ceil(alarm.n * AIR_ALARM_PER_BOMBER)) * FIGHTER_UNIT
        want = math.max(want, math.min(alarmWant, FIGHTER_MAX * FIGHTER_UNIT))
    end
    want = want + WingFighterWant(frame)
    local bucket = math.floor(want / FIGHTER_UNIT)
    if bucket ~= lastFighterWant then
        lastFighterWant = bucket
        local sec = math.floor(frame / 30)
        Spring.Echo(string.format("[LabCtrl] %d:%02d fighter target %.0f (~%d fighters): "
            .. "enemy air %.0f, air labs %d (T2 %d)", math.floor(sec / 60), sec % 60, want,
            bucket, intel and intel.airValue or 0, intel and intel.airLabs or 0,
            intel and intel.t2AirLabs or 0))
    end
    return want
end


-- ── The lab broker: this tick's facts, per-lab facts, and the wants ───────────
-- bar_framework/lab_broker.lua owns the queue mechanics (read, tail order, insert ahead of a busy queue, grace, pending).  This
-- file says WHAT each lab should make: GameFrame fills C (counts and room, this tick), Describe works out one lab's facts, and
-- the wants below are the rules, in priority order (high first).  A new unit rule is one AddWant, not an edit of a cascade.

local C = {}   -- this tick's counts, room, stall and resource state (GameFrame fills it; Bump moves it as orders go out)

-- ── The sink: sink labs, decoy commanders (RAID_BOT has none; DRAGON_ECO's lab controller is where this came from) ────────────
local CMD_GUARD = (CMD and CMD.GUARD) or 25
local function DefIDOf(name) local d = UnitDefNames and UnitDefNames[name]; return d and d.id end

-- PUSH (2026-11-25, user: "a pounder attack ... As the spine gets closer to the enemy try and force a pounder wall.  It needs to be added in slowly
-- so the fast units can keep raiding ... Just 3-5 pounders in a group can be a real menace"; heavy_push.lua runs them): the heavy push units
-- (PUSH.UNITS, in this order of preference per lab) are kept at a share of the army's value that grows from SHARE_MIN to SHARE_MAX as our ground
-- lab nearest the enemy's start goes from FAR to NEAR of the start-to-start distance.  -> metal still to order (C.pushRoom).
--   PUSH = { UNITS = { "corlevlr", "corthud" }, SHARE_MIN = 0.06, SHARE_MAX = 0.25, FAR = 0.75, NEAR = 0.4, FROM = 6 * 60 * 30, NEAR_K = 0.5 }
-- NEAR_K (2026-11-25, user: "when they are made prioritize labs closer to the front ... tell it ~where a unit is going to be used and it picks the
-- nearest lab to that location.  You still need to use many labs, just have a bias towards labs that are close"): the push units are used at the
-- enemy's start; the labs that can build one are ranked by their distance to it (0 = nearest), and the k-th nearest takes a push order only while
-- the push is short by more than NEAR_K x k units' cost -- the front lab whenever it is short, the back ones only for a big shortfall.
local compOn, compLogF, compDefs = false, -1e9, nil
local function ComplementStep(mb, frame, income)
    local P = K.COMPLEMENT
    local LO = WG and WG.LabOrders
    if not (P and LO) then return end
    local unit, labN = P.UNIT or "correap", P.LAB or "coravp"
    local ud, ld, nd = UnitDefNames[unit], UnitDefNames[labN], UnitDefNames[ROLES.Get("nano")] or UnitDefNames.cornanotc
    if not (ud and ld) then return end
    local cost = (ld.metalCost or 0) + (P.NANOS or 8) * ((nd and nd.metalCost) or 0)
    local pay = (income or 0) * (P.PAY_S or 30)
    local was = compOn
    local minInc = P.MIN_INCOME or 0
    if not compOn and frame >= (P.FROM or 0) and pay >= cost and (income or 0) >= minInc then compOn = true
    elseif compOn and (pay < (P.OFF_FRAC or 0.6) * cost or (income or 0) < (P.OFF_FRAC or 0.6) * minInc) then compOn = false end
    if was ~= compOn then
        Spring.Echo(string.format("[CMP] %d:%02d %s: %s (the %s + %d nanos cost %.0f; %ds of income = %.0f)", math.floor(frame / 1800), math.floor(frame / 30) % 60,
            unit, compOn and "ON -- they can be paid" or "off", labN, P.NANOS or 8, cost, P.PAY_S or 30, pay))
    end
    if not compOn then
        -- PLAN_INCOME: from this income the lab is already planned (the request with n = 0), so it stands when MIN_INCOME opens the units
        if P.PLAN_INCOME and frame >= (P.FROM or 0) and (income or 0) >= P.PLAN_INCOME then
            LO.Request("complement", { picks = { unit }, n = 0, tier = P.TIER or "normal" })
        else LO.Drop("complement") end
        return
    end
    compDefs = compDefs or { ud.id }
    local n, have = 0, 0
    for _, uid in ipairs(Spring.GetTeamUnitsByDefs(myTeamID, compDefs) or {}) do n = n + 1; have = have + (ud.metalCost or 0) end
    local army = (mb and (mb.armyValue or mb.armyGround)) or 0
    local want = math.min((P.MAX or 12) - n, math.ceil(((P.SHARE or 0.10) * army - have) / math.max(1, ud.metalCost or 1)))
    want = math.max(0, want)
    -- (renewed with n = 0 too: the request keeps the spine's lab for it planned)
    LO.Request("complement", { picks = { unit }, n = want, tier = P.TIER or "normal" })
    if frame - compLogF >= 1800 then
        compLogF = frame
        Spring.Echo(string.format("[CMP] %d:%02d %s: %d alive (%.0f metal), army %.0f -> %d more asked", math.floor(frame / 1800), math.floor(frame / 30) % 60, unit, n, have, army, want))
    end
end

local pushDefs, pushStart
local function PushRoom(mb, frame)
    local P = K.PUSH
    if not P or frame < (P.FROM or 0) then return 0, 0 end
    if not pushDefs then
        pushDefs = {}
        for _, n in ipairs(P.UNITS or { "corlevlr", "corthud" }) do local d = DefIDOf(n); if d then pushDefs[#pushDefs + 1] = d end end
    end
    if not pushStart then
        local mx, _, mz = Spring.GetTeamStartPosition(myTeamID)
        local myAlly = select(6, Spring.GetTeamInfo(myTeamID, false))
        local gaia = Spring.GetGaiaTeamID and Spring.GetGaiaTeamID()
        for _, t in ipairs(Spring.GetTeamList() or {}) do
            local ally = select(6, Spring.GetTeamInfo(t, false))
            if t ~= gaia and ally ~= myAlly then
                local fx, _, fz = Spring.GetTeamStartPosition(t)
                if fx and mx then pushStart = { mx = mx, mz = mz, fx = fx, fz = fz }; break end
            end
        end
        if not pushStart then return 0, 0 end
    end
    local ps = pushStart
    local D = math.max(1, math.sqrt((ps.fx - ps.mx) ^ 2 + (ps.fz - ps.mz) ^ 2))
    local near = 1e9
    for _, uid in ipairs(Spring.GetTeamUnits(myTeamID) or {}) do
        local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
        if d and d.isFactory and not (d.name or ""):find("ap$") then
            local x, _, z = Spring.GetUnitPosition(uid)
            if x then near = math.min(near, math.sqrt((x - ps.fx) ^ 2 + (z - ps.fz) ^ 2)) end
        end
    end
    local frac = near / D
    local far, nr = P.FAR or 0.75, P.NEAR or 0.4
    local q = math.max(0, math.min(1, (far - frac) / math.max(0.01, far - nr)))
    local share = (P.SHARE_MIN or 0.06) + ((P.SHARE_MAX or 0.25) - (P.SHARE_MIN or 0.06)) * q
    local have = 0
    for _, uid in ipairs(Spring.GetTeamUnitsByDefs(myTeamID, pushDefs) or {}) do
        local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
        if d then have = have + (d.metalCost or 0) end
    end
    local army = (mb and (mb.armyValue or mb.armyGround)) or 0
    -- NEAR_K: rank the labs that can build a push unit by their distance to where it is used (the enemy's start)
    local ranked = {}
    for _, uid in ipairs(Spring.GetTeamUnits(myTeamID) or {}) do
        local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
        if d and d.isFactory and not Spring.GetUnitIsBeingBuilt(uid) then
            local can = CanBuildSet(d.id)
            local ok = false
            for _, pd in ipairs(pushDefs) do if can[pd] then ok = true; break end end
            if ok then
                local x, _, z = Spring.GetUnitPosition(uid)
                if x then ranked[#ranked + 1] = { id = uid, d = math.sqrt((x - ps.fx) ^ 2 + (z - ps.fz) ^ 2) } end
            end
        end
    end
    table.sort(ranked, function(a, b) if a.d ~= b.d then return a.d < b.d end return a.id < b.id end)
    C.pushRank = {}
    for k, e in ipairs(ranked) do C.pushRank[e.id] = k - 1 end
    return share * army - have, share
end
local function SinkLabs()          -- the finished sink labs, in id order
    local out = {}
    if O("SPINE_DECOYS", false) and not SINK_ON then
        SK.spineDragon = SK.spineDragon or {}       -- [labID] = the record the decoy code keeps for a spine Dragon lab
        local spineDragon = SK.spineDragon
        local N = WG and WG.Needs
        local seen = {}
        for _, id in ipairs((N and N.DragonLabs and N.DragonLabs()) or {}) do
            if spGetUnitDefID(id) then
                local x, _, z = Spring.GetUnitPosition(id)
                spineDragon[id] = spineDragon[id] or { id = id, x = x, z = z, ready = true, decoys = {}, decoyMax = DECOY_PER_LAB }
                out[#out + 1] = spineDragon[id]
                seen[id] = true
            end
        end
        for id in pairs(spineDragon) do if not seen[id] then spineDragon[id] = nil end end
        table.sort(out, function(a, b) return a.id < b.id end)
        return out
    end
    for _, L in pairs(CH.SinkLabs(WG)) do
        if L.id and L.ready and spGetUnitDefID(L.id) then out[#out + 1] = L end
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end
local function IsSinkLab(id) return CH.SinkLabs(WG)[id] ~= nil end
-- The rez lab's id while it stands (published by line_transition/rez_lab.lua as WG.RezLab = { id }), else nil.
local function RezLabID()
    local r = WG and WG.RezLab
    return (r and r.id and spGetUnitDefID(r.id)) and r.id or nil
end
-- SUPPORT (bar_framework/army_groups.lua, user 2026-10-30): the army groups' support elements are built up to a fixed size, not as a share.
-- WG.MetalBot.support[el] = { want, have, made, picks } (the unit controller); room = want - held - (ordered - made), a stalled order is
-- forgotten after 3 minutes (the garrison's rule).  spam is the spam lab's alone ("spam-lab") and rez is the rez floor's (C.rezRoom), so
-- neither is in SUP_ORDER.  (Functions on SQUAD: GameFrame has no upvalue slots left.)
SQUAD.SUP_ORDER = { "aa", "antinuke", "jammer" }
function SQUAD.SupportRooms(sup, frame)
    local rooms = {}
    for _, el in ipairs(SQUAD.SUP_ORDER) do
        local w = sup and sup[el]
        if w and (w.want or 0) > 0 and w.picks then
            local T = SQUAD.sup[el] or { ordered = 0, made = 0, moved = 0, lastOrder = 0 }
            SQUAD.sup[el] = T
            local made = w.made or 0
            if made ~= T.made then T.made, T.moved = made, frame end
            if T.ordered < made then T.ordered = made end
            if T.ordered > made and frame - math.max(T.moved, T.lastOrder) > 5400 then T.ordered = made end
            local room = w.want - (w.have or 0) - (T.ordered - made)
            if room > 0 then rooms[el] = room end
        end
    end
    return rooms
end
-- The best of `picks` (names, best first) that any lab we own can build: a T1 lab does not make a Lasher while a T2 vehicle plant could make
-- the flak truck.
-- A raid group is held at the stage waiting for support (unit_runtime launchGate publishes mb.supportHold = { el, have (the pool), need, frame }):
-- { el, room } = what is still to be ordered to reach `need` (units already on order count), nil when nobody waits.
function SQUAD.SupportHold(mb, frame)
    local h = mb and mb.supportHold
    if not (h and frame - (h.frame or -1e9) <= 90) then return nil end
    local T, w = SQUAD.sup[h.el], mb.support and mb.support[h.el]
    if not (T and w) then return nil end
    -- orders that no unit has answered for 20 s are forgotten (a unit lost in the queue, one that went to another owner ...): the passive books wait 3
    -- minutes for that, and a group held for its AA cannot (games A-C, 2026-10-31: the pool stood at 0-5 of 6 for over a minute with orders "pending")
    local made = w.made or 0
    if T.ordered > made and frame - math.max(T.moved or 0, T.lastOrder or 0) > 600 then T.ordered = made end
    local room = (h.need - h.have) - math.max(0, T.ordered - made)
    if room <= 0 then return nil end
    return { el = h.el, room = room }
end
function SQUAD.BestPick(picks)
    for _, n in ipairs(picks or {}) do
        local ud = UnitDefNames and UnitDefNames[n]
        if ud then
            for _, defID in pairs(labs) do
                if CanBuildSet(defID)[ud.id] then return ud.id end
            end
        end
    end
    return nil
end
-- SCOUT WING: "air" / "ground" when labID is one of the scout labs (line_transition/scout_lab.lua publishes WG.ScoutLabs = { air, ground }), else nil.
function SQUAD.ScoutLabKind(labID)
    local r = WG and WG.ScoutLabs
    if not (r and labID) then return nil end
    if r.air == labID then return "air" end
    if r.ground == labID then return "ground" end
    return nil
end
-- a scout lab stands: the other labs' scout wants (scout, scout-ahead) leave scouting past the floor (SCOUTS_FIRST) to the wing
function SQUAD.ScoutLabUp()
    local r = WG and WG.ScoutLabs
    return r ~= nil and ((r.air and spGetUnitDefID(r.air)) or (r.ground and spGetUnitDefID(r.ground))) and true or false
end
-- ... or the scout wing orders its scouts through lab_orders (scout_wing ORDERS: mb.scoutWing.orders once its gates have passed)
SQUAD.WING_KEYS = { ["wing:air"] = true, ["wing:gnd"] = true }
function SQUAD.WingUp()
    if SQUAD.ScoutLabUp() then return true end
    local sw = WG and WG.MetalBot and WG.MetalBot.scoutWing
    return sw ~= nil and sw.orders == true
end
-- REZ_ORDERS: this tick's rez room as the "rez:floor" request; the room left for the other rez wants (rez-starter) is cut by what waits in the queues
function SQUAD.RezOrders()
    local LO = SQUAD.LO
    if not (SQUAD.REZ_ORDERS and LO) then return end
    local st = LO.Status("rez:floor")
    local wait, bld = st and st.queued or 0, st and st.building or 0     -- (Have("rez") counts the started ones already)
    LO.Request("rez:floor", { picks = { ROLES.Get("rez_bot") }, n = math.max(0, C.rezRoom + bld), tier = (SQUAD.REZ_ORDERS == "high") and "high" or "normal",
                              budget = false, require = LO.FirstLabsReady, free_labs = true })
    C.rezRoom = C.rezRoom - wait
end
-- The spam lab's id while it stands (line_transition/spam_lab.lua publishes WG.SpamLab = { id }), else nil.
function SQUAD.SpamLabID()
    local r = WG and WG.SpamLab
    return (r and r.id and spGetUnitDefID(r.id)) and r.id or nil
end

-- The macro's starter bot lab (WG.StarterLab() -> labID, conOpen): it is held for the macro's cons, but makes rez bots between them ("rez-starter").
function SQUAD.StarterLab()
    local f = WG and WG.StarterLab
    if not f then return nil, false end
    local id, conOpen = f()
    if id and spGetUnitDefID(id) then return id, conOpen end
    return nil, false
end

-- Rez bots still to order: the floor (REZ_BASE + army / REZ_PER_ARMY, from REZ_START_FRAME) or the broker's demand, whichever is more, at most
-- REZ_MAX and one per REZ_INCOME_PER_BOT of income; minus what we have; plus the army groups' rez elements.
function SQUAD.RezRoom(mb, frame, metalIncome, have)
    local floor = frame < REZ_START_FRAME and 0 or (REZ_BASE + math.floor(((mb and mb.armyCount) or 0) / REZ_PER_ARMY))
    if SQUAD.REZ_FLOOR_PAYS and floor > 0 then
        local rd = UnitDefNames and UnitDefNames[ROLES.Get("rez_bot")]
        local per = SQUAD.REZ_FLOOR_PAYS * ((rd and rd.metalCost) or 130)
        local reclaim = (mb and mb.rez and mb.rez.reclaim) or 0
        floor = math.min(floor, math.floor(reclaim / math.max(1, per)))
    end
    local want = floor
    local d = SQUAD.REZ_DEMAND and mb and mb.rez
    if d and (d.want or 0) > 0 then
        local byIncome = math.floor(metalIncome / math.max(1, SQUAD.REZ_INCOME_PER_BOT))
        want = math.max(floor, math.min(d.want, byIncome))
    end
    return math.min(REZ_MAX, want) - have + ((mb and mb.support and mb.support.rez and mb.support.rez.want) or 0)
end
-- the line's decoy labs (line_decoy.lua: T2 bot labs on the line, 8 decoys assist each), alive, in id order
local function LineLabs()
    local out, seen = {}, {}
    for _, L in pairs(CH.DecoyLabs(WG)) do
        if L.id and L.ready and spGetUnitDefID(L.id) then out[#out + 1] = L; seen[L.id] = true end
    end
    -- any other lab that has made decoys (a slot's T2 bot lab, the line's T2 bot lab) is assisted by its own decoys too, 8 each
    for id, L in pairs(SK.own) do
        if not seen[id] then
            if spGetUnitDefID(id) then out[#out + 1] = L else SK.own[id] = nil end
        end
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end
local function DecoyWant()
    local list, line = SinkLabs(), LineLabs()
    local plan = CH.SinkPlan(WG)
    if #list == 0 and not (plan and plan.jobs > 0) then return 0 end
    local room = 0
    for _, L in ipairs(list) do room = room + (L.decoyMax or DECOY_PER_LAB) end
    for _, L in ipairs(line) do room = room + (L.decoyMax or 8) end
    if plan then room = room + plan.jobs * plan.perLab end        -- sink labs being placed: their decoys can be on the way already
    return LEDGER.DecoyDemand(C.metalIncome, room, { spend = DECOY_SPEND, rate = (plan and plan.rate) or DECOY_METAL_RATE, min = DECOY_MIN })
end
local function DecoyHave(frame)
    local n = 0
    for uid in pairs(SK.decoys) do if spGetUnitDefID(uid) then n = n + 1 else SK.decoys[uid] = nil end end
    local keep = {}
    for _, f in ipairs(SK.orders) do if frame - f <= DECOY_ORDER_TTL then keep[#keep + 1] = f end end
    SK.orders = keep
    return n + #SK.orders
end
-- each decoy guards (assists) one sink lab: the one with the fewest when it has none (or its lab died); idle ones are re-told
local function AssignDecoy(uid, list)
    local best, bestN
    -- first the lab that made it: the decoys assist their own lab (up to 8), so every decoy-making lab has its build power
    local mk = SK.born[uid]
    if mk and spGetUnitDefID(mk) and not IsSinkLab(mk) and not CH.DecoyLabs(WG)[mk] then
        local rec = SK.own[mk] or { id = mk, decoys = {}, decoyMax = 8, ready = true, line = true, own = true }
        SK.own[mk] = rec
        local n = 0
        for d in pairs(rec.decoys) do if SK.lab[d] == mk and spGetUnitDefID(d) then n = n + 1 end end
        if n < rec.decoyMax then best, bestN = rec, n end
    end
    if best then
        SK.lab[uid] = best.id
        best.decoys[uid] = true
        spGiveOrderToUnit(uid, CMD_GUARD, { best.id }, {})
        Spring.Echo(string.format("[LabCtrl] decoy %d assists its own lab %d (%d/%d)", uid, best.id, bestN + 1, best.decoyMax))
        return best
    end
    -- the line's decoy labs fill first (8 each: build power for more decoys), then the sink labs share the rest
    for _, group in ipairs({ LineLabs(), list }) do
        for _, L in ipairs(group) do
            local n = 0
            for d in pairs(L.decoys) do if SK.lab[d] == L.id and spGetUnitDefID(d) then n = n + 1 end end
            if n < (L.decoyMax or DECOY_PER_LAB) and (not bestN or n < bestN) then best, bestN = L, n end
        end
        if best then break end
    end
    if not best then return nil end
    SK.lab[uid] = best.id
    best.decoys[uid] = true
    spGiveOrderToUnit(uid, CMD_GUARD, { best.id }, {})
    if best.line then Spring.Echo(string.format("[LabCtrl] decoy %d assists line lab %d (%d/%d)", uid, best.id, (bestN or 0) + 1, best.decoyMax or 8)) end
    return best
end
function SK.Tick(frame, metalIncome)        -- GameFrame, every 60 frames, before the labs are serviced
    C.decoyDef = DefIDOf(DECOY_UNIT)
    C.decoyRoom = DecoyWant() - DecoyHave(frame)
    -- the unit cap: no new decoys while fewer slots are free than the sink keeps for its unit (WG.SinkPlan.capReserve, metal_sink SINK_CAP_RESERVE)
    local plan = CH.SinkPlan(WG)
    if plan and (plan.capReserve or 0) > 0 then
        local left = LEDGER.CapLeft(myTeamID)
        if left and left < plan.capReserve then C.decoyRoom = 0 end
    end
    local list = SinkLabs()
    local line = LineLabs()
    if #list == 0 and #line == 0 then return end         -- (a decoy lab of the sink's can stand before the first sink lab: its decoys assist it)
    local alive = {}
    for _, L in ipairs(list) do alive[L.id] = L end
    for _, L in ipairs(line) do alive[L.id] = L end
    for uid in pairs(SK.decoys) do
        if spGetUnitDefID(uid) and not Spring.GetUnitIsBeingBuilt(uid) then
            local L = alive[SK.lab[uid] or -1]
            if not L then AssignDecoy(uid, list)
            else
                local q = Spring.GetUnitCommands(uid, 1)
                if not q or #q == 0 then spGiveOrderToUnit(uid, CMD_GUARD, { L.id }, {}) end
            end
        end
    end
end
function SK.Assign(uid) AssignDecoy(uid, SinkLabs()) end      -- (the callbacks are defined above this block, so they reach it through SK)
function SK.OnCreated(unitID, unitDefID, builderID)
    local d = UnitDefs[unitDefID]
    if d and d.name == DECOY_UNIT and builderID and labs[builderID] then
        SK.decoys[unitID] = true
        SK.born[unitID] = builderID
        if #SK.orders > 0 then table.remove(SK.orders, 1) end
    end
end
function SK.OnDestroyed(unitID)
    SK.decoys[unitID] = nil
    local labID = SK.lab[unitID]
    SK.lab[unitID] = nil
    SK.born[unitID] = nil
    local rec = labID and (CH.SinkLabs(WG)[labID] or CH.DecoyLabs(WG)[labID] or SK.own[labID])
    if rec and rec.decoys then rec.decoys[unitID] = nil end
end

-- an order went out: move the counts the wants read, so two labs in one tick cannot both answer the same shortfall
local function Bump(defID)
    local k = KindOf(defID)
    if k == "scout" then C.scoutRoom, C.scoutsHave = C.scoutRoom - 1, C.scoutsHave + 1
    elseif k == "fighter" then C.fighterValue = C.fighterValue + UnitValue(defID)
    elseif k == "defender" then C.defendersHave = C.defendersHave + 1
    elseif k == "rez" then C.rezRoom = C.rezRoom - 1
    elseif k == "radar" then C.radarRoom, C.radarHave = C.radarRoom - 1, C.radarHave + 1
    elseif k == "bomber" then
        C.bomberRoom = C.bomberRoom - 1
        C.wingBomberRoom = C.wingBomberRoom - UnitValue(defID)
        C.planBomberRoom = C.planBomberRoom - UnitValue(defID)
    elseif k == "guard" then C.guardHave = C.guardHave + UnitValue(defID)
    elseif k == "shuri" then C.shuriRoom = C.shuriRoom - 1; C.guardHave = C.guardHave + UnitValue(defID) end
end

-- Facts about one lab this tick: what it is (spine / T1 spine), what it can build (picks, cache), and what the defence rules
-- would give it (def, floor, raidChoice, canScout).  The wants read these; they decide nothing about the queue.
local function Describe(labID, labDefID, frame)
    local SP = C.SP
    local isSpine = (SP and SP.IsLab(labID)) and true or false
    local t1Spine = (isSpine and SP.IsT1Lab(labID)) and true or false
    local leaving = (isSpine and SP.IsLeaving and SP.IsLeaving(labID)) and true or false
    local lab = { id = labID, defID = labDefID, isSpine = isSpine, t1Spine = t1Spine,
                  skip = leaving or not spGetUnitDefID(labID), liftedHold = false }
    if lab.skip then return lab end
    lab.held = CH.TileLabHeld(WG, labID)      -- owes the macro's air cons (or is the starter lab): the air-rush flush leaves it alone
    if lab.held and SQUAD.StarterLab() == labID then       -- the starter lab: rez bots between the macro's cons ("rez-starter")
        local p = GetArmyPicks(labDefID)
        lab.isStarter, lab.rezDef = true, p and p.rez
    end
    if SINK_ON and IsSinkLab(labID) then lab.isSink = true; return lab end    -- no picks: only the "sink" want applies
    -- the sink's decoy labs (metal_sink SINK_DECOY_LABS): decoy commanders and nothing else ("decoy-lab" owns them)
    local dl = SINK_ON and CH.DecoyLabs(WG)[labID]
    if dl and dl.sink then
        lab.isDecoyLab, lab.only = true, "decoy-lab"
        return lab
    end
    -- the line's rez lab: ONE want ("rez-lab") owns its queue (lab.only), so no floor / scout / radar / army rule can fill it
    if RezLabID() == labID then
        local p = GetArmyPicks(labDefID)
        lab.isRezLab, lab.only, lab.rezDef = true, "rez-lab", p and p.rez
        lab.also = { ["rez-army"] = true }              -- REZ_LAB_ARMY: it may also make the stance's units (below)
        return lab
    end
    -- SUPPORT: the spam lab makes the spam element's units and nothing else ("spam-lab" owns it)
    if SQUAD.SpamLabID() == labID then
        lab.isSpamLab, lab.only = true, "spam-lab"
        return lab
    end
    -- PROXY (proxy_base.lua, user 2026-11-08: "It can ignore the stance, its job is to build the best things to stay alive"): a proxy base's lab makes what
    -- the proxy's crew asks for (WG.ProxyBase.want) and nothing else ("proxy-lab" owns it)
    local pb = WG and WG.ProxyBase
    if pb and pb.labs and pb.labs[labID] then
        lab.isProxyLab, lab.only = true, "proxy-lab"
        return lab
    end
    -- SCOUT WING: a scout lab makes the wing's scouts and nothing else ("scout-lab" owns it)
    local sclKind = SQUAD.ScoutLabKind(labID)
    if sclKind then
        lab.isScoutLab, lab.scoutKind, lab.only = true, sclKind, "scout-lab"
        return lab
    end
    -- TILE_BOT: the air lab makes the macro's air cons first, and the opening bot lab is being reclaimed -- nothing of ours goes
    -- in (or ahead of) either queue then.
    local airConsFirst = CH.TileLabHeld(WG, labID)
    -- STANCE_BOT: a raid outranks the macro's hold on the T1 air lab (it owes air cons all game); the stunner / fighter goes in
    -- AHEAD of the queue (the busy-lab branch inserts one at a time), so the cons are delayed by one build at most.
    local liftedHold = false
    -- Round 3 (user 2026-10-14): the air-con hold also gave way to nothing but raids all game (0 floor Shurikens before
    -- 11:00); the standing Shuriken force (RAID.SHURI_STANDING) may go ahead of the owed cons too.
    local shuriLift = false
    if airConsFirst and not AIR_CONS_FIRST and (RAID.airLab or SHURI_LIFT_ALWAYS) and not isSpine and UnitDefs[labDefID] and UnitDefs[labDefID].name == ROLES.Get("lab_t1_air") then
        airConsFirst, liftedHold = false, true
        shuriLift = C.shuriRoom > 0 and (SHURI_LIFT_ALWAYS or Have("shuri", frame) < RAID.SHURI_STANDING)
    end
    lab.liftedHold = liftedHold
    -- T2/T3 spine labs are the spine's alone; T1 spine labs share the normal logic
    local picks = (not isSpine or t1Spine) and not airConsFirst and GetArmyPicks(labDefID)
    if not picks then return lab end
    -- army_share is 0 for the first minutes: a T1 spine lab then makes scouts only.
    if t1Spine and SP.Share() <= 0 then picks = {} end
    lab.picks = picks
    local cache    = GetBuildCache(labDefID)
    lab.cache      = cache
    local armyA    = picks.cheap or picks.vcheap
    local armyB    = picks.main  or picks.vmain
    local defender = picks.vcheap or picks.vmain
    lab.armyA, lab.armyB = armyA, armyB

    -- DEFENCE: goes ahead of the queue if the lab is busy.
    local def, defWhy = nil, nil
    if C.rush then
        if C.urgentCh ~= "ground" and picks.fighter then
            def, defWhy = picks.fighter, "rush-air"
        elseif C.urgentCh ~= "air" then
            def, defWhy = defender or armyA or armyB, "rush-ground"
        end
    end
    local needFighter = C.fighterValue < C.fighterWant
    -- Bombers inbound: a fighter goes ahead of the queue in every lab that can build one.
    if not def and C.airAlarm and needFighter and picks.fighter then
        def, defWhy = picks.fighter, "alarm-fighter"
    end
    local defenderWant = DEFENDER_TARGET
    if defender and C.enemyGround > 0 then
        defenderWant = math.min(DEFENDER_MAX, math.max(defenderWant,
            math.ceil(DEFENDER_ENEMY_RATIO * C.enemyGround / math.max(1, UnitValueOf(defender)))))
    end
    local needDefender = C.defendersHave < defenderWant
    local floor, floorWhy = nil, nil
    local isShuriLab = picks.cheap and UnitDefs[picks.cheap] and UnitDefs[picks.cheap].name == ROLES.Get("stunner")
    -- RAID_BOT (user 2026-10-13): a standing Shuriken force comes before the fighter floor until RAID.SHURI_STANDING stand (in
    -- the reviewed games the fighter floor -- 40 fighters against heavy enemy air -- took every slot)
    if isShuriLab and C.shuriRoom > 0 and (SHURI_LIFT_ALWAYS or Have("shuri", frame) < RAID.SHURI_STANDING) then
        floor, floorWhy = picks.cheap, "floor-shuriken"
    elseif needFighter and picks.fighter then
        floor, floorWhy = picks.fighter, "floor-fighter"
    elseif C.shuriRoom > 0 and isShuriLab then
        floor, floorWhy = picks.cheap, "floor-shuriken"
    elseif needDefender and defender then
        floor, floorWhy = defender, "floor-defender"
    end
    local canScout = not C.rush and C.scoutRoom > 0 and #cache.scouts > 0
    -- STANCE_BOT: the T1 air lab (builds Shurikens, no ground units) makes stunners -- or fighters -- while raided
    local raidChoice = nil
    if RAID.airLab and not isSpine and picks.cheap and not picks.vcheap and not picks.vmain
       and UnitDefs[picks.cheap] and UnitDefs[picks.cheap].name == ROLES.Get("stunner") then
        local stunMax = RAID.airSup and RAID.STUN_MAX_AIRSUP or RAID.STUN_MAX
        if RAID.fighters and picks.fighter then raidChoice = picks.fighter
        elseif not RAID.fighters and Have("shuri", frame) < stunMax and RAID.stunOrdered < math.max(RAID.need, 2 * UnitValue(picks.cheap)) then
            raidChoice = picks.cheap
        end
    end
    -- RAID_BOT: the T2 air lab answers a ground raid with Wasps (in the reviewed game it kept making T2 cons while the base was
    -- attacked and we held the air), up to the raid's need in value
    if not raidChoice and not C.dragonFirst and RAID.ground and not RAID.fighters and not isSpine and picks.main and not picks.vcheap
       and not picks.vmain and UnitDefs[picks.main] and UnitDefs[picks.main].name == ROLES.Get("raider")
       and RAID.waspOrdered < math.max(RAID.need, 2 * UnitValue(picks.main)) then
        raidChoice = picks.main
    end
    -- the hold was lifted only for the raid answer: nothing else goes into that lab
    if liftedHold and not raidChoice then
        if shuriLift and floorWhy == "floor-shuriken" then def, canScout = nil, false
        else def, floor, canScout = nil, nil, false end
    end
    lab.def, lab.defWhy, lab.floor, lab.floorWhy, lab.canScout, lab.raidChoice = def, defWhy, floor, floorWhy, canScout, raidChoice
    return lab
end

-- every order, from any want: the bot's own bookkeeping.  n = 1 for the first unit a want placed this service (the later ones
-- are queue depth, not new decisions).
local function OnOrder(defID, lab, want, how, frame, n)
    if want.note == false then return end
    if n == 1 or want.noteAll then NoteOrder(defID, frame) end
    if n == 1 then Bump(defID) end
end

local function DragonPick(labDefID)
    local d = UnitDefNames.corcrwh
    return d and CanBuildSet(labDefID)[d.id] and d.id or nil
end

-- the spine's queue depth where there is one, else 3 (Dragons)
local function SpineDepth() local SP = C.SP; return (SP and SP.CFG and SP.CFG.QUEUE_DEPTH) or 3 end

local function RingWant(labDefID, frame)
    if RR.room <= 0 or not RR.ok or frame - RR.last < RR.GAP then return nil end
    return RingRadarPick(labDefID)
end
local function RingOrdered(defID, lab, n, how, frame) RR.last, RR.room = frame, RR.room - 1 end
local function RingLog(defID, lab, frame)
    Spring.Echo(string.format("[LabCtrl] %d:%02d ring-radar     %s in %s", math.floor(frame / 1800),
        math.floor(frame / 30) % 60, UnitDefs[defID].name, UnitDefs[lab.defID].name))
end

RegisterWants = function()
    lb.onOrder = OnOrder
    -- AIR_AA_GATE (header): every want's pick passes through the gate
    local GATE = K.AIR_AA_GATE
    local gatedDef = {}
    if GATE then
        for _, role in ipairs({ "stunner", "raider" }) do
            local ud = UnitDefNames[ROLES.Get(role) or ""]
            if ud then gatedDef[ud.id] = true end
        end
    end
    local gateF, gateOn = -1, false
    local function AirGated(frame)
        if frame == gateF then return gateOn end
        gateF = frame
        local mb = C.mb
        local f = mb and mb.intel and mb.intel.facts
        local was = gateOn
        local aa = f and ((f.aaMobile or 0) + ((mb.intel and mb.intel.airValue) or 0) + (GATE.STATIC_W or 0.25) * (f.aaStatic or 0)) or 0
        if not f or RAID.live then
            gateOn = false
        else
            gateOn = aa >= (GATE.MIN or 2000) and aa >= (GATE.RATIO or 1.0) * (mb.armyAir or 0)
        end
        if gateOn ~= was then
            Spring.Echo(string.format("[LabCtrl] %d:%02d air gate %s: enemy anti-air %.0f vs our air %.0f (Shurikens / Wasps %s)",
                math.floor(frame / 1800), math.floor(frame / 30) % 60, gateOn and "ON" or "off", aa, (mb and mb.armyAir) or 0,
                gateOn and "held" or (RAID.live and "allowed: a raid is on the base" or "allowed again")))
        end
        return gateOn
    end
    local function add(spec)
        if spec.pick then                                                        -- CAP_MODE: nothing off the whitelist at the unit cap
            local pickC = spec.pick
            spec.pick = function(lab, frame, slot)
                local defID, why = pickC(lab, frame, slot)
                if defID and SQUAD.CapBlocked(defID) then return nil end
                return defID, why
            end
        end
        if GATE and spec.pick then
            local pick0 = spec.pick
            spec.pick = function(lab, frame, slot)
                local defID, why = pick0(lab, frame, slot)
                if defID and gatedDef[defID] and AirGated(frame) then return nil end
                return defID, why
            end
        end
        LB.AddWant(lb, spec)
    end
    local function picks(lab) return lab.picks end

    -- ── air defence (user 2026-10-25) ── a large air raid: every lab that can make AA clears its queue once per raid and makes AA
    -- (flak trucks first), ahead of everything; once any bomber has been seen, a standing ground-AA floor goes ahead of busy queues
    add{ name = "air-rush", prio = 150, mode = "flush", grace = 0, why = "air-rush",
         depth = function() return AIR_RUSH_DEPTH end,
         flushKey = function() return C.airRush end,
         applies = function(lab) return C.airRush ~= nil and not lab.held and (C.rushRoom or 0) > 0 end,
         pick = function(lab)
             if (C.rushRoom or 0) <= 0 then return nil end
             local d = AAPick(lab.defID, AA_PICKS)
             if d then C.rushRoom = C.rushRoom - UnitValue(d) end
             return d
         end }
    -- air scouts for the bombing runs (bomb_run's wave scouts): one at a time, ahead of a busy air lab
    add{ name = "bomb-scout", prio = 73, mode = "ahead", why = "bomb-scout",
         applies = function(lab) return (C.bombScoutRoom or 0) > 0 and not lab.held and not lab.isSink and LabCanBuild(lab.defID, ROLES.Get("scout_air")) end,
         pick = function()
             local ud = UnitDefNames[ROLES.Get("scout_air")]
             if ud and (C.bombScoutRoom or 0) > 0 then C.bombScoutRoom = C.bombScoutRoom - 1; return ud.id end
         end }
    -- the picket line's air scouts (unit_runtime PICKET, user 2026-10-29): one at a time, ahead of a busy air lab
    add{ name = "picket-scout", prio = 74, mode = "ahead", why = "picket-scout", grace = 60,
         applies = function(lab) return (C.picketRoom or 0) > 0 and not lab.held and not lab.isSink and not lab.isRezLab and LabCanBuild(lab.defID, ROLES.Get("scout_air")) end,
         pick = function()
             local ud = UnitDefNames[ROLES.Get("scout_air")]
             if ud and (C.picketRoom or 0) > 0 then
                 C.picketRoom = C.picketRoom - 1
                 SQUAD.pk.ordered, SQUAD.pk.lastOrder = SQUAD.pk.ordered + 1, C.frame or 0
                 return ud.id
             end
         end }
    -- user 2026-10-26 (slimegirl game: "no scout"): the first AIR_SCOUTS_EARLY scouts are air scouts, ahead of any queue in any lab that can build one
    -- (outranks the air-con queue, the floors and the army).  C.scoutsHave counts scouts alive, building and ordered (Have), so labs do not over-order.
    -- SCOUTS_FIRST (user 2026-10-27): six ground scouts are the first units out of the vehicle plant -- inserted ahead of the queue every tick until N exist (alive + queued)
    add{ name = "scout-first", prio = 142, mode = "ahead", grace = 15, noPending = true, ignorePending = true, why = "scout-first",
         applies = function(lab) return SCOUTS_FIRST > 0 and C.scoutsHave < SCOUTS_FIRST and lab.canScout and not lab.isSink and not lab.isRezLab end,
         pick = function(lab) if C.scoutsHave < SCOUTS_FIRST then return CheapestScout(lab.cache.scouts) end end }
    add{ name = "air-scout-early", prio = 140, mode = "ahead", why = "air-scout",
         applies = function(lab)
             return AIR_SCOUTS_EARLY > 0 and not C.noSupport and C.scoutsHave < AIR_SCOUTS_EARLY and not lab.isSink and LabCanBuild(lab.defID, ROLES.Get("scout_air"))
         end,
         pick = function()
             local ud = UnitDefNames[ROLES.Get("scout_air")]
             if ud and C.scoutsHave < AIR_SCOUTS_EARLY then return ud.id end
         end }
    -- the spine garrison (user 2026-10-27): the first Pounders go to the two flanks of the spine; ahead of the queue in any lab that can build one
    add{ name = "raid-squad", prio = 123, mode = "ahead", why = "raid-squad", grace = 60,
         applies = function(lab) return (C.squadRoom or 0) > 0 and not lab.isSink and not lab.isRezLab and LabCanBuild(lab.defID, ROLES.Get("raider_veh")) end,
         pick = function()
             local ud = UnitDefNames[ROLES.Get("raider_veh")]
             if ud and (C.squadRoom or 0) > 0 then
                 C.squadRoom = C.squadRoom - 1
                 SQUAD.ordered, SQUAD.lastOrder = SQUAD.ordered + 1, C.frame or 0
                 return ud.id
             end
         end }
    add{ name = "garrison", prio = 124, mode = "ahead", why = "garrison",
         applies = function(lab) return (C.garrisonRoom or 0) > 0 and not lab.isSink and not lab.isRezLab and LabCanBuild(lab.defID, ROLES.Get("pounder")) end,
         pick = function()
             local ud = UnitDefNames[ROLES.Get("pounder")]
             if ud and (C.garrisonRoom or 0) > 0 then
                 C.garrisonRoom = C.garrisonRoom - 1
                 GARRISON.ordered, GARRISON.lastOrder = GARRISON.ordered + 1, C.frame or 0
                 return ud.id
             end
         end }
    -- SUPPORT (army_groups.lua, user 2026-10-30): the groups' support elements up to their fixed size ("enough" -- not a share), one at a time
    -- ahead of a busy queue, just under the AA floor; each element's best pick any of our labs can build (flak truck before Lasher)
    add{ name = "group-support", prio = 96, mode = "ahead", grace = 60, why = "group-support",
         applies = function(lab) return not SQUAD.SUPPORT_ORDERS and C.supRoom ~= nil and next(C.supRoom) ~= nil and not lab.held and not lab.isSink and not lab.isRezLab and not lab.isSpamLab end,
         pick = function(lab)
             local sup = C.mb and C.mb.support
             for _, el in ipairs(SQUAD.SUP_ORDER) do
                 local room, w = C.supRoom[el], sup and sup[el]
                 if room and room > 0 and w then
                     local best = SQUAD.BestPick(w.picks)
                     if best and CanBuildSet(lab.defID)[best] then
                         C.supRoom[el] = room - 1
                         local T = SQUAD.sup[el]
                         T.ordered, T.lastOrder = T.ordered + 1, C.frame or 0
                         if SQUAD.SUP_BUDGET then budget.v = budget.v - ((UnitDefs[best] and UnitDefs[best].metalCost) or 0) end   -- out of the army share
                         return best, "support-" .. el
                     end
                 end
             end
         end }
    -- SUPPORT HOLD (user 2026-10-31): a raid group is held at the stage until the pool has its support (launchGate, mb.supportHold).  The passive
    -- "group-support" want above is one unit per lab behind a busy queue, then a pending gate and a 60-frame grace; this one forces it: top priority
    -- (just under the air rush), every lab that can make the unit inserts one right away at position 1 (15-frame grace, no pending gate) until
    -- what the group waits on is on order.  Counts through the same ordered / made books as "group-support".
    add{ name = "support-rush", prio = 148, mode = "ahead", grace = 15, noPending = true, ignorePending = true, why = "support-rush",
         applies = function(lab) return not SQUAD.SUPPORT_ORDERS and C.supHold ~= nil and C.supHold.room > 0 and not lab.held and not lab.isSink and not lab.isRezLab and not lab.isSpamLab end,
         pick = function(lab)
             local h = C.supHold
             if not (h and h.room > 0) then return nil end
             local w = C.mb and C.mb.support and C.mb.support[h.el]
             local best = w and SQUAD.BestPick(w.picks)
             if not (best and CanBuildSet(lab.defID)[best]) then return nil end
             h.room = h.room - 1
             if C.supRoom and C.supRoom[h.el] then C.supRoom[h.el] = C.supRoom[h.el] - 1 end
             local T = SQUAD.sup[h.el]
             T.ordered, T.lastOrder = T.ordered + 1, C.frame or 0
             if SQUAD.SUP_BUDGET then budget.v = budget.v - ((UnitDefs[best] and UnitDefs[best].metalCost) or 0) end
             return best, "support-rush"
         end }
    -- SUPPORT_ORDERS: the request layer (lab_orders.lua) -- its "lo-high" / "lo-normal" wants; the army budget is charged when a unit starts
    if SQUAD.SUPPORT_ORDERS then
        local okLO, rLO = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/lab_orders.lua")
        if okLO and rLO then
            SQUAD.LO = rLO
            rLO.Install{ add = add, BT = BT, WG = WG, cfg = K.LAB_ORDERS,
                         onStart = function(defID, r)
                             if SQUAD.SUP_BUDGET then budget.v = budget.v - ((UnitDefs[defID] and UnitDefs[defID].metalCost) or 0) end
                         end }
        else Spring.Echo("[LabCtrl] ERROR loading lab_orders: " .. tostring(rLO)) end
    end
    add{ name = "aa-floor", prio = 97, mode = "ahead", why = "aa-floor",
         applies = function(lab) return (C.aaFloorRoom or 0) > 0 and not lab.held and not lab.isSink end,
         pick = function(lab)
             local d = AAPick(lab.defID, AA_FLOOR_PICKS)
             if d then C.aaFloorRoom = C.aaFloorRoom - 1 end
             return d
         end }

    -- ── the spine's labs (T1 and T2/T3) ── cons the spine asks for, stance units on T2, the ring radar unit on T2
    add{ name = "ring-radar-spine", prio = 130, mode = "ahead", noPending = true, grace = SPINE_ORDER_GRACE, why = "ring-radar",
         log = RingLog, onOrder = RingOrdered,
         applies = function(lab) return lab.isSpine and not lab.t1Spine end,
         pick = function(lab, frame) return RingWant(lab.defID, frame) end }
    -- Saviors (cormabm, mobile anti-nuke, built by the T2 vehicle plant), appended wherever the queue stands
    add{ name = "savior", prio = 126, mode = "tail", grace = SPINE_ORDER_GRACE, note = false,
         onOrder = function() C.saviorNeed = false end,   -- one per tick: the queue read-back lags our own order
         applies = function(lab)
             if not (lab.isSpine and not lab.t1Spine and UnitDefNames[ROLES.Get("savior")] and LabCanBuild(lab.defID, ROLES.Get("savior"))) then return false end
             if C.saviorNeed == nil then C.saviorNeed = SaviorHave() < SaviorWant() end
             return C.saviorNeed
         end,
         pick = function() return UnitDefNames[ROLES.Get("savior")].id end }
    -- Keep the queue QUEUE_DEPTH deep: what the spine asks for next, then (T2) the stance's units.
    -- user 2026-10-26: the spine's FIRST ground con goes ahead of the defence picks.  Rush / floor defenders kept the vehicle plant's queue full for
    -- minutes (con at 5:00 instead of 3:35), and the spine's own want only tops up a SHORT queue, so no lab could be placed without a con.
    add{ name = "spine-con-first", prio = SPINE_CON_PRIO, mode = "ahead", why = "spine-con", note = false, ignorePending = true, noPending = true,
         applies = function(lab)
             local SP = C.SP
             return SPINE_CON_FIRST and lab.isSpine and lab.t1Spine and SP and frame_now_ok(C.frame, lab.id)
                    and ((SP.FirstConWanted and SP.FirstConWanted(lab.id)) or (SP.MissingConWanted and SP.MissingConWanted(lab.id, lab.defID)))   -- (+ a con type no spine con is: the T2 bot lab's con bot)
         end,
         pick = function(lab)
             local d = C.SP.NextOrder(lab.id, lab.defID)
             if d and UnitDefs[d] and UnitDefs[d].isBuilder and UnitDefs[d].canMove then return d end
         end }
    add{ name = "spine", prio = 125, mode = "topup", grace = SPINE_ORDER_GRACE, note = false, log = false,
         depth = function() return C.SP.CFG.QUEUE_DEPTH end,
         applies = function(lab) return lab.isSpine end,
         pick = function(lab)
             local SP = C.SP
             local defID = SP.NextOrder(lab.id, lab.defID)
             if not defID and SINK_ON and DECOY_FROM_SPINE and not lab.t1Spine and C.decoyDef and C.decoyRoom > 0 and CanBuildSet(lab.defID)[C.decoyDef] then
                 C.decoyRoom = C.decoyRoom - 1                -- a decoy commander for a sink lab, ahead of the stance's units
                 SK.orders[#SK.orders + 1] = C.frame
                 return C.decoyDef
             end
             if not defID and not lab.t1Spine and SP.Share() > 0 and not (SP.Held and SP.Held()) then
                 defID = StancePick(lab.defID, lab.id)
             end
             return defID
         end }

    -- ── the metal sink ── a finished sink lab makes its unit, forever (the macro places the labs; decoys come from the spine's T2 labs)
    if SINK_ON then
        C.sink = SK
        -- the sink's decoy labs make decoy commanders while the sink is short of them (C.decoyRoom, the same count the spine rule reads)
        add{ name = "decoy-lab", prio = 200, mode = "topup", why = "decoy", depth = function() return DECOY_LAB_DEPTH end,
             applies = function(lab) return lab.isDecoyLab end,
             pick = function(lab)
                 if C.decoyDef and C.decoyRoom > 0 and CanBuildSet(lab.defID)[C.decoyDef] then
                     C.decoyRoom = C.decoyRoom - 1
                     SK.orders[#SK.orders + 1] = C.frame
                     return C.decoyDef
                 end
             end }
        add{ name = "sink", prio = 90, mode = "topup", why = "sink", depth = function() return SINK_DEPTH end,
             applies = function(lab) return lab.isSink end,
             pick = function(lab)
                 local rec = CH.SinkLabs(WG)[lab.id]
                 return rec and DefIDOf(rec.unit) or nil
             end }
    end

    if O("SPINE_DECOYS", false) and not SINK_ON then C.sink = SK end     -- (SPINE_DECOYS: only the decoy tick -- the spine's Dragon labs are spine labs, no sink wants)

    -- ── defence and the standing floor ── (ahead of a busy queue, one unit at a time)
    -- A floating bank in a T2 air plant: Dragons, outranking everything below (the Wasp raid answer included).
    add{ name = "dragon-first", prio = 110, mode = "empty", why = "dragon", depth = SpineDepth,
         applies = function(lab) return lab.picks and C.dragonFirst and not lab.isSpine and not lab.liftedHold and not C.stalled end,
         pick = function(lab) return DragonPick(lab.defID) end }
    -- RAMP_AIR_LABS (2026-11-26, CORE_T1G_AIR v2 game 4: the defence want placed ~1900 orders and the fighter floor put Valiants ahead in
    -- every T1 air plant -- 11 Whirlwinds stood at 16:00 under the bomber ramp): while the stance's plan has bomber_ramp, the raid / defence /
    -- floor wants leave alone the labs that can build the ramp unit (the ground labs still answer raids; Shurikens and fighters come from the
    -- stance's shares there)
    local function RampLab(lab)
        if not SQUAD.RAMP_AIR_LABS then return false end
        local ST = WG and WG.Strategy
        local r = ST and ST.current and ST.current.plan and ST.current.plan.bomber_ramp
        if not r then return false end
        local ud = UnitDefNames[r.unit]
        return ud ~= nil and CanBuildSet(lab.defID)[ud.id] == true
    end
    local function picksNoRamp(lab) return picks(lab) and not RampLab(lab) end
    add{ name = "raid", prio = 100, mode = "ahead", why = "raid-air", applies = picksNoRamp, pick = function(lab) return lab.raidChoice end }
    add{ name = "defence", prio = 95, mode = "ahead", applies = picksNoRamp, pick = function(lab) return lab.def, lab.defWhy end }
    -- the floor ranks under the first scout when the lab is idle, but over the Hawk pool when the lab is busy
    add{ name = "floor", prio = 80, aheadPrio = 92, mode = "ahead", applies = picksNoRamp, pick = function(lab) return lab.floor, lab.floorWhy end }
    add{ name = "radar-pool", prio = 90, mode = "ahead", applies = picks,
         pick = function(lab)
             local p = lab.picks
             if lab.id == C.scoutLab and p.radar and C.radarHave < RAID.RADAR_POOL and not C.stalled and not C.noSupport then return p.radar end
         end }
    -- ONE early scout outranks the floor so the spawn search starts at once; every scout after it waits behind defence.
    -- (Only when the lab can actually build it: letting it block the busy-lab branch deadlocked a busy air lab.)
    add{ name = "first-scout", prio = 85, mode = "empty", why = "scout", applies = picks,
         pick = function(lab) if lab.canScout and C.scoutsHave == 0 then return CheapestScout(lab.cache.scouts) end end }

    -- ── standing roles ── (bombers hunt once the game is won; rez bots, the radar plane, scouts)
    add{ name = "hunt-bomber", prio = 75, mode = "ahead", applies = picks,
         pick = function(lab) if C.bomberRoom > 0 and lab.picks.bomber then return lab.picks.bomber end end }
    add{ name = "wing-bomber", prio = 70, mode = "empty", applies = picks,
         pick = function(lab)
             local b = lab.picks.bomber
             if C.wingBomberRoom > 0 and not C.stalled and b and UnitDefs[b] and UnitDefs[b].name == ROLES.Get("bomber_t2") then return b end
         end }
    add{ name = "plan-bomber", prio = 65, mode = "empty", applies = picks,
         pick = function(lab) if C.planBomberRoom > 0 and not C.stalled and lab.picks.bomber then return lab.picks.bomber end end }
    -- the rez lab makes rez bots and nothing else ("rez-lab" owns it); every other lab only makes them while there is no rez lab
    add{ name = "rez-lab", prio = 200, mode = "topup", why = "rez", depth = function() return REZ_LAB_DEPTH end,
         applies = function(lab) return lab.isRezLab and lab.rezDef ~= nil end,
         pick = function(lab) if C.rezRoom > 0 then return lab.rezDef end end }
    -- user 2026-10-26: the rez bot lab can also make units when needed -- while a raid is on the base (or urgency is "rush"), or while the army share is
    -- high and the metal bank is not empty.  The stance's units that a T1 bot lab can build, ahead of its rez bots.
    add{ name = "rez-army", prio = 150, mode = "ahead", why = "rez-lab-army", log = false,
         applies = function(lab) return lab.isRezLab and C.rezArmyOn end,
         pick = function(lab) return StancePick(lab.defID, lab.id) end }
    -- SUPPORT (army_groups.lua): the spam lab keeps SPAM_LAB_DEPTH queued while the spam element is short (each group's spam runs ahead of it)
    add{ name = "spam-lab", prio = 200, mode = "topup", why = "spam", depth = function() return SQUAD.SPAM_DEPTH end,
         applies = function(lab) return lab.isSpamLab end,
         pick = function(lab)
             local sup = C.mb and C.mb.support
             local w = sup and sup.spam
             if w and (w.want or 0) > (w.have or 0) and w.picks then
                 local d = AAPick(lab.defID, w.picks)
                 if d and SQUAD.SUP_BUDGET then budget.v = budget.v - ((UnitDefs[d] and UnitDefs[d].metalCost) or 0) end   -- out of the army share
                 return d
             end
         end }
    -- SCOUT WING (scout_wing.lua): each scout lab keeps SCOUT_LAB_DEPTH queued while the wing is short of its kind (mb.scoutWing).  Not cut by a
    -- raid (plan.support) and not charged to the army budget: scouts are cheap and the wing must always reinforce itself.
    add{ name = "scout-lab", prio = 200, mode = "topup", why = "scout-wing", note = false, depth = function() return SQUAD.SCL_DEPTH end,
         applies = function(lab) return lab.isScoutLab end,
         pick = function(lab)
             local w = C.mb and C.mb.scoutWing
             local short = w and ((lab.scoutKind == "air") and w.airShort or w.groundShort) or 0
             if short <= 0 then return nil end
             return CheapestScout(GetBuildCache(lab.defID).scouts)
         end }
    -- PROXY: a proxy lab keeps 2 of what the proxy's crew wants queued (Pounders / cons from the T1 lab, Tzars / T2 cons from the T2 lab).  Not charged
    -- to the army budget: the proxy has first call on metal (user 2026-11-08)
    add{ name = "proxy-lab", prio = 200, mode = "topup", why = "proxy", note = false, depth = function() return 2 end,
         applies = function(lab) return lab.isProxyLab end,
         pick = function(lab)
             local pb = WG and WG.ProxyBase
             local name = pb and pb.want and pb.want[lab.id]
             local d = name and DefIDOf(name)
             if d and CanBuildSet(lab.defID)[d] then return d end
         end }
    -- PUSH: a heavy push unit (Pounder / Thug) ahead of the queue in a lab that builds one, while the push is short of its share (PushRoom above)
    add{ name = "push", prio = 72, mode = "ahead", why = "push",
         applies = function(lab) return K.PUSH ~= nil and lab.picks ~= nil and lab.picks ~= false and not lab.isSink and not lab.isRezLab and not lab.only end,
         pick = function(lab)
             if (C.pushRoom or 0) <= 0 then return nil end
             local can = CanBuildSet(lab.defID)
             for _, n in ipairs(K.PUSH.UNITS or { "corlevlr", "corthud" }) do
                 local d = DefIDOf(n)
                 if d and can[d] then
                     local cost = (UnitDefs[d] and UnitDefs[d].metalCost) or 200
                     local rank = (C.pushRank and C.pushRank[lab.id]) or 0       -- (NEAR_K: the front labs first)
                     if C.pushRoom <= (K.PUSH.NEAR_K or 0) * rank * cost then return nil end
                     C.pushRoom = C.pushRoom - cost
                     return d
                 end
             end
         end }
    add{ name = "rez", prio = 60, mode = "empty",
         applies = function(lab) return lab.picks ~= nil and lab.picks ~= false and RezLabID() == nil and not SQUAD.REZ_ORDERS end,
         pick = function(lab) if C.rezRoom > 0 and lab.picks.rez then return lab.picks.rez end end }
    -- user 2026-10-31: rez bots early from the starter bot lab when there is reclaim to get (the macro holds it for its cons: only while
    -- no con order is open and the queue is empty, so a con is never delayed by more than one rez bot)
    add{ name = "rez-starter", prio = 90, mode = "empty", why = "rez-starter",
         applies = function(lab)
             if not (lab.isStarter and lab.rezDef) then return false end
             local _, conOpen = SQUAD.StarterLab()
             return not conOpen
         end,
         pick = function(lab) if C.rezRoom > 0 then return lab.rezDef end end }
    -- many rez bots wanted (more than the rez lab's queue -- or the starter lab's one -- by REZ_OVERFLOW): the other T1 bot labs put one ahead
    -- of their queue too (close spawns 2026-10-31: no room for the rez lab, the starter lab alone made 9 against a want of 42)
    add{ name = "rez-overflow", prio = 58, mode = "ahead", why = "rez-overflow",
         applies = function(lab) return lab.picks ~= nil and lab.picks ~= false and lab.picks.rez ~= nil and not lab.isSink and not SQUAD.REZ_ORDERS end,
         pick = function(lab) if C.rezRoom > (RezLabID() and REZ_LAB_DEPTH or 1) + SQUAD.REZ_OVERFLOW then return lab.picks.rez end end }
    -- LINE_CLICK scout calls: one T2 air lab keeps the radar plane plus one Hawk per call the attack groups have out
    add{ name = "radar-plane", prio = 55, mode = "empty", applies = picks,
         pick = function(lab)
             if C.radarRoom > 0 and lab.picks.radar and not C.stalled and lab.id == C.scoutLab then
                 return lab.picks.radar, (C.callWant > 0 and "scout-call" or "radar-plane")
             end
         end }
    add{ name = "scout", prio = 50, mode = "empty", applies = picks,
         pick = function(lab) if lab.canScout and not SQUAD.WingUp() then return CheapestScout(lab.cache.scouts) end end }
    -- the same scout, ahead of a BUSY queue (one insert, then the broker waits for it to start): a lab that is always working never
    -- reached the empty-queue rule above, so the scout net (creep, perimeter, watch) was never filled
    add{ name = "scout-ahead", prio = 49, aheadPrio = 74, mode = "ahead", why = "scout",
         applies = function(lab) return SCOUT_AHEAD and lab.picks and lab.canScout and not lab.empty and not SQUAD.WingUp() end,
         pick = function(lab) return CheapestScout(lab.cache.scouts) end }
    -- a slow trickle of ring radar units from any lab that can build one; a lab with no army picks can still make it
    add{ name = "ring-radar", prio = 45, mode = "ahead", noPending = true, log = RingLog, onOrder = RingOrdered,
         applies = function(lab) return not lab.isSpine and not lab.isSink and (lab.empty or not lab.picks) end,
         pick = function(lab, frame) return RingWant(lab.defID, frame) end }

    -- ── the army ── the vehicle lab on the spine keeps making the dive army (the spine's share gates it)
    -- ARMY_QUEUE_MIN (user 2026-10-27: "with a bunch of BP on a lab the wait for a new unit is significant"): >0 = the army want TOPS UP instead of waiting for an empty
    -- queue, so the lab always has at least that many orders (and the stance depth, if deeper) and a short grace between top-ups; the nanos never wait for the next order.
    if SQUAD.BLOCK_AIR_STANCE then
        local function AirAllin()
            local ST = WG and WG.Strategy
            local cur = ST and ST.current
            return cur and cur.plan and cur.plan.air_allin
        end
        local stanceCan = {}       -- [labDefID] = can build a unit of the current stance (re-checked when the stance changes)
        local stanceSeen
        add{ name = "block-air", prio = 62, mode = "topup", why = "block-air", log = false, noteAll = true,
             grace = ARMY_QUEUE_MIN > 0 and ARMY_TOPUP_GRACE or nil,
             depth = function() return math.max(2, ARMY_QUEUE_MIN) end,
             applies = function(lab)
                 if lab.isSpine or C.stalled or not AirAllin() then return false end
                 local ST = WG.Strategy
                 if stanceSeen ~= ST.current then stanceCan, stanceSeen = {}, ST.current end
                 local v = stanceCan[lab.defID]
                 if v == nil then
                     local set = CanBuildSet(lab.defID)
                     v = false
                     for _, u in ipairs(ST.current.units or {}) do if u.defID and set[u.defID] and UnitDefs[u.defID] and UnitDefs[u.defID].canFly then v = true end end   -- (air units only: a scout lab's vehicle plant must not take Brutes)
                     stanceCan[lab.defID] = v
                 end
                 return v
             end,
             pick = function(lab) return StancePick(lab.defID, lab.id) end }
    end
    add{ name = "army", prio = 40, mode = ARMY_QUEUE_MIN > 0 and "topup" or "empty", log = false, noteAll = true,
         grace = ARMY_QUEUE_MIN > 0 and ARMY_TOPUP_GRACE or nil,
         -- a lab with this much build power behind it eats one cheap unit per tick: queue a few (the spine's QUEUE_DEPTH)
         depth = function()
             local SP = C.SP
             local d = (WG and WG.Strategy and SP and SP.CFG) and SP.CFG.QUEUE_DEPTH or 1
             return math.max(d, ARMY_QUEUE_MIN)
         end,
         applies = function(lab) return lab.picks and lab.t1Spine and not C.stalled end,
         pick = function(lab)
             -- STANCE_BOT: the stance decides (this includes the line's first vehicle plant, adopted by the spine)
             local choice = StancePick(lab.defID, lab.id)
             if not choice and not (WG and WG.Strategy) then
                 local slowUnit = SlowPick(lab.picks)
                 if slowUnit then choice = slowUnit
                 else
                     local flip = armyFlip[lab.id]
                     armyFlip[lab.id] = not flip
                     choice = (flip and lab.armyA or lab.armyB) or lab.armyA or lab.armyB
                 end
                 if choice then NoteMix(lab.picks, choice) end
             end
             return choice
         end }
    -- Floating bank: Dragons from any lab that can build one (the T2 air plant), queued QUEUE_DEPTH deep.
    add{ name = "dragon-float", prio = 35, mode = "empty", why = "dragon", depth = SpineDepth,
         applies = function(lab)
             return lab.picks and not lab.t1Spine and not lab.isSpine and dragonFloat and not C.stalled and not lab.liftedHold
         end,
         pick = function(lab)
             local d = DragonPick(lab.defID)
             if d and not dragonNoted[lab.id] then
                 dragonNoted[lab.id] = true
                 Spring.Echo("[LabCtrl] float -> Dragon in " .. (UnitDefs[lab.defID].name or "?"))
             end
             return d
         end }
    -- Air labs: guards, only up to the standing size.  No "floating" rule.
    add{ name = "guard", prio = 30, mode = "empty",
         applies = function(lab)
             return lab.picks and not lab.t1Spine and not C.stalled and not lab.liftedHold and C.guardWant - C.guardHave > 0
                    and (lab.picks.cheap or lab.picks.main)
         end,
         pick = function(lab)
             local p = lab.picks
             local flip = armyFlip[lab.id]
             armyFlip[lab.id] = not flip
             return (flip and p.cheap or p.main) or p.cheap or p.main
         end,
         log = function(defID, lab, frame)
             Spring.Echo(string.format("[LabCtrl] %d:%02d guard %s (have %.0f / want %.0f, income %.1f)",
                 math.floor(frame / 1800), math.floor(frame / 30) % 60, UnitDefs[defID] and UnitDefs[defID].name or "?",
                 C.guardHave, C.guardWant, C.metalIncome))
         end }
    -- A lab with no army picks builds NOTHING (the bot lab only makes the two con bots the build order asks for, then is reclaimed).
end

-- CAP_MODE (bar_framework/cap_mode.lua, user 2026-11-08: "The only air unit that should be built is dragons and air scouts.  Only ground unit should be
-- demons and Behemoth" -- everywhere, the proxy too, but cons may still be built): while WG.CapMode.on every want's pick off that list is refused, and the
-- queues lose what is off it every 300 frames
local capAllow
function SQUAD.CapBlocked(defID)
    local cm = WG and WG.CapMode
    if not (cm and cm.on) or not defID then return false end
    if not capAllow then
        capAllow = {}
        for _, role in ipairs({ "sink_unit", "scout_air", "radar_plane", "heavy_t3", "heavy_t3_bot" }) do
            local d = UnitDefNames and UnitDefNames[ROLES.Get(role) or ""]
            if d then capAllow[d.id] = true end
        end
    end
    if capAllow[defID] then return false end
    local d = UnitDefs[defID]
    if d and d.isBuilder and (d.speed or 0) > 0 and not d.canResurrect then return false end      -- (cons)
    return true
end
function SQUAD.CapPurge(frame)
    local n = 0
    for _, uid in ipairs(Spring.GetTeamUnits(myTeamID) or {}) do
        local d = UnitDefs[spGetUnitDefID(uid) or -1]
        if d and d.isFactory then
            local cmds = Spring.GetFactoryCommands and Spring.GetFactoryCommands(uid, -1) or Spring.GetUnitCommands(uid, -1)
            local blocked
            for _, c in ipairs(type(cmds) == "table" and cmds or {}) do
                if c.id and c.id < 0 and SQUAD.CapBlocked(-c.id) then blocked = blocked or {}; blocked[-c.id] = true end
            end
            if blocked then lb.remove(uid, blocked); n = n + 1 end
        end
    end
    if n > 0 then Spring.Echo(string.format("[LabCtrl] %d:%02d CAP: %d lab queue(s) cleared of units off the cap whitelist", math.floor(frame / 1800), math.floor(frame / 30) % 60, n)) end
end

-- ERROR CONTAINMENT (2026-11-12, as unit_runtime's NET.Safe): BAR removes a widget whose callin raises, so one error in a want's pick used to stop every
-- lab for the rest of the game.  SQUAD.Safe(tag, fn, ...) runs one step under pcall and logs "[LUAERR] m:ss lab/<tag> (#n): ..." (at most once per 10 s
-- per tag; match_summary.py prints these rows); each lab is serviced under its own, and SQUAD.WrapCallins (end of Install) nets every callin.
SQUAD.errF, SQUAD.errN = {}, {}
function SQUAD.Safe(tag, fn, ...)
    local ok, err = pcall(fn, ...)
    if ok then return true end
    local f = Spring.GetGameFrame and Spring.GetGameFrame() or 0
    SQUAD.errN[tag] = (SQUAD.errN[tag] or 0) + 1
    if f - (SQUAD.errF[tag] or -1e9) >= 300 then
        SQUAD.errF[tag] = f
        Spring.Echo(string.format("[LUAERR] %d:%02d lab/%s (#%d): %s", math.floor(f / 1800), math.floor(f / 30) % 60, tag, SQUAD.errN[tag], tostring(err)))
    end
    return false
end
function SQUAD.WrapCallins(names)
    for _, name in ipairs(names) do
        local fn, tag = widget[name], "callin/" .. name
        if type(fn) == "function" then widget[name] = function(...) SQUAD.Safe(tag, fn, ...) end end
    end
end

SQUAD.TICK_PHASE = O("TICK_PHASE", 0)   -- (2026-11-22, KPF 20) the 60-frame tick runs this many frames late (off the unit / macro planning frames); CORE_v4 41
function widget:GameFrame(frame)
    if SQUAD.TICK_PHASE > 0 then
        if frame < SQUAD.TICK_PHASE then return end
        frame = frame - SQUAD.TICK_PHASE
    end
    if frame % 60 ~= 0 then return end
    if not myTeamID or not lb then return end
    if frame % 300 == 0 and WG and WG.CapMode and WG.CapMode.on then SQUAD.CapPurge(frame) end

    local ok,  metalCur, metalStorage, metalPull, metalIncome = pcall(spGetTeamResources, myTeamID, "metal")
    local okE, energyCur, energyStorage, energyPull, energyIncome = pcall(spGetTeamResources, myTeamID, "energy")
    wingEnergyOK = okE and type(energyCur) == "number" and type(energyStorage) == "number" and energyStorage > 0
                   and energyCur >= WING_ENERGY_FRAC * energyStorage

    metalCur     = (ok  and type(metalCur)     == "number") and metalCur     or 0
    metalStorage = (ok  and type(metalStorage) == "number") and metalStorage or 0
    metalPull    = (ok  and type(metalPull)    == "number") and metalPull    or 0
    metalIncome  = (ok  and type(metalIncome)  == "number") and metalIncome  or 0
    energyPull   = (okE and type(energyPull)   == "number") and energyPull   or 0
    energyIncome = (okE and type(energyIncome) == "number") and energyIncome or 0
    wingIncome   = metalIncome

    -- Production urgency is judged by the unit controller, which can see both the threat and what is in range to answer it
    -- (threat_map.ProductionUrgency).
    local mb = WG and WG.MetalBot
    C.mb, C.frame, C.metalIncome = mb, frame, metalIncome
    C.urgentCh = mb and mb.urgencyChannel
    C.rush     = ((mb and mb.urgency) or "none") == "rush"
    C.SP       = WG and WG.Spine

    -- The stall guard only blocks DISCRETIONARY spending.  It used to return before anything was decided, and the economy runs
    -- a deliberate stall through the whole growth phase -- so the defence floor, which must be up before the raid, was never built.
    local metalStalling  = metalPull  > metalIncome  * 1.05
    local energyStalling = energyPull > energyIncome * 1.05
    C.stalled = (metalStalling or energyStalling) and metalCur < 50

    -- Late-game float: metal AND energy both banked -> T2 air plants spend it on Dragons (hysteresis, so it does not flap).
    local mFill = metalStorage > 0 and metalCur / metalStorage or 0
    local eFill = (okE and type(energyCur) == "number" and type(energyStorage) == "number" and energyStorage > 0)
                  and energyCur / energyStorage or 0
    budget.eFill = eFill
    BudgetUpdate(frame, (C.SP and C.SP.Share and C.SP.Share()) or 0, metalIncome, mFill, metalCur, metalStorage)
    if mFill >= DRAGON_FLOAT_ON and eFill >= DRAGON_FLOAT_ON then dragonFloat = true
    elseif mFill < DRAGON_FLOAT_OFF or eFill < DRAGON_FLOAT_OFF then dragonFloat = false end
    -- User 2026-10-14: with a good economy and both banks floating, Dragons outrank the Wasp raid answer in the T2 air lab.
    C.dragonFirst = dragonFloat and metalIncome >= RAID.DRAGON_FIRST_INCOME

    -- Home-guard air: how much is standing/ordered against how much we want (see GUARD_*).
    C.guardHave = Have("guard", frame, true) + Have("shuri", frame, true)
    C.shuriRoom = ShuriWant(frame) - Have("shuri", frame)
    C.guardWant = 0
    if frame >= GUARD_START_FRAME then
        local enemyValue = 0
        local intel = mb and mb.intel
        if intel then enemyValue = (intel.airValue or 0) + (intel.groundValue or 0) end
        C.guardWant = math.min(GUARD_MAX, GUARD_INCOME_SECS * metalIncome, GUARD_BASE + GUARD_PER_ENEMY * enemyValue)
    end
    C.enemyGround = (mb and mb.intel and mb.intel.groundValue) or 0

    do   -- REZ_LAB_ARMY: is the rez lab needed for units?
        local rr = mb and mb.raid
        local raidOn = rr ~= nil and frame - (rr.frame or -1e9) <= 300 and (rr.value or 0) >= 500
        local shareHigh = ((C.SP and C.SP.Share and C.SP.Share()) or 0) >= 0.9 and mFill >= 0.25
        C.rezArmyOn = raidOn or shareHigh
    end
    -- STANCE_BOT raid state (see RAID)
    do
        local raid = mb and mb.raid
        local live = raid ~= nil and frame - raid.frame <= RAID.TTL and (raid.value or 0) > 0
        local cov = SQUAD.COVER_AIR_RAID and mb and mb.cover
        if not live and cov and cov.frame and frame - cov.frame <= RAID.TTL and (cov.value or 0) > 0 then
            raid = { frame = cov.frame, value = cov.value, channel = "ground", ground = cov.value, air = 0 }     -- a covered ground threat: the air answer only
            live = true
        end
        local airLosing = mb ~= nil and (mb.airLosses or 0) >= RAID.AIR_LOSSES
        -- a new raid starts the counts over; flickering in and out of sight inside 30 s is the same raid
        if live and frame - RAID.lastLive > 900 then
            RAID.since, RAID.fastOrdered, RAID.stunOrdered, RAID.waspOrdered = frame, 0, 0, 0
        end
        if live then RAID.lastLive = frame end
        if RAID.live ~= live or RAID.fighters ~= (airLosing or (live and raid.channel == "air")) then
            Spring.Echo(string.format("[LabCtrl] %d:%02d raid %s: value %.0f %s, air losses %d",
                math.floor(frame / 1800), math.floor(frame / 30) % 60, live and "ON" or "over",
                raid and raid.value or 0, raid and raid.channel or "-", mb and mb.airLosses or 0))
        end
        RAID.live = live
        RAID.need = live and (raid.value or 0) * RAID.NEED_MULT or 0
        RAID.swap = live and raid.channel ~= "air" and RAID.fastOrdered < RAID.need
        RAID.airLab = live or airLosing
        RAID.fighters = airLosing or (live and raid.channel == "air")
        RAID.ground = live and raid.channel ~= "air"
        RAID.airSup = RAID.AirSuperior(mb)
    end
    -- RAID_BOT: the hold plan's bombers -- while the stance's plan asks for them and we hold the air, the air labs keep
    -- plan.bombers x 30 s of metal income in bombers (click_army's bomber runs use them on enemy build power).
    C.planBomberRoom = 0
    do
        local plan = WG and WG.Strategy and WG.Strategy.Plan and WG.Strategy:Plan()
        if plan and (plan.bombers or 0) > 0 and RAID.airSup then
            C.planBomberRoom = plan.bombers * 30 * metalIncome - Have("bomber", frame, true)
        end
    end

    -- Counts include what is already ordered, and are bumped as orders go out (Bump), so two labs in the same tick cannot both
    -- answer the same shortfall.
    C.fighterValue  = Have("fighter", frame, true)
    C.fighterWant   = FighterWant(frame)
    -- (2026-11-22, KPF 27) published for the nano-column block's T2 air lab gate: are the labs short of fighters?
    if mb then mb.fighters = { want = C.fighterWant, have = C.fighterValue, frame = frame } end
    C.defendersHave = Have("defender", frame)
    C.scoutsHave    = Have("scout", frame)
    C.scoutRoom     = ((mb and mb.scoutWant) or SCOUT_TARGET) - C.scoutsHave
    C.rezRoom       = SQUAD.RezRoom(mb, frame, metalIncome, Have("rez", frame))     -- floor / rez_broker demand (+ SUPPORT: the groups' rez bots)
    SQUAD.RezOrders()                                                              -- REZ_ORDERS: that room goes to lab_orders
    C.pushRoom, C.pushShare = PushRoom(mb, frame)                                  -- PUSH: heavy push units still to order (metal)
    ComplementStep(mb, frame, metalIncome)                                         -- COMPLEMENT: a few T2 units once their lab can be paid
    C.supRoom       = SQUAD.SupportRooms(mb and mb.support, frame)                                    -- SUPPORT: the "group-support" want's room per element
    C.supHold       = SQUAD.SupportHold(mb, frame)                                                    -- SUPPORT: a raid group waits for these ("support-rush")
    C.airAlarm      = (mb and mb.airAlarm and frame - mb.airAlarm.frame <= AIR_ALARM_TTL) and true or false
    C.bombScoutRoom = (mb and mb.bombScoutRoom) or 0          -- air scouts the bombing runs want (bomb_run WAVE_SCOUTS_MAX)
    -- air defence (AA_FLOOR_* / AIR_RUSH above): the rush's id while a large raid is on, and how many ground AA the floor still wants
    local ar = mb and mb.airRaid
    C.airRush = (AIR_RUSH and ar and ar.rush and ar.since) or nil
    C.rushRoom = 0
    if C.airRush then
        C.rushRoom = AIR_RUSH_MULT * (ar.value or 0) - Have("groundaa", frame, true) - Have("fighter", frame, true)
        C.lastRushKey = C.airRush
    elseif C.lastRushKey and lb then
        -- the raid is over: the AA the rush queued comes off the queues (whatever is left of it)
        local set = {}
        for _, n in ipairs(AA_PICKS) do local ud = UnitDefNames and UnitDefNames[n]; if ud then set[ud.id] = true end end
        local nLabs = LB.EndFlush(lb, C.lastRushKey, set)
        local sec = math.floor(frame / 30)
        Spring.Echo(string.format("[LabCtrl] %d:%02d air raid over: the rush's AA taken off %d lab queues", math.floor(sec / 60), sec % 60, nLabs))
        C.lastRushKey = nil
    end
    C.aaFloorRoom = 0
    if ar and (ar.seenMax or 0) > 0 then
        C.aaFloorRoom = math.min(AA_FLOOR_MAX, AA_FLOOR_BASE + math.ceil(AA_FLOOR_PER_BOMBER * ar.seenMax)) - Have("groundaa", frame)
    end
    if AA_STANDING > 0 and frame >= AA_STANDING_FRAME then
        C.aaFloorRoom = math.max(C.aaFloorRoom, AA_STANDING - Have("groundaa", frame))
    end
    -- one T2 air lab (the lowest id that can build the Hawk) keeps the radar plane plus one Hawk per call; the others stay
    -- on Wasps / fighters
    C.callWant      = (mb and mb.callScouts) or 0
    C.radarHave     = Have("radar", frame)
    C.radarRoom     = math.max(RAID.RADAR_POOL, (frame >= RADAR_LATE_FRAME and RADAR_TARGET_LATE or RADAR_TARGET) + C.callWant)
                      - C.radarHave
    C.scoutLab = nil
    for id, defID in pairs(labs) do
        local p = GetArmyPicks(defID)
        if p and p.radar and (not C.scoutLab or id < C.scoutLab) then C.scoutLab = id end
    end
    C.bomberRoom     = (mb and mb.hunt) and (BOMBER_TARGET - Have("bomber", frame)) or 0
    -- v16 wing: bombers up to WingBomberWant (in value); room counted in units of the cheapest bomber a lab can build
    C.wingBomberRoom = WingBomberWant(frame) - Have("bomber", frame, true)
    C.saviorNeed     = nil   -- read on first use this tick (savior want)

    RR.room = ((mb and mb.ringRadarWant) or 0) - Have("ringradar", frame)
    RR.ok   = not C.stalled and metalCur >= RR.MIN_METAL

    -- stance plan.support (user 2026-10-27, lost the spine's nanos while the labs kept making scouts and AA): false = no support units (scouts, radar, ring radar,
    -- the standing AA floor); "unless_raided" = none while a real attack is on us (the under_attack signal: raid worth >= 800 seen within 10 s).  Rez bots, the raid
    -- answers (Shuriken / stun / fighters / the large air raid's AA rush) and the army stay.
    do
        local plan = WG and WG.Strategy and WG.Strategy.Plan and WG.Strategy:Plan()
        local sup = plan and plan.support
        local rr = mb and mb.raid
        local underAttack = rr ~= nil and frame - (rr.frame or -1e9) <= 300 and (rr.home or rr.value or 0) >= 800   -- (rr.home: raid_response THREAT_HOME)
        local off = sup == false or (sup == "unless_raided" and underAttack)
        if off ~= (C.noSupport == true) then
            local sec = math.floor(frame / 30)
            Spring.Echo(string.format("[LabCtrl] %d:%02d support units %s (plan.support=%s)", math.floor(sec / 60), sec % 60, off and "OFF" or "on", tostring(sup)))
        end
        C.noSupport = off
        if off then
            C.scoutRoom, C.bombScoutRoom, C.radarRoom, C.aaFloorRoom, RR.room = 0, 0, 0, 0, 0
        end
    end
    -- the picket line (unit_runtime PICKET): air scouts still missing = wanted - flying - ordered but not yet adopted (an order not adopted in 60 s is dropped)
    C.picketRoom = 0
    do
        local want = mb and mb.picketWant
        if want and want > 0 then
            local P, made = SQUAD.pk, mb.picketMade or 0
            if made ~= P.made then P.made, P.moved = made, frame end
            if P.ordered < made then P.ordered = made end
            if P.ordered > made and frame - math.max(P.moved, P.lastOrder) > 1800 then P.ordered = made end
            C.picketRoom = want - (mb.picketHave or 0) - (P.ordered - made)
        end
    end
    -- the raid squad (unit_runtime RAID_SQUAD, only while the army holds): raiders still missing = wanted - in the squad - ordered but not yet adopted
    C.squadRoom = 0
    do
        local want = mb and mb.squadWant
        if want and want > 0 then
            local made = mb.squadMade or 0
            if made ~= SQUAD.made then SQUAD.made, SQUAD.moved = made, frame end
            if SQUAD.ordered < made then SQUAD.ordered = made end
            if SQUAD.ordered > made and frame - math.max(SQUAD.moved, SQUAD.lastOrder) > 5400 then SQUAD.ordered = made end
            C.squadRoom = want - (mb.squadHave or 0) - (SQUAD.ordered - made)
        end
    end
    -- the spine garrison: Pounders still missing = wanted - standing - ordered but not yet made.  Orders are counted against mb.garrisonMade (units ever made),
    -- not the Have window (a queued Pounder outlives it and was ordered again: 15 orders for 6 units); a stalled order is forgotten after 3 minutes.
    C.garrisonRoom = 0
    do
        local want = mb and mb.garrisonWant
        if want and want > 0 and frame >= GARRISON_START then
            local made = mb.garrisonMade or 0
            local G = GARRISON
            if made ~= G.made then G.made, G.moved = made, frame end
            if G.ordered < made then G.ordered = made end
            if G.ordered > made and frame - math.max(G.moved, G.lastOrder) > 5400 then G.ordered = made end
            C.garrisonRoom = want - (mb.garrisonHave or 0) - (G.ordered - made)
        end
    end

    if C.sink then SQUAD.Safe("sink", C.sink.Tick, frame, metalIncome) end
    if SQUAD.LO then
        SQUAD.Safe("lab_orders", SQUAD.LO.Tick, frame, labs, C.SP, mb)
    end
    if C.SP and C.SP.SetRequired and (SQUAD.LO or SQUAD.SPINE_AIR_LAB) then       -- slot_spine plans a lab for a wanted unit no lab makes
        local want = {}
        if SQUAD.LO then for n in pairs(SQUAD.LO.Wanted()) do want[n] = true end end
        if SQUAD.SPINE_AIR_LAB then
            local short = frame >= SQUAD.SPINE_AIR_FROM and (C.fighterValue < C.fighterWant or C.shuriRoom > 0)
            if short then SQUAD.airShortF = SQUAD.airShortF or frame else SQUAD.airShortF = nil end
            if SQUAD.airShortF and frame - SQUAD.airShortF >= SQUAD.SPINE_AIR_DEMAND_S * 30 and not SQUAD.spineAir then
                SQUAD.spineAir = true
                Spring.Echo(string.format("[LabCtrl] %d:%02d air demand unmet for %ds (fighters %.0f / %.0f, Shuriken room %d): a T1 air lab joins the spine",
                    math.floor(frame / 1800), math.floor(frame / 30) % 60, SQUAD.SPINE_AIR_DEMAND_S, C.fighterValue, C.fighterWant, C.shuriRoom))
            end
            if SQUAD.spineAir then want[ROLES.Get("fighter_t1")] = true end
        end
        C.SP.SetRequired(want)
    end
    for labID, labDefID in pairs(labs) do
        SQUAD.Safe("service", function() LB.Service(lb, Describe(labID, labDefID, frame), frame) end)     -- one lab's failing pick does not stop the others
    end
    SQUAD.Safe("broker", LB.Update, lb, frame)
end
-- the outer net: whatever a callin still raises (the counts at the top of GameFrame, the Unit* bookkeeping) is logged, not fatal
SQUAD.WrapCallins({ "GameFrame", "UnitCreated", "UnitFinished", "UnitDestroyed" })
end

return M
