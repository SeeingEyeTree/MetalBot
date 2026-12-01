-- CORE_NEEDS (2026-11-26, user: "I think stances might also be the wrong kind of abstraction ... I want to move to a system where you give the spine a
-- need and it tries to use all the systems to meet that need"): CORE_v5's config, with production by NEED (bar_framework/needs.lua) instead of the
-- t1_air stances: mass (500 raiders, count first, quality as the 120 s budget allows: Incisor -> Brute -> Tiger -> Demon), fighters before bombers
-- (the goal system's bomb wave), and the located needs (guard / eco) from the defence side.  The share machine is t1_air's share half only
-- (machines/needs_share.lua).  No lab restrictions (user: "The spine can ask for any lab remove any restrictions it has").  The spine's door check
-- sees the buildings that really stand (GRID REAL_OBSTACLES / SLOT_GROUND_TEST; user: "spine grids growing into the starter line and labs getting
-- blocked").  Notes: knowledge/bots/needs_2026-11-26.md.  Changes from CORE_v5 are marked "NEEDS".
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
-- macro_controller.lua -- CORE_v4 (user 2026-10-30): CORE_ROWS_ECO's army (machine, stances, unit settings: "just use core rows stuff") and the scout wing, with the nano-column block instead of the mex grids
-- (line_transition/nano_cols, knowledge/bots/nano_cols_2026-10-30.md): NANO_COLS on, SECOND_SPINE off (it competes with the block for the away side).
-- Every other key is CORE_ROWS_ECO's; the block's options (ferry, recovery, T2 con lab, parking ...) are the framework defaults (LT.CFG NC_*).
-- (CORE_ROWS_ECO header follows)
-- Same bot as RAID_BOT (stances raid_open -> hold -> raid_late), with the macro and lab rules moved into the framework
-- (bar_framework/macro_runtime.lua, bar_framework/lab_rules.lua).  A bot is this config: change a key, not the code.
-- Keys and their defaults: the header and M.DEFAULTS of macro_runtime.lua.  unit_controller.lua is still RAID_BOT's, unchanged.

function widget:GetInfo()
    return {
        name    = "Macro Controller",
        desc    = "CORE_v4: the line, the nano-column block, the spine, CORE_ROWS_ECO's army, the scout wing (bar_framework/macro_runtime.lua)",
        author  = "",
        date    = "2026",
        license = "GNU GPL, v3 or later",
        layer   = 0,
        enabled = true
    }
end

local MACRO = VFS.Include("LuaUI/Widgets/frozen/CORE_NEEDS/bar_framework/macro_runtime.lua")

-- con #n (n >= 4) is queued ROW_GAP frames after the previous one came out, (and, with CON_FALLBACK_FRAMES, even with no money in the bank)
-- user 2026-11-23: a little more gap on the last few opening cons (#6-#12: 12 s, was 5 s) -- the extra mex cons cost the army value an all-in needs.
-- (eco_sim: 12 s for EVERY con from #6 on cut 20:00 income 5500 -> 4438; the rows keep adding cons all game, so only this window)
local ROW_GAP, ROW_INCOME = setmetatable({ [2] = 20 * 30, [3] = 20 * 30 }, { __index = function(_, n) return ((n >= 6 and n <= 12) and 12 or 5) * 30 end }), { [2] = 20, [3] = 30 }

MACRO.Install(widget, WG, {
    NAME        = "CORE_NEEDS",
    -- ROWS THAT SCALE (user 2026-10-26): the 4 lanes as CORE, then a new row (two halves running east and west from the middle of the line, ROW_CONS cons on
    -- each) whenever a con has no lane -- on the side away from the enemy, until the map edge or ROW_UNIT_FRAC of the unit cap.  A con is ordered 5 s after the last one is out
    -- (a metal-bank gate only slowed the T1 phase in eco_sim; CON_BANK_TRIGGER / CON_FALLBACK_FRAMES are the knobs).  T1 phase only; no air lab, so no mex grids yet.
    SCALE_ROWS  = true, ROW_START_FRAME = 0, GOV_ROWS = false,   -- ROW_START_FRAME 0 (was 5:00; eco_sim 8 seeds 2026-10-27: army spent by 6:00 5.6k vs 5.8k, income at 8:00 169 vs 124, at 12:00 358 vs 297, bank 4:00-7:00 ~120 vs ~180 and ~1000 with the line nano cap) -- old note: no con past the first 3 before 5:00: the opening metal goes to the army (replay 2026-10-27: no army spend 4:00-5:00, then a raid at 5:30; eco_sim: army share of spend by 6:00 12% -> 21%, income at 12:00 937 -> 658, still above CORE 528)
    HELP_LANES = true,   -- a con whose lane is done guards a builder on a lane still being built (real game 2026-10-27: 3 cons stood idle at the far end of their lanes from ~9:00)
     ROW_CONS = 3, ROW_BOTH = false, ROW_COLS = 32, ROW_UNIT_FRAC = 0.5, ROW_MAX = 3,   -- 3 grown rows on top of the 4 lanes; each is ONE lane (32 columns, east only), user 2026-10-26
     FAN_ENEMY = -1,  -- NEEDS (user 2026-11-27: "remove the two lanes in the line that are blocking things ... the ones towards the enemy"; the line built them
                      -- after the spine stood, outside the box the spine plans round): no back row past the line's enemy-facing edge (was 2: rows back-4..-6)
     ROW_FAN = true,   -- user 2026-11-21: rows grow 3 ways (3 side rows + 10 rows running back past the starter, nearest the lab first; line_crew LC.FAN)
    MAX_CONS    = 1e9,
    -- NEEDS (2026-11-27, opener study, user: "lab cons on repeat"; knowledge/sessions/opener_2026-11-27.md): the starter lab makes cons back to back
    -- (no gaps, no income / bank gates) and the line picks mex or wind by supply over pull (LINE_WIND_RULE "tandem", line_crew).  eco_sim 6 seeds vs
    -- the ROW_GAP pacing below: metal spent 4:00 6.4k vs 6.3k, 6:00 21.9k vs 20.0k, 10:00 125k vs 92k; income at 20:00 2.9k vs 1.9k.
    -- (Tried and worse in eco_sim: the 1-wind-lab starter line_com_w1 -7% at 4:00, lab first -13%; CMDR_ASSIST_LAB -3%; STARTER_LAB_HIGH no change.)
    CON_GAP     = setmetatable({}, { __index = function() return 0 end }), CON_INCOME = {}, CON_BANK_TRIGGER = 0, CON_FALLBACK_FRAMES = 0,
    LINE_WIND_RULE = "tandem",
    -- NEEDS (2026-11-30, user: "it makes a lot more bot cons at the start ... in close spawns that can kill it ... add some simple gates so it gets
    -- enough army value"): after con #8, con #n waits until the army is worth 250 x (n - 8), from the moment the line vehicle lab stands, to 12:00.
    -- With LT VP_NANO_ASSIST to 6:00 (below), eco_sim 6 seeds: army spend / slimegirl3 baseline 6:00 0.27 -> 0.94, 8:00 1.28 -> 0.82, 10:00 1.77 -> 1.53;
    -- cons at 6:00 36 -> 24; metal spent by 10:00 -6%.  (Gate alone 6:00 0.57; assist alone 0.89; gating before the lab stands cost 10-17%.)
    CON_ARMY_GATE = { after = 8, per_con = 250, till = 12 * 60 * 30, float = 0.3 },   -- (float: user 2026-11-30 real game "was floating 2k metal" -- no hold while the bank is over 30%)
    -- needs-opener (2026-11-29, knowledge/sessions/opener_pacing_2026-11-29.md): kept back to back.  The army baseline's 4-6 min window is SHORT
    -- (18 vs 40 m/s) because the first vehicle lab is late and has little build power behind it.  Every con gap / hold that clears the window
    -- (CON_HOLD_VP, CON_GAP_SPAN, GOV_ROWS, LT VP_NANO_ASSIST) costs 13-24% of the metal spent by 10:00.  The vehicle-lab opener
    -- (STARTER_BP "line_com_vp" + EARLY_SCOUTS 2 Rascals) was -3% / -6% at 4 / 6 min but lost the 8:00 window: off.
    -- was: CON_GAP     = ROW_GAP, CON_INCOME = ROW_INCOME, CON_BANK_TRIGGER = 150, CON_FALLBACK_FRAMES = 5 * 30,   -- eco_sim (ecosim/sweeps/rows1.json, 6 seeds): a bank gate (100-600) is slower than a con every 5 s: income at 10:00 288 / 283 / 220 / 181 vs 358
    -- ROWS: lines that scale with cons (user 2026-10-27); everything else is CORE (state machine, Dragon sink).
    -- (scouts, AA and the raid-response floors of the lab rules still make their few units)
    -- ARMY_SHARE_FIXED (nil = off): the army share comes from CORE's state machine (MACHINE below, machines/core_default.lua), user 2026-10-27; a number pins it (0 = pure scaling)
    SINK        = false,   -- NEEDS (user 2026-11-27: "See if the spine can take over the responsibility of the sink"): Dragons are the needs' dragon class, built by the spine
    -- was: SINK = true,             -- T1GA (user 2026-11-26: "make sure that the sink is on"): Dragon sink labs once the spine cannot spend the income.  T1G: false.  (T1G: no Dragon sink (a float goes into more T1 spine blocks: slot_spine GRID float growth).  CORE_v4: metal sink on (metal_sink.lua): extra labs make Dragons once the spine cannot spend the income
    SINK_UNIT   = "corcrwh",       -- the sink unit: a Dragon (the framework default, named here so it is visible)
    -- user 2026-10-26 (slimegirl game): nothing is known about the enemy at first, so the army share is 35% (SHARE.unscouted) and the units hold at home;
    -- once the enemy is located, game_plan's `scout` rule picks raid_open (weak enemy army) or stays on hold (strong), see strategy_hooks.game_plan
    -- PROXY (user 2026-11-08, proof of concept; bar_framework/proxy_base.lua): when the raids trade badly, a forward base 4k from the enemy's build power near a
    -- map edge -- an air con builds a vehicle plant, the sink's lift flies 4 nanos in, area_defence holds it.  FORCE_FRAME = the test (8:00 whatever the trade):
    -- remove it to start only on bad trades.
    -- user 2026-11-08 (second version): two raid groups take the spot first (unit side PROXY_ARMY), then 8 nanos come in one escorted wave (CONVOY), and the
    -- CREW (proxy/crew.lua: the air con + 4 T1 cons from the proxy lab) builds nanos, Twin Guards, Thistles and a T2 lab; the labs make Pounders / Tzars.
    -- (GROUND_CON: the lab's builder is a spine ground con flown in with the convoy, under its escort; the air con only if none can be lifted)
    PROXY = false,   -- user 2026-11-21: proxy off by default (in every game vs people it was useless or lost the game; knowledge/sessions/human_games_2026-11-21.md)
    -- was: PROXY = { FORCE_FRAME = 8 * 60 * 30, NANOS = 8, CONVOY = true, BEACH = true, CREW = {}, GROUND_CON = true, GROUND_CONS = 3, SCOUTS = 0, BEACH_WAIT_S = 240 },   -- (SCOUTS 0: the Condor waves never showed in a real game; the proxy's air lab scouts instead)   -- (SCOUTS: Condors for the guns' targets, 2026-11-08)
    -- CAP_MODE (user 2026-11-08, bar_framework/cap_mode.lua): at 90% of the cap T1 eco is reclaimed (self-destructed where no nano reaches) to keep 200
    -- slots free for Dragons and the proxy; the labs build only Dragons, air scouts, Demons, Behemoths and cons; the unit side culls fighters, Wasps,
    -- Shurikens and T1 army and sends everything else at the enemy.
    -- T1G: no CAP_MODE (it builds Dragons / Demons / Behemoths).  CORE_v4: CAP_MODE = {},
    DEFENCE_INTERRUPTS = { T2_INCOME = 600, AA_NAMES = { "corerad", "corrl" } },   -- NEEDS: air flying at a spine grid -> a con drops an Eradicator, every nano in reach builds it (user 2026-11-27).   -- NEEDS: T2 pop-ups once income allows (user: a threatened grid gets heavy units AND defence).  CORE_v5: 1e9 (T1 only).   -- T1G: Twin Guards only, never the T2 Viper pop-up.       -- user 2026-11-23: standby cons drop Twin Guards / Viper pop-ups / AA at the forward spine and the nano columns when the units cannot hold a raid (bar_framework/defence_interrupts.lua)
    LINE_CONS_HIGH = true,         -- user 2026-11-08: the line's cons build at HIGH builder priority (first dibs on metal over the spine nanos)
    CMDR_TO_SPINE = true,          -- user 2026-10-27: the commander moves to the spine once its part of the row is done
    TICK_PHASE = 3,                -- 2026-11-22 (KPF 20): the macro's 10-frame tick runs 3 frames after the unit controller's planning frames
    CMDR_HIDE = true, CMDR_HIDE_AT = "spine",   -- user 2026-11-23: the commander hides behind the spine (better defended than the nano columns' edge)              -- 2026-11-22 (KPF 10): once the nano-column block is placed the commander hides at its far edge (jammer + 2 AA, cloak when an enemy is near)
    CAP_T1_FRAC = false,           -- T1G: T1 units are the whole army (strategy.lua would drop them from the stances at 60% of the cap: eco_sim army spend -> 10 m/s from 14:00)
    ARMY_SHARE_MAX = 0.8,  -- NEEDS: no air all-in (CORE_T1G: 0.8).         -- T1GA: the air all-in runs at 0.95 (t1_air allin).  CORE_T1G: 0.8
             -- user 2026-10-29 (BM_akumar6 game: the share sat at 1.0 for 2.5 min and the income went flat): never more than 80% to the army, at least 20% eco
    -- 2026-11-08 (AREA_DEFENCE): v4_rows_raid with the wall stances (12 Incisors / 10 Brutes : 1 Pounder) and defended eco bursts (machines/v4_defence.lua)
    MACHINE    = "needs_share",   -- NEEDS: t1_air's share machine only; the needs pick the units.  CORE_v5: "t1_air"
    NEEDS      = { HEAVY_FRONT = 0.4,   --[[ heavy units from the 40% of their labs nearest the enemy ]] PORTFOLIO = { HEAVY_N = 100, WAVE_MIN = { 60, 30 }, WAVE_INCOME_S = 15 },   --[[ the flow of army spending (needs/portfolio.lua) ]] PLAN = { army = "raid", survive = false, support = "unless_raided", raid_groups = 5, batch = true, prod_s = 3, bomb_bank = true } },   -- NEEDS (bar_framework/needs.lua): the doctrine stance's plan = t1ga_ramp's, without the ramp
            -- T1GA: raid -> mix -> ramp on game state (machines/t1_air.lua).  CORE_T1G: "t1_goals"
          -- T1G: the goal system's posture -> t1g_* stances, never past T1.  CORE_v4: "v4_demons".      -- user 2026-11-09: v4_defence with T3 = Demons in a line (+ AA when air is near), no Tzar groups; also on the first lab that builds Demons.  Was "v4_defence".
    -- (v4_defence's history: user 2026-11-01: raid stances only (rows_eco_legacy without t1_hold / t2_hold; machines/v4_rows_raid.lua).  Was "rows_eco_legacy".)
    -- state machines (machines/core_default.lua, machine_editor.html): when to switch stance and army share; the options below are the fallback if it fails to load
    STANCE     = "t1g_raid",          -- opening game plan: hold until the enemy is located
    HOLD_STANCE = "t1g_fortify",          -- after bad trades while behind (strategy_hooks.game_plan)
    PLAN        = { raid = "t1g_raid", hold = "t1g_fortify", start_hold = true, scout = { min_stay = 1800 } },
    SHARE       = { unscouted = 0.35 },
    ESTOR_SLOTS = 2,               -- the last two slots of the commander row hold energy storage (line_crew)
    LATE_STANCE = "t1g_raid_brutes",     -- once the unit cap is filling (strategy_hooks.cap_switch)
    -- fast stance transitions (2026-10-16, slot_spine.lua): labs swapped in two waves, a resident T1 vehicle + T2 bot con per block,
    -- no nano parking near a swap, an idle lab becomes a T2 bot lab
    SINK_MAX    = 40,              -- 2026-10-25: 10 labs absorb ~4.3k m/s (10 x ~430) and the bank floated to 600k at 9.4k income; one lab with 32 decoys takes ~430 m/s
    SINK_PARALLEL = 5,             -- labs being placed at once (24+ are needed at 9-10k m/s)
    -- user 2026-11-04: the sink makes its own decoys and brings its own build power (eco_sim 2026-11-04, 30 min at 0 / 20 / 60% army: the line's 6 decoy labs made
    -- 40-50 decoys a minute where 100-120 were needed, 0.7-2.4M metal wasted; their exits got blocked in real games).  DECOY_LINE is off (LT_CFG below).
    --   SINK_DECOY_LABS: T2 bot labs at sink spots, placed by a T1 bot con flown there, 11 decoys of their own (~3.9k BP, a decoy every ~9 s)
    --   SINK_LIFT: nano-column nanos flown to the sink sites (16 per decoy lab, up to 32 per sink lab), given back as decoys arrive (bar_framework/sink_lift.lua)
    SINK_DECOY_LABS = true, SINK_LIFT = true,
    SINK_HELPERS = 1,              -- (was 6) the lifted nanos build the lab frames; 6 air-con helpers per frame took the block's cons (eco_sim 2026-11-04: mohos 813 vs 887 at 20:00)
    SINK_NURSERY = "rows",         -- user 2026-11-04: when the block's idle nanos run out, the nano fronts fill the rows the pattern skipped (and refill them once flown)
    SINK_FORECAST = true,          -- user 2026-11-04: the sink sizes itself for the surplus 150 s ahead (the eco's spending falling off, nano_cols/plan.lua forecast)
    SINK_CAP_RESERVE = 40,         -- no new decoys (and no nanos lifted) while fewer than 40 + 2 per sink lab unit-cap slots are free: the Dragons need them
    SINK_PITCH  = 512,             -- room for a lab's ring of lifted nanos between spots (was 384)
    SINK_ROW = 7, SINK_SPARE_ROWS = 6,   -- wider rows, and more spare ones (eco_sim 2026-11-04: "no free sink spot" at 25:56 with 25 labs; with the 512 pitch many spots fall off the map)
    -- the 4-6k opening (CORE_6K, user 2026-10-26): few nanos on the line and the spine until 7:00 -- the metal goes to the army.  CORE_6K's other half (GRIDS_OPENING 1 / MAX 2, no air-con reserve) is NOT used:
    -- in eco_sim it cut 20-min income from ~4.9k to ~0.9k for about the same army
    -- LINE_NANO_CAP removed 2026-10-27 (user): the line builds as many nanos as it can use -- they are the build power the eco scales with; eco_sim: with the cap the bank sat at ~1300 at 5:00, without ~400

    -- the air lab (and with it the mex grids) is built at 6:00 (best of 6/7/8/9/10:00 in eco_sim, ecosim/sweeps/rows4.json; 3 one-lane rows run dry ~8:30); the spine starts early so the army is not held back
    LT_CFG      = { SHARE_GOV = true, GOV_KEEP_GRIDS = true, NANO_CREW_PAUSE_SHARE = 0.5, GOV_AIR_LAB = true, SHARE_GOV_ALPHA_CAP = 0.6, SHARE_GOV_MIN_ALPHA = 0.5,   -- the share governor makes the machine's high shares (start 1.0, push 0.8, attack 1.0) bind, capped at 60% (eco_sim opening4.json: army 37% of spend by 6:00, 28% by 8:00, income at 20:00 3.7k vs 4.8k without it)
        -- air lab at 6:00 (user 2026-10-27: 4:00 / 5:00 / 5:30 ate too much metal and energy; eco_sim, 8 seeds, 20% army, income at 20:00: 2:30 6342, 3:00 6647, 3:30 6809, 4:00 7068, 4:30 6374, 5:00 5472, 6:00 4388; with no army 3:00-3:30 is best, 8.6-8.9k)
        -- user 2026-10-27 (replay): the lab was late and the bank floated -- from 5:00 it goes down as soon as the metal bank floats (AIR_LAB_FLOAT), 7:00 at the latest
        EARLIEST_FRAME = 150 * 60, LATEST_FRAME = 210 * 60, AIR_LAB_FLOAT = true, AIR_LAB_INCOME = 110, GOV_AIR_LAB_MAX = 600,   -- mirror 2026-10-27: the army share kept the bank ~0 until 7:15, so the bank test never passed; income 110 m/s is reached ~5:30; the governor may hold the lab 20 s at most
        NANO_COLS = true,      -- user 2026-10-30: the nano-column block replaces the mex grids (eco_sim: income doubling 1.71 min vs 2.52 for the grids)
        SECOND_SPINE = false,  -- (CORE_ROWS_ECO: true) off with the block: both want the away side.  user 2026-10-27: build power in two places -- line cons that finish a lane start a second spine (line_transition/spine2.lua), so losing one is not fatal
        SPINE_EARLY = true,    -- the spine (and with it the labs' army want) starts when the vehicle plant has a site, not with the first grid: the army starts at 4:00, the air lab at 5:30.  (These four options sat inside the comment above until 2026-10-27 and were never applied.)
        NANO_FIRST = 2, GRID_REACH = true, GRID_REACH_WAIT = 1800,    -- a new grid opens only when a finished nano reaches one of its nano spots (replaces the bridge nano); after 60 s of waiting it opens anyway (eco_sim rows6.json: no wait limit 1722 m/s at 18:00, 60 s 2858, 20 s 2774, gate off 2890)
        GRID_BRIDGE = false,   -- every grid starts with 2 chained nanos; a grid out of reach of a nano gets a bridge nano from its neighbour first (user 2026-10-26)
         VP2 = false, SPINE_AT_VP = true,   --[[ needs clean-up A (2026-11-29, user: "the first two spine labs are vehicle labs"): the spine's own 2 vehicle labs (SPINE_CFG.GRID.FIRST_LABS) take the second line vehicle lab's place; the first block opens when the line vehicle lab stands ]] RAID_FOCUS = false, VP_NANO_ASSIST = true, VP_ASSIST_UNTIL = 6 * 60 * 30, VP_ASSIST_PRIO = 2.2,   --[[ 2026-11-30 (user: the 2 locked nanos could not help the spine's first nanos): spine frames outrank the lab ]]   --[[ NEEDS 2026-11-30: line nanos keep building the vehicle lab's army to 6:00 (CON_ARMY_GATE note) ]] VP_NANOS_FIRST = true, AIR_LAB_NANOS_FIRST = true, AIR_LAB_NANO_ASSIST = false, VP_WAIT_AIR_LAB = false, VP_DONE_FRAME = 4 * 60 * 30 + 15 * 30, GRID_FAST_INCOME = 1, LAB_NANOS_FIRST_GRID = true, GRID_START = { cap = 2, eco = 0, nanos = 2, wait = 30 * 30 }, T2BOT_LAB = false, DECOY_LINE = false, REZ_LAB = false,   --[[ NEEDS (package C, 2026-11-29): no rez lab; rez bots via lab orders (lab_controller REZ_ORDERS); was REZ_LAB = true, REZ_LAB_INCOME = 250 ]]
         SCOUT_LAB = false, RADAR_RING = true, RADAR_RING_ANY_LAB = true,   --[[ NEEDS (package C, 2026-11-29): no scout labs (the wing asks any lab: unit_controller SCOUT_WING ORDERS); the ring's cons from any lab ]] NC_RADAR = true, NC_BUILD_AFTER_NANOS = 3, T2BOT_INCOME = 400, NC_T2_LAB_INCOME = 450, NC_WIND_UNTIL_FUSION = 4,
         NC_T2_LABS_MAX = 16, NC_T2_LAB_AIR_EXTRA = 2, NC_T2_LAB_FLOAT_S = 45,
         NC_T1_AIR_LAB = 280,
         NC_WIND_ROWGAP = true,   -- user 2026-11-21: gaps between wind rows (blueprints/general/nc_wind_block_rowgap16.lua): costs a little eco, worth the resilience
         NC_LAB_ONE_FIRST = true,   -- user 2026-11-21: one T2 air lab first, more when wanted (the 2nd one stalled the eco)
         -- 2026-11-22 (KPF 27, user: too many T2 labs): T2BOT_LAB off (the legacy line T2 bot lab; the spine makes its cons from its own labs), and a
         -- second+ T2 air lab only once every block lab is >= 50% utilized (NC_T2_LAB_NEED, user: "based on utilization ... remove the max";
         -- NC_T2_LABS_MAX / NC_T2_LAB_AIR_EXTRA / NC_T2_LAB_FLOAT_S below are ignored under it; knowledge/tracking_log.md #2)
         NC_T2_LAB_NEED = true,
         NC_LAB_FEED = { R = 400, UTIL = 0.9 },   -- 2026-11-22 (KPF 27, user): more air = more nanos round the lab (fill its N-col rows, never park them), not more labs
         NC_LEAP = { FRONTS = 4, MOST_FRAC = 0.75, CREW = 3, PULL_UNTIL = 8, TRANSPORTS = 3, TRANSPORTS_MAX = 8, HOP_AT = 0.5, FILL = { income = 300 } },   -- user 2026-11-21: watch the leapfrog crews in game (eco_sim: ahead to ~10:00, behind 12-20 min; nano_cols/crews.lua)
         NC_PLAN = true, EP_RATIO = false,
         NC_LAB_RESERVE = { EVERY = 4, OFFSET = 2 },
         -- T1GA (t1ga_t2air, plan.air_prep): T2 air labs + fed nanos in the reserved spots for 60% of the income on the T2 air comp, energy >= 30 E/m
         NC_AIR_PREP = { SPEND_FRAC = 0.6, LAB_BP = 1500, E_RATIO = 30, MAX_LABS = 12, PARALLEL = 2, UNITS = { corhurc = 0.38, corvamp = 0.16, corape = 0.14, corawac = 0.03 } },   -- T1GA (user 2026-11-26): T2 air lab spots kept empty so every nano reaches one; labs only there, only when wanted
         -- (T1GA v1 had NC_AIR_PREP here: T2 air labs + fed nanos + an energy floor; v2 spends on T1 air plants from the spine instead)
         LANE_CON_TO_SPINE = 3,   -- user 2026-11-23: idle line cons (lane done) help the forward spine grow (slot_spine WantsBuilders)
         NC_ESTOR = { AFTER = 6, N = 1 },   -- NEEDS (user 2026-11-27): one block of 6 energy storages in the nano columns (wiggle room for a wind eco)
         NC_LINE_CONSOLIDATE = true, WIND_LATTICE = 64,   -- (WIND_LATTICE 64: the line's winds sit in 64-elmo slots -- the 48 lattice was the old mex grids')        -- NEEDS (user 2026-11-27: "Wind never seemed to consolidate"): the line's winds are consolidated / reclaimed near the unit cap
         NC_MEASURE = true,   -- package B (2026-11-29): [NCM] rows (chain / ground / extent measures; logging only)
         -- package B (user 2026-11-29; knowledge/bots/nanocols_chain_ground_2026-11-29.md): new nanos chain to standing ones and get their help from the
         -- start; ground cons first (air only at T2 / walled off / no ground con free), step-back order; finished line cons go to a free pool for the
         -- spine and the block (no HELP_LANES guard, no 3-con cap); the block's rows are checked live against the spine
         NC_CHAIN = { HELP = 4, HANDOFF = 0.05, WAIT = true, MAX_WAIT_S = 90, PARK_GATE = 0.25 },
         NC_GROUND = { AIR = "fallback", LIFT_R = 1500, FAIL_AIR = 2 },
         NC_KEEP_OFF_SPINE = { PAD = 200 },
         LINE_DONE = "pool",
         NC_UNIT_FRAC = 0.55 },        -- user 2026-11-08 ("it was building the nano col larger than the unit cap would allow"): the block's eco budget 70% -> 55% of the cap   -- user 2026-11-04: the block's mex / energy choice by look-ahead (nano_cols/plan.lua); the energy push uses the same target (no fixed 15)   -- user 2026-11-01: one T1 air lab in the block from 280 m/s: the air lift's transports (Quakers / flak trucks to their groups) and more fighters   -- user 2026-10-31: a lab block holds TWO T2 air labs; up to 10 labs, 2 more while enemy air is near a raid (raidAir), 1 more while the bank floats over 45 s of income.  T2 earlier (600 -> 400 / 450) but wind goes on until 4 fusions stand (user 2026-10-30: E stalled and metal floated; eco_sim 4 seeds: income at 18:00 2591 vs 2520, metal float at 16:00 11.5k vs 13k)
    --     -- NC_BUILD_AFTER_NANOS 3 (user 2026-10-30; eco_sim: first block 7:46 -> 7:01) -- SPAM_LAB (user 2026-10-30): a T1 bot lab + 4 nanos on the line that makes Grunts for the army groups' spam element (line_transition/spam_lab.lua; unit_controller SUPPORT)   -- REZ_LAB: a T1 bot lab on the line for the rez floor (line_transition/rez_lab.lua)        -- a T2 bot lab on the line's last slots at 600 m/s (t2bot_lab.lua): T2 bot cons for the blocks
    -- SCOUT_LAB (SCOUT WING, user 2026-10-30): an air lab (from 7:00) + a vehicle lab (at 250 m/s), 2 nanos each, past the end of lane 4, that make only scouts, rebuilt when killed (line_transition/scout_lab.lua; unit_controller SCOUT_WING)
    SPINE_CFG   = { COVER_FRAC = 0.99,   --[[ (user 2026-11-25: the spine must add bot labs for rez bots / Thugs; at 0.95 the 4% Thug share never got a lab) ]] CONS_MIN = 2, CONS_PER_INCOME = 150, CONS_MAX = 10, EARLY_CONS_LABS = 3, EARLY_CONS_UNTIL = 8 * 60 * 30, CON_CAP = 1, CON_CAP_UNTIL = 8 * 60 * 30, NANO_SHARE_CAP = 0.8,   --[[ 2026-11-24 (game I1: 1 block / min, 60 spine nanos for a need of 242 at 17:40, the army got 20-25% of the spend): more cons, the 1-con cap ends at 6:00, nanos sized to 80% ]] NANO_BUILD_UTIL = 0.45, LAB_MIN_NANOS = 2, CORE_NANOS = 2, GUARD_NANOS = false, BLOCK_LAB_NANOS = 4, RUSH_NANOS = false, RUSH_SHARE = 2, REBUILD_NANOS = true, FLOAT_MULT = 2.5, EARLY_CONS = 1, FIRST_VP = 2, FIRST_LAB_NANOS = 2, LAB_CANDIDATES = { "corlab", "corvp", "corap", "coraap", "coravp", "coralab", "corgant" }   --[[ NEEDS: every lab (Tigers: coravp, Sumos: coralab, Demons: corgant) ]]   --[[ T1GA: the T1 air plants for the bomber ramp, the T2 air plant for t1ga_t2air ]], RECLAIM_UNNEEDED = true, RECLAIM_DELAY = 0, FAST_CLEAR = true, RECLAIM_ON_STALL = true   --[[ T1GA (user 2026-11-26: "as soon as an air lab is not needed it should be eaten ... If you stall on m eat a lab"): unneeded labs are cleared at once by every nano in reach; surplus labs too while metal stalls ]], FRONT = 600, BLOCK_PITCH = 320, WAVE_SWAP = true, BLOCK_CONS = true, BLOCK_CON_UNITS = { "corcv" }, AIR_LABS = { coraap = true }, IDLE_LAB_T2 = true, BUILD_AHEAD = 0.5, NANO_UTIL_GATE = 0,
        -- user 2026-11-23: the FORWARD SPINE (slot_spine GRID): small blocks (a T1 lab + 4 nanos) on a lattice growing toward the fighting / the
        -- enemy's build power; T2 labs swap into the lanes, gantries into the crossings, nanos fill what the swaps empty (knowledge/bots/forward_spine_2026-11-23.md)
        GRID = { CHAIN = true, FIRST_LABS = { "corvp", "corvp" }, EARLY_BLOCKS = 1,   --[[ needs clean-up A (2026-11-29): nanos nearest-first to the standing build power, the anchored block opens, 2 nanos flown in when nothing reaches; the first 2 spine labs are vehicle labs (no other lab before them); one block at a time early (the next when a lab wants a slot) ]] SIDE = 6,   --[[ NEEDS (user 2026-11-27: "The spine grows in the direction of the enemy so you have build power closer to the enemy"): no PULL "home" -- the main spine grows toward the fighting / the enemy; the offshoots ring the base ]] SIDE_COST = 0, COLS = 2, LEAP = false,   --[[ T1GA (user 2026-11-26: "have the spine grow around the base instead of towards the enemy"): PULL home, wide, no leap ]] SHORT_GROW = { MARGIN = 4, FROM = 8 * 60 * 30, AHEAD = 1.5 }, PARALLEL = 4, FLOAT_CONS = 8, REAL_OBSTACLES = true, SLOT_GROUND_TEST = true,
            LAB_UTIL_GATE = { UTIL = 0.45, AGE_S = 60, FEED_S = 30 },   -- NEEDS (user 2026-11-27): nanos round the T2 labs we have before more T2 labs (a new one at 45% utilization)
            OFFSHOOTS = { N = 3, AIR_DROP = 4, ROWS = 0, SIDE = 8 } },   -- (ROWS 0 / SIDE 8: user 2026-11-27, "grow 1 layer around the base, one grid deep" -- each offshoot is an edge strip)   -- NEEDS (user 2026-11-27): mobile grids -- 3 offshoots round the base edge, each block's con + 4 nanos flown in   -- NEEDS: the door check sees the real buildings (user: the spine grew into the starter line)   -- SHORT_GROW / HIGH (user 2026-11-24: "you just need way more nanos and labs"): short of the nanos the spend needs, the lattice grows as if floating (4 blocks at once, 8 cons); its labs and nanos at HIGH builder priority (the nano columns' focus nanos are HIGH)
          -- LEAP (user 2026-11-24): far from the fight (> 4k) the spine opens its next block 2 rows ahead, the first 3 with 2 nanos flown in
        -- (user 2026-11-23, game 3's T3 swap took 3 min with no units made: WAVE_SWAP on = every lab the new stance drops keeps making the old
        -- stance's units; corgant out of AIR_LABS = a T2 ground con from the spine's plants may place the gantry too, not only an air con)
        PARK_FRONT = true, KEEP_UNTIL_BUILT = true, CON_PLAN = true },   -- NEEDS: CON_PLAN = the right con to any lab (con_plan.lua)   -- NEEDS: KEEP_UNTIL_BUILT = make before break (the tier climb reclaimed the T1 plants before the T2 / T3 ones stood)   -- user 2026-11-23: parked nanos are the ones furthest from where units are needed (a raid at home, else the front)
    -- SPINE_CFG (user 2026-11-08: "The bot lab that makes cons for the spine got blocked. Just remove it and use air cons for the t3 labs in the spine"): no T2
    -- bot lab in the spine's candidates and no T2 bot con as a block resident; the T3 lab is an AIR_LABS lab (a T2 air con places it, like the T2 air plant).
    -- SPINE_CFG (user 2026-10-27): GUARD_NANOS false = nanos in the spine are left alone (no guard of a lab), they are only parked to the army share; REBUILD_NANOS replaces nanos the enemy killed
    -- everything else: the defaults in macro_runtime.lua (RAID_BOT's values)
})
