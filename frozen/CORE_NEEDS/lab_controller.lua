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
-- lab_controller.lua -- CORE: the configuration-driven bot (2026-10-16).
-- The lab rules are bar_framework/lab_rules.lua (RAID_BOT's, unchanged); the overrides below are the only difference from it.
-- An empty table is RAID_BOT.  Tunables and tables you can override: the header of lab_rules.lua (M.TUNABLES).

function widget:GetInfo()
    return {
        name    = "Lab Controller",
        desc    = "CORE: queue-based lab manager (bar_framework/lab_rules.lua)",
        author  = "",
        date    = "2026",
        license = "GNU GPL, v3 or later",
        layer   = 0,
        enabled = true
    }
end

local LAB = VFS.Include("LuaUI/Widgets/frozen/CORE_NEEDS/bar_framework/lab_rules.lua")

LAB.Install(widget, WG, {
    -- T1G: the only COMBAT units any lab may build (lab_broker UNIT_ALLOW; cons, scouts without guns, transports, rez bots always pass).  Rascals
    -- (corfav) are the ground scouts.
    -- (2026-11-24: armflash = the Blitz the Cortex vehicle plant builds with tweakdefs/corvp_blitz.lua; it is the cheap / floor unit too)
    VCHEAP_UNIT = "corgator",   -- (Incisors again 2026-11-24 later; "armflash" with the Blitz tweakdef)
    -- NEEDS: no UNIT_ALLOW (user: "remove any restrictions"); CORE_v5's list was:
    -- UNIT_ALLOW = { corhurc = true, corvamp = true, corape = true, corawac = true,   --[[ T1GA: the T2 air step ]] corcrash = true, cormist = true, corcrwh = true,   --[[ T1GA: Trashers / Slashers (the AA rush), Dragons (the sink) ]] armflash = true, corgator = true, corraid = true, corlevlr = true, corveng = true, corbw = true, corshad = true, corfav = true },   -- (no corthud: user 2026-11-25 "Pounders are just better than thugs ... don't add thugs"; the stances keep a Thug share only so the spine plans a bot lab, which then makes rez bots)
    -- PUSH (user 2026-11-25: "a pounder attack ... added in slowly so the fast units can keep raiding ... as the spine gets closer to the enemy try and force
    -- a pounder wall"): Pounders / Thugs at 6% of the army value, up to 25% as the spine's front lab nears the enemy (heavy_push.lua runs them)
    PUSH = { UNITS = { "corlevlr" }, SHARE_MIN = 0.06, SHARE_MAX = 0.25, FAR = 0.75, NEAR = 0.4, FROM = 6 * 60 * 30, NEAR_K = 0.5 },   -- (NEAR_K: the labs nearest the front build them first)
    REZ_OVERFLOW = 0,                 -- (user 2026-11-25, "a rez bot shortage": every T1 bot lab -- the spine's too -- puts a rez bot ahead whenever the rez lab's queue is full; else Thugs)
    REZ_START_FRAME = 8 * 60 * 30,    -- rez floor (user 2026-10-25): the line's T1 bot lab (REZ_LAB) makes rez bots from 8:00 ...
    REZ_BASE = 4, REZ_MAX = 100,      -- ... keeping at least 4 alive (more with the army).  2026-10-25 eco_sim (6 seeds): 3:00 / 8 cost 13% income at 10:00
    TICK_PHASE = 41,                  -- 2026-11-22 (KPF 20): the lab tick runs 41 frames after frame % 60 == 0, off the unit / macro planning frames
    REZ_FLOOR_PAYS = 2,               -- 2026-11-22 (KPF 16): a floor rez bot only while there is 2x its cost of wreck metal to reclaim per bot
    -- user 2026-10-31: above the floor, rez bots follow the work (rez_broker Demand: wreck metal + missing army hp), up to 100, at most one per 8 m/s
    -- of income, from the starter bot lab too (between its cons) and before 8:00 when there is reclaim near the base (REZ_DEMAND, REZ_INCOME_PER_BOT)
    AIR_SCOUTS_EARLY = 0,         -- user 2026-10-27: the air lab comes at 5:30, so the first scouts are six GROUND scouts (corfav) from the vehicle plant (unit_controller MECH.FIND_SCOUTS = 6)
    SCOUTS_FIRST = 6,             -- user 2026-10-27: the first six units out of the vehicle plant are ground scouts (inserted at the head of its queue)
    ARMY_QUEUE_MIN = 3,           -- user 2026-10-27: every army lab keeps units queued (nanos waited for the next order between units); 3 deep from 2026-11-22 (user: so it can always start the next unit at once)
    SPINE_CON_FIRST = true,       -- the spine's first ground con goes ahead of the defence picks
    SPINE_CON_PRIO = 143,         -- needs clean-up A (2026-11-29): the spine con ahead of the 6 scouts (scout-first 142)
    BUDGET_FREE_BANK = 800,       -- a metal bank over 800 lifts the army budget (labs were idle with a 2k bank)
    AA_STANDING = 0, AA_STANDING_FRAME = 5 * 60 * 30,   -- T1G: no standing Lashers (fighters are the AA).  CORE_v4: 3   -- user 2026-10-30: three ground AA at home from 5:00 (all labs were uncovered at 8:00); army groups opt in to AA through unit_controller SUPPORT
    SCOUT_LAB_DEPTH = 2,          -- SCOUT WING: each scout lab keeps two scouts queued while the wing is short (lab_rules "scout-lab")
    FIGHTER_MAX = 1000,           -- 2026-11-22 (user: "a cap can be detrimental"): the fighter target follows the enemy air (was 40 x the T1 fighter)
    AIR_PRESSURE_FIGHTERS = 6,    -- user 2026-10-31: 6 more fighters while enemy air-to-ground units are near a raid group (mb.raidAir, click_army AirPressure; DEFENCE_BOT's air)
    -- user 2026-11-01 (the "spine API"): support elements are ordered through bar_framework/lab_orders.lua at the high tier (ahead of the stance loop, paused while a raid
    -- group is at the spine) instead of group-support / support-rush; PENDING_FIRST: an "ahead" want is not asked for a pick while its lab's pending gate is shut
    SUPPORT_ORDERS = true, PENDING_FIRST = true,
    REZ_ORDERS = "normal",       -- NEEDS (package C, 2026-11-29): no rez lab; the rez room is a lab-order request "rez:floor" (lab_rules REZ_ORDERS)
    -- user 2026-11-08: air on demand.  A T1 air lab joins the spine (after the first two vehicle plants) once the fighter / Shuriken floor has been short for 20 s;
    -- Shurikens / Wasps also answer covered ground threats (cover_defence pushes them out, which is not a raid), as DEFENCE_BOT did
    SPINE_AIR_LAB = true, COVER_AIR_RAID = true,
    BLOCK_AIR_STANCE = false,  -- NEEDS: no air all-in stance.   -- T1GA: in t1ga_t2air (plan.air_allin) the nano columns' T2 air labs build the stance's air
    RAMP_AIR_LABS = false,     -- NEEDS: no bomber ramp (the bomber need instead).      -- T1GA v2: under the bomber ramp the raid / defence / floor wants leave the T1 air plants to the stance (game 4: 11 Whirlwinds at 16:00)
    SPINE_DECOYS = true,   -- NEEDS (user 2026-11-27): decoy commanders guard the spine's Dragon labs (the sink's decoys, without the sink)
    SINK = false,    -- NEEDS: the spine makes the Dragons (needs dragon class); no sink labs.  was: SINK = true,     -- T1GA: the sink labs make Dragons (the macro's SINK).  T1G: no Dragon sink.  CORE_v4: true     -- sink labs make only the sink unit (a Dragon); the macro controller's SINK / SINK_UNIT must match
    DECOY_FROM_SPINE = false,  -- user 2026-11-04: decoys come only from the sink's own decoy labs (metal_sink SINK_DECOY_LABS, lab_rules "decoy-lab")
    AIR_AA_GATE = { MIN = 2000, RATIO = 1.0, STATIC_W = 0.25 },   -- user 2026-10-29 (BM_akumar6 game: 24% of metal into Shurikens / Wasps that died to flak + Hawks): none while the enemy AA is large
})
