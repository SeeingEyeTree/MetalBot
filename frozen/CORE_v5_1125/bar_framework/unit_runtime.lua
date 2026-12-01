-- bar_framework/unit_runtime.lua
-- The unit controller (CORE's = RAID_BOT's, moved here unchanged on 2026-10-25): scouting, click_army / maneuver / perimeter
-- armies by the stance plan, raid response, rez crew, behaviours, WG.MetalBot.  The strategy (stances, plan.army, share) is
-- read from WG.Strategy, so a strategy variant needs no unit-controller code.
--
-- A bot's unit_controller.lua is the widget's GetInfo plus
--     local UNIT = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_runtime.lua")
--     UNIT.Install(widget, WG, { <overrides> })
-- WG is passed in for the same reason as lab_rules.lua (a VFS.Include'd file does not see the widget's own WG; in
-- --server single that is a per-team shim).  Overrides (K): MECH = { <keys of the MECH table below> }, BOMB_RUN = { <bomb_run.lua
-- CFG keys> }, ENDGAME = { <endgame.lua M.* settings, e.g. STRIKE_MIN_VALUE> }, STUN_KILL = { <see UpdateStunKill> } or true.
-- REZ_BROKER = false | { <rez_broker.lua CFG keys> } (default ON: rez_broker.lua owns the rez bots' orders instead of rez_crew.Update).
-- HEAL_PULL = false | { BASE, PER_REZ, MAX, HEAL_TO } (default ON with the rez broker, user 2026-10-31): at most BASE + PER_REZ x rez bots (<= MAX) badly
--   hurt units are pulled back to a rez bot at once, the most valuable first, and wait there until healed to HEAL_TO (HEAL_WAIT frames at most); a hurt unit still has its full dps,
--   so the rest keep fighting.
-- SCOUT_NET = { <scout_net.lua CFG keys> } (default CREEP = true: a map-wide grid of parked scouts for vision; SCOUT_NET = { CREEP = false } opts out).
-- Install(widget, WG, {}) is the plain unit controller.
-- Everything inside Install is CORE's unit_controller.lua, edited only where marked "unit_runtime".
--
-- Stance plan fields read here (2026-10-25, AIR_TIMING):
--   army = "defend"   the ground army DEFENDS (maneuver_defence blobs intercept raids), PUSHES (click_army raid groups at enemy build
--                     power / eco, plus the slow group) while it clearly outweighs the scouted enemy ground army, and RAIDS the far side
--                     (low-risk targets, a garrison stays) when nobody has raided us for a while.  Out, it comes home only when it
--                     trades very badly or loses its critical mass; a raid on us is answered by reinforcements and home guards.  The rule:
--                     M.ArmyMode, options in plan.push = { ratio 1.3, min_value 3000, quiet_s 90, back_value 600, bad_lost 3000,
--                     bad_ratio 0.4, bad_ends 2, crit_frac 0.5, cooldown_s 60, hold_s 20, quiet_def 0.5, keep 0.25, slow 50 }.
--                     Long-range support (Sheldons, Lashers, Banishers) is maneuver_defence's SUPPORT_ROLE: behind the screen, never an
--                     interceptor, no kite.  army = "hold" means the same: click_army's old hold mode (the whole army parked in a ring
--                     at a stage point, launching nothing) is gone.
--   bomb_run = "rally" | "launch"   bomb_run.lua flies the bombers (T1_bombing_run's control: fighters FIGHT ahead, ~4 bombers per eco
--                     point, home when spent).  "rally": hold them at the station and launch at LAUNCH_MIN; "launch": go now with
--                     what stands, later waves at RELAUNCH_MIN.  No stance with bomb_run = bomb_run never runs (CORE).

local M = {}

-- The plan army "defend"'s mode from the game state (pure, tests/test_army_mode.lua).  x = { own, enemy (ground values), quietS (seconds
-- since the last raid on us), raidV (ground value of the raid on us now), trade = click_army.TradeSummary, peak (our ground's highest value
-- since this push / raid began), coolS (seconds since the army last pulled back), prod (army production, metal/s) }; o = plan.push.
-- Returns mode, ratio, why.  trade is the GROUND ARMY's own trade (what our ground units killed and lost, unit_runtime GroundTrade).
--   "defend"  the blobs hold the base
--   "push"    our ground >= ratio x the scouted enemy's: click_army groups + the slow group
--   "raid"    quiet for quiet_s and our ground >= min_value: low-risk raids on the far side (weakly defended targets only), a
--             garrison stays home (user 2026-10-25: "move to the other side if there are not many raids and try low risk raids")
-- Out (push / raid) the army comes home ONLY when it trades very badly (lost >= bad_lost at a kill ratio < bad_ratio, or bad_ends groups
-- spent in a row) or has lost its critical mass (under crit_s seconds of army production -- user 2026-10-25: "an attack should at least be
-- as large as what can be made in 20 seconds" -- or under min_value).  A raid on us does not recall it:
-- raid_response answers with reinforcements, home guards and the garrison (user 2026-10-25: "a raid should just pull reinforcing units
-- and home guard").  After a pull-back no new push / raid for cooldown_s.
function M.ArmyMode(cur, x, o)
    o = o or {}
    local up, minV = o.ratio or 1.3, o.min_value or 3000
    local ratio = (x.enemy or 0) > 0 and (x.own or 0) / x.enemy or nil
    local own = x.own or 0
    local strong = own >= minV and ((ratio == nil and own >= 4 * minV) or (ratio ~= nil and ratio >= up))
    -- av_rates (user 2026-10-27): the scouted ratio looked 1.57x while the enemy reinforced constantly.  Starting a push also needs the PROJECTED ratio
    -- (both sides' army-value rates run ahead by horizon_s) to clear it (o.proj_ratio, default = ratio); without rates the raw ratio decides as before.
    local projOK = x.projRatio == nil or x.projRatio >= (o.proj_ratio or up)
    if not projOK then strong = false end
    if cur == "push" or cur == "raid" then
        local tr = x.trade
        local bad = tr ~= nil and (((tr.lost or 0) >= (o.bad_lost or 3000) and (tr.ratio or 1) < (o.bad_ratio or 0.4))
                                   or (tr.badEnds or 0) >= (o.bad_ends or 2))
        if bad then return "defend", ratio, "trading badly" end
        -- critical mass: at least crit_s seconds of army production (x.prod, metal/s) -- or, without a production rate, crit_frac of the peak
        local crit = x.prod and x.prod > 0 and (o.crit_s or 20) * x.prod or nil
        if own < minV or (crit and own < crit) or (not crit and x.peak and own < (o.crit_frac or 0.5) * x.peak) then
            return "defend", ratio, "lost critical mass"
        end
        if cur == "raid" and strong then return "push", ratio, "ahead" end
        return cur, ratio
    end
    if (x.coolS or 1e9) < (o.cooldown_s or 60) then return "defend", ratio, "cooling down" end
    if strong then return "push", ratio, "ahead" end
    if o.quiet ~= false and own >= minV and (x.raidV or 0) < (o.back_value or 600) and (x.quietS or 0) >= (o.quiet_s or 90)
       and (x.projRatio == nil or x.projRatio >= (o.raid_proj_ratio or 1.0)) then
        return "raid", ratio, "quiet"
    end
    return "defend", ratio
end

M.OPTIONS = { ANCHORS = true, OFFSHOOT_ESCORT = true, FAST_REPLAN = true, FAST_RAIDERS = true, RAID_SQUAD = true, RAID_CARRY = true, ENEMY_INTEL = true, PICKET = true, CLICK_ARMY = true, HOLD_HOME = true, RAID_RESPONSE = true, SPINE_GARRISON = true, HOME_DEFENCE = true, MECH = true, BOMB_RUN = true, ENDGAME = true, STUN_KILL = true, AIR_WING = true, REZ_BROKER = true, SCOUT_NET = true, SUPPORT = true, AA_LAUNCH_WAIT_S = true, SCOUT_WING = true, SUPPORT_FIRST = true, AIR_LIFT = true, SUPPORT_OFF_GRACE_S = true, AREA_DEFENCE = true, PROXY_ARMY = true, LRPC = true, CAP_CULL = true, SAFE_ROUTE = true, RETREAT_DEEP = true, RETREAT_AWAY = true, GOALS = true, KIDNAP = true, SPY_BOMB = true, HOLD_COVER = true, HEAVY_PUSH = true, FIGHTER_SCREEN = true, AIR_RUSH_FIGHTERS = true }
-- KIDNAP (user 2026-11-23, KIDNAP_BOT; nil = off, true or a table of bar_framework/kidnap.lua's M.CFG keys): the kidnapping tool, one saved-up
-- strike at a time -- fighters, then Shurikens, then transports are built up; then every fighter, Shuriken and pool transport is reserved
-- (army_broker Reserve), goes out together, stuns, fills the transports and comes home; the cargo is reclaimed at a jail just outside our base
-- (rez_broker job "jail").  [KID] rows.
-- SPY_BOMB (user 2026-11-23, KIDNAP_BOT; nil = off, true or a table of bar_framework/spy_bomb.lua's M.CFG keys): spy bots walk cloaked to enemy ground
-- groups and self-destruct (an EMP) when the predicted value inside the blast is worth it; blasts go to WG.SpyBlasts for KIDNAP.  [SPY] rows.
-- GOALS (user 2026-11-22; nil = off; true or a cfg table = bar_framework/goal_system.lua's M.CFG keys): the goal system STUB -- LOGS ONLY.
-- Every 10 s it lists the enemy regions of interest (commander, labs, eco, reclaim fields worth >= 10 s of our income) with their
-- defence, scores each against the tools in tools/*.lua (good_vs / bad_vs tags from tools/tags.lua), logs [GOAL] rows and publishes
-- WG.MetalBot.goal.  It gives no orders and sets neither stance nor share.  knowledge/bots/goal_system_2026-11-22.md.
-- PROXY_ARMY (user 2026-11-08, the proxy base; nil = off): { GROUPS = 2, RELEASE_STATIC = n | nil, RELEASE_S = 120, MAX_GROUPS = 4, WANT_AV = 6000, COVER = 1.5,
-- MORE_S = 15, MORE_EVERY_S = 60 }.  When the macro side's proxy_base.lua publishes a spot (WG.ProxyBase),
-- GROUPS raid groups stop raiding and take it (click_army PROXY: clear it, then hold a line in front of it); mb.proxyArmy tells proxy_base when
-- they are there and the ground is clear (its convoy waits for that).  They raid again from where they stand when the proxy is gone, or (RELEASE_STATIC)
-- once that many T2 defences stand there and the proxy's threats have been covered (area_defence's proxy margin >= 1.5, or none) for RELEASE_S.
-- LRPC (user 2026-11-08, the proxy base's Basilisks; nil = off, a table = bar_framework/lrpc_fire.lua's cfg): every LRPC of ours shoots enemy buildings,
-- shields first, then build power, fusions / AFUS, labs; kill_confirm.lua tells when a target out of sight died (a wreck, its radar dot gone).
-- SCOUT_WING (user 2026-10-30; nil = off): the scout wing, bar_framework/scout_wing.lua (its M.CFG keys): it owns every scout the scout labs
-- make (line_transition SCOUT_LAB) -- air scouts orbit outside the enemy footprint, then ours, the rest sweep the map; ground scouts hold posts.
-- SUPPORT (user 2026-10-30; nil = off): the army groups' support elements, bar_framework/army_groups.lua (the table's shape is in its header):
-- SUPPORT = { raid = { aa = { n = 4 }, spam = { n = 6 }, scout = { every_s = 30 } }, slow = { ... }, stage = { ... } }; a stance's
-- plan.group_support replaces it while that stance runs.

function M.Install(widget, WG, K)
K = K or {}
-- On by default for every CORE variant (user 2026-10-25); a bot opts out with REZ_BROKER = false / SCOUT_NET = { CREEP = false }.
if K.REZ_BROKER == nil then K.REZ_BROKER = true end
if K.HEAL_PULL == nil then K.HEAL_PULL = { BASE = 2, PER_REZ = 0.1, MAX = 6, HEAL_TO = 0.9, HEAL_WAIT = 2700 } end
-- HOME_DEFENCE (user 2026-10-26, the _Opal_ game): early Grunts stay close to the base.  R = ground units answer intruders only inside R of the base
-- and are released past R + SLACK (raid_response HOME_R); POST_R = how far out the home guard posts are; LEASH = a guard farther than that from its
-- post walks back (MOVE) before it fights again; GROUP_UNDER = fewer ground guards than this share one post; EARLY_UNTIL / EARLY_MAX = every
-- ground unit built before that frame stays home as a guard (up to EARLY_MAX).  false = the old behaviour.
if K.HOME_DEFENCE == nil then K.HOME_DEFENCE = { R = 700, SLACK = 150, POST_R = 550, LEASH = 250, GROUP_UNDER = 6, EARLY_UNTIL = 5 * 60 * 30, EARLY_MAX = 10 } end
if K.STUN_KILL == nil then K.STUN_KILL = true end     -- user 2026-10-26: on for every CORE variant (STUN_KILL = false opts out)
-- AA_CHASE (2026-11-22, KPF 9): the base AA screen MOVEs toward enemy bombers / gunships seen within R of its post (at most LEASH out), not only in the
-- 8-bomber rush.  { R, LEASH, AGE } or false (default: off; the screen FIGHTs on fixed posts).
if K.AA_CHASE == nil then K.AA_CHASE = false end
do
    local sn = {}
    for k, v in pairs(K.SCOUT_NET or {}) do sn[k] = v end
    if sn.CREEP == nil then sn.CREEP = true end
    K.SCOUT_NET = sn
end
for k in pairs(K) do
    if not M.OPTIONS[k] then Spring.Echo("[CFG] unit_runtime: option '" .. tostring(k) .. "' is not an option (typo?)") end
end
-- RAID_BOT (2026-10-13, from a game review of STANCE_BOT vs a person): STANCE_BOT's unit controller plus
--   * click_army raids early in small groups, commits to build power or escapes when surrounded, finds the hole in the
--     enemy base, and follows the strategy's game plan (WG.Strategy:Plan().army: "raid" / "hold") -- see RAID_CA;
--   * no slow group (slow_front is not loaded): every armed unit is a combat unit and gets its stance's behaviours
--     (Demons / Banishers range_kite, Sheldons kite); rez bots go to rez_crew;
--   * raid response (bar_framework/raid_response.lua, preset RAID) releases responders above KEEP_MULT x the raid's value in their channel (air not counted
--     against ground raids), and restores the stance behaviours of a released responder;
--   * publishes armyGround / armyAir / trade / airKills / airLost for game_state (the game_plan switch, air superiority).
-- LINE_CLICK: this is LINE_BOT's unit controller with the army replaced.  Scouting, intruder response,
-- home guard, retreat plumbing and the WG.MetalBot outputs are unchanged.  The contact line still exists
-- (scout pickets and the "past the line" intruder test use it) but no longer commands the army: the
-- ground blob, fighters and bombers are run by bar_framework/click_army.lua (stage -> dive on enemy
-- build power/eco -> fall back).  line_fight.lua (50-unit FIGHT push) and raid_group.lua are NOT loaded.
--
-- unit_controller.lua  ─  Scout and combat unit manager for Beyond All Reason
-- Scouts explore the map by sector. Combat units hold a deformable "contact line"
-- made of NODE_COUNT independent nodes. Each node advances or holds based on its
-- own local combat state, allowing the front to curve around contested areas.
-- ~55% of army metal value clusters at whichever node group is most contested.
-- Compatible with macro_controller.lua: never touches builders, factories, or commanders.
--
-- MECH_BOT additions, all from game_mechanics.md (sections in brackets):
--   * enemy_intel: a long memory of what the enemy has, feeding everything below [6.2]
--   * recon_plan: once pickets are up, the fastest scout(s) keep re-scouting the enemy
--     base and production; a map-wide sweep in the endgame [6.2, 9]
--   * raid_group: a capped slice of fast units raids weakly defended enemy eco and never
--     retreats [7, 7.2]
--   * Shurikens always stay home as defence (never raiders, never on the line) [7, 7.1]
--   * fighters split between home cover and the line [7.3]
--   * rez_crew: Graverobbers repair, resurrect and reclaim behind the army; wounded
--     units retreat to the nearest rez bot or nano instead of the base centre [1.4, 7.2]
--   * radar plane (corawac) over the army [7 utility]
--   * the line keeps pushing through a fight it is winning instead of freezing on
--     contact [7 "main army ... always trying to engage"]
--   * endgame: detect the won state, hunt the commander with scouts and bombers [9]

local widget = widget
local Spring = Spring
local CMD    = CMD

local spGetUnitDefID       = Spring.GetUnitDefID
local spGetUnitPosition    = Spring.GetUnitPosition
local spGetUnitHealth      = Spring.GetUnitHealth
-- No GetUnitCommands on purpose: reading command queues back lags asymmetrically
-- between host and client.  Order state is tracked widget-side by army_broker.
local spGetUnitAllyTeam    = Spring.GetUnitAllyTeam
local spGiveOrderToUnit    = Spring.GiveOrderToUnit
local spGetMyTeamID        = Spring.GetMyTeamID
local spGetGroundHeight    = Spring.GetGroundHeight
local spGetUnitsInCylinder = Spring.GetUnitsInCylinder
local spIsPosInLos         = Spring.IsPosInLos

local CMD_MOVE   = (CMD and CMD.MOVE)   or 10
local CMD_FIGHT  = (CMD and CMD.FIGHT)  or 16

-- ── Tunables ──────────────────────────────────────────────────────────────────

-- 0.15 was measured as too late: the unit died on the way home.  See
-- knowledge/lessons_learned.md -- this and the two below were measured wins that
-- were never actually present in any bot in the repo.
local RETREAT_HP         = 0.30  -- retreat when HP fraction drops below this
local MAP_MARGIN         = 200   -- keep units at least this far from map edges
local ADVANCE_MIN_UNITS  = 10    -- don't advance until this many combat units exist
local THRUST_FRAC        = 0.55  -- fraction of total army metal value in thrust zone
-- Must match NODE_ENEMY_RADIUS.  These are the same question asked twice -- "are
-- there enemies at this node" -- and having them disagree meant a node could be
-- engaged while the units standing on it were still ordered to MOVE, not FIGHT.
local LOCAL_ENEMY_RADIUS = 600   -- radius for per-unit FIGHT vs MOVE decision

local NODE_COUNT        = 32   -- nodes forming the contact curve
local NODE_ENEMY_RADIUS = 600  -- per-node enemy detection radius (world units)
local ADVANCE_LOOKAHEAD = 150  -- the node must see this far past where it is about to stand
local NODE_ADVANCE_STEP = 120  -- world-units a clear node advances per tick (every 90 frames)
local NODE_MAX_BULGE    = 500  -- max world-units a node can lead its neighbours' average
local NODE_MAX_LAG      = 600  -- max world-units a non-engaged node can trail its neighbours
local THRUST_NODE_HALF  = 5    -- thrust window = thrustIdx ± this many nodes
local ARC_RADIUS        = 500  -- centre node forward distance at init (arc on top of map-entry advance)
local NODE_MIN_SPACING  = 100  -- lateral spacing between adjacent nodes (elmos)
local ROW_SPACING      = 70   -- units on one node stand in a row this far apart (elmos)
local ROW_SIZE         = 8    -- more than this on a node starts a second row behind
local PULL_RANGE       = 5    -- an engaged node pulls units from nodes this many away
local PULL_RATIO       = 1.5  -- ...until it holds this much value per unit of enemy value
local PULL_MAX         = 6    -- ...at most this many units per node per pass
local LIVE_MIN_SPACING  = 250  -- a node closer than this to the previous live node is not used
-- The line used to be clipped to the map rectangle, which on this 12,288-elmo map
-- put its two ends on opposite map edges: halfWidth=7714, a 15,428-elmo front held
-- by ~20 units, one unit per ~375 elmos.  That is not a line, it is a cordon, and it
-- is why units appeared to be "sent nowhere".  A front is only as wide as the army
-- holding it can actually be.
local LINE_MAX_HALF_WIDTH = math.huge   -- edge to edge: the line is vision of every approach
-- Units per node, used to size the ACTIVE span: a 32-node line with 12 units should
-- occupy 3 nodes, not 32.
local UNITS_PER_NODE      = 4
local EDGE_STUCK_MARGIN = 150  -- node is "at edge" when this close to its map limit
local MIN_ENEMY_SAMPLE  = 3    -- minimum visible enemies needed to update target
local TARGET_EMA_ALPHA  = 0.25 -- EMA weight for new enemy centroid (0=frozen, 1=instant)


-- ── Shared framework modules ──────────────────────────────────────────────────
-- Loaded in Initialize so a missing file is a loud error, not a silent no-op.
local MM   = nil   -- bar_framework/map_model.lua
local UQ   = nil   -- bar_framework/unit_query.lua
local TM   = nil   -- bar_framework/threat_map.lua
local ARMY = nil   -- bar_framework/army_broker.lua
local SP   = nil   -- bar_framework/scout_plan.lua
local TL   = nil   -- bar_framework/threat_log.lua (optional: [TML] rows for threat_map_viz)
local EI   = nil   -- bar_framework/enemy_intel.lua
local SN   = nil   -- bar_framework/scout_net.lua (after FIND: group watch, sacrifice runs, perimeter, sweep; the scouting API)
local RG   = nil   -- bar_framework/raid_group.lua
local RC   = nil   -- bar_framework/rez_crew.lua
local RB   = nil   -- bar_framework/rez_broker.lua (K.REZ_BROKER: the one owner of rez-bot orders; rez_crew keeps the finders)
local EG   = nil   -- bar_framework/endgame.lua
local LF   = nil   -- bar_framework/line_fight.lua: NOT loaded in LINE_CLICK (every use is guarded)
local CA   = nil   -- bar_framework/click_army.lua (stage / dive / fall, hurt squads, bombers)
local DC   = nil   -- bar_framework/defense_crew.lua (LINE_CLICK_v16: fires our nuke silos; the macro builds)
local MDm, MD = nil, nil   -- bar_framework/maneuver_defence.lua and its state (the stance plan `army = "maneuver"`)
local shadowUnits = {}     -- units whose stance behaviours include `shadow` (behaviors/shadow.lua): the host moves them
local AW   = nil   -- bar_framework/air_wing.lua (LINE_CLICK_v16: fighters hunt enemy air cons, bombers + escort strike eco)
local BR   = nil   -- bar_framework/bomb_run.lua (unit_runtime: a stance plan's bomb_run; never updated without one)
local brUsed = false   -- a stance has asked for bomb_run at least once
local HOST, CTX = nil, nil   -- STANCE_BOT: bar_framework/behavior_host.lua + behavior_ctx.lua (stance-assigned behaviours, e.g. kite)
local SF   = nil   -- bar_framework/slow_front.lua (Lashers + Pounders + rez bots: fight over reclaim fields)

-- MECH_BOT tunables, one table so they cost one main-chunk local.
local MECH = {
    FIND_SCOUTS        = 2,
    -- Scouting fallbacks (user 2026-11-04).  LINGER_SCOUTS: the first scouts to find the enemy base keep posts just outside it (LINGER_R, +600
    -- where an armed enemy reaches the post) instead of joining scout_net, so the enemy's growth and army stay in view; replacements for
    -- the net are built at home.  LOST_*: no enemy record at all for LOST_FRAMES (after LOST_MIN_FRAME) while the foe point is in our sight
    -- = the base is dead and the commander is elsewhere: FIND restarts map-wide (MM.FoeLost).  FIND_RETRY_*: still not located, or lost,
    -- FIND_RETRY_AFTER frames on: that many more scouts are wanted.
    LINGER_SCOUTS      = 2,
    LINGER_R           = 1600,
    LOST_FRAMES        = 2700,
    LOST_MIN_FRAME     = 7200,
    FIND_RETRY_AFTER   = 9000,
    FIND_RETRY_EXTRA   = 3,
    lingerSet          = {},    -- [unitID] = slot: scouts holding a post at the enemy base
    noneSince          = nil,   -- first frame of the current "no enemy record" stretch
    ANTI_RAID_SHARE    = 0.25,  -- share of raider-type units kept home...
    ANTI_RAID_MIN      = 2,     -- ...at least this many...
    ANTI_RAID_MAX      = 6,     -- ...at most this many
    HOME_FIGHTER_SHARE = 0.5,   -- share of fighters kept as home cover...
    HOME_FIGHTER_MIN   = 4,     -- ...at least this many
    HOME_GROUND_SHARE  = 0.2,   -- share of ground units kept as the home garrison...
    HOME_GROUND_AFTER  = 0,     -- >0: no home garrison at all until this many ground units exist (the first ones go out; HOME_GROUND_MIN alone cannot do it: ceil keeps unit #1)
    HOME_GROUND_MIN    = 3,     -- ...at least this many...
    HOME_GROUND_MAX    = 8,     -- ...at most this many; the rest go to the line
    PUSH_RATIO         = 1.3,   -- an engaged node advances when we outvalue them by this
    PUSH_RADIUS        = 900,   -- ...counting units this close to the node
    RADAR_BACK         = 900,   -- radar plane holds this far behind the army
    RADAR_SPREAD       = 1500,
    INTEL_PERIOD       = 90,
    ENEMY_BASE_R       = 2500,
}
for k, v in pairs(K.MECH or {}) do MECH[k] = v end   -- unit_runtime: a bot's MECH overrides
-- Scouting after FIND is scout_net.lua (the one scouting system: requests, sacrifice runs, group watch, perimeter, sweep).
-- This is only its wiring: which of our units are scouts / radar units, our structure footprint, and the log row.
local NET = {
    RADAR_MIN_RADIUS = 1400,   -- a ground unit with at least this radar radius, unarmed, is a radar unit (not a scout)
    STRUCT_PERIOD = 120,       -- frames between footprint scans
    LOG_PERIOD    = 900,
    radars = {},               -- [unitID] = defID: ground radar units
    struct = {},               -- [defID] = true/false: counts as part of our footprint (cache)
    eco = {},                  -- [defID] = true/false: an eco / production structure, part of the BASE footprint MM.SetBase gets
}
-- (two more fields on NET: the function has no local slots left)  av: av_rates module (.mod), tracker (.t), log frame; gar: SPINE_GARRISON units (.units[unitID]) + .Posts / .Count below
NET.av  = { logF = -1e9 }
NET.iv  = { lastF = -1e9, logF = -1e9 }   -- idle_value (user 2026-10-29): is the army doing anything?  see NET.iv.Update
NET.pk  = { units = {}, made = 0, lastF = -1e9, logF = -1e9 }   -- PICKET: air scouts patrolling across the approach; see NET.pk.Update
NET.gar = { units = {} }
NET.sq  = { units = {}, carry = {} }      -- RAID_SQUAD: the small raid squad that keeps raiding (click_army SetOnly) while the army holds; see NET.sq.Update
                                          -- carry[uid]: RAID_CARRY, a unit that was raiding when the stance turned to hold (see StanceHandover)
-- ERROR CONTAINMENT (2026-11-12): BAR removes a widget whose callin raises, so one nil index in any subsystem used to end the unit controller for
-- the rest of the game.  NET.Safe(tag, fn, ...) runs one subsystem's step under pcall: its error is logged ("[LUAERR] m:ss unit/<tag> (#n): ...",
-- at most once per 10 s per tag; match_summary.py prints these rows) and the other subsystems still run this tick.  NET.WrapCallins (end of Install)
-- puts the same net round every callin as a whole.  (NET fields, not locals: Install is at the 200-locals limit.)
NET.errF, NET.errN = {}, {}
-- RETREAT_AWAY (2026-11-19, death ledger: hurt units walking to / waiting at the heal point died to raids in the base, 8-10k a game):
-- a retreating unit with an armed enemy ground unit within R moves D straight away from it, bent toward its heal point (gx, gz).
function NET.AwayPoint(ux, uz, gx, gz)
    local RA = K.RETREAT_AWAY
    local R, D = RA.R or 900, RA.D or 700
    if not (gx and gz) then gx, gz = ux, uz end          -- (a heal point / base without a z: game 2026-11-19 errors)
    local ex, ez, bd
    for _, eid in ipairs(Spring.GetUnitsInCylinder(ux, uz, R, Spring.ENEMY_UNITS or -4) or {}) do
        local ed = Spring.GetUnitDefID(eid)
        local d = ed and UnitDefs[ed]
        if d and not d.canFly and d.weapons and #d.weapons > 0 then
            local x, _, z = Spring.GetUnitPosition(eid)
            if x then
                local dd = (x - ux) ^ 2 + (z - uz) ^ 2
                if not bd or dd < bd then ex, ez, bd = x, z, dd end
            end
        end
    end
    if not ex then return gx, gz end
    local ax, az = ux - ex, uz - ez
    local ad = math.max(1, math.sqrt(ax * ax + az * az))
    local hx, hz = gx - ux, gz - uz
    local hd = math.max(1, math.sqrt(hx * hx + hz * hz))
    local dx, dz = ax / ad + 0.5 * hx / hd, az / ad + 0.5 * hz / hd
    local dd = math.max(1e-3, math.sqrt(dx * dx + dz * dz))
    NET.awayN = (NET.awayN or 0) + 1
    return MM.Clamp(ux + dx / dd * D, uz + dz / dd * D, 100)
end
-- METALBOT_LUAPROF (eco_sim only: os.getenv is nil in BAR): seconds per subsystem tag, the top ones logged every game-minute as [UPROF]
-- In BAR: a file LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/metalbot_luaprof.flag turns it on too (Spring timers; replay_logs.py on a real game's replay, 2026-11-25)
NET.profClock = (os and os.getenv and os.getenv("METALBOT_LUAPROF") and os.clock) or nil
if not NET.profClock and VFS and VFS.FileExists and VFS.FileExists("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/metalbot_luaprof.flag") and Spring.GetTimer and Spring.DiffTimers then
    local base = Spring.GetTimer()
    NET.profClock = function() return Spring.DiffTimers(Spring.GetTimer(), base) end
end
NET.prof = NET.profClock and {} or nil
do                                                -- "fn" in METALBOT_LUAPROF or in the flag file: per-function timers too (click_army ProfWrap; slower)
    local spec = os and os.getenv and os.getenv("METALBOT_LUAPROF") or nil
    if not spec and NET.prof and VFS and VFS.LoadFile then
        local okL, txt = pcall(VFS.LoadFile, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/metalbot_luaprof.flag")
        if okL then spec = txt end
    end
    NET.profFn = NET.prof and type(spec) == "string" and spec:find("fn") ~= nil or nil
end
NET.LOG = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/log.lua")   -- log channels (2026-11-25): debug rows off by default
NET.profN, NET.profMax, NET.profMem, NET.profHist = {}, {}, {}, { 0, 0, 0 }
-- (2026-11-25, speed refactor Stage 0) every tag is printed with its call count, not only the top 14; NET.ProfBegin / ProfEnd time work that is not a NET.Safe step
function NET.ProfBegin()
    return NET.profClock(), collectgarbage("count")
end
function NET.ProfEnd(tag, t0, m0)
    local dt = NET.profClock() - t0
    local prof = NET.prof
    prof[tag] = (prof[tag] or 0) + dt
    NET.profN[tag] = (NET.profN[tag] or 0) + 1
    if dt > (NET.profMax[tag] or 0) then NET.profMax[tag] = dt end
    if tag == "callin/GameFrame" then                     -- frames over budget: what the player feels as stutter
        local h = NET.profHist
        if dt > 0.016 then h[1] = h[1] + 1 end
        if dt > 0.033 then h[2] = h[2] + 1 end
        if dt > 0.050 then h[3] = h[3] + 1 end
    end
    local dm = collectgarbage("count") - m0                -- KB allocated (a collection inside makes it negative: skipped)
    if dm > 0 then NET.profMem[tag] = (NET.profMem[tag] or 0) + dm end
    local f = Spring.GetGameFrame and Spring.GetGameFrame() or 0
    if f - (NET.profF or 0) >= 1800 then
        NET.profF = f
        local m = math.floor(f / 1800)
        local list = {}
        for k, v in pairs(prof) do list[#list + 1] = { k, v } end
        table.sort(list, function(x, y) return x[2] > y[2] end)
        for i0 = 1, #list, 14 do                           -- every tag, 14 to a row: tag=seconds(calls, max ms)
            local parts = {}
            for i = i0, math.min(i0 + 13, #list) do
                local k = list[i][1]
                parts[#parts + 1] = string.format("%s=%.2f(n%d max %.0fms)", k, list[i][2], NET.profN[k] or 0, 1000 * (NET.profMax[k] or 0))
            end
            Spring.Echo("[UPROF] " .. m .. " cumulative s: " .. table.concat(parts, " "))
        end
        local ml = {}
        for k, v in pairs(NET.profMem) do ml[#ml + 1] = { k, v } end
        table.sort(ml, function(x, y) return x[2] > y[2] end)
        local mp = {}
        for i = 1, math.min(30, #ml) do mp[#mp + 1] = string.format("%s=%.0f", ml[i][1], ml[i][2] / 1024) end
        Spring.Echo("[UPROF] " .. m .. " cumulative MB allocated: " .. table.concat(mp, " "))
        local h = NET.profHist
        Spring.Echo(string.format("[UPROF] %d unit-controller frames over 16 / 33 / 50 ms (cumulative): %d / %d / %d", m, h[1], h[2], h[3]))
    end
end
-- modules time their own sub-steps through this (area_defence "ad/..." tags); nil when the profiler is off
if NET.prof and WG then WG.MetalBotProf = { Begin = NET.ProfBegin, End = NET.ProfEnd } end
function NET.Safe(tag, fn, ...)
    local ok, err
    if NET.prof then
        local t0, m0 = NET.ProfBegin()
        ok, err = pcall(fn, ...)
        NET.ProfEnd(tag, t0, m0)
    else
        ok, err = pcall(fn, ...)
    end
    if ok then return true end
    local f = Spring.GetGameFrame and Spring.GetGameFrame() or 0
    NET.errN[tag] = (NET.errN[tag] or 0) + 1
    if f - (NET.errF[tag] or -1e9) >= 300 then
        NET.errF[tag] = f
        Spring.Echo(string.format("[LUAERR] %d:%02d unit/%s (#%d): %s", math.floor(f / 1800), math.floor(f / 30) % 60, tag, NET.errN[tag], tostring(err)))
    end
    return false
end
function NET.WrapCallins(names)
    for _, name in ipairs(names) do
        local fn, tag = widget[name], "callin/" .. name
        if type(fn) == "function" then widget[name] = function(...) NET.Safe(tag, fn, ...) end end
    end
end
local ROLES = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")   -- unit roles per faction (C4)
local RADAR_PLANE_NAMES = { [ROLES.Get("radar_plane")] = true, armawac = true }
local radarPlanes = {}   -- [unitID] = true
local bombers     = {}   -- [unitID] = true
local antiRaid    = {}   -- [unitID] = true: raider-type units kept home

-- Debug: draw the contact line on the map with map markers, redrawn every
-- DEBUG_DRAW_PERIOD frames.  Set DEBUG_DRAW_LINE = true to turn it on.  Markers are
-- visible to your own team only in a normal game; leave it off for headless tests.
local DEBUG_DRAW_LINE   = false
local DEBUG_DRAW_PERIOD = 450    -- 15 s of game time
local drawnMarks = {}            -- positions of markers to erase before the next draw

-- Frames a unit keeps its node before the line may move it to a different one.
local LINE_MIN_HOLD  = 300
-- Hysteresis so a repaired unit does not flicker between retreating and fighting.
local RETREAT_CLEAR  = 0.05
-- Reinforcements gather before joining the line: this many, or this long, whichever
-- comes first.
local MUSTER_SIZE        = 1   -- LINE_CLICK: click_army stages and masses the units itself
local MUSTER_MAX_WAIT    = 900
local MUSTER_RALLY_DIST  = 700

local musterPool = {}   -- [unitID] = frame it finished

-- Threat response.  Dispatch is absolute (see threat_map): if an attack crosses the
-- respond band, units go, whatever our production state.  These only size it.
local RESPOND_MIN_UNITS   = 3     -- never send a lone unit to die
local RESPOND_ARMY_CAP    = 0.35  -- never commit more than this share of the army
local RESPOND_CHASE_RATIO = 1.10  -- an attacker this much faster, leaving, is not chased

local responding = {}   -- [unitID] = incident it was sent to
local RESP              -- bar_framework/raid_response.lua instance (created in Initialize): the answer to enemies behind the line

-- Home guard: the vehicle plant exists to defend the base, so its output stays there
-- instead of walking to the front; fighters fly cover over the commander, because
-- losing it ends the game.  Both remain eligible to RESPOND and return afterwards.
local HOME_GUARD_RADIUS = 1000   -- posts this far out from the base
local HOME_GUARD_ARC    = 1.05   -- spread across +-60 degrees of the enemy-facing side
local homeGuards  = {}           -- [unitID] = true
local commanderID = nil

-- The line's thrust window from the last assignment pass.  Response may borrow from
-- the wings but never the thrust: game_mechanics 7.1, "local/reserve reinforcements,
-- not main-army pulls".
local lineThrustLo, lineThrustHi = 1, 0

-- ── State ─────────────────────────────────────────────────────────────────────

-- The slow group is Lashers + Pounders (+ rez bots).  slow_front.lua plays it (FIGHT orders, fields of wrecks,
-- rez crew).  Set HUMAN_SLOW = true to leave those units to a player instead: no Lua order reaches them, and
-- human_control_logger.lua records the player's orders ([HCL] cmd rows with comp=cormist/corlevlr/cornecro).
local HUMAN_SLOW = false
-- LINE_CLICK_v13 (user): Mammoths (T2 screen) and Sheldons (T2 long-range support) belong to the slow group too; in
-- the fast groups the Mammoths (speed 23) slowed everyone down.
-- RAID_BOT: no slow group (user 2026-10-13: "an artifact ... not really part of the raiding idea"); those units are
-- ordinary combat units with their stance behaviours.
local SLOW_KIND  = {}

-- RAID_BOT's click_army settings are the "RAID" preset (bar_framework/presets/click_army.lua; click_army.lua has the meaning of each key).
local AIR_TRADE_WINDOW  = 3600      -- frames: air kills / losses counted for air superiority
local airKillLog, airLossLog = {}, {}   -- { f, v }

-- RAID_BOT (user 2026-10-13): ground AA (coraak: longer range, corsent: very effective flak).  Part of it is a screen round
-- the base (posts all round it: air comes from any side), the rest moves with the army (just behind the biggest attack
-- group, else at the stage) so enemy air cannot pick the army off.  They are AA-only, so they are not click_army members
-- (they would count as fighting value against ground and ignore ground targets).
local GROUND_AA = {
    NAMES      = { coraak = true, corsent = true, corcrash = true, cormist = true },   -- unit_runtime: + the T1 AA (Trasher, Lasher)
    SCREEN_FRAC = 0.4, SCREEN_MIN = 2, SCREEN_MAX = 10,   -- base screen size: this share of the ground AA, within min..max
    SCREEN_R   = 1100,     -- post ring radius round the base
    BEHIND     = 300,      -- escorts stand this far behind the army's centre (toward home)
    units = {},            -- [uid] = "screen" | "escort"
}

-- unit_runtime (user 2026-10-25, from a CORE game: it saw one bomber at ~11:30 and a 30-bomber wave on the way at ~13:30 and
-- built no AA).  Enemy bombers in our part of the map (typed contacts, fresh), anywhere -- not only near the base centre, the
-- outer grids are what a bombing run hits.  Published as mb.airRaid (bar_framework/WG_CHANNELS.md):
--   seenMax  most bombers seen at once in our part of the map, ever (the labs' AA floor grows with it)
--   rush     n >= RUSH_MIN or value >= RUSH_VALUE: a large raid; over once fewer than END_MIN bombers have been seen for END_HOLD
--            frames (user 2026-10-25: the first version held it 40 s past the last big sighting and kept making AA).  The labs clear
--            their queues for AA (lab_rules "air-rush"), the army share goes to AIR_RUSH_SHARE (macro_runtime), and every ground
--            AA unit and free fighter FIGHTs at the raid's projected position.
--   since    the frame this rush began (the labs clear once per rush)
-- AIR_RUSH_FIGHTERS (K, 2026-11-26; nil = off, true or { RUSH_MIN, RUSH_VALUE, OUR_FRAC }): enemy fighters in our half count toward the raid / rush too
local AIRDEF = {
    AGE = 450, OUR_FRAC = 0.65, RUSH_MIN = 8, RUSH_VALUE = 1200, END_MIN = 3, END_HOLD = 300, LEAD_S = 12, LOG_EVERY = 300,
    raid = nil,            -- mb.airRaid
    seenMax = 0, lastX = nil, lastZ = nil, lastF = nil, rushUnits = {},
}

local myTeamID    = nil
local myAllyID    = nil
local combatUnits = {}   -- [unitID] = defID
local scoutUnits  = {}   -- [unitID] = defID
local baseX, baseZ     = nil, nil
local targetX, targetZ = nil, nil

-- Contact line (node-based)
local nodes         = nil   -- array[1..NODE_COUNT] of {lateral, adv, engaged}
local thrustNodeIdx = 0     -- index of most-contested node cluster
local lineHalfWidth = 0     -- world-units from centre to wing tip (used at init only)
local lineInited    = false

-- Advance direction (shared; recomputed each UpdateNodes tick)
local advDir  = { x = 0, z = 0 }  -- normalized base→target
local perpDir = { x = 0, z = 0 }  -- perpendicular (left/right along line)
local diagDist = 0                  -- distance base→current target

-- ── Helpers ───────────────────────────────────────────────────────────────────

local function IsCommander(uDefID)
    local d = uDefID and UnitDefs[uDefID]
    if not d then return false end
    return d.customParams ~= nil
        and (d.customParams.iscommander ~= nil or d.customParams.is_commander ~= nil)
end

local function IsScoutDef(uDefID)
    local d = UnitDefs[uDefID]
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
    if string.find(name,  "scout")  or string.find(hName, "scout")
    or string.find(name,  "peep")   or string.find(name,  "flea")
    or string.find(name,  "fink")   or string.find(name,  "phantom")
    or string.find(name,  "weasel") or string.find(name,  "wheelie") then
        return true
    end
    -- the fallback (fast and unarmed) also caught the air transports (corvalk / corseah: no radar), so a lab built a transport as its
    -- "cheapest scout" (user 2026-10-30): a scout must carry a real radar (cons have 50)
    return d.speed and d.speed > 150 and (not d.weapons or #d.weapons == 0) and (d.radarDistance or d.radarRadius or 0) >= 500
end

-- A ground unit that is mostly a radar dish on legs (the T2 labs' radar vehicle / bot).
local function IsRadarUnitDef(uDefID)
    local d = UnitDefs[uDefID]
    if not d or d.canFly or (d.speed or 0) <= 0 or d.isBuilder or d.isFactory then return false end
    if d.weapons and #d.weapons > 0 then return false end
    return (d.radarRadius or d.radarDistance or 0) >= NET.RADAR_MIN_RADIUS
end

local function HasEnemy(units)
    if not units then return false end
    for _, uid in ipairs(units) do
        local allyID = spGetUnitAllyTeam and spGetUnitAllyTeam(uid)
        if allyID and allyID ~= myAllyID then return true end
    end
    return false
end

-- ── Enemy scanning ────────────────────────────────────────────────────────────

local function UpdateEnemyTarget()
    local allUnits = Spring.GetAllUnits and Spring.GetAllUnits()
    if not allUnits or not myAllyID then return end

    local exArr, ezArr = {}, {}
    for _, uid in ipairs(allUnits) do
        local allyID = spGetUnitAllyTeam and spGetUnitAllyTeam(uid)
        if allyID and allyID ~= myAllyID then
            local ex, _, ez = spGetUnitPosition(uid)
            if ex then
                exArr[#exArr + 1] = ex
                ezArr[#ezArr + 1] = ez
            end
        end
    end

    -- Require a minimum sample to ignore lone scouts swinging the target.
    if #exArr < MIN_ENEMY_SAMPLE then return end

    table.sort(exArr)
    table.sort(ezArr)
    local mid  = math.floor(#exArr * 0.5) + 1
    local medX = exArr[mid]
    local medZ = ezArr[mid]

    -- EMA smoothing; first reading sets directly to avoid startup lag.
    if targetX then
        targetX = targetX * (1 - TARGET_EMA_ALPHA) + medX * TARGET_EMA_ALPHA
        targetZ = targetZ * (1 - TARGET_EMA_ALPHA) + medZ * TARGET_EMA_ALPHA
    else
        targetX, targetZ = medX, medZ
    end
end

-- ── Contact line (node-based) ─────────────────────────────────────────────────

local function DefaultTarget()
    -- The enemy's actual (or mirrored) spawn beats a guess at the far corner.
    if MM and MM.Ready() then return MM.Foe() end
    local mapX = Game.mapSizeX or 8192
    local mapZ = Game.mapSizeZ or 8192
    if baseX and baseZ then
        local tx = baseX < mapX * 0.5 and mapX * 0.8 or mapX * 0.2
        local tz = baseZ < mapZ * 0.5 and mapZ * 0.8 or mapZ * 0.2
        return tx, tz
    end
    return mapX * 0.5, mapZ * 0.5
end

-- SINK: where the enemy base is -- the centre of the enemy labs we remember, else their spawn (DefaultTarget).
local function EnemyBase()
    if EI and EI.Records then
        local sx, sz, n = 0, 0, 0
        for _, rec in pairs(EI.Records()) do
            if rec.c and rec.c.factory and rec.x then sx, sz, n = sx + rec.x, sz + rec.z, n + 1 end
        end
        if n > 0 then return sx / n, sz / n end
    end
    return DefaultTarget()
end

local SINK_EXTRAS = {}       -- [unitID] = true: sink units (Dragons) that carry the stance's `extras` behaviours
local SINK_GATHER = 600      -- elmos in front of the sink lab (toward the enemy) where they wait for their wave

local function RecomputeLineDir(tx, tz)
    if not baseX then return end
    local dx   = tx - baseX
    local dz   = tz - baseZ
    local dist = math.sqrt(dx * dx + dz * dz)
    if dist < 1 then return end
    advDir.x  = dx / dist
    advDir.z  = dz / dist
    perpDir.x = -advDir.z
    perpDir.z =  advDir.x
    diagDist  = dist
end

-- Maximum adv value before node's world position exits map bounds.
local function MaxAdvForNode(lateral)
    local mapX   = Game.mapSizeX or 8192
    local mapZ   = Game.mapSizeZ or 8192
    -- The line stops at the enemy base: past it, nodes only run along the map edges.
    local maxAdv = diagDist
    local perpX  = perpDir.x * lateral
    local perpZ  = perpDir.z * lateral
    if advDir.x > 1e-6 then
        maxAdv = math.min(maxAdv, (mapX - MAP_MARGIN - baseX - perpX) / advDir.x)
    elseif advDir.x < -1e-6 then
        maxAdv = math.min(maxAdv, (MAP_MARGIN - baseX - perpX) / advDir.x)
    end
    if advDir.z > 1e-6 then
        maxAdv = math.min(maxAdv, (mapZ - MAP_MARGIN - baseZ - perpZ) / advDir.z)
    elseif advDir.z < -1e-6 then
        maxAdv = math.min(maxAdv, (MAP_MARGIN - baseZ - perpZ) / advDir.z)
    end
    return math.max(0, maxAdv)
end

-- Minimum adv needed so the world position is within map bounds.
-- Necessary when the base is near a map edge and the lateral offset pushes the node off-map.
local function MinAdvForNode(lateral)
    local mapX   = Game.mapSizeX or 8192
    local mapZ   = Game.mapSizeZ or 8192
    local minAdv = 0
    local perpX  = perpDir.x * lateral
    local perpZ  = perpDir.z * lateral
    if advDir.x > 1e-6 then
        local req = (MAP_MARGIN - baseX - perpX) / advDir.x
        if req > minAdv then minAdv = req end
    elseif advDir.x < -1e-6 then
        local req = (mapX - MAP_MARGIN - baseX - perpX) / advDir.x
        if req > minAdv then minAdv = req end
    end
    if advDir.z > 1e-6 then
        local req = (MAP_MARGIN - baseZ - perpZ) / advDir.z
        if req > minAdv then minAdv = req end
    elseif advDir.z < -1e-6 then
        local req = (mapZ - MAP_MARGIN - baseZ - perpZ) / advDir.z
        if req > minAdv then minAdv = req end
    end
    return math.max(0, minAdv)
end

-- World position of a node from its (lateral, adv) parameterization.
-- Recomputed on-the-fly using current advDir/perpDir so direction changes apply instantly.
local function NodeWorldPos(node)
    return baseX + advDir.x * node.adv + perpDir.x * node.lateral,
           baseZ + advDir.z * node.adv + perpDir.z * node.lateral
end

-- Lateral extent of the perpendicular line through the map centre, clipped to the
-- map rectangle. Its two ends land exactly on map edges, so nodes spread across
-- the full width of the map instead of a fixed-size window around the base.
local function LateralRange()
    local mapX = Game.mapSizeX or 8192
    local mapZ = Game.mapSizeZ or 8192
    local cx, cz = mapX * 0.5, mapZ * 0.5
    local lmin, lmax = -math.huge, math.huge
    if math.abs(perpDir.x) > 1e-6 then
        local a = (MAP_MARGIN - cx) / perpDir.x
        local b = (mapX - MAP_MARGIN - cx) / perpDir.x
        lmin = math.max(lmin, math.min(a, b))
        lmax = math.min(lmax, math.max(a, b))
    end
    if math.abs(perpDir.z) > 1e-6 then
        local a = (MAP_MARGIN - cz) / perpDir.z
        local b = (mapZ - MAP_MARGIN - cz) / perpDir.z
        lmin = math.max(lmin, math.min(a, b))
        lmax = math.min(lmax, math.max(a, b))
    end
    if lmin > lmax or lmin == -math.huge then
        return -NODE_MIN_SPACING * (NODE_COUNT - 1) / 2, NODE_MIN_SPACING * (NODE_COUNT - 1) / 2
    end
    -- Clip to a width an army can actually hold, centred on where the map clip put
    -- it.  Without this the front is as wide as the map regardless of army size.
    local mid = (lmin + lmax) * 0.5
    if (lmax - lmin) * 0.5 > LINE_MAX_HALF_WIDTH then
        lmin, lmax = mid - LINE_MAX_HALF_WIDTH, mid + LINE_MAX_HALF_WIDTH
    end
    return lmin, lmax
end

-- Spread node laterals evenly over the full map width (node.t in [-1,1] is fixed;
-- lateral follows the current advance direction so the ends stay on the map edges).
local function SpreadNodeLaterals()
    local lmin, lmax = LateralRange()
    local mid, half = (lmin + lmax) * 0.5, (lmax - lmin) * 0.5
    for i = 1, NODE_COUNT do
        nodes[i].lateral = mid + nodes[i].t * half
    end
end

local function InitNodes()
    nodes = {}
    thrustNodeIdx = math.floor(NODE_COUNT / 2)
    for i = 1, NODE_COUNT do
        nodes[i] = { t = (i - 1) / (NODE_COUNT - 1) * 2 - 1, lateral = 0, adv = 0,
                     engaged = false, atEdge = false }
    end
    SpreadNodeLaterals()
    for i = 1, NODE_COUNT do
        local node   = nodes[i]
        local minAdv = MinAdvForNode(node.lateral)
        -- Arc on top of the minimum advance needed to land on-map.
        -- Centre gets full ARC_RADIUS bump; ends get 0 and sit on the map edge.
        local arcBump = ARC_RADIUS * math.max(0, math.cos(math.pi * 0.5 * node.t))
        node.adv = math.min(minAdv + arcBump, MaxAdvForNode(node.lateral))
    end
end

local function InitContactLine()
    if lineInited or not baseX then return end
    lineInited = true
    local tx, tz = DefaultTarget()
    RecomputeLineDir(tx, tz)
    InitNodes()
    local lmin, lmax = LateralRange()
    lineHalfWidth = (lmax - lmin) * 0.5
    Spring.Echo("[UnitCtrl] Contact line init: " .. NODE_COUNT
        .. " nodes, halfWidth=" .. math.floor(lineHalfWidth))
end

-- Returns the node index whose neighbourhood has the most engaged nodes.
local function FindThrustNode()
    local bestScore = -1
    local bestIdx   = math.floor(NODE_COUNT / 2)
    for i = 1, NODE_COUNT do
        local score = 0
        local lo = math.max(1, i - THRUST_NODE_HALF)
        local hi = math.min(NODE_COUNT, i + THRUST_NODE_HALF)
        for j = lo, hi do
            if nodes[j].engaged then score = score + 1 end
        end
        -- Tie-break: prefer centre
        local centreDist = math.abs(i - NODE_COUNT / 2)
        if score > bestScore or (score == bestScore and centreDist < math.abs(bestIdx - NODE_COUNT / 2)) then
            bestScore = score
            bestIdx   = i
        end
    end
    return bestIdx
end

-- Our combat value against their armed value around a point: >1 means we are ahead.
-- Unarmed enemies (eco, cons) do not hold a node back.
local function LocalValues(x, z)
    local ours, theirs = 0, 0
    for _, uid in ipairs(spGetUnitsInCylinder(x, z, MECH.PUSH_RADIUS) or {}) do
        local defID = spGetUnitDefID(uid)
        if defID then
            if combatUnits[uid] then
                ours = ours + ((UnitDefs[defID] and UnitDefs[defID].metalCost) or 0)
            elseif spGetUnitAllyTeam(uid) ~= myAllyID and UQ and UQ.has_weapons(defID) then
                theirs = theirs + ((UnitDefs[defID] and UnitDefs[defID].metalCost) or 0)
            end
        end
    end
    return ours, theirs
end

local function LocalBalance(x, z)
    local ours, theirs = LocalValues(x, z)
    if theirs <= 0 then return math.huge end
    return ours / theirs
end

local function UpdateNodes()
    if not lineInited or not nodes then return end

    local tx, tz
    if targetX then tx, tz = targetX, targetZ
    else            tx, tz = DefaultTarget() end
    RecomputeLineDir(tx, tz)
    SpreadNodeLaterals()

    local count = 0
    for _ in pairs(combatUnits) do count = count + 1 end
    -- Advance toward the default target even before anything has been sighted.
    -- Requiring targetX (which is only set after seeing MIN_ENEMY_SAMPLE enemies)
    -- meant that a bot which never scouted never moved at all: no sighting, no
    -- target, no advance, army parked at home for the whole game.
    local canAdvance = count >= ADVANCE_MIN_UNITS

    -- Update each node independently. World pos is computed from (lateral, adv)
    -- using the current advDir, so a direction change reorients all nodes instantly.
    for i = 1, NODE_COUNT do
        local node   = nodes[i]
        local wx, wz = NodeWorldPos(node)
        if spGetUnitsInCylinder then
            node.engaged = HasEnemy(spGetUnitsInCylinder(wx, wz, NODE_ENEMY_RADIUS))
            node.winning = node.engaged and LocalBalance(wx, wz) >= MECH.PUSH_RATIO
        end
        -- The line is a perimeter we KNOW is safe, so it only moves into ground that we
        -- can see and that holds no enemy.  A node never pushes through a fight, and it
        -- never steps into the dark: a friendly unit has to give sight of the spot first.
        if canAdvance and not node.engaged then
            local ax = wx + advDir.x * (NODE_ADVANCE_STEP + ADVANCE_LOOKAHEAD)
            local az = wz + advDir.z * (NODE_ADVANCE_STEP + ADVANCE_LOOKAHEAD)
            local seen = true
            if spIsPosInLos then
                seen = spIsPosInLos(ax, spGetGroundHeight(ax, az) or 0, az, myAllyID) and true or false
            end
            if seen and spGetUnitsInCylinder
               and HasEnemy(spGetUnitsInCylinder(ax, az, NODE_ENEMY_RADIUS)) then
                seen = false
            end
            node.blocked = not seen
            if seen then node.adv = node.adv + NODE_ADVANCE_STEP end
        end
        local maxAdv = MaxAdvForNode(node.lateral)
        node.adv     = math.max(node.adv, MinAdvForNode(node.lateral))
        node.adv     = math.min(node.adv, maxAdv)
        node.adv     = math.max(0, node.adv)
        -- Flag nodes that have run out of forward room so unit assignment skips them.
        node.atEdge  = (maxAdv - node.adv) <= EDGE_STUCK_MARGIN
    end

    -- Two-pass smoothing for stability
    for _ = 1, 2 do
        -- Anti-bulge: cap how far a node can lead its neighbours
        for i = 2, NODE_COUNT - 1 do
            local cur    = nodes[i]
            local avgAdv = (nodes[i - 1].adv + nodes[i + 1].adv) * 0.5
            if cur.adv > avgAdv + NODE_MAX_BULGE then
                cur.adv = avgAdv + NODE_MAX_BULGE
            end
        end
        -- Anti-lag: push non-engaged nodes that trail too far back toward the line
        for i = 2, NODE_COUNT - 1 do
            local cur    = nodes[i]
            local avgAdv = (nodes[i - 1].adv + nodes[i + 1].adv) * 0.5
            if not cur.engaged and cur.adv < avgAdv - NODE_MAX_LAG then
                cur.adv = cur.adv + (avgAdv - NODE_MAX_LAG - cur.adv) * 0.4
            end
        end
    end

    thrustNodeIdx = FindThrustNode()
end

-- Units on each node from the last assignment pass (for the debug drawing).
local lineLoad = {}
-- Units pulled onto an engaged node from nearby ones: [unitID] = node index.
local linePulled = {}

-- Returns {[unitID] = nodeIdx}.  The whole line is occupied, edge to edge: k units
-- take k evenly spaced nodes, so the army gives vision of every route to the base
-- instead of piling onto one spot.
local function AssignUnitPositions()
    if not nodes then return {} end

    local units = {}
    for unitID in pairs(combatUnits) do
        local role = ARMY and ARMY.RoleOf(unitID)
        if spGetUnitDefID(unitID) and not musterPool[unitID] and not homeGuards[unitID]
           and (role == nil or role == "LINE") then
            units[#units + 1] = unitID
        end
    end
    local k = #units
    if k == 0 then lineLoad = {}; return {} end
    table.sort(units)

    -- Live nodes: walking along the line, a node closer than LIVE_MIN_SPACING to the
    -- last live one is redundant (nodes pinned at a map edge or corner stack on top of
    -- each other near the enemy base and would only hold units where nothing happens).
    local live, lx, lz = {}, nil, nil
    for pass = 1, 2 do
        for i = 1, NODE_COUNT do
            -- Pass 1 skips nodes pinned against the map edge: they cannot advance, and
            -- only collect units along the border.  Pass 2 (nothing else left) takes all.
            if pass == 2 or not nodes[i].atEdge then
                local x, z = NodeWorldPos(nodes[i])
                if not lx or (x - lx) ^ 2 + (z - lz) ^ 2 >= LIVE_MIN_SPACING ^ 2 then
                    live[#live + 1] = i
                    lx, lz = x, z
                end
            end
        end
        if #live > 0 then break end
    end

    -- k evenly spaced live nodes (centred in k equal bands of the line).
    local slots = math.min(k, #live)
    local spread, seen = {}, {}
    for j = 1, slots do
        local n = live[math.max(1, math.min(#live, math.floor((j - 0.5) / slots * #live + 0.5)))]
        if not seen[n] then seen[n] = true; spread[#spread + 1] = n end
    end

    -- Response may borrow from the wings but never the contested window.
    lineThrustLo = math.max(1, thrustNodeIdx - THRUST_NODE_HALF)
    lineThrustHi = math.min(NODE_COUNT, thrustNodeIdx + THRUST_NODE_HALF)

    local positions, load = {}, {}
    local valid = {}
    for _, n in ipairs(spread) do valid[n] = true end

    -- Keep a unit on the node it already holds while that node is still in the
    -- spread; otherwise the emptiest node.  Re-dealing from scratch shifted the whole
    -- army sideways whenever one unit was built or lost.
    local function Place(list)
        local unplaced = {}
        for _, uid in ipairs(list) do
            local cur = ARMY and ARMY.Slot(uid)
            if cur and valid[cur] and (load[cur] or 0) == 0 then
                positions[uid] = cur
                load[cur] = 1
            else
                unplaced[#unplaced + 1] = uid
            end
        end
        for _, uid in ipairs(unplaced) do
            local best, bestLoad = spread[1], math.huge
            for _, n in ipairs(spread) do
                local l = load[n] or 0
                if l < bestLoad then best, bestLoad = n, l end
            end
            positions[uid] = best
            load[best] = (load[best] or 0) + 1
        end
    end

    Place(units)

    -- An engaged node pulls units from nearby nodes (up to PULL_RANGE away) until it holds
    -- PULL_RATIO x the enemy value near it: the fighting is where the units should be, the
    -- rest of the line is vision.  A pull lasts while its node stays engaged.
    for uid, n in pairs(linePulled) do
        if not (nodes[n] and nodes[n].engaged) or not positions[uid] then
            linePulled[uid] = nil
        else
            positions[uid] = n
        end
    end
    local unitsAt = {}
    for uid, n in pairs(positions) do
        if not linePulled[uid] then
            local t = unitsAt[n]
            if not t then t = {}; unitsAt[n] = t end
            t[#t + 1] = uid
        end
    end
    for e = 1, NODE_COUNT do
        if nodes[e].engaged then
            local wx, wz = NodeWorldPos(nodes[e])
            local ours, theirs = LocalValues(wx, wz)
            local pulls = 0
            for dist = 1, PULL_RANGE do
                for side = -1, 1, 2 do
                    local d = e + side * dist
                    local list = unitsAt[d]
                    if list and not nodes[d].engaged then
                        table.sort(list)
                        local give = #list - 1   -- keep eyes on the donor
                        while give > 0 and pulls < PULL_MAX and ours < theirs * PULL_RATIO do
                            local uid = table.remove(list)
                            positions[uid], linePulled[uid] = e, e
                            ours = ours + ((UnitDefs[combatUnits[uid]] or {}).metalCost or 0)
                            pulls, give = pulls + 1, give - 1
                        end
                    end
                end
            end
        end
    end

    load = {}
    for _, n in pairs(positions) do load[n] = (load[n] or 0) + 1 end
    lineLoad = load
    return positions
end

-- ── Scout assignment ──────────────────────────────────────────────────────────

-- The structures we have built, for scout_net's perimeter (rescanned every NET.STRUCT_PERIOD frames).
-- An eco / production structure (mex, energy, factory, nano / build power, storage): what the BASE footprint is made of.  A
-- structure with a weapon and none of those properties (a turret) is not -- a forward turret must not drag the base outward.
local function IsEcoStructure(d)
    if not d then return false end
    if (d.extractsMetal or 0) > 0 or (d.energyMake or 0) >= 20 or (d.windGenerator or 0) > 0 or (d.tidalGenerator or 0) > 0 then return true end
    if d.isFactory or (d.buildSpeed or 0) > 0 or (d.metalStorage or 0) >= 500 or (d.energyStorage or 0) >= 1000 then return true end
    if (d.metalMake or 0) > 0 or (d.energyUpkeep or 0) < -20 then return true end
    return false
end

local function NetFootprint()
    local pts, eco = {}, {}
    for _, uid in ipairs(Spring.GetTeamUnits(myTeamID) or {}) do
        local defID = spGetUnitDefID(uid)
        local ok = NET.struct[defID]
        if ok == nil then
            local d = UnitDefs[defID]
            ok = d ~= nil and (d.isBuilding == true or (d.speed or 0) == 0) and not d.canFly
            NET.struct[defID] = ok
            NET.eco[defID] = ok and IsEcoStructure(d) or false
        end
        if ok then
            local x, _, z = spGetUnitPosition(uid)
            if x then
                pts[#pts + 1] = x; pts[#pts + 1] = z
                if NET.eco[defID] then eco[#eco + 1] = x; eco[#eco + 1] = z end
            end
        end
    end
    SN.SetStructures(pts)
    if MM and MM.SetBase then
        MM.SetBase(#eco > 0 and eco or pts)
        local f = Spring.GetGameFrame()
        if f - (NET.baseLogF or -1e9) >= 1800 and MM.Ready() then
            NET.baseLogF = f
            local bx, bz = MM.Base()
            local hx, hz = MM.Home()
            Spring.Echo(string.format("[MM] %d:%02d base footprint centre %d,%d radius %d (%d eco structures); spawn %d,%d is %d from the centre",
                math.floor(f / 1800), math.floor(f / 30) % 60, bx, bz, MM.BaseRadius(), math.floor(#eco / 2), hx, hz, math.sqrt((bx - hx) ^ 2 + (bz - hz) ^ 2)))
        end
    end
end

-- Where an attacking group wants a radar plane to look (click_army's scout calls), stepped back out of known anti-air.
local function AskForCalls(frame)
    if not (CA and SN and MM and MM.Ready()) then return end
    local ax, az = MM.Axis()
    local perGroup = {}
    for _, req in ipairs(CA.ScoutRequests()) do
        local gid = req[3]
        perGroup[gid] = (perGroup[gid] or 0) + 1
        local x, z = req[1], req[2]
        for _ = 1, 3 do
            if not EI or EI.ThreatAt(frame, x, z, "air") <= 0 then break end
            x, z = x - ax * 300, z - az * 300
        end
        x, z = MM.Clamp(x, z, MAP_MARGIN)
        SN.RequestScout(x, z, { key = "ca" .. gid .. "_" .. perGroup[gid], kind = "hawk", untilMode = "expire",
                                ttl = 150, by = "click_army" })
    end
end

local netHawks = {}   -- radar planes scout_net gave a job this pass (UpdateRadarPlanes parks the rest)

local function AliveList(set)
    local ids = {}
    for uid in pairs(set) do
        if spGetUnitDefID(uid) then ids[#ids + 1] = uid else set[uid] = nil end
    end
    table.sort(ids)
    return ids
end

-- Is the sighted enemy base gone with nothing else known (commander elsewhere)?  Then FIND restarts over the whole map.
function MECH.CheckLost(frame)
    if not (EI and SP and SP.FoeFound() and SP.ReopenFind) or frame < MECH.LOST_MIN_FRAME then return end
    local known = EI.Commander() ~= nil
    if not known then
        for _, rec in pairs(EI.Records()) do
            if not rec.c.mobile or frame - rec.frame <= 900 then known = true; break end
        end
    end
    if known then MECH.noneSince = nil; return end
    MECH.noneSince = MECH.noneSince or frame
    if frame - MECH.noneSince < MECH.LOST_FRAMES then return end
    local fx, fz = MM.Foe()
    if Spring.IsPosInLos and not Spring.IsPosInLos(fx, 0, fz, myAllyID) then return end   -- not yet seen empty: keep waiting
    MM.MarkFoeLost(true)
    SP.ReopenFind(frame)
    MECH.noneSince = nil
    for uid in pairs(MECH.lingerSet) do MECH.lingerSet[uid] = nil end
end

-- The first scouts to reach the enemy base keep a post on a ring just outside it (on the home side, spread by slot).
-- Returns the set of unitIDs held, so scout_net leaves them alone.
function MECH.Linger(frame, scouts)
    local set = MECH.lingerSet
    for uid in pairs(set) do
        if not spGetUnitDefID(uid) then set[uid] = nil end
    end
    if MECH.LINGER_SCOUTS <= 0 or not SP.FoeFound() or MM.FoeLost() then return set end
    local fx, fz = MM.Foe()
    local n = 0
    for _ in pairs(set) do n = n + 1 end
    while n < MECH.LINGER_SCOUTS do      -- fill from the scouts nearest the base
        local best, bestD
        for _, uid in ipairs(scouts) do
            if not set[uid] then
                local x, _, z = Spring.GetUnitPosition(uid)
                if x then
                    local d = (x - fx) ^ 2 + (z - fz) ^ 2
                    if not bestD or d < bestD then best, bestD = uid, d end
                end
            end
        end
        if not best then break end
        local slot = 1
        while true do
            local used = false
            for _, s in pairs(set) do if s == slot then used = true end end
            if not used then break end
            slot = slot + 1
        end
        set[best] = slot; n = n + 1
    end
    local hx, hz = MM.Home()
    local base = math.atan2(hz - fz, hx - fx)
    for uid, slot in pairs(set) do
        local a = base + ((slot % 2 == 0) and 1 or -1) * math.ceil((slot - 1) / 2 + 0.5) * 0.5
        local r = MECH.LINGER_R
        local px, pz = MM.Clamp(fx + math.cos(a) * r, fz + math.sin(a) * r, 200)
        if EI and EI.ThreatAt(frame, px, pz, "ground") > 0 then
            px, pz = MM.Clamp(fx + math.cos(a) * (r + 600), fz + math.sin(a) * (r + 600), 200)
        end
        ARMY.Claim(ARMY.PRIO.SCOUT, uid, { role = "SCOUT", cmd = CMD_MOVE, x = px, z = pz }, frame)
    end
    return set
end

-- FIND (scout_lanes) finds the enemy base with the first scouts.  From then on scout_net runs every scout, ground radar
-- unit and radar plane we have: requests, sacrifice runs, group watch, the perimeter and the sweep.
local function AssignScouts(frame)
    if not SP or not ARMY then return end
    MECH.CheckLost(frame)

    local scouts, mobile = {}, {}
    for unitID in pairs(scoutUnits) do
        if spGetUnitDefID(unitID) then
            scouts[#scouts + 1] = unitID
            mobile[#mobile + 1] = unitID
        end
    end
    -- Every mobile unit clears the sectors it stands in, so the army keeps the map
    -- fresh as it moves and scouts are spent only on what nobody else is looking at.
    for unitID in pairs(combatUnits) do
        if spGetUnitDefID(unitID) then mobile[#mobile + 1] = unitID end
    end
    local xs, zs = {}, {}                     -- (one position fetch for both: speed refactor 2026-11-25)
    for i = 1, #mobile do
        local x, _, z = spGetUnitPosition(mobile[i])
        xs[i], zs[i] = x or false, z or false
    end
    SP.Observe(frame, mobile, xs, zs)
    if SN then SN.Observe(frame, mobile, xs, zs) end

    local hunting = EG and EG.Hunting()
    local _, _, _, income = Spring.GetTeamResources(myTeamID, "metal")
    local finding = SP.Mode() == "find" and not hunting
    if finding then
        local plan = SP.Plan(frame, scouts, income or 0)
        if SP.Mode() == "find" then
            for unitID, spec in pairs(plan) do ARMY.Claim(ARMY.PRIO.SCOUT, unitID, spec, frame) end
        else
            finding = false       -- the foe was just located: scout_net takes over from this pass
        end
    end
    for uid in pairs(netHawks) do netHawks[uid] = nil end
    if not SN then return end

    if frame % NET.STRUCT_PERIOD == 0 or not SN.Centre() then NetFootprint() end
    AskForCalls(frame)
    local radars, hawks = AliveList(NET.radars), AliveList(radarPlanes)
    local info = { income = income or 0, hunting = hunting }
    if EI then
        local x, z, f = EI.Commander()
        if x then info.commander = { x = x, z = z, frame = f } end
    end
    local netScouts = scouts
    if finding then netScouts = {}
    else
        local held = MECH.Linger(frame, scouts)
        if next(held) then
            netScouts = {}
            for _, uid in ipairs(scouts) do if not held[uid] then netScouts[#netScouts + 1] = uid end end
        end
    end
    local claims = SN.Step(frame, { scouts = netScouts, radars = radars, hawks = hawks }, info)
    for unitID, spec in pairs(claims) do
        ARMY.Claim(ARMY.PRIO.SCOUT, unitID, spec, frame)
        if radarPlanes[unitID] then netHawks[unitID] = true end
    end
    if frame % NET.LOG_PERIOD == 0 and not finding then
        local st, w = SN.Stats(), SN.Want()
        Spring.Echo(string.format(
            "[SN] %d:%02d scouts=%d/%d radars=%d/%d hawks=%d groups=%d watch=%d posts=%d lost=%d hurt=%d sac sent=%d lost=%d served=%d creep=%d/%d radar=%d/%d lost=%d backed=%d",
            math.floor(frame / 1800), math.floor(frame / 30) % 60, #scouts, w.scouts, #radars, w.radars, #hawks,
            st.groups, st.watchers, st.posts, st.lost, st.hurt, st.sacSent, st.sacLost, st.served,
            w.nCreep or 0, st.creepPosts or 0, w.nCreepRadar or 0, st.creepRadarPosts or 0, st.creepLost or 0, st.creepRetreats or 0))
    end
end

-- How many scouts the lab controller should keep: FIND needs two; after that scout_net sizes it from its jobs.
local function ScoutWant(frame)
    if SN and (SP and SP.Mode() ~= "find" or (EG and EG.Hunting())) then
        local n = 0
        for _ in pairs(MECH.lingerSet) do n = n + 1 end
        return SN.Want().scouts + n      -- the ones at the enemy base are not home supply: replacements are built at home
    end
    -- still searching (not located by FIND_RETRY_AFTER, or the base was lost): more scouts for the map-wide search
    if frame >= MECH.FIND_RETRY_AFTER then return MECH.FIND_SCOUTS + MECH.FIND_RETRY_EXTRA end
    return MECH.FIND_SCOUTS
end

-- ── Line orders ───────────────────────────────────────────────────────────────

-- The line no longer gives orders (click_army plays the army); the pass still keeps its node loads and the thrust window
-- up to date for the debug drawing and the raid response.
local function IssueLineOrders(frame)
    if not lineInited or not baseX or not nodes or not ARMY then return end
    AssignUnitPositions()
end

-- Hold newly built units at a rally point until enough have gathered to be worth
-- sending.  A unit that walks to the front the moment it finishes arrives alone and
-- dies alone; this is the piecemeal-engagement problem the pm_* tracker fields
-- measure.  The timeout matters as much as the count: with a slow factory, waiting
-- for a full group forever is its own failure.
local function UpdateMuster(frame)
    if not ARMY or not baseX then return end

    local n, oldest = 0, nil
    for unitID, joined in pairs(musterPool) do
        if spGetUnitDefID(unitID) then
            n = n + 1
            if not oldest or joined < oldest then oldest = joined end
        else
            musterPool[unitID] = nil
        end
    end
    if n == 0 then return end

    if n >= MUSTER_SIZE or (oldest and (frame - oldest) >= MUSTER_MAX_WAIT) then
        for unitID in pairs(musterPool) do
            if ARMY.RoleOf(unitID) == "MUSTER" then ARMY.Release(unitID) end
            musterPool[unitID] = nil
        end
        return
    end

    -- Rally ahead of the base so the group does not sit in the factory's exit.
    local rx = baseX + advDir.x * MUSTER_RALLY_DIST
    local rz = baseZ + advDir.z * MUSTER_RALLY_DIST
    if MM then rx, rz = MM.Clamp(rx, rz, MAP_MARGIN) end
    for unitID in pairs(musterPool) do
        ARMY.Claim(ARMY.PRIO.MUSTER, unitID, {
            role = "MUSTER", cmd = CMD_MOVE, x = rx, z = rz,
        }, frame)
    end
end


-- ── Response to enemies behind the line ───────────────────────────────────────
-- Driven by what we SEE, not by damage: damage means we were already too late.  Any
-- remembered enemy mobile unit that is on our side of the line is an intruder.  Nearby
-- intruders form a group, and the nearest able units are sent at it until they are
-- worth up to raid_response's NEED_MULT x what we saw there.  No bands, no thresholds.  (The logic is bar_framework/raid_response.lua.)


-- Advance of the line itself at a given lateral offset (interpolated between nodes).
local function LineAdvAt(lat)
    local first, last = nodes[1], nodes[NODE_COUNT]
    if lat <= first.lateral then return first.adv end
    if lat >= last.lateral then return last.adv end
    for i = 1, NODE_COUNT - 1 do
        local a, b = nodes[i], nodes[i + 1]
        if lat <= b.lateral then
            local span = b.lateral - a.lateral
            local f = span > 0 and (lat - a.lateral) / span or 0
            return a.adv + (b.adv - a.adv) * f
        end
    end
    return last.adv
end

-- Ground guards hold posts on the enemy-facing side of the base; air guards orbit
-- the commander.  Directions come from the real home->foe axis, so the posts face
-- wherever the enemy actually spawned.
-- RAID_BOT: ground AA orders.  Screen units FIGHT on posts spread all round the base; escorts FIGHT just behind the biggest
-- attack group (click_army's centroid), else at the stage.  A screen post that died is refilled from the escorts.
local function UpdateGroundAA(frame)
    if not ARMY or not baseX then return end
    -- unit_runtime: a large air raid -- every ground AA unit and every free fighter goes at it (FIGHT at its projected position)
    local raid = AIRDEF.raid
    if raid and raid.rush and raid.tx then
        local n = 0
        for uid in pairs(GROUND_AA.units) do
            if spGetUnitDefID(uid) then
                ARMY.Claim(ARMY.PRIO.RESPOND, uid, { role = "AIR_DEF", cmd = CMD_FIGHT, x = raid.tx, z = raid.tz }, frame)
                AIRDEF.rushUnits[uid] = true
                n = n + 1
            end
        end
        for uid, defID in pairs(combatUnits) do
            local role = ARMY.RoleOf(uid)
            if UQ and UQ.is_air(defID) and UQ.is_dedicated_aa(defID) and spGetUnitDefID(uid)
               and role ~= "BOMBRUN" and role ~= "STRIKE" then
                ARMY.Claim(ARMY.PRIO.RAID, uid, { role = "AIR_DEF", cmd = CMD_FIGHT, x = raid.tx, z = raid.tz }, frame)
                AIRDEF.rushUnits[uid] = true
                n = n + 1
            end
        end
        raid.defenders = n
        return
    end
    if next(AIRDEF.rushUnits) then              -- the rush is over: give its units back
        for uid in pairs(AIRDEF.rushUnits) do
            if ARMY.RoleOf(uid) == "AIR_DEF" then ARMY.Release(uid) end
        end
        AIRDEF.rushUnits = {}
    end
    local screen, escort = {}, {}
    for uid, role in pairs(GROUND_AA.units) do
        if spGetUnitDefID(uid) then
            if role == "screen" then screen[#screen + 1] = uid else escort[#escort + 1] = uid end
        else
            GROUND_AA.units[uid] = nil
        end
    end
    local n = #screen + #escort
    if n == 0 then return end
    local want = math.min(GROUND_AA.SCREEN_MAX, math.max(GROUND_AA.SCREEN_MIN, math.ceil(n * GROUND_AA.SCREEN_FRAC)))
    if NET.ad then want = want + NET.ad.HomeAAWant() end         -- AREA_DEFENCE: the checklist's air row asks for more base AA
    table.sort(escort)
    while #screen < want and #escort > 0 do
        local uid = table.remove(escort, 1)
        GROUND_AA.units[uid] = "screen"
        screen[#screen + 1] = uid
    end
    table.sort(screen)
    local sbx, sbz = baseX, baseZ
    if MM and MM.Ready() then sbx, sbz = MM.Base() end          -- the ring is round the eco footprint, not the commander's spawn (user 2026-10-28)
    local AC = K.AA_CHASE
    for i, uid in ipairs(screen) do
        local a = (i - 1) / #screen * 2 * math.pi
        local x, z = sbx + math.cos(a) * GROUND_AA.SCREEN_R, sbz + math.sin(a) * GROUND_AA.SCREEN_R
        if MM then x, z = MM.Clamp(x, z, MAP_MARGIN) end
        -- AA_CHASE (2026-11-22, KPF 9): enemy air that hits the ground (bombers, gunships) seen within R of the post -> MOVE toward it, at most LEASH
        -- out of the post (MOVE: the screen fires on the way and does not stop for ground targets)
        local ax, az
        if AC and EI and EI.AirGroundNearest then ax, az = EI.AirGroundNearest(frame, x, z, AC.R or 1500, AC.AGE or 90) end
        if not (HOST and HOST:IsHeld(uid, frame)) then          -- (a Lasher range_kite is stepping back: not re-posted until the step is done)
            if ax then
                local dx, dz = ax - x, az - z
                local d = math.sqrt(dx * dx + dz * dz)
                local step = math.min(d, AC.LEASH or 900)
                local mx, mz = x, z
                if d > 1 then mx, mz = x + dx / d * step, z + dz / d * step end
                if MM then mx, mz = MM.Clamp(mx, mz, MAP_MARGIN) end
                ARMY.Claim(ARMY.PRIO.HOME_GUARD, uid, { role = "AA_SCREEN", cmd = CMD_MOVE, x = mx, z = mz }, frame)
            else
                ARMY.Claim(ARMY.PRIO.HOME_GUARD, uid, { role = "AA_SCREEN", cmd = CMD_FIGHT, x = x, z = z }, frame)
            end
        end
    end
    -- unit_runtime (user 2026-10-25: the Tigers "had no AA with them"): with attack groups out, the escorts are shared over ALL of
    -- them -- the main push and each raid group -- by value, each escort FIGHTing just behind its group's core
    if #escort > 0 and CA and CA.Groups then
        local gs = {}
        for _, g in ipairs(CA.Groups() or {}) do if (g.state == "attack" or g.state == "proxy") and g.cx then gs[#gs + 1] = g end end
        if #gs > 0 then
            table.sort(gs, function(a, b) return (a.value or 0) > (b.value or 0) end)
            local tot = 0
            for _, g in ipairs(gs) do tot = tot + (g.value or 0) end
            local k = 1
            for gi, g in ipairs(gs) do
                local n = (gi == #gs) and (#escort - k + 1) or math.floor(#escort * (g.value or 0) / math.max(tot, 1) + 0.5)
                local hx, hz = baseX - g.cx, baseZ - g.cz
                local d = math.sqrt(hx * hx + hz * hz)
                local bx, bz = g.cx, g.cz
                if d > 1 then bx, bz = g.cx + hx / d * math.min(d, GROUND_AA.BEHIND), g.cz + hz / d * math.min(d, GROUND_AA.BEHIND) end
                for j = 1, n do
                    local uid = escort[k]
                    if not uid then break end
                    local a, r = j * 2.4, 60 * math.sqrt(j)
                    local x, z = bx + math.cos(a) * r, bz + math.sin(a) * r
                    if MM then x, z = MM.Clamp(x, z, MAP_MARGIN) end
                    if not (HOST and HOST:IsHeld(uid, frame)) then
                        ARMY.Claim(ARMY.PRIO.LINE, uid, { role = "AA_ESCORT", cmd = CMD_FIGHT, x = x, z = z }, frame)
                    end
                    k = k + 1
                end
            end
            return
        end
    end
    if #escort > 0 then
        local cx, cz
        if CA then cx, cz = CA.Centroid() end
        if not cx and CA then cx, cz = CA.StagePoint() end
        if cx then
            local hx, hz = baseX, baseZ
            local dx, dz = hx - cx, hz - cz
            local d = math.sqrt(dx * dx + dz * dz)
            if d > 1 then cx, cz = cx + dx / d * math.min(d, GROUND_AA.BEHIND), cz + dz / d * math.min(d, GROUND_AA.BEHIND) end
            for i, uid in ipairs(escort) do
                local a, r = i * 2.4, 60 * math.sqrt(i)
                local x, z = cx + math.cos(a) * r, cz + math.sin(a) * r
                if MM then x, z = MM.Clamp(x, z, MAP_MARGIN) end
                if not (HOST and HOST:IsHeld(uid, frame)) then
                    ARMY.Claim(ARMY.PRIO.LINE, uid, { role = "AA_ESCORT", cmd = CMD_FIGHT, x = x, z = z }, frame)
                end
            end
        end
    end
end

-- SPINE_GARRISON (user 2026-10-27: 6 Pounders, 3 on each side of the spine, hold the early T1 phase).  The flanks: the block row's ends along the spine's
-- stacking direction (geo.px, geo.pz) plus FLANK_OFF, a little ahead of the row.  Before a block exists: either side of cell 1's anchor.
function NET.gar.Posts()
    local SG = K.SPINE_GARRISON
    local SPN = WG and WG.Spine
    if not (SG and SPN and SPN.Front) then return nil end
    local geo, blocks = SPN.Front()
    if not (geo and geo.px) then return nil end
    local cx, cz, lo, hi = nil, nil, 0, 0
    if blocks and #blocks > 0 then
        local sx, sz = 0, 0
        for _, b in ipairs(blocks) do sx, sz = sx + b.x, sz + b.z end
        cx, cz = sx / #blocks, sz / #blocks
        for _, b in ipairs(blocks) do
            local t = (b.x - cx) * geo.px + (b.z - cz) * geo.pz
            if t < lo then lo = t end
            if t > hi then hi = t end
        end
    elseif baseX then
        cx, cz = baseX + geo.dx * 600, baseZ + geo.dz * 600
    else
        return nil
    end
    local off = SG.FLANK_OFF or 330
    local ahead = SG.AHEAD or 120
    local function Post(t)
        local x, z = cx + geo.px * t + geo.dx * ahead, cz + geo.pz * t + geo.dz * ahead
        if MM then x, z = MM.Clamp(x, z, MAP_MARGIN) end
        return { x = x, z = z }
    end
    return { Post(lo - off), Post(hi + off) }
end
function NET.gar.Count()
    local n = 0
    for uid in pairs(NET.gar.units) do
        if spGetUnitDefID(uid) then n = n + 1 else NET.gar.units[uid] = nil end
    end
    return n
end

local function UpdateHomeGuard(frame)
    if not ARMY or not baseX then return end

    local ground, air = {}, {}
    for uid in pairs(homeGuards) do
        local defID = spGetUnitDefID(uid)
        if defID then
            if UQ.is_air(defID) then air[#air + 1] = uid else ground[#ground + 1] = uid end
        else
            homeGuards[uid] = nil
        end
    end

    -- the spine garrison: its own posts, a loose cluster per flank; the rest of the guards use the base posts below
    do
        local posts = next(NET.gar.units) and NET.gar.Posts() or nil
        if posts then
            local mine, rest = {}, {}
            for _, uid in ipairs(ground) do if NET.gar.units[uid] then mine[#mine + 1] = uid else rest[#rest + 1] = uid end end
            table.sort(mine)
            local HC0 = K.HOME_DEFENCE
            for i, uid in ipairs(mine) do
                local side = (i - 1) % 2 + 1
                local k = math.floor((i - 1) / 2)
                local oa = k * 2.4 + side
                local px, pz = posts[side].x + math.cos(oa) * (30 + 45 * k), posts[side].z + math.sin(oa) * (30 + 45 * k)
                local role, cmd = "HOME_GUARD", CMD_FIGHT
                local ux, _, uz = spGetUnitPosition(uid)
                local r = ARMY.RoleOf(uid)
                local lash = (HC0 and HC0.LEASH or 250)
                if ux and not responding[uid] then
                    local d2 = (ux - px) ^ 2 + (uz - pz) ^ 2
                    if (d2 > lash ^ 2 and (r == "HOME_RETURN" or r == "HOME_GUARD" or r == nil)) or (r == "HOME_RETURN" and d2 > (lash * 0.7) ^ 2) then
                        role, cmd = "HOME_RETURN", CMD_MOVE
                    end
                end
                ARMY.Claim(ARMY.PRIO.HOME_GUARD, uid, { role = role, cmd = cmd, x = px, z = pz, minHold = LINE_MIN_HOLD }, frame)
            end
            ground = rest
        end
    end

    local ax, az = 1, 0
    if MM and MM.Ready() then ax, az = MM.Axis() end
    local centre = math.atan2(az, ax)
    table.sort(ground)   -- stable post assignment
    local HC = K.HOME_DEFENCE
    local posts = math.max(1, math.min(3, #ground))
    if HC and #ground < (HC.GROUP_UNDER or 6) then posts = 1 end     -- a small garrison stands together
    local postR = HC and HC.POST_R or HOME_GUARD_RADIUS
    for i, uid in ipairs(ground) do
        local k = (i - 1) % posts
        local t = (posts == 1) and 0 or (k / (posts - 1)) * 2 - 1
        local a = centre + t * HOME_GUARD_ARC
        -- user 2026-10-28: the posts ring the eco footprint's centre, not the commander's spawn
        local pbx, pbz = baseX, baseZ
        if MM and MM.Ready() then pbx, pbz = MM.Base() end
        local x, z = pbx + math.cos(a) * postR, pbz + math.sin(a) * postR
        if MM then x, z = MM.Clamp(x, z, MAP_MARGIN) end
        if HC and posts == 1 then            -- a small garrison stands in a loose cluster around the post, not on one point
            local oa, orr = i * 2.4, 40 + 35 * math.floor((i - 1) / 5)
            x, z = x + math.cos(oa) * orr, z + math.sin(oa) * orr
        end
        -- a guard that has wandered past the leash walks back to its post (it fights again once it is home); the walk is its own role so
        -- the claim is re-issued, and raid_response does not pick a returning unit
        local role, cmd = "HOME_GUARD", CMD_FIGHT
        if HC and HC.LEASH then
            local ux, _, uz = spGetUnitPosition(uid)
            local r = ARMY.RoleOf(uid)
            local far = ux and (ux - x) ^ 2 + (uz - z) ^ 2 > HC.LEASH ^ 2
            local home = ux and (ux - x) ^ 2 + (uz - z) ^ 2 <= (HC.LEASH * 0.7) ^ 2
            if far and (r == "HOME_RETURN" or r == "HOME_GUARD" or r == nil) and not responding[uid] then role, cmd = "HOME_RETURN", CMD_MOVE
            elseif r == "HOME_RETURN" and not home then role, cmd = "HOME_RETURN", CMD_MOVE end
        end
        ARMY.Claim(ARMY.PRIO.HOME_GUARD, uid, {
            role = role, cmd = cmd, x = x, z = z, minHold = LINE_MIN_HOLD,
        }, frame)
    end

    if HC and #ground > 0 and frame % 300 == 0 then
        local far, ret, n = 0, 0, 0
        for _, uid in ipairs(ground) do
            local ux, _, uz = spGetUnitPosition(uid)
            if ux then
                n = n + 1
                far = math.max(far, math.sqrt((ux - baseX) ^ 2 + (uz - baseZ) ^ 2))
                if ARMY.RoleOf(uid) == "HOME_RETURN" then ret = ret + 1 end
            end
        end
        local nm, nc = 0, 0
        for _ in pairs(musterPool) do nm = nm + 1 end
        for _ in pairs(combatUnits) do nc = nc + 1 end
        Spring.Echo(string.format("[HG] %d:%02d %d ground home guards, farthest %.0f from base (post %.0f, R %s), %d walking back; muster %d, combat %d",
            math.floor(frame / 1800), math.floor(frame / 30) % 60, n, far, postR, tostring(HC.R), ret, nm, nc))
    end

    local cx, cz = baseX, baseZ
    if commanderID then
        local x, _, z = spGetUnitPosition(commanderID)
        if x then cx, cz = x, z end
    end
    for _, uid in ipairs(air) do
        ARMY.Claim(ARMY.PRIO.HOME_GUARD, uid, {
            role = "HOME_GUARD", cmd = CMD_FIGHT, x = cx, z = cz,
        }, frame)
    end
end

-- Pull badly damaged units home, and hand them back to the line once repaired.
-- Without the release a retreated unit would keep its priority-1 duty forever and
-- never rejoin, because nothing lower may claim it.
local function UpdateRetreats(frame)
    if not ARMY or not baseX then return end
    NET.pulled = NET.pulled or {}            -- HEAL_PULL: [unitID] = frame it was pulled back (a unit nobody heals goes back after HEAL_WAIT)
    local pulledSince = NET.pulled
    local hurt, retreating = {}, {}
    local healWait = (K.HEAL_PULL and K.HEAL_PULL.HEAL_WAIT) or 2700
    local healTo = (K.HEAL_PULL and RB and K.HEAL_PULL.HEAL_TO) or (RETREAT_HP + RETREAT_CLEAR)   -- a pulled unit waits for the rez bot to heal it
    for unitID in pairs(combatUnits) do
        -- Raiders are committed and do not retreat (game_mechanics 7.2).
        if spGetUnitDefID(unitID) and not (RG and RG.IsRaider(unitID))
           and not (LF and LF.IsRaider(unitID))
           and not (CA and (CA.IsRaiding(unitID) or CA.IsSquadRetreating(unitID)))
           and not (BR and BR.CFG and BR.CFG.NO_RETURN and BR.InWave and BR.InWave(unitID)) then   -- (bomb_run NO_RETURN: a wave's bombers never pull out)
            local hp, maxHP = spGetUnitHealth(unitID)
            if hp and maxHP and maxHP > 0 then
                local frac = hp / maxHP
                local on = ARMY.RoleOf(unitID) == "RETREAT"
                local waited = on and frac >= RETREAT_HP and frame - (pulledSince[unitID] or frame) > healWait
                local deep = false
                if K.RETREAT_DEEP and frac < RETREAT_HP and not on then   -- RETREAT_DEEP (2026-11-19): deep on the enemy side a hurt unit fights on
                    local ux, _, uz = spGetUnitPosition(unitID)
                    deep = ux ~= nil and MM.BaseDist(ux, uz) > (K.RETREAT_DEEP.FRAC or 0.6) * MM.Dist()
                end
                if deep then
                    -- (stays where it is: no RETREAT claim)
                elseif waited then
                    ARMY.Release(unitID)                -- pulled back but nobody healed it: back to the fight
                elseif frac < RETREAT_HP or (on and frac < healTo) then
                    local d = UnitDefs[combatUnits[unitID]]
                    hurt[#hurt + 1] = { uid = unitID, frac = frac, v = (1 - frac) * ((d and d.metalCost) or 0), on = on }
                elseif on and frac >= healTo then
                    ARMY.Release(unitID)
                end
            end
        end
    end
    -- HEAL_PULL (user 2026-10-31): only a few at once -- the ones already walking back first, then the most valuable
    local cap = #hurt
    if K.HEAL_PULL and RB then
        local hp = K.HEAL_PULL
        cap = math.min(hp.MAX or 6, (hp.BASE or 2) + math.floor((hp.PER_REZ or 0) * (RC and RC.Count() or 0)))
        table.sort(hurt, function(a, b) if a.on ~= b.on then return a.on end return a.v > b.v end)
    end
    for i, h in ipairs(hurt) do
        local unitID = h.uid
        if i <= cap then
            -- Healing costs only time (1.4): go to the nearest rez bot or nano
            -- turret rather than all the way to the base centre.
            local rx, rz = baseX, baseZ
            local ux, _, uz = spGetUnitPosition(unitID)
            if RC and ux then
                local hx, hz = RC.HealPoint(ux, uz, nil, UQ.is_air(combatUnits[unitID]))   -- aircraft: a nano, not a rez bot
                if hx then rx, rz = hx, hz end
            end
            if K.RETREAT_AWAY and ux then rx, rz = NET.AwayPoint(ux, uz, rx, rz) end   -- RETREAT_AWAY: away from the nearest armed enemy
            ARMY.Claim(ARMY.PRIO.RETREAT, unitID, {
                role = "RETREAT", cmd = CMD_MOVE, x = rx, z = rz,
            }, frame)
            retreating[unitID] = true
            pulledSince[unitID] = pulledSince[unitID] or frame
        elseif h.on then
            ARMY.Release(unitID)                    -- over the cap: back to the fight
        end
    end
    for uid in pairs(pulledSince) do if not retreating[uid] then pulledSince[uid] = nil end end
    if RB then RB.SetPatients(retreating) end
end

-- ── MECH_BOT planners ─────────────────────────────────────────────────────────

-- game_mechanics 2.3's one-number cost, the same scale enemy_intel values things on.
local function Value(defID)
    local d = defID and UnitDefs[defID]
    return d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
end

-- Where the army actually is: value-weighted centre of the units holding the line.
local function LineCentroid()
    if not ARMY then return nil end
    if CA then
        local cx, cz = CA.Centroid()
        if cx then return cx, cz end
        local sx, sz = CA.StagePoint()
        if sx then return sx, sz end
    end
    local sx, sz, v = 0, 0, 0
    for _, uid in ipairs(ARMY.Roster("LINE")) do
        local defID = combatUnits[uid]
        local x, _, z = spGetUnitPosition(uid)
        if defID and x then
            local c = Value(defID)
            sx, sz, v = sx + x * c, sz + z * c, v + c
        end
    end
    if v <= 0 then return nil end
    return sx / v, sz / v
end

-- Radar planes with no job from scout_net (group radar, perimeter radar, a click_army call) wait behind the army, spread
-- across it, stepping back while their spot is covered by remembered anti-air.
local function UpdateRadarPlanes(frame, fx, fz)
    if not (ARMY and MM and MM.Ready()) then return end
    local ids = {}
    for uid in pairs(radarPlanes) do
        if not spGetUnitDefID(uid) then radarPlanes[uid] = nil
        elseif not netHawks[uid] then ids[#ids + 1] = uid end
    end
    if #ids == 0 then return end
    table.sort(ids)
    local ax, az = MM.Axis()
    local px, pz = MM.Perp()
    local hx, hz = MM.Home()
    local cx, cz = (fx or hx) - ax * MECH.RADAR_BACK, (fz or hz) - az * MECH.RADAR_BACK
    local spread = MECH.RADAR_SPREAD
    -- RAID_BOT (user 2026-10-13): Hawks with no job wait with the main fighter force (click_army's fighter post: behind the
    -- front, out of enemy AA), ready to be pulled for a scout call
    if CA and CA.FighterPost then
        local px2, pz2 = CA.FighterPost(frame)
        if px2 then cx, cz, spread = px2, pz2, 250 end
    end
    for i, uid in ipairs(ids) do
        local k = (i - 1) - (#ids - 1) / 2
        local x, z = cx + px * k * spread, cz + pz * k * spread
        for _ = 1, 6 do
            if not EI or EI.ThreatAt(frame, x, z, "air") <= 0 then break end
            x, z = x - ax * 400, z - az * 400
        end
        x, z = MM.Clamp(x, z, MAP_MARGIN)
        ARMY.Claim(ARMY.PRIO.SCOUT, uid, { role = "RADAR", cmd = CMD_MOVE, x = x, z = z }, frame)
    end
end

local function UpdateMechRoles(frame)
    local fx, fz = LineCentroid()
    if RG then
        local recruited = RG.Update(frame, combatUnits)
        for uid in pairs(recruited or {}) do musterPool[uid] = nil end
    end
    if RB then RB.Update(frame, fx, fz) elseif RC then RC.Update(frame, fx, fz) end
    UpdateRadarPlanes(frame, fx, fz)
end

local function UpdateEndgame(frame)
    if not (EG and MM and MM.Ready()) then return end
    if frame % 150 == 0 then
        local armyValue = 0
        for uid, defID in pairs(combatUnits) do
            if spGetUnitDefID(uid) then armyValue = armyValue + Value(defID) end
        end
        local fx, fz = LineCentroid()
        local frontFrac = fx and (MM.Forward(fx, fz) / math.max(1, MM.Dist())) or 0
        local foeX, foeZ = MM.Foe()
        EG.Update(frame, armyValue, frontFrac,
                  SN and SN.LastSeenNear(foeX, foeZ, MECH.ENEMY_BASE_R))
    end
    local ids = {}
    for uid in pairs(bombers) do
        if spGetUnitDefID(uid) then ids[#ids + 1] = uid else bombers[uid] = nil end
    end
    table.sort(ids)
    if #ids > 0 then EG.Strike(frame, ids) end
end

-- LINE_CLICK_v16: our own missiles go at the densest cluster of enemy build power / economy.
local function UpdateNukes(frame)
    if not (DC and EI) or frame % 150 ~= 0 then return end
    DC.Fire(frame, EI.RaidTargets(frame), EI, baseX, baseZ)
end

-- LINE_CLICK_v16: bombers heading for the base.  An enemy bomber contact counts when it is inside
-- AIR_ALARM_NEAR of the base, or inside AIR_ALARM_FAR and closer than the last time we saw that same unit.
-- Published as mb.airAlarm = {frame, n, x, z, dist}: the labs rush fighters, the macro builds flak.
local AIR_ALARM_NEAR, AIR_ALARM_FAR, AIR_ALARM_AGE = 2800, 6500, 450
local bomberDist = {}   -- [enemy unitID] = last distance to the base
local airAlarm = nil
local function UpdateAirAlarm(frame)
    if not (TM and UQ and baseX) then return end
    local n, nx, nz, nd = 0, nil, nil, math.huge
    for id, c in pairs(TM.Contacts()) do
        if c.defID and frame - c.frame <= AIR_ALARM_AGE and UQ.is_bomber(c.defID) then
            -- user 2026-10-28: the distance to the nearest eco structure (a base that grew away from the spawn raises the alarm on time)
            local d = (MM and MM.BaseDist and MM.Ready()) and MM.BaseDist(c.x, c.z) or math.sqrt((c.x - baseX) ^ 2 + (c.z - baseZ) ^ 2)
            local prev = bomberDist[id]
            bomberDist[id] = d
            if d <= AIR_ALARM_NEAR or (d <= AIR_ALARM_FAR and prev and d < prev - 50) then
                n = n + 1
                if d < nd then nd, nx, nz = d, c.x, c.z end
            end
        end
    end
    for id in pairs(bomberDist) do
        local c = TM.Contacts()[id]
        if not c or frame - c.frame > AIR_ALARM_AGE * 3 then bomberDist[id] = nil end
    end
    if n > 0 then
        if not airAlarm or frame - airAlarm.frame > 900 then
            Spring.Echo(string.format("[UnitCtrl] %d:%02d AIR ALARM: %d bomber(s) heading for the base, nearest %d away",
                math.floor(frame / 1800), math.floor(frame / 30) % 60, n, nd))
        end
        airAlarm = { frame = frame, n = n, x = nx, z = nz, dist = nd }
    end
end

-- unit_runtime (K.STUN_KILL, AIR_TIMING; user 2026-10-25: "when an enemy unit gets stunned nothing goes to kill it"): a visible enemy
-- that is stunned (Spring.GetUnitIsStunned) gets up to PER_TARGET of the nearest free armed ground units within RANGE on ATTACK (RESPOND
-- priority) until it dies or wakes.  Units busy intercepting, raiding, retreating or answering an air raid are left alone.  "[STUN]" rows.
local STUN = { PER_TARGET = 4, RANGE = 1500, MAX_TARGETS = 6, GRACE = 150, seen = {}, LOG_EVERY = 300, on = {}, lastLog = -1e9, kills = 0 }   -- on[target] = { uid ... }
local STUN_BUSY = { RETREAT = true, RAID = true, MD_RESPOND = true, RESPOND = true, AIR_DEF = true, BOMBRUN = true, STRIKE = true,
                    AIRWING = true, STUN_KILL = true }
local function UpdateStunKill(frame)
    if not (K.STUN_KILL and ARMY and TM and Spring.GetUnitIsStunned) then return end
    local cfg = type(K.STUN_KILL) == "table" and K.STUN_KILL or {}
    local per, range, maxT = cfg.PER_TARGET or STUN.PER_TARGET, cfg.RANGE or STUN.RANGE, cfg.MAX_TARGETS or STUN.MAX_TARGETS
    -- targets: fresh enemy contacts that are stunned now.  A target STAYS a target for GRACE frames after it was last seen stunned
    -- (the stun wearing off, or the contact dropping out of sight for a moment, used to release the whole crew and re-pick the
    -- same target a tick later: the units flip-flopped instead of finishing the kill).  It ends when the target dies or the grace runs out.
    local grace = cfg.GRACE or STUN.GRACE
    local seen = STUN.seen
    for id, c in pairs(TM.Contacts()) do
        if c.defID and frame - (c.frame or -1e9) <= 30 and not c.air then
            local _, stunned = Spring.GetUnitIsStunned(id)
            if stunned then seen[id] = { frame = frame, x = c.x, z = c.z } end
        end
    end
    local targets, live = {}, {}
    for id, e in pairs(seen) do
        if frame - e.frame <= grace and (spGetUnitDefID(id) or frame - e.frame <= 30) then
            local t = { id = id, x = e.x, z = e.z, crew = STUN.on[id] and #STUN.on[id] or 0 }
            targets[#targets + 1] = t
            live[id] = t
        else
            seen[id] = nil
        end
    end
    -- crewed targets first (never evicted by the MAX_TARGETS cap), then the rest in a fixed order
    table.sort(targets, function(a, b)
        if (a.crew > 0) ~= (b.crew > 0) then return a.crew > 0 end
        return a.id < b.id
    end)
    for tid, list in pairs(STUN.on) do                            -- dead or awake: hand the units back
        if not live[tid] then
            if not spGetUnitDefID(tid) then STUN.kills = STUN.kills + 1 end
            for _, uid in ipairs(list) do if ARMY.RoleOf(uid) == "STUN_KILL" then ARMY.Release(uid) end end
            STUN.on[tid] = nil
        end
    end
    if #targets == 0 then return end
    -- free armed ground units (click_army members, maneuver blobs, home guards)
    local pool = {}
    local function consider(uid, defID)
        local d = UnitDefs[defID]
        if d and not d.canFly and d.weapons and #d.weapons > 0 and spGetUnitDefID(uid) and not STUN_BUSY[ARMY.RoleOf(uid) or ""]
           and not (CA and CA.IsSweeping and CA.IsSweeping(uid)) then      -- (click_army ECO_SWEEP: a sweeping raider keeps running through the eco)
            local x, _, z = spGetUnitPosition(uid)
            if x then pool[#pool + 1] = { uid = uid, x = x, z = z } end
        end
    end
    for uid, defID in pairs(combatUnits) do consider(uid, defID) end
    if MD then for uid, u in pairs(MD.units) do consider(uid, u.defID) end end
    local used, nT = {}, 0
    for _, t in ipairs(targets) do
        if nT >= maxT then break end
        local list = STUN.on[t.id] or {}
        local keep = {}
        for _, uid in ipairs(list) do if ARMY.RoleOf(uid) == "STUN_KILL" then keep[#keep + 1] = uid; used[uid] = true end end
        table.sort(pool, function(a, b) return (a.x - t.x) ^ 2 + (a.z - t.z) ^ 2 < (b.x - t.x) ^ 2 + (b.z - t.z) ^ 2 end)
        for _, u in ipairs(pool) do
            if #keep >= per then break end
            if not used[u.uid] and (u.x - t.x) ^ 2 + (u.z - t.z) ^ 2 <= range * range then
                if ARMY.Claim(ARMY.PRIO.RESPOND, u.uid, { role = "STUN_KILL", cmd = CMD.ATTACK or 20, targetID = t.id, x = t.x, z = t.z }, frame) then
                    keep[#keep + 1] = u.uid; used[u.uid] = true
                end
            end
        end
        if #keep > 0 then STUN.on[t.id] = keep; nT = nT + 1 end
    end
    if nT > 0 and frame - STUN.lastLog >= STUN.LOG_EVERY then
        STUN.lastLog = frame
        Spring.Echo(string.format("[STUN] %d:%02d %d stunned enemies under attack (%d stunned in sight), %d killed so far",
            math.floor(frame / 1800), math.floor(frame / 30) % 60, nT, #targets, STUN.kills))
    end
end

-- unit_runtime: enemy bombers anywhere in our part of the map (AIRDEF above).  Every 30 frames.
local function UpdateAirRaid(frame)
    if not (TM and UQ and MM and MM.Ready and MM.Ready()) then return end
    local dist = math.max(1, MM.Dist())
    local n, value, sx, sz = 0, 0, 0, 0
    for _, c in pairs(TM.Contacts()) do
        -- AIR_RUSH_FIGHTERS (2026-11-26, CORE_T1G_AIR, user: "have rush aa trigger for fighters flying over ... make it cost more to try and
        -- trade figs"): enemy fighters in our half count as a raid too (the labs' AA rush, every ground AA unit to them)
        local isRaider = c.defID and (UQ.is_bomber(c.defID) or (K.AIR_RUSH_FIGHTERS and UQ.is_air(c.defID) and UQ.is_dedicated_aa(c.defID)))
        if c.defID and frame - c.frame <= AIRDEF.AGE and isRaider and MM.Forward(c.x, c.z) <= AIRDEF.OUR_FRAC * dist then
            local d = UnitDefs[c.defID]
            local v = d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
            n, value, sx, sz = n + 1, value + v, sx + c.x * v, sz + c.z * v
        end
    end
    local r = AIRDEF.raid or { seenMax = 0 }
    AIRDEF.raid = r
    local clock = string.format("%d:%02d", math.floor(frame / 1800), math.floor(frame / 30) % 60)
    if n > 0 then
        local cx, cz = sx / math.max(value, 1), sz / math.max(value, 1)
        -- where it will be in LEAD_S seconds (from the last sighting), so the slow AA heads for where the bombers are going
        local tx, tz = cx, cz
        if AIRDEF.lastF and frame - AIRDEF.lastF <= 90 and AIRDEF.lastX then
            local dt = math.max(1, frame - AIRDEF.lastF)
            tx = cx + (cx - AIRDEF.lastX) / dt * AIRDEF.LEAD_S * 30
            tz = cz + (cz - AIRDEF.lastZ) / dt * AIRDEF.LEAD_S * 30
        end
        tx, tz = MM.Clamp(tx, tz, MAP_MARGIN)
        AIRDEF.lastX, AIRDEF.lastZ, AIRDEF.lastF = cx, cz, frame
        if n > r.seenMax and (r.seenMax == 0 or frame - (r.logF or -1e9) >= AIRDEF.LOG_EVERY) then
            r.logF = frame
            Spring.Echo(string.format("[AIRDEF] %s %d enemy bomber(s) in our half at (%d,%d), value %d: AA floor up", clock, n, cx, cz, value))
        end
        r.seenMax = math.max(r.seenMax, n)
        r.frame, r.n, r.value, r.x, r.z, r.tx, r.tz = frame, n, value, cx, cz, tx, tz
        if n >= AIRDEF.RUSH_MIN or value >= AIRDEF.RUSH_VALUE then
            if not r.rush then
                r.rush, r.since = true, frame
                Spring.Echo(string.format("[AIRDEF] %s AIR RAID: %d bombers (value %d) at (%d,%d) -> RUSH AA: labs cleared for AA, army share up, all AA to (%d,%d)",
                    clock, n, value, cx, cz, tx, tz))
            end
            r.rushF = frame
        end
    end
    if n < AIRDEF.END_MIN then r.n, r.value = n, value end        -- the live raid (the labs size the rush by r.value)
    if n >= AIRDEF.END_MIN then r.bigF = frame end
    if r.rush and frame - (r.bigF or r.rushF or 0) > AIRDEF.END_HOLD then
        r.rush = false
        Spring.Echo(string.format("[AIRDEF] %s air raid over (fewer than %d bombers seen for %d s; %d AA units and fighters were sent)", clock,
            AIRDEF.END_MIN, AIRDEF.END_HOLD / 30, r.defenders or 0))
    end
end

-- Redraw the line: a polyline over the nodes the army occupies, a point per engaged
-- node, and a label at the thrust node.  Everything drawn last time is erased first.
local function DrawLine()
    if not (Spring.MarkerAddLine and Spring.MarkerAddPoint and Spring.MarkerErasePosition) then return end
    for _, m in ipairs(drawnMarks) do Spring.MarkerErasePosition(m[1], m[2], m[3]) end
    drawnMarks = {}
    if not (lineInited and nodes and baseX) then return end

    local function Pos(node)
        local x, z = NodeWorldPos(node)
        return x, (spGetGroundHeight(x, z) or 0) + 10, z
    end
    local px, py, pz
    for i = 1, NODE_COUNT do
        local x, y, z = Pos(nodes[i])
        if px then Spring.MarkerAddLine(px, py, pz, x, y, z) end
        drawnMarks[#drawnMarks + 1] = { x, y, z }
        px, py, pz = x, y, z
        local n = lineLoad[i] or 0
        if n > 0 or nodes[i].engaged then
            Spring.MarkerAddPoint(x, y, z, string.format("%d:%d%s", i, n,
                nodes[i].engaged and " ENGAGED" or (nodes[i].blocked and " HOLD" or "")))
        end
    end
    local tx, ty, tz = Pos(nodes[math.min(NODE_COUNT, math.max(1, thrustNodeIdx))])
    Spring.MarkerAddPoint(tx, ty, tz, "THRUST node " .. thrustNodeIdx)
    drawnMarks[#drawnMarks + 1] = { tx, ty, tz }
end

-- Published for the other widgets.  Read-only for them; only this widget writes it.
-- The lab controller decides what to build from it, the macro whether to pull the
-- vehicle plant forward and where the commander is safe.
local function PublishState(frame)
    if not WG then return end
    local mb = WG.MetalBot or {}
    WG.MetalBot = mb
    local urgency, worst, ch = TM.ProductionUrgency()
    mb.urgency, mb.urgencyDeficit, mb.urgencyChannel = urgency, worst, ch
    mb.foeDist = MM and MM.Ready() and MM.Dist() or nil
    mb.frame = frame
    if MM and MM.Ready() then
        mb.homeX, mb.homeZ = MM.Home()
        mb.foeX, mb.foeZ = MM.Foe()
        mb.axisX, mb.axisZ = MM.Axis()
    end
    local threats = {}
    for _, g in ipairs(RESP and RESP.clusters or {}) do
        threats[#threats + 1] = { x = g.x, z = g.z, channel = g.channel }
    end
    mb.threats = threats
    if EI then mb.intel = EI.Summary(frame) end
    -- where the enemy's build power stands (its labs count 3x a static builder), for proxy_base.lua's spot: { x, z, n, frame }
    if EI and frame % 150 == 0 then
        local sx, sz, w, n = 0, 0, 0, 0
        for _, rec in pairs(EI.Records()) do
            local c = rec.c
            if c and not c.mobile and (c.factory or (c.bp or 0) > 0) and rec.x then
                local k = c.factory and 3 or 1
                sx, sz, w, n = sx + rec.x * k, sz + rec.z * k, w + k, n + 1
            end
        end
        if w > 0 then mb.enemyBP = { x = sx / w, z = sz / w, n = n, frame = frame } end
    end
    mb.scoutWant = ScoutWant(frame)
    mb.bombScoutRoom = (BR and brUsed and BR.ScoutRoom) and BR.ScoutRoom() or 0     -- air scouts the bombing runs still want (lab_rules)
    mb.ringRadarWant = (SN and SP and SP.Mode() ~= "find") and SN.Want().radars or 0
    mb.callScouts = CA and CA.ScoutDemand() or 0    -- LINE_CLICK: Hawks the labs should keep for the groups
    local n, armyV = 0, 0
    for uid, defID in pairs(combatUnits) do
        if spGetUnitDefID(uid) then n = n + 1; armyV = armyV + Value(defID) end
    end
    for uid in pairs(SINK_EXTRAS) do                  -- SINK: the Dragons are army spend too
        local defID = spGetUnitDefID(uid)
        if defID then n = n + 1; armyV = armyV + Value(defID) end
    end
    if MD then                                        -- maneuver plan: the blobs (and the shadows) are army spend too
        for uid, u in pairs(MD.units) do
            if spGetUnitDefID(uid) then n = n + 1; armyV = armyV + Value(u.defID) end
        end
        for uid, defID in pairs(shadowUnits) do
            if spGetUnitDefID(uid) then n = n + 1; armyV = armyV + Value(defID) end
        end
    end
    mb.armyCount = n
    mb.rez = RB and RB.Demand() or nil                -- rez_broker: how many rez bots the reclaim / repair wants (lab_rules' rez floor)
    for uid, _ in pairs(GROUND_AA.units) do           -- RAID_BOT: ground AA is army spend too
        local defID = spGetUnitDefID(uid)
        if defID then n = n + 1; armyV = armyV + Value(defID) end
    end
    if NET.ag then                                    -- SUPPORT: the support elements' own units (not the adopted rez bots) are army spend too
        for uid, o in pairs(NET.ag.Units()) do
            if not o.adopt and spGetUnitDefID(uid) then n = n + 1; armyV = armyV + Value(o.defID) end
        end
    end
    local adUnits = NET.ad and NET.ad.Units() or nil  -- (built once: both loops below read it; the same table, the same order)
    if NET.ad then                                    -- AREA_DEFENCE: the wall's and the air squad's units are army spend too
        for uid, defID in pairs(adUnits) do
            if spGetUnitDefID(uid) then n = n + 1; armyV = armyV + Value(defID) end
        end
    end
    if NET.anc then mb.anchors = NET.anc.Counts() end
    if NET.dl and NET.dl.Trade then local k, l = NET.dl.Trade("PUSH", 180, Spring.GetGameFrame()); mb.pushTrade = { killed = k, lost = l } end   -- (needs/portfolio.lua: heavy's results)                -- ANCHORS: { [guard key] = anchors } (the guard need's `have`)
    if K.SPINE_GARRISON then mb.garrisonHave, mb.garrisonWant, mb.garrisonMade = NET.gar.Count(), K.SPINE_GARRISON.N or 6, NET.gar.made or 0 end   -- the labs' 'garrison' want reads these
    if K.SPINE_GARRISON and (Spring.GetGameFrame() % 900 == 0) then
        local p = NET.gar.Posts()
        Spring.Echo(string.format("[GAR] %d:%02d garrison %d / %d Pounders, flank posts %s", math.floor(Spring.GetGameFrame() / 1800), math.floor(Spring.GetGameFrame() / 30) % 60,
            mb.garrisonHave, mb.garrisonWant, p and string.format("(%d,%d) (%d,%d)", p[1].x, p[1].z, p[2].x, p[2].z) or "none yet"))
    end
    mb.armyValue = armyV    -- metal value of our combat units (the army_share hook compares it with the scouted enemy's)
    -- RAID_BOT, for game_state: armed ground / air value (metal cost, as the enemy's is counted), the raids' trade, and
    -- the air trade of the last AIR_TRADE_WINDOW frames
    local gv, av = 0, 0
    for uid, defID in pairs(combatUnits) do
        if spGetUnitDefID(uid) then
            if UQ and UQ.is_air(defID) then av = av + (UQ.metal_cost(defID) or 0)
            else gv = gv + ((UQ and UQ.metal_cost(defID)) or 0) end
        end
    end
    -- unit_runtime: the maneuver blobs' units (and shadows) are ground army too -- they are not in combatUnits, so in the plan army
    -- "defend" armyGround was 0 and the push / raid decision compared nothing with the enemy (the army never moved out)
    if MD then
        for uid, u in pairs(MD.units) do
            if spGetUnitDefID(uid) and not combatUnits[uid] then gv = gv + ((UQ and UQ.metal_cost(u.defID)) or 0) end
        end
    end
    for uid, defID in pairs(shadowUnits) do
        if spGetUnitDefID(uid) and not combatUnits[uid] then gv = gv + ((UQ and UQ.metal_cost(defID)) or 0) end
    end
    if NET.ad then
        for uid, defID in pairs(adUnits) do
            if spGetUnitDefID(uid) and not combatUnits[uid] then
                if UQ and UQ.is_air(defID) then av = av + (UQ.metal_cost(defID) or 0) else gv = gv + ((UQ and UQ.metal_cost(defID)) or 0) end
            end
        end
    end
    mb.armyGround, mb.armyAir = gv, av
    mb.trade = CA and CA.TradeSummary and CA.TradeSummary(frame) or nil
    local function Recent(log)
        local v, keep = 0, {}
        for _, e in ipairs(log) do
            if frame - e.f <= AIR_TRADE_WINDOW then v = v + e.v; keep[#keep + 1] = e end
        end
        return v, keep
    end
    mb.airKills, airKillLog = Recent(airKillLog)
    mb.airLost, airLossLog = Recent(airLossLog)
    mb.hunt = (EG and EG.Hunting()) or false
    mb.airAlarm = airAlarm
    mb.airRaid = AIRDEF.raid     -- unit_runtime: enemy bombers in our half; rush = a large raid (AIRDEF)
    mb.raidAir = CA and CA.AirPressure and CA.CFG and CA.CFG.AIR_PRESSURE and CA.AirPressure() or nil   -- enemy air-to-ground units near a raid group (click_army AIR_PRESSURE): { active, near, lastF }
    -- raid state for the labs (mb.raid, mb.airLosses): raid_response.lua
    if RESP then RESP.Publish(frame, mb) end
    if NET.ad then NET.ad.Publish(frame, mb) end      -- AREA_DEFENCE: mb.cover (the launch gate, home_quiet_s) and mb.defence
end

-- Once a minute: what we know and what the new roles are doing, for the logs.
local function EchoMech(frame)
    if not EI then return end
    local sm = EI.Summary(frame)
    local anti = 0
    for uid in pairs(antiRaid) do if spGetUnitDefID(uid) then anti = anti + 1 end end
    local radar = 0
    for uid in pairs(radarPlanes) do if spGetUnitDefID(uid) then radar = radar + 1 end end
    Spring.Echo(string.format(
        "[UC/intel] %d:%02d known=%d air=%.0f gnd=%.0f labs=%d(air %d, t2 %d) last_armed=%ds "
        .. "cmdr=%s | scouts want=%d raid=%s/%d anti_raid=%d rez=%d radar=%d hunt=%s",
        math.floor(frame / 1800), math.floor(frame / 30) % 60, sm.known, sm.airValue,
        sm.groundValue, sm.labs, sm.airLabs, sm.t2Labs,
        math.max(-1, math.floor((frame - sm.lastArmed) / 30)),
        sm.commanderFrame and string.format("%d,%d@%ds", sm.commanderX, sm.commanderZ,
            math.floor((frame - sm.commanderFrame) / 30)) or "-",
        ScoutWant(frame), RG and RG.Stage() or "-", RG and RG.Count() or 0, anti,
        RC and RC.Count() or 0, radar, tostring(EG and EG.Hunting() or false)))
end

-- ── Widget callbacks ──────────────────────────────────────────────────────────

function widget:Initialize()
    myTeamID = spGetMyTeamID()
    myAllyID = Spring.GetMyAllyTeamID and Spring.GetMyAllyTeamID()

    local okM, rM = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/map_model.lua")
    local okU, rU = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_query.lua")
    local okT, rT = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/threat_map.lua")
    local okA, rA = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/army_broker.lua")
    if not okA then Spring.Echo("[UnitCtrl] ERROR loading army_broker: " .. tostring(rA)); return end
    ARMY = rA
    do   -- DEATH LEDGER (2026-11-19, logging only): value lost / killed per army_broker role ([DTH] / [DTHL] rows)
        local okD, rD = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/death_ledger.lua")
        if okD and rD then NET.dl = rD; rD.Init{ ARMY = ARMY, teamID = myTeamID } end
    end
    -- Round 4: per-unit command frequency (unit_clock.lua): 0.5 Hz scouts / quiet guards, 1 Hz the rest, 2 Hz raiding or
    -- with an enemy near; each unit's orders go out on its own frame instead of all on frame % 30 == 0.
    local okK, rK = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_clock.lua")
    if okK and rK then
        ARMY.SetClock(rK)
        -- FAST_RAIDERS (user 2026-10-27): raiders (units in click_army groups, the raid squad) and raid defenders (responders) with an enemy near are commanded at 3 Hz
        if K.FAST_RAIDERS and ARMY.SetFastFn then
            ARMY.SetFastFn(function(uid) return responding[uid] ~= nil or NET.sq.units[uid] == true or (CA ~= nil and CA.InGroup ~= nil and CA.InGroup(uid))
                                                or (NET.ad ~= nil and NET.ad.Engaged(uid)) end)     -- AREA_DEFENCE: a wall / air unit on a threat
        end
    else Spring.Echo("[UnitCtrl] unit_clock not loaded: " .. tostring(rK)) end
    -- LINE_CLICK: scout_lanes.lua is scout_plan.lua with a lane sweep of the enemy half in FIND mode
    local okS, rS = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/scout_lanes.lua")
    if not okS then Spring.Echo("[UnitCtrl] ERROR loading scout_lanes: " .. tostring(rS)); return end
    SP = rS
    if not okM then Spring.Echo("[UnitCtrl] ERROR loading map_model: "  .. tostring(rM)); return end
    if not okU then Spring.Echo("[UnitCtrl] ERROR loading unit_query: " .. tostring(rU)); return end
    if not okT then Spring.Echo("[UnitCtrl] ERROR loading threat_map: " .. tostring(rT)); return end
    MM, UQ, TM = rM, rU, rT
    MM.Init(myTeamID, myAllyID)
    TM.Init{ MM = MM, UQ = UQ, teamID = myTeamID, allyID = myAllyID }
    SP.Init{ MM = MM, UQ = UQ, TM = TM, allyID = myAllyID }
    local okL, rL = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/threat_log.lua")
    if okL and rL then
        TL = rL
        TL.Init{ TM = TM, UQ = UQ, MM = MM, teamID = myTeamID, allyID = myAllyID }
    end

    -- MECH_BOT modules.  Each is optional: a load failure is loud but only switches off
    -- that behaviour, never the whole controller.
    local function Load(name)
        local ok, r = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/" .. name .. ".lua")
        if ok and r then return r end
        Spring.Echo("[UnitCtrl] ERROR loading " .. name .. ": " .. tostring(r))
        return nil
    end
    EI = Load("enemy_intel")
    -- ENEMY_INTEL = { NAME = value, ... }: enemy_intel's module settings for this bot (e.g. BLIP_SCOUT_SPEED)
    if EI then for k, v in pairs(K.ENEMY_INTEL or {}) do EI[k] = v end end
    NET.av.mod = Load("av_rates")
    NET.iv.mod = Load("idle_value")
    if NET.iv.mod then NET.iv.t = NET.iv.mod.New() end
    if NET.av.mod then NET.av.t = NET.av.mod.New() end
    if EI then EI.Init{ UQ = UQ, MM = MM, allyID = myAllyID } end
    -- unit_runtime SCOUT_WING: the scout labs' units (bar_framework/scout_wing.lua); before scout_net in UnitFinished, so it never sees them
    NET.sw = K.SCOUT_WING and Load("scout_wing") or nil
    if NET.sw then NET.sw.Init{ MM = MM, ARMY = ARMY, EI = EI, WG = WG, allyID = myAllyID, teamID = myTeamID, cfg = K.SCOUT_WING } end
    SN = EI and Load("scout_net")
    if SN then
        SN.Init{ MM = MM, UQ = UQ, EI = EI, allyID = myAllyID, cfg = K.SCOUT_NET }
        if WG then WG.ScoutNet = SN end
    end
    -- LINE_CLICK: raid_group's capped raiders are replaced by click_army's dives (same job, one owner).
    RG = nil
    RC = Load("rez_crew")
    if RC then RC.Init{ MM = MM, UQ = UQ, EI = EI, ARMY = ARMY,
                        teamID = myTeamID, allyID = myAllyID } end
    -- GOALS: the goal system stub (logs only)
    NET.gs = (K.GOALS and EI) and Load("goal_system") or nil
    if NET.gs then
        NET.gs.Init{ EI = EI, RC = RC, TL = Load("tool_loader"), MM = MM, teamID = myTeamID,
                     cfg = type(K.GOALS) == "table" and K.GOALS or nil,
                     ArmyValue = function() return (WG and WG.MetalBot and WG.MetalBot.armyValue) or 0 end,
                     CA = function() return CA end, UQ = UQ, WG = WG }      -- (GOALS.ACT: the mass plan holds / focuses click_army; CA is loaded after this)
    end
    RB = (RC and K.REZ_BROKER) and Load("rez_broker") or nil
    if RB then RB.Init{ RC = RC, MM = MM, ARMY = ARMY, EI = EI, UQ = UQ, combat = combatUnits,
                        -- PROXY_ARMY: the proxy's own rez bots (its bot lab's) work only at the proxy while it stands
                        home = K.PROXY_ARMY and function(uid)
                            local PB = WG and WG.ProxyBase
                            if NET.proxyBorn[uid] and PB and PB.x and PB.labID then return PB.x, PB.z, 1200 end
                        end or nil,
                        -- user 2026-10-31: idle rez bots follow the attack group likely to trade soonest (click_army's groups), else the stage
                        groups = function() return CA and CA.Groups() or nil end,
                        stage = function() if CA then return CA.StagePoint() end end,
                        cfg = type(K.REZ_BROKER) == "table" and K.REZ_BROKER or nil } end
    EG = EI and Load("endgame")
    if EG then EG.Init{ EI = EI, MM = MM, UQ = UQ, ARMY = ARMY, TM = TM, teamID = myTeamID, cfg = K.ENDGAME } end
    LF = nil
    CA = EI and Load("click_army")
    if CA then
        NET.caAway = K.RETREAT_AWAY and true or nil   -- RETREAT_AWAY: set into click_army's CFG after its Init (below, in the first GameFrame)
        CA.prof = WG and WG.MetalBotProf or nil      -- (speed refactor: click_army's "ca/..." sub-tags, only while profiling)
        CA.profFn = NET.profFn                       -- ("fn" in the luaprof flag / METALBOT_LUAPROF=fn: also time its helpers, "ca/fn/...")
        CA.Init{ cfg = Load("bot_config").Preset("click_army", "RAID", K.CLICK_ARMY), label = "RAID_BOT",     -- CLICK_ARMY = { ... }: a variant's click_army tweaks (CORE_ROWS_ECO: the opening raid)
                 unseen = function(x, z, f, whole) if SP and SP.NextUnseen then return SP.NextUnseen(x, z, f, whole) end end,   -- (an `and` chain would cut the second return value, z)
                 holdHome = (K.HOLD_HOME or (K.RAID_RESPONSE and K.RAID_RESPONSE.COVER) or K.AREA_DEFENCE) and function()
                     if NET.capOn then return false end                  -- CAP: at the unit cap everything goes
                     -- RAID_RESPONSE.COVER (user 2026-10-30): no raid launches, and no batch leaves, while a threat on our side is uncovered (cover_defence;
                     -- AREA_DEFENCE publishes the same mb.cover)
                     -- (HOLD_COVER = false, 2026-11-23 CORE_T1G, user: "fighting as much as it can on the enemy side ... only pulling back to defend a little
                     -- bit"): the walls / area_defence answer the threat, raids still launch)
                     local cv = K.HOLD_COVER ~= false and WG and WG.MetalBot and WG.MetalBot.cover
                     if cv and Spring.GetGameFrame() - (cv.frame or -1e9) <= 90 and (cv.uncovered or 0) > 0 then
                         if Spring.GetGameFrame() - (NET.coverHoldLogF or -1e9) >= 450 then
                             NET.coverHoldLogF = Spring.GetGameFrame()
                             Spring.Echo(string.format("[COVER] %s launch held: %d threat(s) uncovered (value %.0f)",
                                 string.format("%d:%02d", math.floor(Spring.GetGameFrame() / 1800), math.floor(Spring.GetGameFrame() / 30) % 60),
                                 cv.uncovered, cv.uncoveredValue or 0))
                         end
                         return true
                     end
                     if not K.HOLD_HOME then return false end
                     local r = WG and WG.MetalBot and WG.MetalBot.raid
                     -- proportional (user 2026-10-28): new production stays home only while the units already answering are worth less than what the
                     -- reachable intruders call for (raid_response's need / committed); a raid nobody can reach holds nothing
                     return r ~= nil and Spring.GetGameFrame() - (r.frame or -1e9) <= 90 and (r.ground or 0) >= (K.HOLD_HOME.VALUE or 300)
                            and (r.need or math.huge) > 0 and (r.committed or 0) < (r.need or math.huge)
                 end or nil,
                 -- SUPPORT aa with min_frac (user 2026-10-31): while enemy air is near a raid (mb.raidAir) the next raid group waits until the pool holds that
                 -- share of the group's AA (half a complement), at most K.AA_LAUNCH_WAIT_S (150) seconds so a missing lab cannot stall the raids
                 launchGate = function(frame, nStaged)
                     if NET.capOn then return false end                  -- CAP: at the unit cap everything goes
                     local ag, ra = NET.ag, WG and WG.MetalBot and WG.MetalBot.raidAir
                     local mbx = WG and WG.MetalBot
                     if frame < (NET.aaPassUntil or -1) then return false end
                     local name, have, need, deficit
                     if ag and ra and ra.active then name, have, need, deficit = ag.PoolShort("raid") end
                     if not name then NET.aaWaitF = nil; if mbx then mbx.supportHold = nil end; return false end
                     NET.aaWaitF = NET.aaWaitF or frame
                     local clock = string.format("%d:%02d", math.floor(frame / 1800), math.floor(frame / 30) % 60)
                     if frame - NET.aaWaitF > (K.AA_LAUNCH_WAIT_S or 150) * 30 then
                         Spring.Echo(string.format("[SUP] %s raid group leaves with %d / %d %s after waiting %ds", clock, have, need, name, K.AA_LAUNCH_WAIT_S or 150))
                         NET.aaWaitF, NET.aaPassUntil = nil, frame + 60
                         if mbx then mbx.supportHold = nil end
                         return false
                     end
                     -- what the held group waits on, for the labs (lab_rules "support-rush": every lab that can make it inserts one at once)
                     if mbx then mbx.supportHold = { el = name, have = have, need = need + (deficit or 0), frame = frame } end   -- the groups out are filled first
                     if frame - (NET.aaHoldLogF or -1e9) >= 450 then
                         NET.aaHoldLogF = frame
                         Spring.Echo(string.format("[SUP] %s launch held for AA: %d / %d %s in the pool (%d units staged; the groups out lack %d more)", clock, have, need, name, nStaged or 0, deficit or 0))
                     end
                     return true
                 end,
                 MM = MM, UQ = UQ, EI = EI, ARMY = ARMY, combat = combatUnits, guards = homeGuards,
                 muster = musterPool, scouts = scoutUnits, responding = responding, bombers = bombers,
                 isHunting = function() return EG and EG.Hunting() or false end,
                 -- a unit a behaviour is stepping back (range_kite / kite) is not re-ordered until the step is done
                 isHeld = function(uid, f) return HOST ~= nil and HOST:IsHeld(uid, f) end }
    end
    -- the raid response (raid_response.lua): shares the controller's tables, reads the line and the behaviour host through getters
    do
        local RRm = Load("raid_response")
        if RRm and ARMY and UQ then
            RESP = RRm.New{ cfg = Load("bot_config").Preset("raid_response", "RAID", (function()
                                local t = K.HOME_DEFENCE and { HOME_R = K.HOME_DEFENCE.R, HOME_SLACK = K.HOME_DEFENCE.SLACK } or {}
                                for k, v in pairs(K.RAID_RESPONSE or {}) do t[k] = v end     -- RAID_RESPONSE = { KEEP_MULT = 1.5, INTRUDER_TTL = 450 }: a variant's tweaks
                                -- AREA_DEFENCE (2026-11-08): ground raids are area_defence's; raid_response answers air raids only
                                if K.AREA_DEFENCE then
                                    if t.COVER then Spring.Echo("[UnitCtrl] AREA_DEFENCE replaces RAID_RESPONSE.COVER: COVER switched off"); t.COVER = nil end
                                    t.GROUND_EXTERNAL = true
                                end
                                return t
                            end)()), label = "RAID_BOT",
                            ARMY = ARMY, UQ = UQ, TM = TM, CA = CA, MM = MM, EI = EI,
                            combatUnits = combatUnits, musterPool = musterPool, responding = responding,
                            teamID = myTeamID, allyID = myAllyID, isCommander = IsCommander, lineAdvAt = LineAdvAt,
                            line = function() return nodes, baseX, baseZ, advDir, perpDir end,
                            host = function() return HOST end, ctx = function() return CTX end,
                            ground = function() return NET.ad end }
        end
    end
    MDm = Load("maneuver_defence")      -- built on the first unit of a maneuver plan (EnsureMD), with the plan's settings
    DC = Load("defense_crew")
    if DC then DC.Init{ teamID = myTeamID } end
    AW = EI and Load("air_wing")
    if AW then AW.Init{ MM = MM, UQ = UQ, EI = EI, ARMY = ARMY, combat = combatUnits, guards = homeGuards, bombers = bombers,
                        -- RAID_BOT: the idle wing waits at click_army's fighter post (behind the front, out of enemy AA)
                        station = CA and CA.FighterPost and function(f) return CA.FighterPost(f) end or nil,
                        convoy = function() return WG and WG.ProxyConvoy end,     -- the proxy base's convoy (macro side sink_lift): the wing escorts it
                        proxy = function() return WG and WG.ProxyBase end,         -- ... and keeps a guard of fighters at the proxy once it is down
                        request = function(key, spec)                                -- (its losses replaced through the lab-order API)
                            local LO = WG and WG.LabOrders
                            if not LO then return end
                            if spec then LO.Request(key, spec) elseif LO.Drop then LO.Drop(key) end
                        end,
                        cfg = K.AIR_WING, label = "unit_runtime" } end
    -- unit_runtime: bomb_run for stances whose plan has bomb_run (claims at RAID priority, above endgame's BOMBER_WAIT parking)
    BR = EI and K.BOMB_RUN ~= false and Load("bomb_run")      -- (BOMB_RUN = false: no bombing runs at all -- CORE_v5_HUMAN, 2026-11-25, for frame time)
    if BR then BR.Init{ MM = MM, UQ = UQ, EI = EI, ARMY = ARMY, bombers = bombers, combat = combatUnits, guards = homeGuards, scouts = scoutUnits,
                        cfg = K.BOMB_RUN, label = "unit_runtime" } end
    SF = nil        -- RAID_BOT: no slow group
    -- STANCE_BOT: behaviours the stance assigns (stances/<name>.lua: behaviors / cfg per unit).  The kite replaces
    -- slow_front's fast-chargers-only back-off, so that is switched off here and slow_front keeps its hands off a
    -- unit the host is moving (SetHold).
    do
        local okH, BH = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/behavior_host.lua")
        local okC, BC = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/behavior_ctx.lua")
        if okH and okC and BH and BC then
            -- RAID_BOT: after a behaviour's own order (a kite step) the broker's memory of the unit's last order is stale,
            -- so a BLOB unit is released: click_army's next claim (once the hold is over) goes out instead of being
            -- dropped as "already ordered".
            HOST = BH.New{ give = function(uid, cmd, params)
                Spring.GiveOrderToUnit(uid, cmd, params, {})
                -- unit_runtime: the maneuver blobs' roles too, so their next claim is sent instead of dropped as "already ordered"
                local role = ARMY and ARMY.RoleOf(uid)
                if role == "BLOB" or role == "MD_POST" or role == "MD_RESPOND" or role == "MD_RETURN" or role == "MD_SUPPORT"
                   or role == "AA_SCREEN" or role == "AA_ESCORT" or (role and role:sub(1, 4) == "SUP_") then ARMY.Release(uid) end     -- (Lashers: range_kite 2026-10-28; SUP_*: army_groups' support elements)
            end }
            CTX = BC.New{ UQ = UQ, MM = MM, allyID = myAllyID }
            -- range_kite: no kiting while the unit defends the base (raid response, home guard) -- it moves in front
            CTX.Defending = function(uid)
                local role = ARMY and ARMY.RoleOf(uid)
                return role == "RESPOND" or role == "HOME_GUARD" or responding[uid] ~= nil or homeGuards[uid] == true
            end
            -- behaviors/gator_raid.lua + brute_raid.lua: who is driving the unit (the army broker's role, "GROUP" for a click_army raid group member)
            CTX.RoleOf = function(uid)
                if CA and CA.InGroup and CA.InGroup(uid) then return "GROUP" end
                return (ARMY and ARMY.RoleOf(uid)) or "none"
            end
            -- behaviors/intercept.lua: the raid cluster each responder answers, what it protects, and the order sink
            CTX.ClusterOf = function(uid) return responding[uid] end
            CTX.Assets    = function() return RESP.Assets(Spring.GetGameFrame()) end
            CTX.Order     = function(frame, uid, cmd, x, z) return RESP.Order(frame, uid, cmd, x, z) end
            -- behaviors/dragon_raid.lua + dragon_defend.lua (metal sink): what they ask of the unit controller
            CTX.EnemyBase      = EnemyBase
            CTX.EnemyRecords   = function() return EI and EI.Records() or {} end
            CTX.EnemyCommander = function() if EI then return EI.Commander() end end
            CTX.Intruders      = function() return MD and MD.clusters or {} end   -- the enemy groups the maneuver plan sees (none otherwise: the Dragons gather and wait)
            CTX.Gather         = function()
                local labs = WG and WG.SinkLabs
                local lab = labs and next(labs) and select(2, next(labs))
                if not (lab and lab.x) then return nil end
                local ex, ez = EnemyBase()
                local dx, dz = (ex or lab.x) - lab.x, (ez or lab.z) - lab.z
                local l = math.sqrt(dx * dx + dz * dz)
                if l < 1 then return lab.x, lab.z end
                return lab.x + dx / l * SINK_GATHER, lab.z + dz / l * SINK_GATHER
            end
        else
            Spring.Echo("[UnitCtrl] behaviours not loaded: " .. tostring(BH) .. " " .. tostring(BC))
        end
    end
    -- SUPPORT (user 2026-10-30): the army-group records and the support elements they opt into (bar_framework/army_groups.lua).  Loaded after the
    -- behaviour host (its claims leave a unit a behaviour is stepping alone).  giveBack: an element nobody wants any more returns its units here.
    -- AIR_LIFT (2026-11-01; nil = off, true or a cfg table): slow support units go by air transport (bar_framework/air_lift.lua)
    -- SAFE_ROUTE (user 2026-11-09; nil = off, {} or a cfg table = on; bar_framework/safe_route.lua): long trips go round known enemy positions --
    -- click_army's groups plan theirs (strength = the group), and every other far MOVE / FIGHT the broker sends (support walking out, stragglers,
    -- scouts, fighters, retreats) goes to its own route's next corner (strength = the unit).  Our losses mark the map for 2 minutes.
    if K.SAFE_ROUTE and EI and ARMY then
        NET.sr = Load("safe_route")
        if NET.sr then
            NET.sr.Init{ EI = EI, MM = MM, cfg = type(K.SAFE_ROUTE) == "table" and K.SAFE_ROUTE or nil }
            if WG then WG.SafeRoute = NET.sr end
            if CA and CA.SetRouter then CA.SetRouter(NET.sr) end
            local min2 = NET.sr.CFG.BROKER_MIN ^ 2
            ARMY.SetRouter(function(uid, spec, frame)
                local x, _, z = Spring.GetUnitPosition(uid)
                if not x or (spec.x - x) ^ 2 + (spec.z - z) ^ 2 < min2 then return nil end
                local def = Spring.GetUnitDefID(uid)
                local air = def and UQ.is_air(def)
                return NET.sr.Next(frame, x, z, spec.x, spec.z, air and "air" or "ground", spec.strength or (def and UQ.metal_cost(def)) or 0, uid)
            end)
        end
    end
    if K.AIR_LIFT and ARMY then
        NET.lift = Load("air_lift")
        if NET.lift then NET.lift.Init{ WG = WG, EI = EI, MM = MM, ARMY = ARMY, cfg = type(K.AIR_LIFT) == "table" and K.AIR_LIFT or nil } end
    end
    if K.SUPPORT and CA and ARMY then
        NET.ag = Load("army_groups")
        if NET.ag then
            NET.ag.Init{ ARMY = ARMY, CA = CA, MM = MM, EI = EI, SN = SN, RB = RB, RC = RC, UQ = UQ, HOST = HOST, WG = WG, cfg = K.SUPPORT,
                LIFT = NET.lift, offGrace = (K.SUPPORT_OFF_GRACE_S or 0) * 30,
                -- SUPPORT_FIRST: a short aa element takes GROUND_AA escorts (never the base screen); accept(defID) = the element takes that type
                takeEscortAA = K.SUPPORT_FIRST and function(n, accept)
                    local out = {}
                    for uid, role in pairs(GROUND_AA.units) do
                        if #out >= n then break end
                        local d = spGetUnitDefID(uid)
                        if role == "escort" and d and accept(d) then out[#out + 1] = uid end
                    end
                    for _, uid in ipairs(out) do
                        GROUND_AA.units[uid] = nil
                        if ARMY.RoleOf(uid) then ARMY.Release(uid) end
                        if HOST and HOST.Remove then HOST:Remove(uid) end            -- no range_kite: support AA gets MOVE orders only
                    end
                    if #out > 0 then Spring.Echo(string.format("[SUP] %d GROUND_AA escort(s) join the aa element", #out)) end
                    return out
                end or nil,
                plan = function() return WG and WG.Strategy and WG.Strategy.Plan and WG.Strategy:Plan() end,
                giveBack = function(uid, defID, el)
                    if el == "aa" then GROUND_AA.units[uid] = "escort"                       -- back to the AA escorts / screen
                    elseif el == "spam" then combatUnits[uid] = defID; musterPool[uid] = Spring.GetGameFrame()   -- an ordinary army unit
                    end                                                                     -- Savior: defense_crew moves it again; jammer: idle
                end }
        end
    end
    if K.LRPC and EI then                                  -- LRPC: the Basilisks' targets and kill confirmation
        local LFm, KCm = Load("lrpc_fire"), Load("kill_confirm")
        if LFm and KCm then
            NET.kc = KCm.New{ teamID = myTeamID }
            NET.lf = LFm
            LFm.Init{ cfg = type(K.LRPC) == "table" and K.LRPC or nil, EI = EI, UQ = UQ, KC = NET.kc, teamID = myTeamID }
        end
    end
    -- AREA_DEFENCE (user 2026-11-08; nil = off, a table = its cfg): one owner for defending the areas we have built (bar_framework/area_defence.lua):
    -- the Pounder / Tzar wall, the air responders (Shurikens, Wasps), army units borrowed for what those cannot cover (handed back after), a threat
    -- checklist, a construction stub.  Replaces RAID_RESPONSE.COVER and army_groups' home records.
    if K.AREA_DEFENCE and ARMY and TM and MM then
        local ADm = Load("area_defence")
        if ADm then
            NET.ad = ADm.New{ cfg = type(K.AREA_DEFENCE) == "table" and K.AREA_DEFENCE or nil, label = "unit_runtime",
                ARMY = ARMY, UQ = UQ, TM = TM, EI = EI, MM = MM, CA = CA, HOST = HOST, LIFT = NET.lift, WG = WG,
                combatUnits = combatUnits, musterPool = musterPool, responding = responding, teamID = myTeamID, allyID = myAllyID,
                -- a Tzar the walls no longer want: to the raid groups' stop element, else an ordinary army unit
                giveBack = function(uid, defID)
                    if NET.ag and NET.ag.Offer(uid, defID) then return end
                    combatUnits[uid] = defID; musterPool[uid] = Spring.GetGameFrame()
                end,
                -- the base AA screen: its value, its size, and the size it would have without the checklist's extra (the labs' defence:aa request)
                homeAA = function()
                    local v, n, all = 0, 0, 0
                    for uid, role in pairs(GROUND_AA.units) do
                        local d = spGetUnitDefID(uid)
                        if d then
                            all = all + 1
                            if role == "screen" then n = n + 1; v = v + Value(d) end
                        end
                    end
                    for uid in pairs(homeGuards) do
                        local d = spGetUnitDefID(uid)
                        if d and UQ.is_air(d) and UQ.is_dedicated_aa(d) then v = v + Value(d) end       -- home fighters
                    end
                    return v, n, math.min(GROUND_AA.SCREEN_MAX, math.max(GROUND_AA.SCREEN_MIN, math.ceil(all * GROUND_AA.SCREEN_FRAC)))
                end }
        end
    end
    -- HEAVY_PUSH (user 2026-11-25; nil = off, true or a table of bar_framework/heavy_push.lua's M.CFG keys): Pounder / Thug squads of 3-5 that
    -- gather at the spine's front lab and attack-move at the enemy, separate from the raid groups.  [PUSH] rows.
    if K.HEAVY_PUSH and ARMY and EI and MM then
        NET.push = Load("heavy_push")
        if NET.push then
            NET.push.Init{ ARMY = ARMY, EI = EI, MM = MM, teamID = myTeamID, cfg = type(K.HEAVY_PUSH) == "table" and K.HEAVY_PUSH or nil }
        end
    end
    -- FIGHTER_SCREEN (2026-11-26, CORE_T1G_AIR; nil = off, true or a table of bar_framework/fighter_screen.lua's M.CFG keys): every free fighter
    -- FIGHTs at posts round the base (no scout sees the bombers' bank); a bomb_run launch takes them all as its escort.  [FS] rows.
    if K.FIGHTER_SCREEN and ARMY and MM then
        NET.fscreen = Load("fighter_screen")
        if NET.fscreen then
            NET.fscreen.Init{ ARMY = ARMY, UQ = UQ, MM = MM, teamID = myTeamID, cfg = type(K.FIGHTER_SCREEN) == "table" and K.FIGHTER_SCREEN or nil }
        end
    end
    -- KIDNAP / SPY_BOMB (user 2026-11-23, KIDNAP_BOT)
    if K.KIDNAP and ARMY and EI and MM then
        NET.kid = Load("kidnap")
        if NET.kid then
            NET.kid.Init{ ARMY = ARMY, UQ = UQ, EI = EI, MM = MM, RB = RB, WG = WG, teamID = myTeamID, allyID = myAllyID,
                cfg = type(K.KIDNAP) == "table" and K.KIDNAP or nil,
                -- area_defence's Shurikens (its air squad), and handing one back to it
                homeShuri = function()
                    local n = 0
                    if NET.ad and NET.ad.air and NET.ad.air.Units then
                        for _, ow in pairs(NET.ad.air.Units()) do
                            local d = UnitDefs[ow.defID]
                            if d and d.name == "corbw" then n = n + 1 end
                        end
                    end
                    return n
                end,
                homeOffer = function(uid, defID) return NET.ad ~= nil and NET.ad.Offer(uid, defID) end }
        end
    end
    -- ANCHORS (2026-11-26, CORE_NEEDS; bar_framework/defence/anchor.lua): the Pounders / Sumos a threatened spine block's labs make for its guard
    -- need (needs/guard.lua) hold MOVE posts in front of those labs; handed to the wall / army when the threat has gone
    if K.ANCHORS and ARMY then
        local ANm = Load("defence/anchor")
        if ANm then NET.anc = ANm.New{ ARMY = ARMY, WG = WG, offer = function(uid, defID) return NET.ad ~= nil and NET.ad.Offer(uid, defID) end } end
    end
    -- OFFSHOOT_ESCORT (2026-11-27; bar_framework/offshoot_escort.lua): a little of the army holds an offshoot that has no lab yet, released once it is going
    if K.OFFSHOOT_ESCORT and CA then
        NET.oe = Load("offshoot_escort")
        if NET.oe then NET.oe.Init{ CA = CA, WG = WG, cfg = K.OFFSHOOT_ESCORT } end
    end
    if K.SPY_BOMB and ARMY and EI and MM then
        NET.spy = Load("spy_bomb")
        if NET.spy then
            NET.spy.Init{ ARMY = ARMY, UQ = UQ, EI = EI, MM = MM, WG = WG, teamID = myTeamID, allyID = myAllyID,
                Sweeping = function(uid) return CA and CA.IsSweeping and CA.IsSweeping(uid) end,   -- (crush leaves a sweeping raider alone)
                groups = function() return CA and CA.Groups and CA.Groups() or nil end,     -- click_army's raid groups (spy ESCORT)
                cfg = type(K.SPY_BOMB) == "table" and K.SPY_BOMB or nil }
        end
    end
    if SF then
        SF.Init{ MM = MM, UQ = UQ, EI = EI, ARMY = ARMY, label = "RAID_BOT", cfg = HOST and { CHARGE_SPEED = 1e9 } or nil }
        if HOST and SF.SetHold then SF.SetHold(function(uid, f) return HOST:IsHeld(uid, f) end) end
    end
end

-- The commander is seen here rather than in UnitFinished: commanders are builders,
-- and UnitFinished returns early for builders before its commander branch.
function widget:UnitCreated(unitID, unitDefID, teamID, builderID)
    if teamID ~= myTeamID then return end
    if NET.ag then NET.ag.NoteCreated(unitID, builderID) end     -- SUPPORT: the spam lab's units are known by their builder
    if NET.sw then NET.sw.NoteCreated(unitID, unitDefID, builderID) end   -- SCOUT_WING: so are the scout labs'
    if NET.ad and NET.ad.NoteCreated then NET.ad.NoteCreated(unitID, unitDefID, builderID) end   -- AREA_DEFENCE: and the proxy labs' (they stay at the proxy)
    if NET.anc then NET.anc.NoteCreated(unitID, unitDefID, builderID) end   -- ANCHORS: a guard's lab's anchor
    if K.PROXY_ARMY and builderID then                                  -- PROXY_ARMY: units of the proxy's labs (its rez bots stay there)
        local PB = WG and WG.ProxyBase
        if PB and PB.labs and PB.labs[builderID] then NET.proxyBorn[unitID] = true end
    end
    if IsCommander(unitDefID) then commanderID = unitID end
    if IsCommander(unitDefID) and not baseX then
        local x, _, z = spGetUnitPosition(unitID)
        if x then
            baseX, baseZ = x, z
            if MM then MM.SetHome(x, z) end
            InitContactLine()
        end
    end
end

local function CountHome(pred)
    local home, all = 0, 0
    for uid, defID in pairs(combatUnits) do
        if spGetUnitDefID(uid) and pred(defID) then
            all = all + 1
            if homeGuards[uid] then home = home + 1 end
        end
    end
    return home, all
end

local function IsGroundDef(defID) return not UQ.is_air(defID) end

-- Size of the ground garrison for a given number of ground units.
local function GroundGarrison(all)
    if (MECH.HOME_GROUND_AFTER or 0) > 0 and all < MECH.HOME_GROUND_AFTER then return 0 end      -- the first units are free (the opening raid)
    return math.min(MECH.HOME_GROUND_MAX,
        math.max(MECH.HOME_GROUND_MIN, math.ceil(all * MECH.HOME_GROUND_SHARE)))
end

-- Free ground guards beyond the garrison so they muster and join the line.  Covers
-- units that were guards before the garrison grew a cap, and a garrison the army
-- has outgrown.
local function ReleaseSurplusGuards(frame)
    if not (UQ and ARMY) then return end
    local home, all = CountHome(IsGroundDef)
    local keep = GroundGarrison(all)
    local HC = K.HOME_DEFENCE
    if HC and HC.EARLY_UNTIL and frame < HC.EARLY_UNTIL then keep = math.max(keep, HC.EARLY_MAX or 10) end   -- early units stay home
    local surplus = home - NET.gar.Count() - keep
    if surplus <= 0 then return end
    local ids = {}
    for uid, defID in pairs(combatUnits) do
        if homeGuards[uid] and not NET.gar.units[uid] and spGetUnitDefID(uid) and IsGroundDef(defID) then
            ids[#ids + 1] = uid
        end
    end
    table.sort(ids, function(a, b) return a > b end)   -- newest first; keep the old guards
    for i = 1, math.min(surplus, #ids) do
        local uid = ids[i]
        homeGuards[uid] = nil
        if ARMY.RoleOf(uid) == "HOME_GUARD" then ARMY.Release(uid) end
        musterPool[uid] = frame
    end
end

-- Where a new armed unit goes: home cover or the line.  Ground units fill a bounded
-- garrison and the rest go to the line; before, every ground unit stayed home forever
-- and nothing ever reached the line.  Fighters split between home cover and the line,
-- so the main army has air cover too (7.3).  Of the fast raider-type units a few stay
-- home as the anti-raid reserve (7: "fast units held back to intercept raids").
-- ── Maneuver plan (stance plan `army = "maneuver"`, bar_framework/maneuver_defence.lua) ──
-- The stance picks the army module: raid / hold = click_army (above), maneuver = blobs on a perimeter that intercept the
-- groups the shadows keep in view and go back to their posts.  Off for every other stance.
-- unit_runtime (2026-10-25): plan army = "defend" (and "hold", whose parked ring is gone) defends with the blobs and pushes with
-- click_army's raid groups while our ground army outweighs the scouted enemy's by plan.push.ratio (see the header).
-- The OUT army's own trade (2026-10-26: the units in click_army groups and the committed ones -- not the blobs defending the base, whose
-- losses to raids recalled a push that was 3.2x the enemy), since the current push / raid began, within GROUND_TRADE_S seconds: what
-- those units killed (attacker id) and lost (2026-10-25: click_army's group trade read 300k killed for 156k lost while 380 Tigers lost 159k
-- and killed 57k, so the pull-back never fired).
local GROUND_TRADE_S = 150
local gtrade = {}            -- { f, killed, lost }
local function IsGroundArmy(defID)
    local d = defID and UnitDefs[defID]
    return d ~= nil and not d.canFly and not d.isBuilder and (d.speed or 0) > 0 and d.weapons ~= nil and #d.weapons > 0
end
local function NoteGroundTrade(frame, killed, lost) gtrade[#gtrade + 1] = { f = frame, killed = killed, lost = lost } end
local function GroundTrade(frame, since)
    local k, l, keep = 0, 0, {}
    for _, e in ipairs(gtrade) do
        if frame - e.f <= GROUND_TRADE_S * 30 then
            keep[#keep + 1] = e
            if not since or e.f >= since then k, l = k + e.killed, l + e.lost end
        end
    end
    gtrade = keep
    return { killed = k, lost = l, ratio = l > 0 and k / l or (k > 0 and 99 or 1) }
end
-- army production, metal/s: metal income x the strategy's army share
local function ArmyProduction()
    local _, _, _, inc = Spring.GetTeamResources(myTeamID, "metal")
    local share = WG and WG.Strategy and WG.Strategy.Share and WG.Strategy:Share() or 0
    return (tonumber(inc) or 0) * (tonumber(share) or 0)
end

local push                -- below
local function DefendPlan(plan) return plan ~= nil and (plan.army == "defend" or plan.army == "hold") end
-- click_army's settings for the current army mode: the slow group, the raid-group cap and SIDE_R while pushing, production-sized launches
-- and batch reinforcements while out.  Called from UpdatePush (so a new mode has them on the tick it starts) and before CA.Update.
local function ApplyCAPush(plan)
    if not (CA and CA.CFG) then return end
    -- A raid plan (army = "raid") opts in with its own fields (user 2026-10-28; all default off): plan.raid_groups = how many fast raid
    -- groups at once (CLICK_ARMY MAX_GROUPS), plan.slow_group = units slower than 50 (Pounders, Thugs) walk as one more, slow group,
    -- plan.batch = new units gather at the stage and join in batches worth plan.prod_s (default 15) seconds of army production.
    local raidPlan = plan ~= nil and plan.army == "raid"
    local slowOn = DefendPlan(plan) and ((plan.push and plan.push.slow) or 50) or (raidPlan and plan.slow_group and (plan.slow_speed or 50)) or 0
    if CA.SetSlowSpeed then CA.SetSlowSpeed(slowOn) end
    push.caGroups = push.caGroups or CA.CFG.MAX_GROUPS
    local pushing = DefendPlan(plan) and push.mode == "push"
    CA.CFG.MAX_GROUPS = pushing and ((plan.push and plan.push.raid_groups) or 2) or (raidPlan and plan.raid_groups) or push.caGroups
    -- SUPPORT arty (2026-11-01): while the arty element is on, at least its `groups` raid groups (the stance's own count may be lower)
    local minG = NET.ag and NET.ag.MinGroups and NET.ag.MinGroups() or 0
    if minG > 0 then CA.CFG.MAX_GROUPS = math.max(CA.CFG.MAX_GROUPS or 0, minG) end
    CA.CFG.SIDE_R = pushing and ((plan.push and plan.push.side_r) or 2500) or nil
    -- out (push / raid): a group launches with at least prod_s seconds of army production, and reinforcements gather and go in batches of
    -- that size (user 2026-10-25: "it never waited to group up ... most alive units were reinforcing")
    local out = DefendPlan(plan) and push.mode ~= "defend"
    local batchRaid = raidPlan and plan.batch
    CA.CFG.LAUNCH_PROD_S = out and ((plan.push and plan.push.prod_s) or 20) or (batchRaid and (plan.prod_s or 15)) or nil
    CA.CFG.BATCH_REINFORCE = out or batchRaid or false
    if CA.SetProduction then CA.SetProduction((raidPlan and batchRaid) and ArmyProduction() or push.prod or 0) end
end

push = { on = false, mode = "defend", since = nil, ratio = nil, lastRaidF = 0, logF = -1e9, caDef = nil, peak = nil, backF = -1e9 }
-- av_rates: sampled once a second whatever the plan; published as mb.avOwnRate / avEnemyRate / avProjRatio (the fsm signals own_av_rate, enemy_av_rate, proj_ratio)
function NET.av.Update(frame)
    local AVR, avT = NET.av.mod, NET.av.t
    if not (avT and WG and WG.MetalBot) then return end
    local mb = WG.MetalBot
    local enemy = EI and EI.GroundValue and EI.GroundValue(frame) or 0
    local own = mb.armyGround or 0
    AVR.Sample(avT, frame, own, enemy)
    local r = AVR.Rates(avT, frame)
    local proj = AVR.Project(own, enemy, r, (WG.AvHorizonS or AVR.CFG.HORIZON_S))
    mb.avOwnRate, mb.avEnemyRate, mb.avProjRatio = r.own, r.enemy, proj
    if r.own and NET.LOG.On("AV") and frame - NET.av.logF >= 900 then
        NET.av.logF = frame
        Spring.Echo(string.format("[AV] %d:%02d own ground %.0f (%+.1f m/s) enemy scouted %.0f (reinforcing %.1f m/s) -> projected ratio %s (raw %s)",
            math.floor(frame / 1800), math.floor(frame / 30) % 60, own, r.own, enemy, r.enemy,
            proj and string.format("%.2f", proj) or "?", enemy > 0 and string.format("%.2f", own / enemy) or "?"))
    end
end

-- RAID_SQUAD (user 2026-10-27: "always have a small raid group even when defending, like 5 gators that steer away from the enemy and find exposed eco"): while the plan is a
-- maneuver / hold plan (the blobs are the army), up to N raider-type units are taken out of the blobs and given to click_army alone (CA.SetOnly) with SURVIVE on; they launch as a
-- group from the stage like in the raid opening and are refilled from the blobs as they die.  In a raid plan click_army has every unit and no squad is kept.
-- plan.raid_sections = { n, quiet_s, min_units, cooldown_s } (user 2026-10-28: "if a section of t1_hold is not being attacked, like 5 or so, it
-- should send out one of the nodes to be a raid group"): while the plan holds and nothing is inside the ring for quiet_s, a blob that has no live
-- enemy group within its watch reach and no responders gives its units (min_units or more) to click_army as one more raid group, up to n
-- sections out at once.  A released section is NEVER recalled -- not on an attack either (it cannot get back in time, reinforcements defend);
-- it ends when its units are dead.  Taken the same way as the raid squad (MDm.Remove, ARMY.Release, NET.sq.units).
NET.sq.sec = {}            -- [uid] = section id of a released section's unit
NET.sq.secN, NET.sq.secLast, NET.sq.insideF = 0, -1e9, -1e9
function NET.sq.Sections(frame)
    local plan = WG and WG.Strategy and WG.Strategy.Plan and WG.Strategy:Plan()
    local RS = plan and plan.raid_sections
    if not (RS and MD and MD.blobs) then return end
    for _, cl in ipairs(MD.clusters or {}) do if cl.inside then NET.sq.insideF = frame end end
    local alive = {}
    for uid, id in pairs(NET.sq.sec) do alive[id] = true end
    local out = 0
    for _ in pairs(alive) do out = out + 1 end
    if out >= (RS.n or 1) then return end
    if (frame - NET.sq.insideF) < (RS.quiet_s or 5) * 30 then return end
    if (frame - NET.sq.secLast) < (RS.cooldown_s or 60) * 30 then return end
    local reach = ((MD.R or (MD.PK and MD.PK.R_MIN) or 900) + ((MD.K and MD.K.WATCH) or 600) + 300) ^ 2
    local per = {}
    for uid, u in pairs(MD.units) do
        if u.blob and not u.back and not u.support and not (MD.responding and MD.responding[uid]) and spGetUnitDefID(uid) then
            local l = per[u.blob]; if not l then l = {}; per[u.blob] = l end
            l[#l + 1] = uid
        end
    end
    local bestB, bestN
    for bi, list in pairs(per) do
        local b = MD.blobs[bi]
        if b and #list >= (RS.min_units or 5) then
            local quiet = true
            for _, cl in ipairs(MD.clusters or {}) do
                if (cl.x - b.x) ^ 2 + (cl.z - b.z) ^ 2 <= reach then quiet = false; break end
            end
            if quiet and (not bestN or #list > bestN) then bestB, bestN = bi, #list end
        end
    end
    if not bestB then return end
    NET.sq.secN = NET.sq.secN + 1
    local id, list = NET.sq.secN, per[bestB]
    table.sort(list)
    for _, uid in ipairs(list) do
        MDm.Remove(MD, uid)
        if ARMY then ARMY.Release(uid) end
        NET.sq.units[uid] = true
        NET.sq.sec[uid] = id
    end
    NET.sq.secLast = frame
    Spring.Echo(string.format("[SECTION] %d:%02d released blob %d (%d units) as raid group #%d -- quiet, not recalled", math.floor(frame / 1800), math.floor(frame / 30) % 60, bestB, #list, id))
end

function NET.sq.Update(frame)
    local SQ = K.RAID_SQUAD
    if not (SQ and CA and CA.SetOnly) then return end
    if not (NET.sq.isManeuver and NET.sq.isManeuver()) or not MD then
        CA.SetOnly(nil)
        local mb0 = WG and WG.MetalBot
        if mb0 then mb0.squadWant = 0 end
        return
    end      -- ManeuverPlan is defined further down: set below it
    local n = 0
    for uid in pairs(NET.sq.units) do
        if spGetUnitDefID(uid) then
            if not NET.sq.sec[uid] and not NET.sq.carry[uid] then n = n + 1 end   -- (a released section / carried raid is not part of the small squad's count)
        else NET.sq.units[uid] = nil; NET.sq.sec[uid] = nil; NET.sq.carry[uid] = nil end
    end
    NET.sq.Sections(frame)
    local want = SQ.N or 5
    if n < want then
        local raider = ROLES.Get("raider_veh")
        local cands = {}
        for uid, u in pairs(MD.units) do
            local d = UnitDefs[u.defID]
            if d and d.name == raider and spGetUnitDefID(uid) and not (MD.responding and MD.responding[uid]) then cands[#cands + 1] = uid end
        end
        table.sort(cands, function(a, b) return a > b end)
        for _, uid in ipairs(cands) do
            if n >= want then break end
            MDm.Remove(MD, uid)
            if ARMY then ARMY.Release(uid) end
            NET.sq.units[uid] = true
            NET.sq.made = (NET.sq.made or 0) + 1
            n = n + 1
        end
    end
    local mb = WG and WG.MetalBot
    if mb then mb.squadHave, mb.squadWant, mb.squadMade = n, want, NET.sq.made or 0 end         -- the labs' 'raid-squad' want reads these
    CA.SetOnly(NET.sq.units)
end

-- idle_value (user 2026-10-29): every 2 s, which of our mobile armed units are within 15 s of a comparable amount of enemy value (armed units,
-- eco, build power we know of); idle units lose worth with an 80 s time constant.  Published as mb.armyEffValue / armyIdleFrac / armyWasted
-- (signals army_value_eff, army_idle_frac, army_wasted) and one [IDLE] row a minute.  Reads only; changes no order.
function NET.iv.Update(frame)
    local IV, t = NET.iv.mod, NET.iv.t
    if not (IV and t and EI and WG and WG.MetalBot) or frame - NET.iv.lastF < 60 then return end
    NET.iv.lastF = frame
    local own = {}
    for _, uid in ipairs(Spring.GetTeamUnits(myTeamID) or {}) do
        local defID = spGetUnitDefID(uid)
        local d = defID and UnitDefs[defID]
        if d and (d.speed or 0) > 0 and not d.isBuilder and UQ.has_weapons(defID) and not UQ.is_commander(defID) then
            local x, _, z = spGetUnitPosition(uid)
            if x then own[#own + 1] = { id = uid, x = x, z = z, v = (d.metalCost or 0) + (d.energyCost or 0) / 70, speed = d.speed } end
        end
    end
    local enemy = {}
    for _, rec in pairs(EI.Records()) do
        local c = rec.c
        if c and rec.x and (not c.mobile or frame - (rec.frame or -1e9) <= 900) then enemy[#enemy + 1] = { x = rec.x, z = rec.z, v = c.value } end
    end
    local r = IV.Update(t, frame, own, enemy)
    local mb = WG.MetalBot
    mb.armyEffValue, mb.armyIdleFrac, mb.armyWasted = r.eff, r.idleFrac, r.wasted
    if frame - NET.iv.logF >= 1800 then
        NET.iv.logF = frame
        Spring.Echo(string.format("[IDLE] %d:%02d army %d units value %.0f: idle %d units (%.0f%% of value), effective value %.0f, wasted so far %.0f",
            math.floor(frame / 1800), math.floor(frame / 30) % 60, r.n, r.value, r.idleN, 100 * r.idleFrac, r.eff, r.wasted))
    end
end

-- PICKET = { N = 2, FRAC = 0.4, START_FRAME = 4 * 60 * 30, ARRIVE = 400, WIDTH = 0.8 } (nil = off; user 2026-10-29, the BM_akumar6 game:
-- the 9:00 raid got in with a 100% army lead, and akumar's air scouts showed what good warning looks like): N air scouts fly back and forth
-- along a PICKET LINE across the approach -- perpendicular to the base -> enemy axis, FRAC of the way to the enemy -- each on its own
-- segment of the line (the line spans WIDTH x the base-to-enemy distance either side of the axis, clamped to the map).  Alternating MOVE
-- orders to the two ends (a PATROL re-stated by the order heartbeat would restart from wherever the plane is).  From START_FRAME the labs
-- keep N alive (lab_rules 'picket-scout', from mb.picketWant / picketHave / picketMade).  Anything flying past the line is seen early.
function NET.pk.Take(unitID)
    local P = K.PICKET
    local used, n = {}, 0
    for uid, r in pairs(NET.pk.units) do
        if spGetUnitDefID(uid) then used[r.slot] = true; n = n + 1 else NET.pk.units[uid] = nil end
    end
    if n >= (P.N or 2) then return false end
    local slot = 1
    while used[slot] do slot = slot + 1 end
    NET.pk.units[unitID] = { slot = slot, leg = 1 }
    NET.pk.made = NET.pk.made + 1
    return true
end
function NET.pk.Update(frame)
    local P = K.PICKET
    if not (P and MM and MM.Ready() and ARMY) then return end
    local N = P.N or 2
    local mb = WG and WG.MetalBot
    if mb then
        local have = 0
        for uid in pairs(NET.pk.units) do if spGetUnitDefID(uid) then have = have + 1 end end
        mb.picketWant = (frame >= (P.START_FRAME or 7200)) and N or 0
        mb.picketHave, mb.picketMade = have, NET.pk.made
    end
    if frame - NET.pk.lastF < 15 then return end
    NET.pk.lastF = frame
    local D = MM.Dist()
    if not D or D <= 0 then return end
    local fwd, W = (P.FRAC or 0.4) * D, (P.WIDTH or 0.8) * D
    local seg = 2 * W / N
    for uid, r in pairs(NET.pk.units) do
        if not spGetUnitDefID(uid) then
            NET.pk.units[uid] = nil
        else
            local l0 = -W + (r.slot - 1) * seg
            local ax, az = MM.PointAt(fwd, l0)
            local bx, bz = MM.PointAt(fwd, l0 + seg)
            ax, az = MM.Clamp(ax, az, 300)
            bx, bz = MM.Clamp(bx, bz, 300)
            local tx, tz = ax, az
            if r.leg == 2 then tx, tz = bx, bz end
            local x, _, z = spGetUnitPosition(uid)
            if x and (x - tx) ^ 2 + (z - tz) ^ 2 <= (P.ARRIVE or 400) ^ 2 then
                r.leg = 3 - r.leg
                if r.leg == 2 then tx, tz = bx, bz else tx, tz = ax, az end
            end
            ARMY.Claim(ARMY.PRIO.SCOUT, uid, { role = "PICKET", cmd = CMD_MOVE, x = tx, z = tz }, frame)
        end
    end
    if frame - NET.pk.logF >= 1800 and next(NET.pk.units) then
        NET.pk.logF = frame
        local n = 0
        for _ in pairs(NET.pk.units) do n = n + 1 end
        Spring.Echo(string.format("[PICKET] %d:%02d %d of %d air scouts on the line %.0f out (%.0f%% of the way to the enemy)",
            math.floor(frame / 1800), math.floor(frame / 30) % 60, n, N, fwd, 100 * (P.FRAC or 0.4)))
    end
end

local function UpdatePush(frame)
    local t0, m0
    if NET.prof then t0, m0 = NET.ProfBegin() end       -- (sub-step tags "push/...", profiling only)
    NET.av.Update(frame)
    if t0 then NET.ProfEnd("push/av", t0, m0); t0, m0 = NET.ProfBegin() end
    NET.iv.Update(frame)
    if t0 then NET.ProfEnd("push/idle_value", t0, m0); t0, m0 = NET.ProfBegin() end
    NET.pk.Update(frame)
    if t0 then NET.ProfEnd("push/picket", t0, m0); t0, m0 = NET.ProfBegin() end
    if NET.sw then NET.sw.Step(frame) end      -- SCOUT_WING
    if t0 then NET.ProfEnd("push/scout_wing", t0, m0) end
    local plan = WG and WG.Strategy and WG.Strategy.Plan and WG.Strategy:Plan()
    if CA and CA.SetSurvive then CA.SetSurvive((plan and plan.survive) or (K.RAID_SQUAD ~= nil and plan ~= nil and plan.army ~= "raid")) end        -- the stance's plan.survive (raid_start): click_army steers away and dives only into holes
    if CA and CA.SetLine then CA.SetLine(plan and plan.line) end      -- the stance's plan.line (t3_demons): Demon groups march as a line abreast
    if not DefendPlan(plan) then push.on, push.mode, push.since = false, "defend", nil; return end
    local o = plan.push or {}
    local holdF = (o.hold_s or 20) * 30
    local own = (WG.MetalBot and WG.MetalBot.armyGround) or 0
    local enemy = EI and EI.GroundValue and EI.GroundValue(frame) or 0
    -- a ground raid on us now (raid_response's record, fresh), or an intruder inside the blobs' ring
    local raid = WG.MetalBot and WG.MetalBot.raid
    local raidV = (raid and frame - (raid.frame or -1e9) <= 60) and (raid.ground or 0) or 0
    if MD then for _, cl in ipairs(MD.clusters or {}) do if cl.inside then raidV = math.max(raidV, cl.v or 0) end end end
    if raidV >= (o.back_value or 600) then push.lastRaidF = frame end
    local quietS = (frame - push.lastRaidF) / 30
    if push.mode ~= "defend" then push.peak = math.max(push.peak or 0, own) else push.peak = nil end
    if push.mode ~= "defend" and not push.startF then push.startF = frame end
    if push.mode == "defend" then push.startF = nil end
    local trade = GroundTrade(frame, push.startF)
    local caT = CA and CA.TradeSummary and CA.TradeSummary(frame) or nil
    trade.badEnds = caT and caT.badEnds or 0
    local prod = ArmyProduction()
    push.prod = prod
    local want, ratio, why = M.ArmyMode(push.mode, { own = own, enemy = enemy, quietS = quietS, raidV = raidV, trade = trade,
                                                     peak = push.peak, coolS = (frame - push.backF) / 30, prod = prod,
                                                     projRatio = WG.MetalBot and WG.MetalBot.avProjRatio }, o)
    push.ratio = ratio
    if frame - push.logF >= 1800 then
        push.logF = frame
        Spring.Echo(string.format("[UnitCtrl] %d:%02d army plan %s: own ground %.0f vs enemy %.0f (ratio %s), quiet %ds, raid on us %.0f",
            math.floor(frame / 1800), math.floor(frame / 30) % 60, push.mode:upper(), own, enemy, ratio and string.format("%.2f", ratio) or "?",
            math.floor(quietS), raidV))
    end
    if want == push.mode then push.since = nil; return end
    push.since = push.since or frame
    -- coming home on a bad trade / lost mass: at once (the army is losing); going out: held hold_s
    local need = (want == "defend") and 30 or holdF
    if frame - push.since >= need then
        local from = push.mode
        push.mode, push.on, push.since = want, want ~= "defend", nil
        if want == "defend" then push.backF = frame; push.startF = nil else push.startF = push.startF or frame end
        Spring.Echo(string.format("[UnitCtrl] %d:%02d army plan %s -> %s (%s): own ground %.0f (peak %.0f) vs enemy %.0f (ratio %s), trade %s, quiet %ds, raid on us %.0f",
            math.floor(frame / 1800), math.floor(frame / 30) % 60, from:upper(), want:upper(), why or "-", own, push.peak or own, enemy,
            ratio and string.format("%.2f", ratio) or "?",
            trade and string.format("%.0f/%.0f", trade.killed or 0, trade.lost or 0) or "-", math.floor(quietS), raidV))
    end
    -- raid mode picks only weakly defended targets (click_army TARGET_DEF_MAX x quiet_def)
    if CA and CA.CFG then
        push.caDef = push.caDef or CA.CFG.TARGET_DEF_MAX
        CA.CFG.TARGET_DEF_MAX = (push.mode == "raid") and push.caDef * (o.quiet_def or 0.5) or push.caDef
    end
    ApplyCAPush(plan)                       -- the new mode's click_army settings from its first tick
end

local function ManeuverPlan()
    local plan = WG and WG.Strategy and WG.Strategy.Plan and WG.Strategy:Plan()
    if plan == nil then return false end
    if DefendPlan(plan) then return not push.on end
    return plan.army == "maneuver"
end

NET.sq.isManeuver = ManeuverPlan

local function MDBaseCfg(plan)
    -- unit_runtime: the plan army "defend" plays long-range support as support (maneuver_defence SUPPORT_ROLE) unless its stance says not
    local cfg = {}
    if DefendPlan(plan) then cfg.SUPPORT_ROLE, cfg.MAX_GROUP_SPEED = true, 150 end
    -- HOME_DEFENCE (user 2026-10-26: the scouts were ignored by a minimum threat): every threat, however small, gets a unit
    if K.HOME_DEFENCE then cfg.MIN_UNIT_V, cfg.MIN_THREAT, cfg.SCOUT_V, cfg.MIN_RESPONDERS = 1, 1, 0, 1 end
    return cfg
end

local function EnsureMD()
    if MD then return MD end
    if not (MDm and ARMY and TM) then return nil end
    local plan = WG.Strategy:Plan()
    local cfg = MDBaseCfg(plan)
    for k, v in pairs((plan and plan.maneuver) or {}) do cfg[k] = v end
    MD = MDm.New{ ARMY = ARMY, teamID = myTeamID, mapX = Game.mapSizeX or 8192, mapZ = Game.mapSizeZ or 8192,
                  enemyBase = EnemyBase, contacts = function() return TM.Contacts() end, cfg = cfg,
                  blipValue = EI and EI.BlipValue or nil }
    return MD
end

-- Does this armed unit belong to the maneuver plan?  A unit whose stance behaviours include `shadow` stays with the behaviour host
-- (and is not in the blobs); any other armed ground unit becomes part of the blobs.
local function ManeuverTake(unitID, unitDefID, d)
    if not EnsureMD() then return false end
    local names = WG.Strategy:BehaviorsFor(unitDefID)
    for _, n in ipairs(names or {}) do
        if n == "shadow" then
            shadowUnits[unitID] = unitDefID
            if HOST then WG.Strategy:Assign(HOST, unitID, unitDefID) end
            return true
        end
    end
    if d.weapons and #d.weapons > 0 and not d.canFly and not IsScoutDef(unitDefID) then
        MDm.Add(MD, unitID, unitDefID)
        -- unit_runtime: support in the blobs gets no kite -- the blobs place it behind the screen and at range; a kite step and the
        -- blob's order fought over the unit (Sheldons were pulled back and forth)
        local u = MD.units[unitID]
        if HOST and not (u and u.support) then WG.Strategy:Assign(HOST, unitID, unitDefID) end
        return true
    end
    return false
end

-- A stance change that involves the maneuver plan (into it, out of it, or between two maneuver stances) RELEASES the army: every
-- ground combat unit, blob unit and shadow is forgotten by every controller and registered again exactly as a new unit would be
-- (UnitFinished), so the new stance's plan and behaviours take them -- blobs <-> click_army groups, a Rascal that shadowed becomes
-- a scout, a unit that gains a behaviour gets it.  Other stance changes (raid_open -> hold ...) are left as they were.
-- unit_runtime (user 2026-10-25: "the pull back should only apply to reinforcing units ... if a unit is attacking eco it should just keep
-- going, it is unlikely to make it out anyway"): on a pull-back (push / raid -> defend), a unit whose click_army group is ATTACKING the base
-- (state attack, a target -- eco / build power / the commander -- and the unit within COMMIT_R of it; not escaping) is COMMITTED: it is not
-- handed home, it FIGHTs at its target (RAID priority), and when that is gone it takes the nearest enemy eco within COMMIT_NEXT_R.
-- With nothing left it is registered again like a new unit.  Units fighting the army, walking, reinforcing go home as before.
local COMMIT = { R = 2000, NEXT_R = 3000, units = {} }        -- units[uid] = { defID, tx, tz, tid }
local function CommittedNow(uid)
    if not (CA and CA.GroupOf) then return nil end
    local g = CA.GroupOf(uid)
    if not (g and g.state == "attack" and g.target and g.engage ~= "escape") then return nil end
    local x, _, z = spGetUnitPosition(uid)
    if not x then return nil end
    local t = g.target
    if (x - t.x) ^ 2 + (z - t.z) ^ 2 > COMMIT.R * COMMIT.R then return nil end
    return { tx = t.x, tz = t.z, tid = t.uid }
end
local function UpdateCommitted(frame)
    if not next(COMMIT.units) or not ARMY then return end
    local targets = EI and EI.RaidTargets and EI.RaidTargets(frame) or {}
    for uid, c in pairs(COMMIT.units) do
        local x, _, z = spGetUnitPosition(uid)
        if not x then
            COMMIT.units[uid] = nil
        else
            if c.tid and not spGetUnitDefID(c.tid) and (x - c.tx) ^ 2 + (z - c.tz) ^ 2 < 250 * 250 then c.tid = nil end
            if not c.tid or not spGetUnitDefID(c.tid) then          -- the target is gone: the nearest enemy eco near it
                local best, bd
                for _, t in ipairs(targets) do
                    local d = (t.x - x) ^ 2 + (t.z - z) ^ 2
                    if d <= COMMIT.NEXT_R * COMMIT.NEXT_R and (not bd or d < bd) then best, bd = t, d end
                end
                if best then c.tx, c.tz, c.tid = best.x, best.z, best.uid else c.tid = nil end
            end
            if c.tid then
                ARMY.Claim(ARMY.PRIO.RAID, uid, { role = "COMMITTED", cmd = CMD_FIGHT, x = c.tx, z = c.tz }, frame)
            else                                                     -- nothing left to hit: back to the army like a new unit
                COMMIT.units[uid] = nil
                if ARMY.RoleOf(uid) == "COMMITTED" then ARMY.Release(uid) end
                widget:UnitFinished(uid, c.defID, myTeamID)
            end
        end
    end
end

local lastStance, lastManeuver = nil, false
NET.proxyArmy = { key = nil }      -- (NET fields, not locals: Install is at Lua's 200-local limit)
NET.proxyBorn = NET.proxyBorn or {}
-- BEHEMOTHS (user 2026-11-08: the proxy's T3 lab "just builds Behemoth (corjugg) that move commands towards the enemy base"; each as it is made): a
-- Behemoth from a proxy lab MOVEs toward the enemy's build power (role JUGG, RAID priority: click_army and area_defence leave it alone)
function NET.UpdateJuggs(frame)
    local jd = UnitDefNames and UnitDefNames[ROLES.Get("heavy_t3") or ""]
    if not (jd and ARMY) then return end
    local mb = WG and WG.MetalBot
    local bp = mb and mb.enemyBP
    local tx, tz
    if bp and bp.x then tx, tz = bp.x, bp.z elseif MM and MM.Ready and MM.Ready() then tx, tz = MM.Foe() end
    if not tx then return end
    local n = 0
    for uid in pairs(NET.proxyBorn) do
        local defID = Spring.GetUnitDefID(uid)
        if not defID then NET.proxyBorn[uid] = nil
        elseif defID == jd.id and not Spring.GetUnitIsBeingBuilt(uid) then
            NET.juggSeen = NET.juggSeen or {}
            if not NET.juggSeen[uid] then NET.juggSeen[uid] = true; Spring.Echo(string.format("[JUGG] %d:%02d Behemoth %d moves on the enemy's build power at %d,%d", math.floor(frame / 1800), math.floor(frame / 30) % 60, uid, tx, tz)) end
            ARMY.Claim(ARMY.PRIO.RAID, uid, { role = "JUGG", cmd = 10, x = tx, z = tz }, frame)
            n = n + 1
        end
    end
    if n > 0 and frame % 1800 == 0 then Spring.Echo(string.format("[JUGG] %d:%02d %d Behemoth(s) moving on %d,%d", math.floor(frame / 1800), math.floor(frame / 30) % 60, n, tx, tz)) end
    -- the proxy T2 lab's flak trucks (macro side crew.lua: made while the proxy loses cons / buildings to air) hold a ring round the proxy
    local fd = UnitDefNames[ROLES.Get("aa_flak_truck") or ""]
    local PB = WG and WG.ProxyBase
    if fd and PB and PB.x then
        local i = 0
        for uid in pairs(NET.proxyBorn) do
            if Spring.GetUnitDefID(uid) == fd.id and not Spring.GetUnitIsBeingBuilt(uid) then
                i = i + 1
                local a = i * 2.4
                local px, pz = PB.x + math.cos(a) * 350, PB.z + math.sin(a) * 350
                for k = 1, 12 do                                     -- (off the labs blueprint's spots: WG.ProxyBase.keepOut)
                    local inside = false
                    for _, c in ipairs(PB.keepOut or {}) do if (c.x - px) ^ 2 + (c.z - pz) ^ 2 < c.r * c.r then inside = true; break end end
                    if not inside then break end
                    a = a + 0.52
                    px, pz = PB.x + math.cos(a) * (350 + 30 * k), PB.z + math.sin(a) * (350 + 30 * k)
                end
                ARMY.Claim(ARMY.PRIO.RAID, uid, { role = "PROXY_AA", cmd = 10, x = px, z = pz }, frame)
            end
        end
    end
end

-- CAP (user 2026-11-08: "Have it self d figs, wasps, t1 mexs, any t1 units and just be super aggressive with units that exist.  At unit cap it is just
-- about throwing as much metal as possible at the enemy as quickly as possible ... just send everything not needed for defense"): while the macro side's
-- cap_mode.lua says WG.CapMode.on --
--   ATTACK: click_army launches at CAP_LAUNCH_AV with up to CAP_GROUPS groups, no hold-home / AA launch gate, no home garrison or home fighters;
--   CULL: until the free slots reach the cap mode's want (Dragons, the proxy), fighters, Wasps, Shurikens and T1 army are self-destructed (CAP_CULL a
--   tick, those in their countdown counted as freed); the proxy's own units (within CAP_PROXY_R of it) are left alone -- they hold it.
NET.cap = { pending = {}, saved = nil, culled = 0 }
function NET.CapStep(frame)
    local cm = WG and WG.CapMode
    local on = cm ~= nil and cm.on == true and frame - (cm.frame or -1e9) <= 300
    local C = NET.cap
    local clock = string.format("%d:%02d", math.floor(frame / 1800), math.floor(frame / 30) % 60)
    if on ~= (NET.capOn == true) then
        NET.capOn = on
        local keys = { "MAX_GROUPS", "LAUNCH_MIN_AV", "EARLY_LAUNCH", "LAUNCH_RATIO", "LAUNCH_FORCE_AV" }
        local mkeys = { "HOME_GROUND_MAX", "HOME_GROUND_MIN", "HOME_GROUND_SHARE", "HOME_FIGHTER_MIN", "HOME_FIGHTER_SHARE" }
        if on then
            C.saved = { ca = {}, mech = {} }
            if CA and CA.CFG then
                for _, k in ipairs(keys) do C.saved.ca[k] = CA.CFG[k] end
                CA.CFG.MAX_GROUPS, CA.CFG.LAUNCH_MIN_AV, CA.CFG.EARLY_LAUNCH = math.max(CA.CFG.MAX_GROUPS or 2, 8), 600, nil
                CA.CFG.LAUNCH_RATIO, CA.CFG.LAUNCH_FORCE_AV = 0, 600
            end
            for _, k in ipairs(mkeys) do C.saved.mech[k] = MECH[k]; MECH[k] = 0 end
            Spring.Echo(string.format("[CAP] %s unit side ON: everything attacks (up to 8 groups from 600 value, no home garrison); fighters, Wasps, Shurikens and T1 army are culled to keep %d slots free", clock, cm.want or 0))
        elseif C.saved then
            if CA and CA.CFG then for _, k in ipairs(keys) do CA.CFG[k] = C.saved.ca[k] end end
            for _, k in ipairs(mkeys) do MECH[k] = C.saved.mech[k] end
            C.saved = nil
            Spring.Echo(string.format("[CAP] %s unit side off", clock))
        end
    end
    if not on then return end
    local inFlight = 0
    for uid, f in pairs(C.pending) do
        if not Spring.GetUnitDefID(uid) then C.pending[uid] = nil; C.culled = C.culled + 1
        elseif frame - f > 450 then C.pending[uid] = nil
        else inFlight = inFlight + 1 end
    end
    local need = (cm.want or 0) - (cm.free or 0) - inFlight
    if need <= 0 then return end
    local PB = WG and WG.ProxyBase
    local pr2 = (PB and PB.x) and 1500 * 1500 or nil
    local names = {}
    for _, role in ipairs({ "stunner", "raider" }) do local d = UnitDefNames[ROLES.Get(role) or ""]; if d then names[d.id] = true end end
    local cands = {}
    for _, uid in ipairs(Spring.GetTeamUnits(myTeamID) or {}) do
        local defID = Spring.GetUnitDefID(uid)
        local d = defID and UnitDefs[defID]
        if d and not C.pending[uid] and not d.isBuilder and (d.speed or 0) > 0 and not (d.customParams and d.customParams.iscommander)
           and not Spring.GetUnitIsBeingBuilt(uid) then
            local rank
            if d.canFly and UQ.is_dedicated_aa(defID) then rank = 1                                 -- fighters
            elseif names[defID] then rank = 2                                                       -- Wasps, Shurikens
            elseif not d.canFly and UQ.has_weapons(defID) and (tonumber((d.customParams or {}).techlevel) or 1) <= 1 then rank = 3   -- T1 army
            end
            if rank and pr2 then
                local x, _, z = Spring.GetUnitPosition(uid)
                if x and (x - PB.x) ^ 2 + (z - PB.z) ^ 2 <= pr2 then rank = nil end               -- (the proxy's own: they hold it)
            end
            if rank then cands[#cands + 1] = { uid = uid, rank = rank, v = (d.metalCost or 0) } end
        end
    end
    table.sort(cands, function(a, b) if a.rank ~= b.rank then return a.rank < b.rank end return a.v < b.v end)
    local n = 0
    for _, c in ipairs(cands) do
        if n >= math.min(need, K.CAP_CULL or 25) then break end
        Spring.GiveOrderToUnit(c.uid, 65, {}, {})                   -- CMD.SELFD (once: a second order would cancel it)
        C.pending[c.uid] = frame
        n = n + 1
    end
    if n > 0 and frame - (C.logF or -1e9) >= 600 then
        C.logF = frame
        Spring.Echo(string.format("[CAP] %s %d free of %d wanted: %d unit(s) self-destructing (%d candidates; %d culled so far)", clock, cm.free or 0, cm.want or 0, n, #cands, C.culled))
    end
end

-- LRPC SCOUTS (user 2026-11-08: "the lrpcs did not know what to shoot.  Have a wave of 10 t2 air scouts every 90 seconds or so just so they can update
-- what is actually there"): while the proxy has guns (WG.ProxyBase.lrpc / calamity; the macro side keeps the Condors stocked), every Condor flies out
-- together every 90 s, spread on a ring round the enemy's build power (role LRPC_SCOUT, RAID priority), and waits at the proxy between waves.
NET.lsc = { st = {}, waveF = -1e9 }
function NET.LrpcScouts(frame)
    local PB = WG and WG.ProxyBase
    -- the proxy air lab's scouts (user 2026-11-08: "a t2 air lab that makes a scout every 30 seconds to get vision"): each orbits the enemy's build power
    -- on a 1200 ring, moving on round it (RAID priority, role LRPC_SCOUT) until it dies
    do
        local sd = UnitDefNames[ROLES.Get("scout_air") or ""]
        local mbs = WG and WG.MetalBot
        local bps = mbs and mbs.enemyBP
        -- (user 2026-11-08: "You want the scouts to try and get vision in range of the lrpcs, and check where they are firing": each scout flies to one
        -- of the spots the guns are firing at (lrpc_fire TargetPoints), the next one every 20 s; with nothing being fired at, the ring)
        local pts = NET.lf and NET.lf.TargetPoints and NET.lf.TargetPoints() or {}
        if sd and bps and bps.x and ARMY then
            local i = 0
            for uid in pairs(NET.proxyBorn) do
                if Spring.GetUnitDefID(uid) == sd.id and not Spring.GetUnitIsBeingBuilt(uid) then
                    i = i + 1
                    local x, z
                    if #pts > 0 then
                        local p = pts[(uid + math.floor(frame / 600)) % #pts + 1]
                        x, z = p.x, p.z
                    else
                        local a = (uid % 17) * 0.37 + frame / 30 * 0.05
                        x, z = bps.x + math.cos(a) * 1200, bps.z + math.sin(a) * 1200
                    end
                    ARMY.Claim(ARMY.PRIO.RAID, uid, { role = "LRPC_SCOUT", cmd = 10, x = x, z = z }, frame)
                end
            end
        end
    end
    if not (PB and PB.x and ((PB.lrpc or 0) + (PB.calamity or 0)) > 0) then return end
    local d = UnitDefNames[ROLES.Get("radar_plane") or ""]
    local mb = WG and WG.MetalBot
    local bp = mb and mb.enemyBP
    if not (d and bp and bp.x and ARMY) then return end
    local L = NET.lsc
    local mine = {}
    for _, uid in ipairs(Spring.GetTeamUnits(myTeamID) or {}) do
        if Spring.GetUnitDefID(uid) == d.id and not Spring.GetUnitIsBeingBuilt(uid) then mine[#mine + 1] = uid end
    end
    for uid in pairs(L.st) do if not Spring.GetUnitDefID(uid) then L.st[uid] = nil end end
    if not L.firstF and #mine > 0 then L.firstF, L.waveF = frame, frame - 90 * 30 end        -- (the first wave: 5 up, or 3 minutes after the first)
    if (#mine >= 5 and frame - L.waveF >= 90 * 30) or (#mine > 0 and frame - L.waveF >= 180 * 30) then      -- (a wave, not one at a time)
        L.waveF = frame
        table.sort(mine)
        for i, uid in ipairs(mine) do
            local a = i * 2 * math.pi / #mine
            L.st[uid] = { x = bp.x + math.cos(a) * 1200, z = bp.z + math.sin(a) * 1200 }
        end
        Spring.Echo(string.format("[LRPC] %d:%02d scout wave: %d Condor(s) over the enemy's build power at %d,%d", math.floor(frame / 1800), math.floor(frame / 30) % 60, #mine, bp.x, bp.z))
    end
    for _, uid in ipairs(mine) do
        local st = L.st[uid]
        local x, _, z = Spring.GetUnitPosition(uid)
        if st and x and (x - st.x) ^ 2 + (z - st.z) ^ 2 < 350 * 350 then L.st[uid], st = nil, nil end      -- (over its point: back to the proxy)
        if st then ARMY.Claim(ARMY.PRIO.RAID, uid, { role = "LRPC_SCOUT", cmd = 10, x = st.x, z = st.z }, frame)
        else ARMY.Claim(ARMY.PRIO.RAID, uid, { role = "LRPC_SCOUT", cmd = 10, x = PB.x, z = PB.z }, frame) end
    end
end

function NET.UpdateProxyArmy(frame)
    local proxyArmy = NET.proxyArmy
    local P = K.PROXY_ARMY
    if not (P and CA and CA.Retask) then return end
    NET.UpdateJuggs(frame)
    local PB = WG and WG.ProxyBase
    local mb = WG and WG.MetalBot
    if PB and PB.x then
        local key = PB.key or 0
        if proxyArmy.key ~= key then
            proxyArmy.key = key
            local ax, az = 1, 0
            local bp = mb and mb.enemyBP
            if bp and bp.x then
                local dx, dz = bp.x - PB.x, bp.z - PB.z
                local d = math.sqrt(dx * dx + dz * dz)
                if d > 1 then ax, az = dx / d, dz / d end
            end
            -- (to the STAGE first, if the macro side has one: they wait out of sight until GO, then move onto the spot -- CA.ProxyGo below)
            local tx, tz = PB.x, PB.z
            if PB.stage and not PB.go then tx, tz = PB.stage.x, PB.stage.z end
            CA.Retask(frame, (type(P) == "table" and P.GROUPS) or 2, tx, tz, ax, az, "proxy base, " .. tostring(PB.state) .. (PB.stage and not PB.go and " (to the stage)" or ""))
            proxyArmy.go = PB.go or not PB.stage
        end
        if PB.go and not proxyArmy.go then
            proxyArmy.go = true
            if CA.ProxyGo then CA.ProxyGo(frame, PB.x, PB.z) end
        end
        if CA.SetProxyLine then CA.SetProxyLine(math.min((PB.front or 0) + 300, 2200)) end   -- the proxy groups' line: 300 past the static's front edge (2200 at most)
        -- clear: a proxy group is at the spot (the first one there is enough: eco_sim 2026-11-08, the second walked 113 s) and no proxy group there
        -- has seen an enemy at it for clearS seconds
        local gs = CA.ProxyGroups()
        local clearS, arrived, n, v = nil, false, 0, 0
        for _, g in ipairs(gs) do
            n, v = n + g.n, v + g.value
            if g.arrivedF then
                arrived = true
                local s = g.clearSince and (frame - g.clearSince) / 30 or 0
                clearS = clearS and math.min(clearS, s) or s
            end
        end
        if mb then mb.proxyArmy = { key = key, groups = #gs, n = n, value = v, arrived = arrived, clearS = arrived and (clearS or 0) or 0, frame = frame } end
        -- the base holds on its own: its T2 static stands and its threats have been covered for RELEASE_S -> the groups raid again
        local rs = type(P) == "table" and P.RELEASE_STATIC
        if rs and #gs > 0 then
            local pd = mb and mb.defence and mb.defence.proxy
            local ok = (PB.static or 0) >= rs and (not pd or (pd.threats or 0) == 0 or (pd.margin or 0) >= 1.5)
            if ok then proxyArmy.okF = proxyArmy.okF or frame else proxyArmy.okF = nil end
            if proxyArmy.okF and frame - proxyArmy.okF >= ((P.RELEASE_S or 120) * 30) then
                CA.ReleaseProxy(frame, string.format("the proxy holds on its own: %d T2 defences, covered %ds", PB.static or 0, math.floor((frame - proxyArmy.okF) / 30)), true)
                proxyArmy.okF, proxyArmy.released = nil, key
            end
        end
        -- MORE (user 2026-11-08: "keep pulling raid groups in as needed to defend ... it can pull units from the main base to help get it online even after it
        -- has landed"): the proxy's threats not covered (area_defence's proxy margin < 1) for MORE_S -> one more raid group (up to MAX_GROUPS) and new
        -- units until the proxy groups are worth COVER x the threat (at least WANT_AV); again every MORE_EVERY_S while it lasts
        local pd = mb and mb.defence and mb.defence.proxy
        local short = pd and (pd.threats or 0) > 0 and (pd.margin or 99) < 1
        if short then proxyArmy.shortF = proxyArmy.shortF or frame else proxyArmy.shortF = nil end
        local T = type(P) == "table" and P or {}
        if proxyArmy.shortF and frame - proxyArmy.shortF >= (T.MORE_S or 15) * 30 and frame - (proxyArmy.moreF or -1e9) >= (T.MORE_EVERY_S or 60) * 30 then
            proxyArmy.moreF = frame
            local want = math.max(T.WANT_AV or 6000, (T.COVER or 1.5) * (pd.value or 0))
            CA.ProxyMore(frame, math.min(T.MAX_GROUPS or 4, #gs + 1), want,
                string.format("the proxy's threats (%.0f) are not covered: margin %.2f for %ds", pd.value or 0, pd.margin or 0, math.floor((frame - proxyArmy.shortF) / 30)))
        end
    elseif proxyArmy.key then
        proxyArmy.key = nil
        CA.ReleaseProxy(frame, "the proxy base is gone")
        if mb then mb.proxyArmy = nil end
    end
end

local function StanceHandover(frame)
    local name = WG and WG.Strategy and WG.Strategy.Name and WG.Strategy:Name()
    if name and push.on then name = name .. "+" .. push.mode end    -- unit_runtime: defend <-> push / raid hands the army over like a stance change
    if not name or name == lastStance then return end
    local prev, was, now = lastStance, lastManeuver, ManeuverPlan()
    lastStance, lastManeuver = name, now
    if MD and MDm.Reconfigure then                    -- the new stance's own maneuver settings (ring distance ...)
        local plan = WG.Strategy:Plan()
        MDm.Reconfigure(MD, MDBaseCfg(plan), plan and plan.maneuver)
    end
    if not now and WG and WG.MetalBot then WG.MetalBot.blobs = nil end
    if prev == nil or not (was or now) then return end
    local list = {}
    for uid, defID in pairs(combatUnits) do
        local d = UnitDefs[defID]
        if d and not d.canFly then list[uid] = defID end
    end
    if MD then for uid, u in pairs(MD.units) do list[uid] = u.defID end end
    for uid, defID in pairs(shadowUnits) do list[uid] = defID end
    -- RAID_SQUAD: raiders already out in click_army groups stay out (up to N): they are not handed to the blobs, so a stance change does not pull a raid group home
    if K.RAID_SQUAD and now and CA and CA.InGroup then
        local raider, kept = ROLES.Get("raider_veh"), 0
        for uid in pairs(NET.sq.units) do if spGetUnitDefID(uid) then kept = kept + 1 end end
        for uid, defID in pairs(list) do
            if kept >= (K.RAID_SQUAD.N or 5) then break end
            local d = UnitDefs[defID]
            if d and d.name == raider and spGetUnitDefID(uid) and CA.InGroup(uid) then
                NET.sq.units[uid] = true; list[uid] = nil; kept = kept + 1
            end
        end
    end
    -- RAID_CARRY (user 2026-10-29, the BM_akumar6 game: every push was pulled home halfway across the map by a stance flip to hold and killed
    -- nothing; "never fully recall a raid, it is more how real people play"): a stance change into the maneuver plan leaves EVERY unit of an
    -- attacking click_army group with click_army (the RAID_SQUAD path, any unit type, no limit).  The group plays on -- its own retreat /
    -- escape / spent rules still apply -- and its units stay raiders until they die, like a released raid section.  Needs RAID_SQUAD.
    if K.RAID_CARRY and K.RAID_SQUAD and now and CA and CA.IsRaiding then
        local nCarry = 0
        for uid in pairs(list) do
            if spGetUnitDefID(uid) and CA.IsRaiding(uid) then
                NET.sq.units[uid], NET.sq.carry[uid] = true, true
                list[uid] = nil
                nCarry = nCarry + 1
            end
        end
        if nCarry > 0 then
            Spring.Echo(string.format("[UnitCtrl] %d:%02d stance %s -> %s: %d raiding units keep going (RAID_CARRY)",
                math.floor(frame / 1800), math.floor(frame / 30) % 60, tostring(prev), name, nCarry))
        end
    end
    -- unit_runtime: a "raid" leaves a garrison (plan.push.keep, the slowest units) in the blobs; it is not handed to click_army
    local garrison = {}
    if push.mode == "raid" and MD then
        local plan = WG.Strategy:Plan()
        local keep = (plan and plan.push and plan.push.keep) or 0.25
        local ids = {}
        for uid, defID in pairs(list) do if spGetUnitDefID(uid) then ids[#ids + 1] = { uid = uid, sp = (UnitDefs[defID] or {}).speed or 0 } end end
        table.sort(ids, function(a, b) if a.sp ~= b.sp then return a.sp < b.sp end return a.uid < b.uid end)
        for i = 1, math.floor(#ids * keep) do garrison[ids[i].uid] = true end
    end
    -- user 2026-10-26: a raid at the base always keeps its responders.  Blob units sent out against an intruder group are not handed to
    -- click_army when the army goes out (push / raid, or a push stance): they stay blob units and finish the job (the game log: a push
    -- started 45 s after a pull-back and took the units that were defending).
    local nResp = 0
    if MD then
        for uid, r in pairs(MD.responding) do
            if r.state == "out" and MD.units[uid] and not garrison[uid] and spGetUnitDefID(uid) then garrison[uid] = true; nResp = nResp + 1 end
        end
    end
    -- a pull-back (out -> the maneuver blobs): units attacking the base stay committed (COMMIT above)
    local nCommit = 0
    if now and not was and DefendPlan(WG.Strategy:Plan()) then
        for uid, defID in pairs(list) do
            local c = spGetUnitDefID(uid) and CommittedNow(uid)
            if c then
                c.defID = defID
                COMMIT.units[uid] = c
                list[uid] = nil
                combatUnits[uid], musterPool[uid] = nil, nil
                ARMY.Claim(ARMY.PRIO.RAID, uid, { role = "COMMITTED", cmd = CMD_FIGHT, x = c.tx, z = c.tz }, frame)
                nCommit = nCommit + 1
            end
        end
        if nCommit > 0 then
            Spring.Echo(string.format("[UnitCtrl] %d:%02d pull-back: %d units attacking the base keep going (committed)",
                math.floor(frame / 1800), math.floor(frame / 30) % 60, nCommit))
        end
    end
    local n = 0
    for uid, defID in pairs(list) do
        if garrison[uid] and MD.units[uid] then
            if ARMY then ARMY.Release(uid) end                    -- stays a blob unit; MD claims it again
        elseif garrison[uid] then
            combatUnits[uid] = nil
            if ARMY then ARMY.Release(uid) end
            MDm.Add(MD, uid, defID)
        elseif spGetUnitDefID(uid) then
            n = n + 1
            combatUnits[uid], homeGuards[uid], musterPool[uid], antiRaid[uid], shadowUnits[uid] = nil, nil, nil, nil, nil
            scoutUnits[uid], responding[uid] = nil, nil
            if MD then MDm.Remove(MD, uid) end
            if RESP then RESP.Forget(uid) end
            if HOST then HOST:Remove(uid) end
            if ARMY then ARMY.Release(uid) end
            if NET.sq.carry[uid] then NET.sq.units[uid], NET.sq.carry[uid] = nil, nil end   -- a carried raider no longer raiding: back to the plan
            widget:UnitFinished(uid, defID, myTeamID)
        end
    end
    Spring.Echo(string.format("[UnitCtrl] %d:%02d stance %s -> %s: %d units released to the %s plan%s", math.floor(frame / 1800),
        math.floor(frame / 30) % 60, prev, name, n, now and "maneuver" or "click_army",
        nResp > 0 and string.format(" (%d stay to answer a raid)", nResp) or ""))
end

local function StaysHome(unitDefID)
    if not UQ then return true end
    if IsGroundDef(unitDefID) then
        -- The new unit is not in combatUnits yet, hence the +1.
        local home, all = CountHome(IsGroundDef)
        -- HOME_DEFENCE: every early ground unit stays home (up to EARLY_MAX): they are the defence, not an attack group
        local HC = K.HOME_DEFENCE
        if HC and HC.EARLY_UNTIL and Spring.GetGameFrame() < HC.EARLY_UNTIL and home < (HC.EARLY_MAX or 10) then return true end
        return home < GroundGarrison(all + 1)
    end
    local count = CountHome
    if UQ.is_dedicated_aa(unitDefID) then
        local home, all = count(UQ.is_dedicated_aa)
        return home < math.max(MECH.HOME_FIGHTER_MIN, math.ceil(all * MECH.HOME_FIGHTER_SHARE))
    end
    -- Shurikens are home defence: never raiders, never sent to the line.
    local ud = UnitDefs[unitDefID]
    if RG and ud and RG.NEVER_RAID[ud.name] then return true, true end
    -- RAID_BOT: Shurikens are a standing home force that answers raids (raid_group, which held this rule, is not loaded)
    if ud and ud.name == "corbw" then return true, true end
    if RG and RG.IsRaiderDef(unitDefID) then
        local home, all = count(RG.IsRaiderDef)
        local want = math.min(MECH.ANTI_RAID_MAX,
            math.max(MECH.ANTI_RAID_MIN, math.ceil(all * MECH.ANTI_RAID_SHARE)))
        return home < want, true
    end
    return false
end

function widget:UnitFinished(unitID, unitDefID, teamID)
    if teamID ~= myTeamID then return end
    if NET.lf then NET.lf.OnFinished(unitID, unitDefID) end             -- LRPC: a Basilisk joins the gun line
    local d = UnitDefs[unitDefID]
    if not d or d.isFactory then return end
    if NET.spy and NET.spy.Take(unitID, unitDefID) then return end     -- SPY_BOMB: a spy bot is a "builder" too (it builds nothing), so before the builder early-out
    -- Rez bots are builders, so this has to come before the builder early-out.
    if d.isBuilder then
        -- Rez bots belong to the slow group (slow_front.lua), not to rez_crew; with HUMAN_SLOW nothing orders them.
        if RC and RC.IsRezDef(unitDefID) then
            if SF and not HUMAN_SLOW then SF.Add(unitID, "rez")
            else RC.Add(unitID) end         -- RAID_BOT: no slow group, rez_crew trails the army
            return
        end
        return
    end
    if not d.speed or d.speed <= 0 then return end
    if d.name == "cormabm" then                     -- Savior (mobile anti-nuke): stays by the lab, defense_crew stockpiles it
        if NET.ag then NET.ag.Offer(unitID, unitDefID) end     -- SUPPORT antinuke: or it walks with a group (defense_crew still stockpiles it)
        return
    end
    if (d.transportCapacity or 0) > 0 then return end   -- an air transport belongs to whoever ordered it (line_transition nano_cols/ferry.lua via air_transport.lua), not the army
    if d.name == "corcrwh" and WG and WG.SinkLabs then   -- SINK on: the stance's extras give the Dragon its behaviours
        SINK_EXTRAS[unitID] = true
        if HOST and WG.Strategy then WG.Strategy:Assign(HOST, unitID, unitDefID) end
        return
    end
    if NET.sw and NET.sw.Take(unitID, unitDefID) then return end     -- SCOUT_WING: a scout lab's unit is the wing's, before PICKET / scout_net
    if RADAR_PLANE_NAMES[d.name] then radarPlanes[unitID] = true; return end
    if K.PICKET and d.name == ROLES.Get("scout_air") and NET.pk.Take(unitID) then return end     -- PICKET (below) before the scout jobs
    if UQ and UQ.is_bomber(unitDefID) then bombers[unitID] = true; return end
    if NET.kid and NET.kid.Offer(unitID, unitDefID) then return end    -- KIDNAP: a Shuriken over area_defence's HOME_SHURI joins the kidnap pack
    if NET.anc and NET.anc.Take(unitID, unitDefID) then return end     -- ANCHORS: a threatened spine block's anchor (before the wall takes Pounders)
    if NET.ad and NET.ad.Offer(unitID, unitDefID) then return end      -- AREA_DEFENCE: Pounders / Tzars to the wall, Shurikens / Wasps to the air squad

    if IsCommander(unitDefID) then
        if not baseX then
            local x, _, z = spGetUnitPosition(unitID)
            if x then
                baseX, baseZ = x, z
                if MM then MM.SetHome(x, z) end
                InitContactLine()
            end
        end
        return
    end

    -- unit_runtime: ground AA first -- the maneuver blobs and the slow group (Lashers) used to take it, and then it was never AA
    if GROUND_AA.NAMES[d.name] then
        local n, screen = 0, 0
        for uid, role in pairs(GROUND_AA.units) do
            if spGetUnitDefID(uid) then n = n + 1; if role == "screen" then screen = screen + 1 end
            else GROUND_AA.units[uid] = nil end
        end
        local want = math.min(GROUND_AA.SCREEN_MAX, math.max(GROUND_AA.SCREEN_MIN, math.ceil((n + 1) * GROUND_AA.SCREEN_FRAC)))
        if NET.ad then want = want + NET.ad.HomeAAWant() end     -- AREA_DEFENCE: the checklist's air row asks for more base AA
        -- SUPPORT aa: once the base screen has its share, the groups' AA elements are filled before the shared escort
        -- a raid group held for its AA (mb.supportHold, launchGate): the element takes the unit before the base screen does
        local hold = WG and WG.MetalBot and WG.MetalBot.supportHold
        local holding = hold ~= nil and Spring.GetGameFrame() - (hold.frame or -1e9) <= 150
        -- SUPPORT_FIRST (2026-11-01): the elements before the base screen once the screen has its minimum, and no stance behaviour (range_kite) for an
        -- element's AA: it gets MOVE orders and air targets only ("Whistlers should always move commands not fight")
        local first = K.SUPPORT_FIRST and screen >= GROUND_AA.SCREEN_MIN
        if (screen >= want or holding or first) and NET.ag and NET.ag.Offer(unitID, unitDefID) then
            if HOST and WG and WG.Strategy and not K.SUPPORT_FIRST then WG.Strategy:Assign(HOST, unitID, unitDefID) end
            return
        end
        if NET.ag and NET.ag.NoteBypass then NET.ag.NoteBypass(unitDefID) end
        GROUND_AA.units[unitID] = (screen < want) and "screen" or "escort"
        -- user 2026-10-28: the stance's behaviours for a Lasher too (range_kite: "they just sit in the base doing nothing"); the AA post
        -- keeps its claim, the behaviour steps the unit back when a ground enemy is inside its range and holds it for the step
        if HOST and WG and WG.Strategy then WG.Strategy:Assign(HOST, unitID, unitDefID) end
        return
    end

    -- SUPPORT: a support element (the spam lab's Grunts, a jammer ...) before the garrison, the maneuver blobs and the slow group take the unit
    if NET.ag and NET.ag.Offer(unitID, unitDefID) then return end

    -- SPINE_GARRISON: the first N Pounders stay as the spine's garrison.  This must come before the maneuver blobs and the slow group, which take every Pounder
    -- (the first real game: 6 Pounders built, garrison 0 / 6 all game)
    do
        local SG = K.SPINE_GARRISON
        if SG and d.name == ROLES.Get("pounder") and d.weapons and #d.weapons > 0 and NET.gar.Count() < (SG.N or 6) then
            NET.gar.units[unitID] = true
            NET.gar.made = (NET.gar.made or 0) + 1      -- ever made: the labs' 'garrison' want counts orders against it
            combatUnits[unitID] = unitDefID
            homeGuards[unitID] = true
            if HOST and WG and WG.Strategy then WG.Strategy:Assign(HOST, unitID, unitDefID) end
            return
        end
    end

    if ManeuverPlan() and ManeuverTake(unitID, unitDefID, d) then return end

    -- Lashers and Pounders are never registered with the army/guard/retreat/respond/muster controllers:
    -- they are the slow group, played by slow_front.lua (or by a player when HUMAN_SLOW).
    if SLOW_KIND[d.name] then
        if SF and not HUMAN_SLOW then SF.Add(unitID, SLOW_KIND[d.name]) end
        if HOST and WG and WG.Strategy then WG.Strategy:Assign(HOST, unitID, unitDefID) end
        return
    end


    if IsRadarUnitDef(unitDefID) then
        NET.radars[unitID] = unitDefID
    elseif IsScoutDef(unitDefID) then
        scoutUnits[unitID] = unitDefID
    elseif d.weapons and #d.weapons > 0 then
        local home, isRaider = StaysHome(unitDefID)
        combatUnits[unitID] = unitDefID
        -- RAID_BOT: the stance's behaviours (range_kite, kite) for every combat unit, not just the old slow kinds
        if HOST and WG and WG.Strategy then WG.Strategy:Assign(HOST, unitID, unitDefID) end
        if home then
            homeGuards[unitID] = true
            if isRaider then antiRaid[unitID] = true end
        else
            musterPool[unitID] = Spring.GetGameFrame()
        end
    end
end

function widget:UnitDamaged(unitID, unitDefID, unitTeam, damage, paralyzer,
                            weaponDefID, projectileID, attackerID, attackerDefID)
    if LF and unitTeam ~= myTeamID then LF.OnEnemyDamaged(attackerID, unitDefID) end
    if SN and unitTeam == myTeamID and attackerID and (scoutUnits[unitID] or NET.radars[unitID]) then
        local ux, _, uz = spGetUnitPosition(unitID)
        if ux then SN.OnHurt(unitID, ux, uz, Spring.GetGameFrame()) end
    end
    if not TM or unitTeam ~= myTeamID then return end
    if TL then TL.OnDamaged(unitID, unitDefID, damage, weaponDefID, projectileID,
                            attackerID, attackerDefID, Spring.GetGameFrame()) end
    local t0, m0
    if NET.prof then t0, m0 = NET.ProfBegin() end
    TM.OnDamaged(unitID, unitDefID, damage, weaponDefID, projectileID,
                 attackerID, attackerDefID, Spring.GetGameFrame())
    if t0 then NET.ProfEnd("dmg/threat_map", t0, m0) end
end

function widget:UnitDestroyed(unitID, unitDefID, teamID, attackerID, attackerDefID, attackerTeam)
    if NET.dl then NET.Safe("death_ledger", NET.dl.OnDestroyed, unitID, unitDefID, teamID, attackerID, attackerDefID, attackerTeam, Spring.GetGameFrame()) end
    if NET.sw and teamID == myTeamID then NET.sw.Lost(unitID) end     -- SCOUT_WING
    if teamID == myTeamID then                                          -- KIDNAP / SPY_BOMB: their units
        if NET.kid then NET.Safe("kidnap", NET.kid.OnDestroyed, unitID, teamID) end
        if NET.spy then NET.Safe("spy_bomb", NET.spy.OnDestroyed, unitID) end
    end
    if NET.sr and teamID == myTeamID and attackerTeam and attackerTeam ~= myTeamID then          -- SAFE_ROUTE: where we lose units is dangerous
        local x, _, z = Spring.GetUnitPosition(unitID)
        local d = UnitDefs[unitDefID]
        if x and d then NET.sr.NoteDeath(x, z, (d.metalCost or 0) + (d.energyCost or 0) / 70, d.canFly, Spring.GetGameFrame()) end
    end
    if NET.lf then                                                     -- LRPC: a gun lost / a target seen dying
        if teamID == myTeamID then NET.lf.OnDestroyed(unitID) elseif NET.kc then NET.kc.OnDestroyed(unitID) end
    end
    if NET.ad then                                                     -- AREA_DEFENCE: its losses, and what its units killed
        if teamID == myTeamID then NET.ad.OnDestroyed(unitID, unitDefID)
        elseif attackerTeam == myTeamID and attackerID then NET.ad.NoteKill(attackerID, unitDefID) end
    end
    -- unit_runtime: the ground army's own trade (GroundTrade)
    do
        local f = Spring.GetGameFrame()
        local d = UnitDefs[unitDefID]
        local v = d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
        local function Out(uid) return uid ~= nil and (COMMIT.units[uid] ~= nil or (CA ~= nil and CA.InGroup ~= nil and CA.InGroup(uid))) end
        if teamID == myTeamID then
            if IsGroundArmy(unitDefID) and attackerTeam and attackerTeam ~= myTeamID and Out(unitID) then NoteGroundTrade(f, 0, v) end
        elseif attackerTeam == myTeamID and IsGroundArmy(attackerDefID) and Out(attackerID) then
            NoteGroundTrade(f, v, 0)
        end
        -- av_rates: every armed enemy unit we kill (the enemy's reinforcement rate = change in the scouted value + what we killed)
        if NET.av.t and teamID ~= myTeamID and attackerTeam == myTeamID and d and not d.isBuilder and (d.weapons and #d.weapons > 0) and (d.speed or 0) > 0 then
            NET.av.mod.NoteKill(NET.av.t, f, v)
        end
    end
    -- our air unit shot down by an enemy fighter (armed air that is not a bomber): the labs answer with fighters
    if teamID == myTeamID and attackerID and UQ and UQ.is_air(unitDefID) then
        local ad = spGetUnitDefID(attackerID)
        if ad and UQ.is_air(ad) and UQ.can_hit_air(ad) and not UQ.is_bomber(ad) then
            if RESP then RESP.NoteAirLoss(Spring.GetGameFrame()) end
        end
    end
    if TM then
        if TL then TL.OnUnitDestroyed(unitID, unitDefID, teamID == myTeamID,
                                      Spring.GetGameFrame(), attackerID) end
        TM.OnUnitDestroyed(unitID, unitDefID, teamID == myTeamID,
                           Spring.GetGameFrame(), attackerID)
    end
    if SN and teamID == myTeamID and (scoutUnits[unitID] or NET.radars[unitID] or radarPlanes[unitID]) then
        local ux, _, uz = spGetUnitPosition(unitID)
        if ux and attackerID then SN.OnLost(unitID, ux, uz, Spring.GetGameFrame()) else SN.Forget(unitID) end
    end
    -- RAID_BOT: the air trade (air superiority): enemy armed air we killed, any air unit of ours lost
    if UQ and unitDefID and UQ.is_air(unitDefID) then
        local f = Spring.GetGameFrame()
        if teamID == myTeamID then
            airLossLog[#airLossLog + 1] = { f = f, v = UQ.metal_cost(unitDefID) or 0 }
        elseif UQ.has_weapons(unitDefID) and myAllyID and Spring.GetUnitAllyTeam and Spring.GetUnitAllyTeam(unitID) ~= myAllyID then
            airKillLog[#airKillLog + 1] = { f = f, v = UQ.metal_cost(unitDefID) or 0 }
        end
    end
    NET.radars[unitID]    = nil
    combatUnits[unitID]   = nil
    shadowUnits[unitID]   = nil
    if MD then MDm.Remove(MD, unitID) end
    SINK_EXTRAS[unitID]   = nil
    scoutUnits[unitID]    = nil
    musterPool[unitID]    = nil
    responding[unitID]    = nil
    homeGuards[unitID]    = nil
    NET.gar.units[unitID] = nil
    radarPlanes[unitID]   = nil
    bombers[unitID]       = nil
    antiRaid[unitID]      = nil
    GROUND_AA.units[unitID] = nil
    if NET.ag then NET.ag.OnDestroyed(unitID) end
    if RESP then RESP.Forget(unitID) end
    if unitID == commanderID then commanderID = nil end
    if SP then SP.Forget(unitID) end
    if RG then RG.OnDestroyed(unitID) end
    if RC then RC.Remove(unitID) end
    if SF then SF.Remove(unitID) end
    if HOST then HOST:Remove(unitID) end
    if LF then LF.OnDestroyed(unitID) end
    linePulled[unitID] = nil
    if CA then
        local ux, _, uz = spGetUnitPosition(unitID)
        CA.OnDestroyed(unitID, unitDefID, teamID == myTeamID, Spring.GetGameFrame(), ux, uz)
    end
    if AW then
        local ux, _, uz = spGetUnitPosition(unitID)
        AW.OnDestroyed(unitID, unitDefID, teamID == myTeamID, Spring.GetGameFrame(), ux, uz)
    end
    if BR and brUsed then     -- unit_runtime: the bombing run's losses and kills
        local ux, _, uz = spGetUnitPosition(unitID)
        BR.OnDestroyed(unitID, unitDefID, teamID == myTeamID, Spring.GetGameFrame(), ux, uz)
    end
    if EI and teamID ~= myTeamID then EI.OnDestroyed(unitID) end
end

-- One-shot check that the shared geometry and unit-stat helpers agree with the
-- game.  Travel frames are printed for the units that actually kill this bot, at
-- THIS match's spawn distance -- arrival times differ by ~18% between cross and
-- in-line spawns, so a deadline copied from one run as a frame number is wrong on
-- most others.
local geomEchoed = false
local function EchoGeometry()
    if geomEchoed or not MM or not UQ or not MM.Ready() then return end
    geomEchoed = true

    local mx, mz = MM.MapSize()
    local hx, hz = MM.Home()
    local fx, fz = MM.Foe()
    local ax, az = MM.Axis()
    Spring.Echo(string.format(
        "[UC/geom] map %dx%d home %d,%d foe %d,%d (%s) dist %d axis %.2f,%.2f",
        mx, mz, hx, hz, fx, fz, MM.FoeSource(), MM.Dist(), ax, az))
    Spring.Echo(string.format(
        "[UC/geom] halfplane home=%s foe=%s mid=%s (expect true/false/true)",
        tostring(MM.IsOurHalf(hx, hz)), tostring(MM.IsOurHalf(fx, fz)),
        tostring(MM.IsOurHalf(select(1, MM.Mid()), select(2, MM.Mid())))))

    -- Everything corvp can build, plus the units that actually kill this bot.
    local probe = {"corbw", "corveng", "corshad", "corape"}
    local vp = UnitDefNames and UnitDefNames["corvp"]
    if vp and vp.buildOptions then
        for _, optID in ipairs(vp.buildOptions) do
            local od = UnitDefs[optID]
            if od and (od.speed or 0) > 0 and not od.isBuilder then
                probe[#probe + 1] = od.name
            end
        end
    end

    for _, n in ipairs(probe) do
        local ud = UnitDefNames and UnitDefNames[n]
        if ud then
            local d = ud.id
            Spring.Echo(string.format(
                "[UC/def] %-9s spd=%-6.1f cost=%-5.0f gnd=%-5s aaOnly=%-5s scout=%-5s rng=%-6.0f travel=%-6.0ff intrinsic=%.0f",
                n, UQ.max_speed(d), UQ.metal_cost(d),
                tostring(UQ.can_hit_ground(d)), tostring(UQ.is_dedicated_aa(d)),
                tostring(UQ.is_scout(d)), UQ.max_weapon_range(d),
                MM.TravelFrames(UQ.max_speed(d)), TM and TM.Intrinsic(d) or 0))
        end
    end
end

-- Report each attack once when it first crosses a band, and again if it escalates.
-- Echo-only for now: nothing acts on this yet, so the numbers can be checked against
-- the exploiter bots' known arrival times before any unit is moved because of them.
local incidentSeen = setmetatable({}, { __mode = "k" })   -- (weak keys: an incident threat_map dropped is forgotten here too)
local function EchoThreat(frame)
    if not TM then return end
    -- (2026-11-25: the air / ground ChannelScore results were computed here every second and never used)
    local urgency, worst                      -- (once per call, on the first band change: it was re-done for every changed incident -- 275 ms frames)
    for _, inc in ipairs(TM.Incidents()) do
        local score = TM.IncidentScore(inc)
        local band  = TM.IncidentBand(inc, score)
        if band ~= "ignore" and incidentSeen[inc] ~= band then
            incidentSeen[inc] = band
            local sec = math.floor(frame / 30)
            if urgency == nil then urgency, worst = TM.ProductionUrgency() end
            local ch = inc.channel == "unknown" and "ground" or inc.channel
            Spring.Echo(string.format(
                "[UC/threat] %d:%02d %-7s %-7s score=%-6.0f at %d,%d leaving=%-5s | reach=%-6.0f total=%-6.0f | deficit=%.2f %s",
                math.floor(sec / 60), sec % 60, band, inc.channel, score,
                inc.x, inc.z, tostring(TM.IsLeaving(inc)),
                TM.AvailableStrength(ch, inc.x, inc.z), TM.OwnStrength(ch),
                worst, urgency))
        end
    end
end

-- AREA_DEFENCE: once per raid-response pass (a planner error is logged, not fatal to the unit controller)
function NET.DefenceStep(frame)       -- (a NET field: Install is at the 200-locals limit)
    if not NET.ad then return end
    local t0, m0
    if NET.prof then t0, m0 = NET.ProfBegin() end
    local ok, err = pcall(NET.ad.Step, frame)
    if t0 then NET.ProfEnd("area_defence", t0, m0) end
    if not ok and frame - (NET.adErrF or -1e9) >= 300 then NET.adErrF = frame; Spring.Echo("[DEF] error: " .. tostring(err)) end
    if NET.oe then
        local ok3, err3 = pcall(NET.oe.Step, frame)
        if not ok3 and frame - (NET.oeErrF or -1e9) >= 300 then NET.oeErrF = frame; Spring.Echo("[DEF] offshoot escort error: " .. tostring(err3)) end
    end
    if NET.anc then
        local ok2, err2 = pcall(NET.anc.Step, frame)
        if not ok2 and frame - (NET.ancErrF or -1e9) >= 300 then NET.ancErrF = frame; Spring.Echo("[DEF] anchors error: " .. tostring(err2)) end
    end
end

-- LRPC's kill confirmation (kill_confirm.lua): wrecks (features are always visible), radar dots leaving, our own shells' impacts (BAR's VisibleExplosion)
if K.LRPC then
    function widget:FeatureCreated(featureID, allyTeam) if NET.kc then NET.kc.OnFeatureCreated(featureID) end end
    function widget:UnitLeftRadar(unitID, unitTeam) if NET.kc then NET.kc.OnLeftRadar(unitID, Spring.GetGameFrame()) end end
    function widget:VisibleExplosion(px, py, pz, weaponID, ownerID)
        if NET.kc and ownerID and Spring.GetUnitTeam(ownerID) == myTeamID then NET.kc.OnExplosion(px, pz, ownerID, true) end
    end
end

-- HUMAN TAKEOVER (bar_framework/human_takeover.lua; HUMAN_TAKEOVER is a global only in the takeover's include env): the person's units leave the
-- bot's registries (army, muster, home guard, anti-raid, responders) and come back when handed back.  2026-11-25, user: "the unit controller lag
-- grew to be unplayable" -- owned units never join a raid group, so they sat in the free / muster pools for good and every planner scanned, sorted
-- and routed them each tick (a real game with 416 owned units: unit controller 25.8 s per game-minute at 14:00, 14 s without the takeover).
NET.htParked = {}        -- [unitID] = { defID, muster, home, anti }   (on NET: the file is at Lua's 200-locals limit)
function NET.HtPark(frame)
    local htParked = NET.htParked
    local HT = HUMAN_TAKEOVER
    if not HT then return end
    for uid in pairs(HT.owned) do
        if not htParked[uid] and (combatUnits[uid] or musterPool[uid] or homeGuards[uid]) then
            htParked[uid] = { defID = combatUnits[uid], muster = musterPool[uid] ~= nil, home = homeGuards[uid], anti = antiRaid[uid] }
            combatUnits[uid], musterPool[uid], homeGuards[uid], antiRaid[uid], responding[uid] = nil, nil, nil, nil, nil
        end
    end
    for uid, p in pairs(htParked) do
        if not HT.owned[uid] then
            htParked[uid] = nil
            if spGetUnitDefID(uid) and p.defID then            -- handed back: an army unit again (to the muster pool unless it was a home guard)
                combatUnits[uid] = p.defID
                if p.home then homeGuards[uid] = true; antiRaid[uid] = p.anti else musterPool[uid] = frame end
            end
        end
    end
end

function widget:GameFrame(frame)
    local S = NET.Safe      -- every subsystem step runs under pcall (ERROR CONTAINMENT, top of Install): one failing does not stop the rest
    if frame % 15 == 0 then S("human_takeover_park", NET.HtPark, frame) end
    if NET.caAway and CA and CA.CFG then CA.CFG.RETREAT_AWAY = NET.AwayPoint; NET.caAway = nil end
    if frame % 30 == 0 then S("geometry", EchoGeometry) end
    if NET.lf then S("lrpc", NET.lf.Update, frame) end                            -- LRPC
    if NET.dl and frame % 30 == 0 then S("death_ledger", NET.dl.Update, frame) end   -- DEATH LEDGER

    if TM then
        if frame % TM.SCAN_PERIOD == 0 then S("threat_scan", TM.ScanContacts, frame) end
        if frame % 30 == 0 then
            S("threat_map", TM.Update, frame)
            S("threat_echo", EchoThreat, frame)
            if TL then S("threat_log", TL.Frame, frame) end
            S("publish", PublishState, frame)
            if WG and WG.MetalBot then WG.MetalBot.pushMode = push.mode end     -- fsm signal push_mode
        end
    end
    if EI and frame % MECH.INTEL_PERIOD == 0 then S("enemy_intel", EI.Scan, frame) end
    if NET.gs and frame % NET.gs.CFG.PERIOD == 0 then                          -- GOALS: the goal system stub (logs only)
        S("goal_system", NET.gs.Step, frame)
        if WG and WG.MetalBot then WG.MetalBot.goal = NET.gs.Last() end
    end

    -- Scan for enemies every ~5s.  Sector freshness is now tracked by scout_plan.
    if frame % 150 == 0 then
        S("enemy_target", UpdateEnemyTarget)
    end

    -- Update nodes (advance/hold/smooth) every ~3s.
    if frame % 90 == 0 then
        S("nodes", UpdateNodes)
    end

    if NET.sr then S("safe_route", NET.sr.Update, frame) end                   -- SAFE_ROUTE: the cost grid (rebuilt on its own period)
    -- (every 15 frames, was 10: 2026-11-25 speed pass, user: "making it faster is more important" -- the host rebuilt a record per unit each tick)
    if HOST and frame % 15 == 8 then S("behaviours", HOST.Update, HOST, frame, CTX)      -- (8: off the planning frame, KPF 20)
    elseif HOST and HOST.fastAny then S("behaviours_fast", HOST.Update, HOST, frame, CTX, true) end      -- behaviours with a cfg.period (demon_press, range_kite period) run between ticks

    -- unit clock: re-tier the duties once a second (offset from the planners), send the held orders on their frames
    if TM and frame % 30 == 7 then S("clock", function() ARMY.UpdateClock(frame, TM.Contacts()) end) end
    S("flush", ARMY.Flush, frame)
    if CA and CA.Step then S("click_army_step", CA.Step, frame) end      -- SPREAD_GROUPS: the attack groups queued by the planning frame

    -- Retreat is checked more often than the line is replanned, and claimed first
    -- so a damaged unit is off the line before the line tries to re-task it.
    if frame % 30 == 0 then
        if ARMY then S("sweep", ARMY.Sweep, frame) end
        S("retreats", UpdateRetreats, frame)
        S("surplus_guards", ReleaseSurplusGuards, frame)
        if RESP then S("raid_response", RESP.Dispatch, frame) end
        NET.DefenceStep(frame)
        S("home_guard", UpdateHomeGuard, frame)
        S("ground_aa", UpdateGroundAA, frame)
        S("muster", UpdateMuster, frame)
        -- unit_runtime: a stance plan's bomb_run flies the bombers (and, in a wave, the fighters as escort); the air wing waits
        -- while a wave is out so it does not pull the escort away
        local bplan = WG and WG.Strategy and WG.Strategy.Plan and WG.Strategy:Plan()
        local bombPlan = bplan and bplan.bomb_run and { bomb = true, launch = bplan.bomb_run == "launch" } or nil
        -- GOALS.ACT: the goal system's bomb plan (target, wave size, hold / go) flies the bombers whatever the stance says
        local gplan = NET.gs and NET.gs.BombPlan and NET.gs.BombPlan()
        -- (2026-11-27, needs/portfolio.lua) the needs' bombing run sizes the wave by income (>= 60 Whirlwinds / 30 Hailstorms): the bank holds until then
        local NW = WG and WG.Needs
        local bw = NW and NW.BombWave and NW.BombWave()
        if gplan and bw and bw > (gplan.need or 0) then
            gplan.need = bw
            local g = WG.MetalBot and WG.MetalBot.goal
            gplan.hold = ((g and g.bombers) or 0) < bw
            gplan.fullWave = true             -- (bomb_run: no BANK_MAX_S launch of a part wave while the needs' bank fills)
        end
        if gplan then bombPlan = gplan end
        if bombPlan then bombPlan.stancePlan = bplan end     -- (bomb_run BANK_STANCE_FLAG reads the current stance's plan)
        if bombPlan then brUsed = true end
        local brAir = false
        if BR and brUsed and not (EG and EG.Hunting()) then
            S("bomb_run", BR.Update, frame, bombPlan)
            if BR.Summary and WG.MetalBot then WG.MetalBot.bomb = BR.Summary(frame) end   -- (the bomb_* signals: wave feedback)
            brAir = BR.Mode() ~= "rally" or (bombPlan ~= nil and BR.CFG.RALLY_FIGHTERS)
        end
        if AW and not brAir and not (EG and EG.Hunting()) then S("air_wing", AW.Update, frame) end    -- before CA: its fighters are claimed first
        S("push", UpdatePush, frame)
        S("stance_handover", StanceHandover, frame)
        S("committed", UpdateCommitted, frame)
        S("proxy_army", NET.UpdateProxyArmy, frame)
        S("cap", NET.CapStep, frame)
        if K.PROXY_ARMY then S("lrpc_scouts", NET.LrpcScouts, frame) end
        if ManeuverPlan() then
            -- maneuver plan: the blobs, not click_army, are the ground army
            if MD then
                local t0M, m0M
                if NET.prof then t0M, m0M = NET.ProfBegin() end
                local okM, errM = pcall(MDm.Update, MD, frame)
                if t0M then NET.ProfEnd("maneuver", t0M, m0M) end
                if not okM then Spring.Echo("[MD] error: " .. tostring(errM)) end
                local mb = WG and WG.MetalBot
                if mb then                                -- the blob posts, for line_transition's radar posts
                    local bl = {}
                    for _, b in ipairs(MD.blobs or {}) do bl[#bl + 1] = { x = b.x, z = b.z, n = b.n } end
                    mb.blobs = bl
                end
            end
            if K.RAID_SQUAD and CA then            -- the raid squad: click_army commands only these units
                S("raid_squad", NET.sq.Update, frame)
                S("click_army", function() CA.SetMode("raid", frame); CA.Update(frame) end)
            end
        elseif CA then
            if K.RAID_SQUAD and CA.SetOnly then CA.SetOnly(nil) end
            -- unit_runtime: always raid here.  plan army = "hold" used to park the whole army at the stage point (click_army
            -- hold mode); now "hold" / "defend" run the maneuver blobs and reach this branch only while pushing.
            -- A "defend" push runs click_army's slow group (plan.push.slow, default 50: Mammoths / Pounders screen, Sheldons
            -- behind them, trading with the enemy army) next to the fast groups that hunt build power.
            local plan = WG and WG.Strategy and WG.Strategy.Plan and WG.Strategy:Plan()
            -- a "defend" PUSH = the main push (the slow group: Mammoths, Sheldons, Banishers ... below plan.push.slow) and
            -- plan.push.raid_groups fast groups (default 2) that go for the sides (SIDE_R) while the main push draws the enemy army
            S("click_army", function()
                if CA.SetSlowSpeed then
                    CA.SetSlowSpeed(DefendPlan(plan) and ((plan.push and plan.push.slow) or 50) or 0)
                end
                ApplyCAPush(plan)
                CA.SetMode("raid", frame)
                CA.Update(frame)
            end)
            if MD and (push.mode == "raid" or next(MD.units)) then   -- the garrison / the raid's responders keep their posts while the rest is out
                local t0M, m0M
                if NET.prof then t0M, m0M = NET.ProfBegin() end
                local okM, errM = pcall(MDm.Update, MD, frame)
                if t0M then NET.ProfEnd("maneuver", t0M, m0M) end
                if not okM then Spring.Echo("[MD] error: " .. tostring(errM)) end
            end
        end
        -- SUPPORT: the group records follow click_army's groups as they stand after this tick, then the elements give their orders
        if NET.ag then S("army_groups", function() NET.ag.Sync(frame); NET.ag.Update(frame) end) end
        if NET.lift then S("air_lift", NET.lift.Update, frame) end       -- AIR_LIFT: after the elements asked for their lifts
        if NET.kid then S("kidnap", NET.kid.Update, frame) end           -- KIDNAP: after the air lift (its transports are claimed over the lift's)
        if NET.push then S("heavy_push", NET.push.Update, frame) end
        if NET.fscreen then S("fighter_screen", NET.fscreen.Update, frame) end   -- FIGHTER_SCREEN: fighters on posts round the base      -- HEAVY_PUSH: the Pounder / Thug squads
        if NET.spy then S("spy_bomb", NET.spy.Update, frame) end         -- SPY_BOMB: targets and the lab request
        if SF and not HUMAN_SLOW then S("slow_front", SF.Update, frame) end
    end

    -- Half-step planning pass while any unit is in the clock's HIGH tier (raiding / an enemy near): the groups, retreats
    -- and responses are re-planned at 2 Hz instead of 1 Hz, so the 2 Hz units have fresh orders to send.
    -- FAST_RAIDERS: while any unit is in the FAST tier, groups and responders are also re-planned at frames 10 and 20 of every second (with 0 and 15 that is 4 passes a second)
    -- FAST_REPLAN = false (speed refactor stage 3, 2026-11-25, user: "cut re-plan to 2 Hz"): no extra passes -- the planners re-plan at frames 0 and
    -- 15 at most (2 Hz); the FAST tier still sets each unit's order rate in army_broker, kites / behaviours keep their own clock.  nil / true = 4 passes.
    if K.FAST_RAIDERS and K.FAST_REPLAN ~= false and (frame % 30 == 10 or frame % 30 == 20) and ARMY.Clock() and ARMY.Clock().AnyFast and ARMY.Clock().AnyFast() then
        S("sweep", ARMY.Sweep, frame)
        if RESP then S("raid_response", RESP.Dispatch, frame) end
        NET.DefenceStep(frame)
        if CA then S("click_army", CA.Update, frame) end
    end
    if frame % 30 == 15 and ARMY.Clock() and ARMY.Clock().AnyHigh() then
        S("sweep", ARMY.Sweep, frame)
        S("retreats", UpdateRetreats, frame)
        if RESP then S("raid_response", RESP.Dispatch, frame) end
        NET.DefenceStep(frame)
        if CA and not ManeuverPlan() then S("click_army", CA.Update, frame) end
    end

    -- Issue guidance and scout orders every ~2s.  The raid, rez and radar claims go
    -- after the line's, which they outrank anyway.
    if frame % 60 == 0 then
        S("scouts", AssignScouts, frame)
        S("line_orders", IssueLineOrders, frame)
        S("mech_roles", UpdateMechRoles, frame)
        if LF then S("line_fight", LF.Update, frame) end
    end
    if LF and frame % 30 == 15 and nodes then
        local hot = {}
        for i = 1, NODE_COUNT do
            if nodes[i].engaged then
                local x, z = NodeWorldPos(nodes[i])
                hot[#hot + 1] = { x = x, z = z }
            end
        end
        LF.UpdateFocus(frame, hot)
    end
    if DEBUG_DRAW_LINE and frame % DEBUG_DRAW_PERIOD == 0 then DrawLine() end
    if frame % 30 == 0 then S("endgame", UpdateEndgame, frame) end
    if NET.spy and frame % NET.spy.C.CHECK == 0 then S("spy_fast", NET.spy.Fast, frame) end   -- SPY_BOMB: the blast check
    if frame % 30 == 0 then S("air_alarm", UpdateAirAlarm, frame); S("air_raid", UpdateAirRaid, frame); S("stun_kill", UpdateStunKill, frame) end
    S("nukes", UpdateNukes, frame)
    if frame % 1800 == 900 then S("mech_echo", EchoMech, frame) end

    if ARMY and frame % 1800 == 0 then
        local n, byRole = ARMY.Stats()
        local parts = {}
        for role, c in pairs(byRole) do parts[#parts + 1] = role .. "=" .. c end
        local clk = ARMY.Clock()
        Spring.Echo(string.format("[UC/army] %d:%02d units=%d orders=%d fast=%d %s",
            math.floor(frame / 1800), math.floor(frame / 30) % 60,
            n, ARMY.OrdersIssued(), clk and clk.CountFast and clk.CountFast() or 0, table.concat(parts, " ")))
    end
end
-- the outer net: whatever a callin still raises (the unit bookkeeping in the Unit* callins, the steps above that are not wrapped) is logged, not fatal
NET.WrapCallins({ "GameFrame", "UnitCreated", "UnitFinished", "UnitDamaged", "UnitDestroyed", "FeatureCreated", "UnitLeftRadar", "VisibleExplosion" })
end

return M
