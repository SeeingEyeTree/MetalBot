-- CORE_v5 (promoted 2026-11-26, user: "This can be promoted as CORE v5 it is pretty good"): CORE_T1G_AIR -- the T1 raid opener, a T1 bomber
-- timing attack, an eco burst, then T2 air (knowledge/bots/core_t1g_air_2026-11-26.md).  The previous CORE_v5 is frozen as CORE_v5_1125.
-- CORE_T1G_AIR v2 (2026-11-26, user after v1's 0-of-3: "using t1 bombers instead of t2 might be better ... 23k was just spent on t2 labs
-- ... give bombers a ramping function of the metal that would go to eco"): CORE_T1G's raiding opener (Incisors -> Brutes), then -- on game
-- state, machine t1_air -- the army share eases up and the extra goes to T1 bombers (Whirlwinds; stance t1ga_ramp, plan.bomber_ramp) from
-- the spine's T1 air plants; Shurikens answer raids.  The bombers bank landed behind the base at most 75 s and go at once when scouted; every
-- fighter escorts.  The spine grows round the base.  (v1, the T2 swap: machines/t1_air_t2.lua, stances t1ga_prep / air / air_hold.)
-- Notes: knowledge/bots/core_t1g_air_2026-11-26.md.  Changes from CORE_T1G are marked "T1GA".
-- CORE_T1G (2026-11-23): CORE_v4's economy with a T1-ONLY army run by the goal system (user: "try and beat the saved version of CORE that was
-- played in those games with just gators brutes fighters, shurikens, and pounders ... the biggest thing will be implementing the goal system well").
-- Opponent: candidates/CORE_1121.  Combat units: Incisor, Brute, Pounder, Valiant, Shuriken, Whirlwind (lab_rules UNIT_ALLOW); the eco may go T2.
-- The goal system (unit_runtime GOALS = { ACT = true }) picks the posture raid / fortify / bomb / mass, machines/t1_goals.lua maps it to the
-- t1g_* stances; bombers fly by the goal's bomb plan, the mass army by click_army's goal focus.  Notes: knowledge/sessions/t1_goals_2026-11-23.md.
-- Everything else is CORE_v4's config (copied 2026-11-23); the T1-scope changes are marked "T1G".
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
    -- KPF 48 (user 2026-11-27): a rez bot never walks past a wreck -- one within 400 or at most 300 off its way is taken first, the best one queued behind it
    REZ_BROKER = { NEAR_R = 400, DETOUR = 300 },
    ANCHORS = true,   -- 2026-11-30: the anchors the macro's GUARDS ask the threatened spine labs for (defence/anchor.lua: MOVE at the threat, then to heavy_push)
    RAID_RESPONSE = { KEEP_MULT = 1.5, INTRUDER_TTL = 450, OUR_HALF = true, THREAT_HOME = true,
                      AIR_PACK = { MIN = 6, WAIT_S = 20, AA_RATIO = 1.5, AA_R = 900, AA_WAIT_S = 40, RALLY = 0.2 } },   -- user 2026-11-08: Shurikens / Wasps group up (6 or 20 s), hold off enemy AA until 1.5x its value, then shoot it first
      -- (COVER, user 2026-10-30, is replaced by AREA_DEFENCE below: its threat model and line / cut / chase orders are area_defence's borrowed-army squad)
    -- AREA_DEFENCE (user 2026-11-08; bar_framework/area_defence.lua): one owner for defending the base (labs, eco, nanos within 4k of the spawn): the Pounder +
    -- Tzar WALL stands on the front the raids come from, in front of the eco (the stance makes 1 Pounder per 12 Incisors / 10 Brutes; Pounders over the walls'
    -- want are reclaimed by the nanos); the AIR squad (every Shuriken and Wasp) answers what the wall cannot reach; ARMY units are borrowed only for the rest
    -- and handed back after; a threat checklist (ground raids, heavy ground, air-to-ground, nukes, long range) and a construction stub.  Raid_response answers
    -- air raids only.  mb.defence's def_* signals drive machines/v4_defence.lua's defended eco bursts.
    -- 2026-11-22 (KPF 6): scouts within 900 of the eco count full cost (raiding, not scouting), and the "worth answering" floor is 3 s of income (25..120)
    AREA_DEFENCE = { AIR_SPLIT = true, AIR = { KEEP_R = 2400, HOLD_FRAC = 0.6 },   --[[ user 2026-11-24 (Blitz mirror): Shurikens split over every threat in reach, a keeper stays on its stunned unit ]] THREATS = { FORT_R = 1200, SCOUT_RAID_R = 900, MIN_VALUE_INC_S = 3, MIN_VALUE_FLOOR = 25 },
        SPINE_AREA = true, NC_AREA = true, FAR_AIR = true, FAR_WALL_POUNDERS = false,
        -- T1G (user 2026-11-23: "fill them in as far from the labs first ... use air trans to get them there as fast as possible")
        WALL_FILL = "far", WALL = { LIFT_POUNDERS = true, LIFT_R = 1500, RESERVE = 0, HANDOFF = true, N = 2, FLOOR_MAX = 4, PRESS_WALLS = 1, GROUPS_MAX = 6 }   --[[ (user 2026-11-25: "put less in the walls ... the best defence is a good offence": 2 per wall, at most 6 walls, was 3 x up to 12) ]]   --[[ HANDOFF / RESERVE 0 (user 2026-11-25, the Pounder attack): the walls keep what they want, the rest go to heavy_push (was RESERVE 1e6: every Pounder stayed on a wall) ]] },   -- RESERVE: no Pounder is reclaimed; extras thicken the walls (the stances make many)   -- (2026-11-23: off -- in eco_sim it ordered 437 Pounders, the walls never filled, and the army want starved)   -- user 2026-11-23: the forward spine and the nano columns are areas (walls, air, the macro's defence interrupts); FAR_AIR: a raid on the nano columns the ground cannot reach in time -> air   -- 2026-11-19 FORT_R: a threat next to enemy armed static is held off out of its reach, not charged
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
    MECH = { HOME_GROUND_AFTER = 3, HOME_GROUND_MIN = 0, HOME_GROUND_SHARE = 0.05, HOME_GROUND_MAX = 2, FIND_SCOUTS = 6, HOME_FIGHTER_SHARE = 0.25, HOME_FIGHTER_MIN = 2 },
    -- T1G AGGRESSION (user 2026-11-23: "Units that are attacking should always commit to the dive.  If it goes poorly that means the dive logic
    -- needs refinement ... fighting as much as it can on the enemy side of the map, and only pulling back to defend a little bit ... never waiting
    -- more than 20 seconds to group up units ... error on the side of being too aggressive with ground units"): no escape, eager commits, defended
    -- targets taken, a group is spent only when nearly dead, hurt units fight on, the commander dived more readily, 20 s at most at the stage.
    CLICK_ARMY = { PUSH_AVOID = { R = 1500, W = 0.5 },   --[[ 2026-11-30 (user): raids score targets near the heavy push x0.5 ]]  EARLY_LAUNCH = { f0 = 7200, av0 = 300, f1 = 25200, av1 = 1200 }, LAUNCH_RATIO_EARLY = 0, LAUNCH_RATIO = 0, LAUNCH_MAX_WAIT_S = 5, LAUNCH_MAX_WAIT_MIN_AV = 300, MAX_WAIT_JOIN_R = 3000, WAVE_OVER_MAX = 3,   --[[ game E1 2026-11-24: 5-unit groups dove and died, then batches walked 8k alone to them -- a wave is ~20 Blitz (2500), batches join only a group near the stage, else they are the next wave ]]
                   ESCAPE_RATIO = 99, ESCAPE_LOSS_FRAC = 1.0, COMMIT_RATIO = 0.5, COMMIT_NO_MOBILE = true, DIRECT_DIVE = true, ECO_SWEEP = true, NO_FALL = false, FLANK_DIVE = { LAB_SCALE = 750, LAB_CAP = 4000, NEAR_SCALE = 2500, NEAR_DIVE = 2000 },   --[[ NEAR_* (user 2026-11-25: a group walked past an exposed wind block to farther eco) ]] TIME_DEF = { FIGHTER_ESCORT = false,   --[[ T1GA: no fighters over the deep groups (user 2026-11-26: fighters over the enemy base ring alarm bells) ]] HEAVY_W = 1.5, COMMIT_WIN = true, HOLD_LOW = false, HOLD_R = 2500, HOLD_SAFE = 0.15, HOLD_STEPS = 12, REACT_DIST = 2000, NEAR_OTHER = 0.1, OTHER_R = 2500 }   --[[ squads (the user's game vs DRAGON_ECO 2026-11-24: squads of 6-11 on several parts of the base at once): launch at 1200 (~10 Incisors) from 7:00, 4 squads before any joins, each target 2500 from the others ]], SET_TARGET = true, NO_ATTACK = true,   --[[ 2026-11-24 (game vs DRAGON_ECO: 24 Pounders read as 25k of defence; commits streamed into them; ATTACK orders let Pounders catch the Incisors): Pounders x1.5 (was 2.5), commit only when winning, mass when nothing is soft, set target + keep moving ]]
                   -- JOIN_SAFE (user 2026-11-24: "units are not staged, they just safely join existing groups ... if they can't get to a group safely they make a new
                   -- group"): new units join the nearest attack group on a safe way at once; only the blocked ones gather for a new group.  (The creeping stage,
                   -- STAGE_DYNAMIC CREEP, was tried in test H and is off: "staging implies stopping, you never stop".)
                   JOIN_SAFE = { MIN_GROUPS = 2, BALANCE = true, MAX_TRY = 3, MAX_GROUP_AV = 1500 }, GROUP_SCOUT = { AHEAD = 350 }   --[[ user 2026-11-24: "I send my units across the map right from the start ... probing from 5:30 ... Don't stage just try and work with safe reinforce"; "one scout in the group ... see pounders before they can ever hit anything": the first units go at 300 (5 s wait at most), 2 groups then safe joins, a scout ahead of every group ]], NO_FIGHT = true,   --[[ NO_FIGHT (user 2026-11-24): raiders never FIGHT, they go in (MOVE / ATTACK) or pull back ]]   --[[ TIME_DEF (user 2026-11-24, after game F2): targets by defence that can get there in time, Pounders / Tzars x2.5, turn away when defenders converge, fighters over the deep group ]]   --[[ FLANK_DIVE (user 2026-11-24): two groups, one per side, run wide along the side of the enemy base and dive at the eco farthest from its labs; the forward stage (0.35) and NO_FALL are off again: "the units just streamed into their death" ]]   --[[ 2026-11-24 (replay analysis: the people only MOVE on our eco and stay on our side): a raid on the enemy eco runs through it shooting buildings, survivors of a spent group stay where they are, the stage is a third of the way across (STAGE_FRAC 0.35, was 0.12) ]]   --[[ DIRECT_DIVE: user 2026-11-23 "they need to just go in ... dancing around does nothing" ]] SURROUND_SECTORS = 99, COMMIT_R = 1200, TARGET_DEF_MAX = 1.5,   --[[ 1.5 (default) after game 6: at 3.0 the one group fought armies all game, 5k of eco / BP killed ]] FALL_FRAC = 0.05, CMDR_OPEN_FRAC = 0.8,
                   MIN_GROUP_UNITS = 1, STAGE_FRAC = 0.12, MAX_GROUPS = 5, UNSEEN_FIRST = true,   -- (user 2026-11-23: "one big raid instead of lots of different small ones"; the stances set raid_groups = 1 too)
                   LEG_LEAD = 600, AIR_PRESSURE = true,
                   -- user 2026-10-31: fighters wait on the enemy's side (half way to the foe with no group out, 1500 behind the biggest group otherwise; both stepped back out of enemy AA)
                   -- and go to a raid group the moment enemy air-to-ground units are near it (split over the threatened groups).  POST_BACK 500 was too close (user)
                   FIGHTER_IDLE_FRAC = nil, FIGHTER_POST_BACK = 1500, FIGHTER_RESPOND = false,   -- T1GA: fighters stay home (fighter_screen) until a wave launches.  CORE_T1G: 0.5 / true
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
                   HURT_STAY_DEEP = 0,   -- T1G: every hurt unit in a group stays and fights (CORE_v4: 0.6)
                   -- 2026-11-19: slow enemy units (Pounder / Tzar walls on posts) stay in the threat picture for 60 s after we lose sight of them, fading
                   SLOW_MEMORY = { SPEED = 60, AGE = 1800 },
                   -- 2026-11-19: raid groups focus fire on armed enemy ground units in reach (best value per remaining hp, no overkill)
                   FOCUS_FIRE = { SCAN = 900, RANGE = 0.9, OVERKILL_S = 2 },
                   STATIC_W = 2.0,
                   -- T1G (user: "gators set target on shuriken -- they can do a decent job killing them"): low-hp enemy air that hits the ground is a focus target
                   FOCUS_AIR = { HP_MAX = 700, BONUS = 3 } },
                   -- (EVADE_ALLY = { PULL = 0.5, R = 3000 }, evade toward our nearest other group, tried 2026-11-19: fired 0-13x a game, 8 games 3W 2L 3D -- off)   -- 2026-11-19: towers count double in the raid groups' threat measures   -- LEG_LEAD (user 2026-10-29): each move ends 600 past the front-most unit, so units do not slow down between legs
    -- T1G: no HOLD_HOME and no cover hold (HOLD_COVER false): raids launch while the walls / area_defence answer threats at home.  CORE_v4: HOLD_HOME = { VALUE = 300 },
    HOLD_COVER = false,
    FAST_RAIDERS = true,        -- user 2026-10-27: raiders and raid defenders with an enemy near get orders at 3 Hz (unit_clock FAST tier)
    -- T1G: no separate raid squad (one big raid).  CORE_v4: RAID_SQUAD = { N = 5 },     -- user 2026-10-27: five gators keep raiding (survive-first) while the army holds, refilled from the blobs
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
    -- T1G: no support elements (Lashers / flak / Tzars are not in the T1 list).  CORE_v4:
    --[==[ SUPPORT = { raid = { aa = { when_air = true, n_t1 = 12, n_t2 = 6, n_arty = 2, n_arty_air = 6, MOVE = true, CHASE_R = 900, per_air = 1.0, n_min = 2 },   -- per_air (user 2026-11-23): AA metal = 1x the enemy air near the group (39 Lashers by 9:00 in game 3)   -- CHASE_R 2026-11-22 (KPF 9)
                         -- user 2026-11-02 ("the quakers did exactly what I wanted ... they just might not be the right unit"): "stopping power" -- 2 Tzars per
                         -- group (support/stop.lua: support/arty.lua's behaviour, SET_TARGET on the densest clump in range; heavy transports lift them).
                         -- The Quaker element is kept: arty = { n = 5, groups = 3, from_income = 300 } in place of stop brings it back.
                         stop = { n = 2, groups = 3, from_income = 300 } } }, ]==]
                -- (home = { t1stop, stop }, user 2026-11-02: the Pounder / Tzar home groups, is now AREA_DEFENCE's wall)
    SUPPORT_FIRST = true, AIR_LIFT = true, SUPPORT_OFF_GRACE_S = 120,
    -- AA_CHASE (2026-11-22, KPF 9; human games: Lashers sat on their posts while bombers hit the eco): the base AA screen MOVEs up to 900 toward enemy
    -- bombers / gunships seen within 1500 of its post; the groups' aa elements lean their post up to 700 toward them (SUPPORT aa CHASE_R)
    AA_CHASE = { R = 1500, LEASH = 900, AGE = 90 },
    -- SAFE_ROUTE (user 2026-11-09, bar_framework/safe_route.lua): long trips go round remembered enemy positions, radar dots and where we lost units --
    -- click_army's groups and every far MOVE / FIGHT the broker sends.  { } = its defaults.
    -- T1G: no SAFE_ROUTE (it routed the dive round threats; user: "ignore everything else and go in").  CORE_v4: SAFE_ROUTE = {},
    -- 2026-11-23 (from KIDNAP_BOT, user: "add the changes to main core"; "don't add spies to core v4 for now"): spy_bomb with SPIES off = CRUSH
    -- only: every stunned enemy (a Shuriken's) with our army near gets 2-6 of our units MOVEd in round it (flanking, full laser damage, it cannot
    -- run when the stun ends).  KIDNAP with no strikes: a small transport pool picks up stunned enemies near home (area defence's stuns).
    SPY_BOMB = { SPIES = false },
    -- T1G: no kidnap transports.  CORE_v4: KIDNAP = { STRIKES = false, TRANS_N = 4, HEAVY_N = 1 },
    RETREAT_DEEP = { FRAC = 0 },   -- T1G: a hurt unit anywhere past our eco fights on (CORE_v4: 0.6)
    -- GOALS (user 2026-11-22, bar_framework/goal_system.lua): the goal system STUB -- logs [GOAL] rows (enemy ROIs + the tool it would send), no orders
    -- T1G: the goal system ACTS (posture, bomb plan, mass + focus; bar_framework/goal_system.lua ACT)
    GOALS = { ACT = true, MASS = false, BOMB_NEED_CMD = 33, BOMB_CMD_READY = true }, HEAVY_PUSH = { UNITS = { corlevlr = true }, RALLY_LINE = true, TARGET = "cluster", REZ = { SPREAD = 160, MAX_FRAC = 1.0, ESCORT_PER = 2, HOLD_S = 90, FRONT_LABS = 5, ADOPT_R = 2500, JOB_MAX = 5, STANDOFF = 72, TIER = "high", LABS_PER = 8, LABS_MAX = 6 }, AA = { UNIT = "cormist", PER = 3, SPREAD = 150, BACK = 100 }, CLUSTER = { CMD_BIAS = 1.0 }, MOVE_CLEAR = { AHEAD = 300, MIN_FRAC = 0.15, AT_TARGET_R = 700, HOLD_S = 6 }, CMD_NEAR_R = 2500, ARC = { GAP = 64, AHEAD = 400, BEND = 150 }, ONE_GROUP = { CORE_R = 900, ROW_N = 14, ROW_GAP = 140 }, LAUNCH = { REZ = 6, NEAR = 700, MAX_WAIT_S = 75 } },   --[[ ONE_GROUP (user 2026-11-30: "only be one group new units just add on to it to make it wider or fill in gaps") ]]   --[[ GAP 64 / SPREADs (user 2026-11-30: "spread out a little bit more. They were getting blocked by their own units") ]]   --[[ AA (user 2026-11-30: "The pounders died to shurikens almost every time"): 1 Lasher per 3 Pounders, behind them ]]   --[[ 2026-11-30 (user): line up at the rally and go at 3; FIGHT at the nearest group of enemy buildings (labs' build power biased); each squad's own rez bots repair the lowest-hp Pounder, then resurrect the wrecks behind it ]]   --[[ HEAVY_PUSH (user 2026-11-25): Pounder / Thug squads of 3-5 from the spine's front, attack-moving at the enemy, separate from the raids ]]   --[[ user 2026-11-24 (Blitz mirror: 17 Whirlwinds left the commander at 12%): the commander only with ~33 standing, else eco waves ]]   -- (game 4, 2026-11-23: the mass focus sent 2k launches into the enemy labs and split the army; user: "take the existing raid logic and just have it group up a little more and commit": one raid group, the raid logic picks targets)   -- (mass: 20 s at most at the stage, then it goes with what stands)
    -- T1G: endgame's unchecked commander strike stays out of the way (no AA check; it fought bomb_run for the bombers), and bomb_run leaves the
    -- fighters to the air wing / click_army between waves; a launch takes every fighter, the wave is the bombers gathered at the station
    ENDGAME = { STRIKE_MIN_VALUE = 1e12, STRIKE_PARK = false },
    -- T1GA (user 2026-11-26): the bombers bank LANDED behind the base (STATION_BACK, LAND: "if the unit is on the ground it is harder to spot")
    -- for at most 75 s (6 at least), and go at once with what stands when an enemy comes within 1300 of the bank (SCOUTED_R: "better to go with
    -- fewer bombers than to give extra time for them to build aa") -- both only in the ramp stance (plan.bomb_bank).  Every fighter escorts, 2
    -- Finches fly ahead; AA_MAX / COMMIT_AA high: get past the AA to the eco / commander; drops on eco on the way (OPPORTUNE)
    BOMB_RUN = { RALLY_FIGHTERS = false, ALL_FIGHTERS = true, FIXED_WAVE = true, GATHER_R = 1e6,   --[[ T1GA (user 2026-11-26: bombers left for the next wave could have gone with the first): every banked bomber goes ]] WAVE_SCOUTS_MIN = 0, WAVE_SCOUTS_MAX = 2, WAVE_SCOUT_NAMES = { corfink = true, corawac = true }, ENERGY_BIAS = 3,   --[[ ENERGY_BIAS (user 2026-11-26): energy producers x3 -- cripple one facet of the enemy eco ]]
                 BANK_MAX_S = 75, BANK_STANCE_FLAG = "bomb_bank", BANK_MIN = 6, NO_RETURN = true,   --[[ NO_RETURN (user 2026-11-26: "bombers can't run away"): no spent / time return, no heal pull ]]
                 STATION_BACK = 1200, LAND = true, SCOUTED_R = 1300,
                 LAUNCH_MIN = 400, RELAUNCH_MIN = 400, LAUNCH_FLOOR = 400, AA_MAX = 3.0, COMMIT_AA = 2.0, PER_TARGET = 4, OPPORTUNE = { CORRIDOR = 400, SAFETY = 1.2, GROUND = 0.5 } },   -- (GROUND: armed enemy ground units on the line too, at half their value)
    -- T1GA (user 2026-11-26: "have rush aa trigger for fighters flying over ... make it cost more to try and trade figs"): enemy fighters in our half
    -- count as an air raid (the labs' AA rush: Trashers / Slashers; all ground AA to them)
    AIR_RUSH_FIGHTERS = true,
    -- T1GA: every free fighter on posts round the base while the bombers bank (no scout sees them); a launch takes them all
    -- T1GA (user 2026-11-26: "Don't have the fighters fly over before the bombing run you just need to make an educated guess"): the air wing
    -- never sweeps the enemy eco and hunts only enemy air within 2500 of our base / its station
    AIR_WING = { NO_SWEEP = true, HUNT_NEAR_R = 2500 },
    FIGHTER_SCREEN = { POSTS = 10, R_OUT = 1400, FRONT_W = 2 },   -- OPPORTUNE (user 2026-11-24, Blitz mirror): bombers drop on eco on their line first, reloaded before their point   -- (wave scouts: eyes on an old commander sighting)
    -- (RETREAT_AWAY = { R = 900, D = 700 }, a retreating unit steps away from the nearest armed enemy, tried 2026-11-19: retreat losses did not fall -- off)   -- 2026-11-19: the same for the hurt-unit pull-back (units in no attack group)
})
