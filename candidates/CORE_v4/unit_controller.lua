-- unit_controller.lua -- CORE: the unit rules are bar_framework/unit_runtime.lua (CORE's / RAID_BOT's unit controller, moved there
-- unchanged on 2026-10-25).  The strategy (stances, plan.army, share) comes from WG.Strategy, so a variant needs no code here.
-- Overrides: the header of unit_runtime.lua.

function widget:GetInfo()
    return {
        name    = "Unit Controller",
        desc    = "Node-curve contact line with sector scouting (macro_controller compatible)",
        author  = "",
        date    = "2026",
        license = "GNU GPL, v3 or later",
        layer   = 0,
        enabled = true
    }
end

local UNIT = VFS.Include("LuaUI/Widgets/bar_framework/unit_runtime.lua")

-- Creep scouts (scout_net CREEP) and the rez broker (REZ_BROKER) are unit_runtime defaults, so this stays the plain CORE controller.
-- RAID_RESPONSE (user 2026-10-27): responders shrink to 1.5x the raid's value (was 3x) and a raid not seen for 15 s (was 30 s) is over, so units do not over-chase.
-- The opening raid (user 2026-10-27; stance raid_start, army = "raid" + survive): units leave as soon as they are made, no early home guards, the first three ground units are free,
-- a small garrison after that; new production stays home while a ground raid is on the base (HOLD_HOME), six ground scouts first (FIND_SCOUTS), blind groups go to unseen ground.
UNIT.Install(widget, WG, {
    RAID_RESPONSE = { KEEP_MULT = 1.5, INTRUDER_TTL = 450, OUR_HALF = true, THREAT_HOME = true,
                      AIR_PACK = { MIN = 6, WAIT_S = 20, AA_RATIO = 1.5, AA_R = 900, AA_WAIT_S = 40, RALLY = 0.2 } },   -- user 2026-11-08: Shurikens / Wasps group up (6 or 20 s), hold off enemy AA until 1.5x its value, then shoot it first
      -- (COVER, user 2026-10-30, is replaced by AREA_DEFENCE below: its threat model and line / cut / chase orders are area_defence's borrowed-army squad)
    -- AREA_DEFENCE (user 2026-11-08; bar_framework/area_defence.lua): one owner for defending the base (labs, eco, nanos within 4k of the spawn): the Pounder +
    -- Tzar WALL stands on the front the raids come from, in front of the eco (the stance makes 1 Pounder per 12 Incisors / 10 Brutes; Pounders over the walls'
    -- want are reclaimed by the nanos); the AIR squad (every Shuriken and Wasp) answers what the wall cannot reach; ARMY units are borrowed only for the rest
    -- and handed back after; a threat checklist (ground raids, heavy ground, air-to-ground, nukes, long range) and a construction stub.  Raid_response answers
    -- air raids only.  mb.defence's def_* signals drive machines/v4_defence.lua's defended eco bursts.
    -- 2026-11-22 (KPF 6): scouts within 900 of the eco count full cost (raiding, not scouting), and the "worth answering" floor is 3 s of income (25..120)
    AREA_DEFENCE = { THREATS = { FORT_R = 1200, SCOUT_RAID_R = 900, MIN_VALUE_INC_S = 3, MIN_VALUE_FLOOR = 25 },
        SPINE_AREA = true, NC_AREA = true, FAR_AIR = true, FAR_WALL_POUNDERS = false },   -- (2026-11-23: off -- in eco_sim it ordered 437 Pounders, the walls never filled, and the army want starved)   -- user 2026-11-23: the forward spine and the nano columns are areas (walls, air, the macro's defence interrupts); FAR_AIR: a raid on the nano columns the ground cannot reach in time -> air   -- 2026-11-19 FORT_R: a threat next to enemy armed static is held off out of its reach, not charged
      -- (ARMY = { GROUP_NEAR_R = 2000 }, raid-group units near our eco borrowed too, was tried 2026-11-19: ledger 1.04, the borrowed army traded 0.81 -- off)   -- 2026-11-19 FORT_R: a threat next to enemy armed static is held off out of its reach, not charged
    -- PROXY_ARMY (user 2026-11-08, the proxy base): when the macro side picks a proxy spot, 2 raid groups stop raiding and take it (clear scouts, hold a
    -- line in front of it); the nanos are flown in once they hold it.  area_defence then defends the spot as an area of its own (its own walls, a third of the air).
    -- Once 6 T2 defences stand there and its threats have been covered for 2 minutes, the groups raid again from there.
    PROXY_ARMY = false,   -- user 2026-11-21: proxy off by default (in every game vs people it was useless or lost the game; knowledge/sessions/human_games_2026-11-21.md)
    -- was: PROXY_ARMY = { GROUPS = 2, RELEASE_STATIC = 6 },      -- (GROUPS is not used with CLICK_ARMY.PROXY_FROM_NEW: the proxy group is new units, not raid groups)
    -- LRPC (user 2026-11-08): the proxy's Basilisks shoot shields, then build power, fusions / AFUS, labs; kills out of sight are confirmed by the wreck
    -- or the radar dot (bar_framework/lrpc_fire.lua, kill_confirm.lua).
    LRPC = false,   -- only the proxy builds Basilisks (proxy off, user 2026-11-21)
    -- was: LRPC = {},
      -- THREAT_HOME (user 2026-10-29): under_attack / the con hold count only threats near the eco, scouts at 0.1   -- OUR_HALF (user 2026-10-28): an enemy seen on our side of the map is an intruder; HOME_R is from the eco footprint
    HOME_DEFENCE = { R = 700, SLACK = 150, POST_R = 550, LEASH = 250, GROUP_UNDER = 6, EARLY_UNTIL = 0, EARLY_MAX = 0 },
    -- HOME_FIGHTER_SHARE / MIN (user 2026-10-31): fighters were half at home guard, the rest at the stage 12% out -- a quarter (at least 2) stays home, the rest wait forward (CLICK_ARMY FIGHTER_*)
    MECH = { HOME_GROUND_AFTER = 3, HOME_GROUND_MIN = 0, HOME_GROUND_SHARE = 0.15, HOME_GROUND_MAX = 4, FIND_SCOUTS = 6, HOME_FIGHTER_SHARE = 0.25, HOME_FIGHTER_MIN = 2 },
    CLICK_ARMY = { EARLY_LAUNCH = { f0 = 7200, av0 = 130, f1 = 25200, av1 = 1800 }, LAUNCH_RATIO_EARLY = 0, MIN_GROUP_UNITS = 1, STAGE_FRAC = 0.12, MAX_GROUPS = 2, UNSEEN_FIRST = true,
                   LEG_LEAD = 600, AIR_PRESSURE = true,
                   -- user 2026-10-31: fighters wait on the enemy's side (half way to the foe with no group out, 1500 behind the biggest group otherwise; both stepped back out of enemy AA)
                   -- and go to a raid group the moment enemy air-to-ground units are near it (split over the threatened groups).  POST_BACK 500 was too close (user)
                   FIGHTER_IDLE_FRAC = 0.5, FIGHTER_POST_BACK = 1500, FIGHTER_RESPOND = true,
                   -- user 2026-11-01: a group with its Quakers screens them (ESCORT) instead of raiding; one whose support is on the way stays out but never dives
                   -- (RESERVE); under air pressure a raid group does not outrun its AA (AA_PACE).  army_groups feeds each group's support every tick.
                   ESCORT = true, RESERVE = true, AA_PACE = true,
                   -- user 2026-11-09: a trickle no longer holds a Tzar group -- with a light front part of the screen splits off as a raid group (MOVE only)
                   -- and the Tzars move through (support/stop.lua PUSH); Demons never screen
                   ESCORT_DIVE = true, SCREEN_SKIP = { cordemon = true },
                   -- user 2026-11-09: the proxy's beachhead is made of new units (half of them, ~3k of value), never the raid groups that are out -- the
                   -- raiding phase keeps going -- and while the proxy is asked for the raids hit the far side of the enemy base from it
                   PROXY_FROM_NEW = false, PROXY_DIVERT = false,   -- (proxy off 2026-11-21)
                   -- 2026-11-19 (death ledger: hurt raiders died walking home from the enemy base): deep on the enemy side a hurt unit stays and fights
                   HURT_STAY_DEEP = 0.6,
                   -- 2026-11-19: slow enemy units (Pounder / Tzar walls on posts) stay in the threat picture for 60 s after we lose sight of them, fading
                   SLOW_MEMORY = { SPEED = 60, AGE = 1800 },
                   -- 2026-11-19: raid groups focus fire on armed enemy ground units in reach (best value per remaining hp, no overkill)
                   FOCUS_FIRE = { SCAN = 900, RANGE = 0.9, OVERKILL_S = 2 },
                   STATIC_W = 2.0 },
                   -- (EVADE_ALLY = { PULL = 0.5, R = 3000 }, evade toward our nearest other group, tried 2026-11-19: fired 0-13x a game, 8 games 3W 2L 3D -- off)   -- 2026-11-19: towers count double in the raid groups' threat measures   -- LEG_LEAD (user 2026-10-29): each move ends 600 past the front-most unit, so units do not slow down between legs
    HOLD_HOME = { VALUE = 300 },
    FAST_RAIDERS = true,        -- user 2026-10-27: raiders and raid defenders with an enemy near get orders at 3 Hz (unit_clock FAST tier)
    RAID_SQUAD = { N = 5 },     -- user 2026-10-27: five gators keep raiding (survive-first) while the army holds, refilled from the blobs
    ENEMY_INTEL = { BLIP_SCOUT_SPEED = 120 },   -- user 2026-10-29: a radar dot faster than any armed enemy type seen (Rovers ~166) is a scout, not army
    PICKET = { N = 4, FRAC = 0.4, START_FRAME = 3 * 60 * 30 },   -- user 2026-10-29: two air scouts fly a picket line across the approach for early warning
    -- SCOUT WING (user 2026-10-30, bar_framework/scout_wing.lua): owns the scout labs' units (macro SCOUT_LAB).  Air scouts: 3 orbit just outside the enemy's
    -- buildings (the ring grows as they build out), 2 orbit our base, the rest sweep the map for stale ground and lost enemy groups; ground scouts hold posts
    -- on the axis, its flanks and our approaches.  Want 6 air + 4 ground, more with income (16 / 10 at most); every loss is rebuilt at once.  { } = its defaults.
    SCOUT_WING = { FLEE_R = 1300, AA_MEMORY = 1800 },   -- 2026-11-19: air scouts flee enemy fighters, and ring / rover danger remembers mobile AA for 60 s
    RAID_CARRY = true,          -- user 2026-10-29 (BM_akumar6 game): a stance flip to hold never recalls a raid; every attacking unit keeps going until it dies
    -- SUPPORT (user 2026-10-31): the AA element while enemy air-to-ground units are near a raid group (mb.raidAir, CLICK_ARMY AIR_PRESSURE; vs DEFENCE_BOT's air
    -- raids died to Shurikens / Wasps): 12 Lashers (T1) or 6 flak trucks (T2) per raid group.  The three standing AA (lab AA_STANDING) stay at home.
    -- user 2026-11-01: from 300 m/s income (held 20 s, then for good) an ARTY element -- 5 Quakers for each of 3 raid groups (support/arty.lua) -- and every raid
    -- group gets 2 flak trucks, 6 while raidAir is on (aa n_arty / n_arty_air).  No launch hold any more (min_frac removed: "units at home when we don't need to
    -- defend are a waste"): groups go out, their support is flown to them (AIR_LIFT, bar_framework/air_lift.lua: Quakers / flak trucks far from their group
    -- go by air transport to 800 behind it).  SUPPORT_FIRST: a new AA unit goes to the elements once the base screen has 2, short elements take the old
    -- GROUND_AA escorts, element AA gets no range_kite (MOVE only, air targets first).  SUPPORT_OFF_GRACE_S: an element switched off keeps its units 2 min.
    SUPPORT = { raid = { aa = { when_air = true, n_t1 = 12, n_t2 = 6, n_arty = 2, n_arty_air = 6, MOVE = true, CHASE_R = 900, per_air = 1.0, n_min = 2 },   -- per_air (user 2026-11-23): AA metal = 1x the enemy air near the group (39 Lashers by 9:00 in game 3)   -- CHASE_R 2026-11-22 (KPF 9)
                         -- user 2026-11-02 ("the quakers did exactly what I wanted ... they just might not be the right unit"): "stopping power" -- 2 Tzars per
                         -- group (support/stop.lua: support/arty.lua's behaviour, SET_TARGET on the densest clump in range; heavy transports lift them).
                         -- The Quaker element is kept: arty = { n = 5, groups = 3, from_income = 300 } in place of stop brings it back.
                         stop = { n = 2, groups = 3, from_income = 300 } } },
                -- (home = { t1stop, stop }, user 2026-11-02: the Pounder / Tzar home groups, is now AREA_DEFENCE's wall)
    SUPPORT_FIRST = true, AIR_LIFT = true, SUPPORT_OFF_GRACE_S = 120,
    -- AA_CHASE (2026-11-22, KPF 9; human games: Lashers sat on their posts while bombers hit the eco): the base AA screen MOVEs up to 900 toward enemy
    -- bombers / gunships seen within 1500 of its post; the groups' aa elements lean their post up to 700 toward them (SUPPORT aa CHASE_R)
    AA_CHASE = { R = 1500, LEASH = 900, AGE = 90 },
    -- SAFE_ROUTE (user 2026-11-09, bar_framework/safe_route.lua): long trips go round remembered enemy positions, radar dots and where we lost units --
    -- click_army's groups and every far MOVE / FIGHT the broker sends.  { } = its defaults.
    SAFE_ROUTE = {},
    -- 2026-11-23 (from KIDNAP_BOT, user: "add the changes to main core"; "don't add spies to core v4 for now"): spy_bomb with SPIES off = CRUSH
    -- only: every stunned enemy (a Shuriken's) with our army near gets 2-6 of our units MOVEd in round it (flanking, full laser damage, it cannot
    -- run when the stun ends).  KIDNAP with no strikes: a small transport pool picks up stunned enemies near home (area defence's stuns).
    SPY_BOMB = { SPIES = false },
    KIDNAP = { STRIKES = false, TRANS_N = 4, HEAVY_N = 1 },
    RETREAT_DEEP = { FRAC = 0.6 },
    -- GOALS (user 2026-11-22, bar_framework/goal_system.lua): the goal system STUB -- logs [GOAL] rows (enemy ROIs + the tool it would send), no orders
    GOALS = true,
    -- (RETREAT_AWAY = { R = 900, D = 700 }, a retreating unit steps away from the nearest armed enemy, tried 2026-11-19: retreat losses did not fall -- off)   -- 2026-11-19: the same for the hurt-unit pull-back (units in no attack group)
})
