-- [single-client shim, team 0] added by single_client.py; see its docstring
do
    local T = 0
    local RS, RV, RWG = Spring, VFS, WG
    local G = (getfenv and getfenv(0)) or _G

    -- --profile: P is this team's shim cost record. Every engine function reached through the shim goes through a timed
    -- proxy (P.eng: engine ms per function, P.innerMs/innerN: total), and every shimmed Spring function is timed as a
    -- whole at the end of this block (P.api: gross ms, engine ms inside it, calls, engine calls inside it). The shim's
    -- own Lua cost is gross - engine; the timer overhead (P.rec inside a measured interval, P.unrec outside it) is
    -- calibrated once and subtracted when [SHIMMS] rows are written.
    local P
    if false then
        RWG.__mbShimProf = RWG.__mbShimProf or {}
        P = RWG.__mbShimProf[T]
        if not P then
            local GT, DT = RS.GetTimer, RS.DiffTimers
            P = { eng = {}, api = {}, innerMs = 0, innerN = 0, visN = 0, rec = 0, unrec = 0, lastRow = 0, rowT = GT(),
                  GT = GT, DT = DT }
            local real = RS
            local function fin(e, t, ...)
                local dt = DT(GT(), t, true)
                e[1], e[2] = e[1] + dt, e[2] + 1
                P.innerMs, P.innerN = P.innerMs + dt, P.innerN + 1
                return ...
            end
            P.fin = fin
            P.proxy = setmetatable({}, { __index = function(tb, k)
                local f = real[k]
                if type(f) ~= "function" or k == "GetTimer" or k == "DiffTimers" then return f end
                local e = P.eng[k]
                if not e then e = { 0, 0 }; P.eng[k] = e end
                local w = function(...) local t = GT(); return fin(e, t, f(...)) end
                rawset(tb, k, w)
                return w
            end })
            -- calibrate: an empty call through the proxy path, N times
            local dummy, e, N = function() end, { 0, 0 }, 5000
            local t0 = GT()
            for _ = 1, N do local t = GT(); fin(e, t, dummy()) end
            local tot = DT(GT(), t0, true) / N
            P.rec = e[1] / N
            P.unrec = math.max(0, tot - P.rec)
            P.innerMs, P.innerN = 0, 0
        end
        RS = P.proxy
    end

    local floor, unpack = math.floor, unpack or table.unpack
    local spAlly, spTeam, spLos = RS.GetUnitAllyTeam, RS.GetUnitTeam, RS.GetUnitLosState

    -- 3 = own allyteam or in LOS, 2 = radar blip of a known type, 1 = untyped radar blip, 0 = unseen
    local function vis(u)
        if P then P.visN = P.visN + 1 end
        local a = spAlly(u)
        if a == nil then return 0 end
        if a == T then return 3 end
        local n = spLos(u, T, true)
        if type(n) ~= "number" then return 0 end
        if n % 2 == 1 then return 3 end
        -- a blip keeps its type only if seen in LOS (4) AND on radar ever since (8), as the engine's "typed" rule
        if floor(n / 2) % 2 == 1 then return (floor(n / 4) % 2 == 1 and floor(n / 8) % 2 == 1) and 2 or 1 end
        return 0
    end
    local function filt(list)
        if type(list) ~= "table" then return list end
        local out = {}
        for i = 1, #list do
            local u = list[i]
            if vis(u) > 0 then out[#out + 1] = u end
        end
        return out
    end
    local function own(u) return spTeam(u) == T end

    local S = setmetatable({}, { __index = RS })
    S.GetMyTeamID       = function() return T end
    S.GetMyAllyTeamID   = function() return T end
    S.GetLocalTeamID    = function() return T end
    S.GetLocalAllyTeamID = function() return T end
    S.GetSpectatingState = function() return false, false, false end
    S.IsReplay = function() return false end
    local myPlayer = RS.GetMyPlayerID and RS.GetMyPlayerID()
    S.GetPlayerInfo = function(pid, ...)
        local r = { RS.GetPlayerInfo(pid, ...) }
        if pid == myPlayer and r[1] ~= nil then r[3], r[4], r[5] = false, T, T end  -- spectator, team, allyteam
        return unpack(r, 1, table.maxn(r))
    end

    local echo, tag = RS.Echo, "<T" .. T .. "> "
    S.Echo = function(a, ...) return echo(tag .. tostring(a), ...) end

    for _, name in ipairs({ "GetAllUnits", "GetVisibleUnits" }) do
        local f = RS[name]
        if f then S[name] = function(...) return filt(f(...)) end end
    end
    -- Area queries take an optional team selector (a team id, or MY_UNITS -2 / ALLY_UNITS -3 / ENEMY_UNITS -4),
    -- which the engine resolves against the SPECTATOR's allyteam. Resolve it against T instead.
    local ALL, MY, ALLY, ENEMY = RS.ALL_UNITS or -1, RS.MY_UNITS or -2, RS.ALLY_UNITS or -3, RS.ENEMY_UNITS or -4
    for name, argc in pairs({ GetUnitsInCylinder = 3, GetUnitsInRectangle = 4, GetUnitsInSphere = 4,
                              GetUnitsInBox = 6, GetUnitsInPlanes = 1 }) do
        local f = RS[name]
        if f then
            S[name] = function(...)
                local args = { ... }
                local sel = args[argc + 1]
                if sel == MY or sel == ALLY then args[argc + 1] = T; return f(unpack(args, 1, argc + 1)) end
                if sel == ENEMY then
                    args[argc + 1] = ALL
                    local r, out = f(unpack(args, 1, argc + 1)), {}
                    for i = 1, #(r or {}) do
                        local u = r[i]
                        if spAlly(u) ~= T and vis(u) > 0 then out[#out + 1] = u end
                    end
                    return out
                end
                return filt(f(...))
            end
        end
    end
    S.GetTeamUnits = function(team, ...)
        local r = RS.GetTeamUnits(team, ...)
        if team == T then return r end
        return filt(r)
    end
    for _, name in ipairs({ "GetTeamUnitCount", "GetTeamResources", "GetTeamStatsHistory", "GetTeamUnitsCounts",
                            "GetTeamUnitsSorted", "GetTeamUnitsByDefs", "GetTeamUnitDefCount" }) do
        local f = RS[name]
        if f then S[name] = function(team, ...) if team == T then return f(team, ...) end return nil end end
    end

    local function gate(names, need)
        for _, name in ipairs(names) do
            local f = RS[name]
            if f then S[name] = function(u, ...) if u and vis(u) >= need then return f(u, ...) end return nil end end
        end
    end
    gate({ "GetUnitDefID" }, 2)
    gate({ "GetUnitPosition", "GetUnitTeam", "GetUnitAllyTeam", "GetUnitBasePosition", "GetUnitIsDead" }, 1)
    gate({ "GetUnitHealth", "GetUnitVelocity", "GetUnitIsBeingBuilt", "GetUnitIsBuilding", "GetUnitBuildFacing",
           "GetUnitDirection", "GetUnitHeading", "GetUnitRadius", "GetUnitIsStunned", "GetUnitStates",
           "GetUnitExperience", "GetUnitIsActive", "GetUnitRulesParam", "GetUnitIsCloaked", "GetUnitTransporter",
           "GetUnitIsTransporting", "GetUnitWeaponState", "GetUnitNearestEnemy" }, 3)
    for _, name in ipairs({ "GetUnitCommands", "GetUnitCommandCount", "GetFactoryCommands", "GetUnitWorkerTask",
                            "GetUnitStockpile", "GetUnitLastAttacker", "GetUnitResources", "GetUnitCurrentCommand",
                            "GetCommandQueue" }) do
        local f = RS[name]
        if f then S[name] = function(u, ...) if u and spAlly(u) == T then return f(u, ...) end return nil end end
    end

    for _, name in ipairs({ "IsPosInLos", "IsPosInRadar", "IsPosInAirLos", "GetPositionLosState" }) do
        local f = RS[name]
        if f then S[name] = function(x, y, z, a) return f(x, y, z, a or T) end end
    end

    S.GiveOrderToUnit = function(u, ...) if own(u) then return RS.GiveOrderToUnit(u, ...) end return false end
    S.GiveOrderArrayToUnit = function(u, ...)
        if own(u) then return RS.GiveOrderArrayToUnit(u, ...) end
        return false
    end
    local function ownList(list)
        local out = {}
        for i = 1, #list do if own(list[i]) then out[#out + 1] = list[i] end end
        return out
    end
    S.GiveOrderToUnitArray = function(list, ...) return RS.GiveOrderToUnitArray(ownList(list), ...) end
    S.GiveOrderArrayToUnitArray = function(list, ...) return RS.GiveOrderArrayToUnitArray(ownList(list), ...) end
    S.GiveOrderToUnitMap = function(map, ...)
        local out = {}
        for u, v in pairs(map) do if own(u) then out[u] = v end end
        return RS.GiveOrderToUnitMap(out, ...)
    end

    RWG.__mbTeams = RWG.__mbTeams or {}
    local tw = RWG.__mbTeams[T]
    if not tw then
        tw = setmetatable({}, { __index = RWG })
        RWG.__mbTeams[T] = tw
    end

    -- Modules see what they saw before (the LuaUI globals, no bare WG) except Spring and VFS. Normally every include
    -- shares LuaUI's one global table, so the env is shared by all of team T's widgets (and only theirs).
    RWG.__mbInc = RWG.__mbInc or {}
    local incEnv = RWG.__mbInc[T]
    if not incEnv then
        incEnv = setmetatable({ Spring = S }, { __index = G })
        RWG.__mbInc[T] = incEnv
    end
    local V = setmetatable({}, { __index = RV })
    V.Include = function(f, env, mode) return RV.Include(f, env or incEnv, mode) end
    incEnv.VFS = V

    if P then
        -- time every shimmed function as a whole (gross), and the engine time inside it (see the P block above)
        local GT, DT = P.GT, P.DT
        local function fin2(a, t, i0, n0, ...)
            local dt = DT(GT(), t, true)
            a[1], a[2], a[3], a[4] = a[1] + dt, a[2] + P.innerMs - i0, a[3] + 1, a[4] + P.innerN - n0
            return ...
        end
        for k, f in pairs(S) do
            if type(f) == "function" then
                local a = P.api[k]
                if not a then a = { 0, 0, 0, 0 }; P.api[k] = a end
                S[k] = function(...)
                    local t, i0, n0 = GT(), P.innerMs, P.innerN
                    return fin2(a, t, i0, n0, f(...))
                end
            end
        end
    end

    Spring, VFS, WG = S, V, tw
    __MB_SHIM = { T = T, vis = vis, prof = false, P = P }
end


do
    local f = function() return false end
    for _, k in ipairs({ "GiveOrderToUnit", "GiveOrderToUnitArray", "GiveOrderToUnitMap", "GiveOrderArrayToUnit",
                         "GiveOrderArrayToUnitArray", "GiveOrder" }) do Spring[k] = f end
    Spring.SendCommands = function() end
end
-- macro_controller.lua -- CORE_v4 (user 2026-10-30): CORE_ROWS_ECO's army (machine, stances, unit settings: "just use core rows stuff") and the scout wing, with the nano-column block instead of the mex grids
-- (line_transition/nano_cols, knowledge/bots/nano_cols_2026-10-30.md): NANO_COLS on, SECOND_SPINE off (it competes with the block for the away side).
-- Every other key is CORE_ROWS_ECO's; the block's options (ferry, recovery, T2 con lab, parking ...) are the framework defaults (LT.CFG NC_*).
-- (CORE_ROWS_ECO header follows)
-- Same bot as RAID_BOT (stances raid_open -> hold -> raid_late), with the macro and lab rules moved into the framework
-- (bar_framework/macro_runtime.lua, bar_framework/lab_rules.lua).  A bot is this config: change a key, not the code.
-- Keys and their defaults: the header and M.DEFAULTS of macro_runtime.lua.  unit_controller.lua is still RAID_BOT's, unchanged.

function widget:GetInfo()
    return {
        name    = "Macro Controller T0",
        desc    = "CORE_v4: the line, the nano-column block, the spine, CORE_ROWS_ECO's army, the scout wing (bar_framework/macro_runtime.lua)",
        author  = "",
        date    = "2026",
        license = "GNU GPL, v3 or later",
        layer   = 0,
        enabled = true
    }
end

local MACRO = VFS.Include("LuaUI/Widgets/bar_framework/macro_runtime.lua")

-- con #n (n >= 4) is queued ROW_GAP frames after the previous one came out, (and, with CON_FALLBACK_FRAMES, even with no money in the bank)
local ROW_GAP, ROW_INCOME = setmetatable({ [2] = 20 * 30, [3] = 20 * 30 }, { __index = function() return 5 * 30 end }), { [2] = 20, [3] = 30 }

MACRO.Install(widget, WG, {
    NAME        = "CORE_v4",
    -- ROWS THAT SCALE (user 2026-10-26): the 4 lanes as CORE, then a new row (two halves running east and west from the middle of the line, ROW_CONS cons on
    -- each) whenever a con has no lane -- on the side away from the enemy, until the map edge or ROW_UNIT_FRAC of the unit cap.  A con is ordered 5 s after the last one is out
    -- (a metal-bank gate only slowed the T1 phase in eco_sim; CON_BANK_TRIGGER / CON_FALLBACK_FRAMES are the knobs).  T1 phase only; no air lab, so no mex grids yet.
    SCALE_ROWS  = true, ROW_START_FRAME = 0, GOV_ROWS = false,   -- ROW_START_FRAME 0 (was 5:00; eco_sim 8 seeds 2026-10-27: army spent by 6:00 5.6k vs 5.8k, income at 8:00 169 vs 124, at 12:00 358 vs 297, bank 4:00-7:00 ~120 vs ~180 and ~1000 with the line nano cap) -- old note: no con past the first 3 before 5:00: the opening metal goes to the army (replay 2026-10-27: no army spend 4:00-5:00, then a raid at 5:30; eco_sim: army share of spend by 6:00 12% -> 21%, income at 12:00 937 -> 658, still above CORE 528)
    HELP_LANES = true,   -- a con whose lane is done guards a builder on a lane still being built (real game 2026-10-27: 3 cons stood idle at the far end of their lanes from ~9:00)
     ROW_CONS = 3, ROW_BOTH = false, ROW_COLS = 32, ROW_UNIT_FRAC = 0.5, ROW_MAX = 3,   -- 3 grown rows on top of the 4 lanes; each is ONE lane (32 columns, east only), user 2026-10-26
    MAX_CONS    = 1e9,
    CON_GAP     = ROW_GAP, CON_INCOME = ROW_INCOME, CON_BANK_TRIGGER = 150, CON_FALLBACK_FRAMES = 5 * 30,   -- eco_sim (ecosim/sweeps/rows1.json, 6 seeds): a bank gate (100-600) is slower than a con every 5 s: income at 10:00 288 / 283 / 220 / 181 vs 358
    -- ROWS: lines that scale with cons (user 2026-10-27); everything else is CORE (state machine, Dragon sink).
    -- (scouts, AA and the raid-response floors of the lab rules still make their few units)
    -- ARMY_SHARE_FIXED (nil = off): the army share comes from CORE's state machine (MACHINE below, machines/core_default.lua), user 2026-10-27; a number pins it (0 = pure scaling)
    SINK        = true,             -- metal sink on (metal_sink.lua): extra labs make Dragons once the spine cannot spend the income
    SINK_UNIT   = "corcrwh",       -- the sink unit: a Dragon (the framework default, named here so it is visible)
    -- user 2026-10-26 (slimegirl game): nothing is known about the enemy at first, so the army share is 35% (SHARE.unscouted) and the units hold at home;
    -- once the enemy is located, game_plan's `scout` rule picks raid_open (weak enemy army) or stays on hold (strong), see strategy_hooks.game_plan
    -- PROXY (user 2026-11-08, proof of concept; bar_framework/proxy_base.lua): when the raids trade badly, a forward base 4k from the enemy's build power near a
    -- map edge -- an air con builds a vehicle plant, the sink's lift flies 4 nanos in, area_defence holds it.  FORCE_FRAME = the test (8:00 whatever the trade):
    -- remove it to start only on bad trades.
    -- user 2026-11-08 (second version): two raid groups take the spot first (unit side PROXY_ARMY), then 8 nanos come in one escorted wave (CONVOY), and the
    -- CREW (proxy/crew.lua: the air con + 4 T1 cons from the proxy lab) builds nanos, Twin Guards, Thistles and a T2 lab; the labs make Pounders / Tzars.
    -- (GROUND_CON: the lab's builder is a spine ground con flown in with the convoy, under its escort; the air con only if none can be lifted)
    PROXY = { FORCE_FRAME = 8 * 60 * 30, NANOS = 8, CONVOY = true, BEACH = true, CREW = {}, GROUND_CON = true, GROUND_CONS = 3, SCOUTS = 0, BEACH_WAIT_S = 240 },   -- (SCOUTS 0: the Condor waves never showed in a real game; the proxy's air lab scouts instead)   -- (SCOUTS: Condors for the guns' targets, 2026-11-08)
    -- CAP_MODE (user 2026-11-08, bar_framework/cap_mode.lua): at 90% of the cap T1 eco is reclaimed (self-destructed where no nano reaches) to keep 200
    -- slots free for Dragons and the proxy; the labs build only Dragons, air scouts, Demons, Behemoths and cons; the unit side culls fighters, Wasps,
    -- Shurikens and T1 army and sends everything else at the enemy.
    CAP_MODE = {},
    LINE_CONS_HIGH = true,         -- user 2026-11-08: the line's cons build at HIGH builder priority (first dibs on metal over the spine nanos)
    CMDR_TO_SPINE = true,          -- user 2026-10-27: the commander moves to the spine once its part of the row is done
    ARMY_SHARE_MAX = 0.8,          -- user 2026-10-29 (BM_akumar6 game: the share sat at 1.0 for 2.5 min and the income went flat): never more than 80% to the army, at least 20% eco
    -- 2026-11-08 (AREA_DEFENCE): v4_rows_raid with the wall stances (12 Incisors / 10 Brutes : 1 Pounder) and defended eco bursts (machines/v4_defence.lua)
    MACHINE    = "v4_demons",      -- user 2026-11-09: v4_defence with T3 = Demons in a line (+ AA when air is near), no Tzar groups; also on the first lab that builds Demons.  Was "v4_defence".
    -- (v4_defence's history: user 2026-11-01: raid stances only (rows_eco_legacy without t1_hold / t2_hold; machines/v4_rows_raid.lua).  Was "rows_eco_legacy".)
    -- state machines (machines/core_default.lua, machine_editor.html): when to switch stance and army share; the options below are the fallback if it fails to load
    STANCE     = "legacy/raid_start_wall",          -- opening game plan: hold until the enemy is located
    HOLD_STANCE = "legacy/t1_hold",          -- after bad trades while behind (strategy_hooks.game_plan)
    PLAN        = { raid = "legacy/raid_open", hold = "legacy/t1_hold", start_hold = true, scout = { min_stay = 1800 } },
    SHARE       = { unscouted = 0.35 },
    ESTOR_SLOTS = 2,               -- the last two slots of the commander row hold energy storage (line_crew)
    LATE_STANCE = "legacy/raid_late",     -- once the unit cap is filling (strategy_hooks.cap_switch)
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
         VP2 = true, RAID_FOCUS = false, VP_NANO_ASSIST = false, VP_NANOS_FIRST = true, AIR_LAB_NANOS_FIRST = true, AIR_LAB_NANO_ASSIST = false, VP_WAIT_AIR_LAB = false, VP_DONE_FRAME = 4 * 60 * 30 + 15 * 30, GRID_FAST_INCOME = 1, LAB_NANOS_FIRST_GRID = true, GRID_START = { cap = 2, eco = 0, nanos = 2, wait = 30 * 30 }, T2BOT_LAB = true, DECOY_LINE = false, REZ_LAB = true, REZ_LAB_INCOME = 250,
         SCOUT_LAB = true, RADAR_RING = true, NC_RADAR = true, NC_BUILD_AFTER_NANOS = 3, T2BOT_INCOME = 400, NC_T2_LAB_INCOME = 450, NC_WIND_UNTIL_FUSION = 4,
         NC_T2_LABS_MAX = 10, NC_T2_LAB_AIR_EXTRA = 2, NC_T2_LAB_FLOAT_S = 45,
         NC_T1_AIR_LAB = 280,
         NC_PLAN = true, EP_RATIO = false,
         NC_UNIT_FRAC = 0.55 },        -- user 2026-11-08 ("it was building the nano col larger than the unit cap would allow"): the block's eco budget 70% -> 55% of the cap   -- user 2026-11-04: the block's mex / energy choice by look-ahead (nano_cols/plan.lua); the energy push uses the same target (no fixed 15)   -- user 2026-11-01: one T1 air lab in the block from 280 m/s: the air lift's transports (Quakers / flak trucks to their groups) and more fighters   -- user 2026-10-31: a lab block holds TWO T2 air labs; up to 10 labs, 2 more while enemy air is near a raid (raidAir), 1 more while the bank floats over 45 s of income.  T2 earlier (600 -> 400 / 450) but wind goes on until 4 fusions stand (user 2026-10-30: E stalled and metal floated; eco_sim 4 seeds: income at 18:00 2591 vs 2520, metal float at 16:00 11.5k vs 13k)
    --     -- NC_BUILD_AFTER_NANOS 3 (user 2026-10-30; eco_sim: first block 7:46 -> 7:01) -- SPAM_LAB (user 2026-10-30): a T1 bot lab + 4 nanos on the line that makes Grunts for the army groups' spam element (line_transition/spam_lab.lua; unit_controller SUPPORT)   -- REZ_LAB: a T1 bot lab on the line for the rez floor (line_transition/rez_lab.lua)        -- a T2 bot lab on the line's last slots at 600 m/s (t2bot_lab.lua): T2 bot cons for the blocks
    -- SCOUT_LAB (SCOUT WING, user 2026-10-30): an air lab (from 7:00) + a vehicle lab (at 250 m/s), 2 nanos each, past the end of lane 4, that make only scouts, rebuilt when killed (line_transition/scout_lab.lua; unit_controller SCOUT_WING)
    SPINE_CFG   = { CONS_MIN = 1, CONS_PER_INCOME = 500, CONS_MAX = 4, EARLY_CONS_LABS = 3, EARLY_CONS_UNTIL = 10 * 60 * 30, CON_CAP = 1, CON_CAP_UNTIL = 10 * 60 * 30, NANO_SHARE_CAP = 0.6, NANO_BUILD_UTIL = 0.45, LAB_MIN_NANOS = 2, CORE_NANOS = 2, GUARD_NANOS = false, BLOCK_LAB_NANOS = 4, RUSH_NANOS = false, RUSH_SHARE = 2, REBUILD_NANOS = true, FLOAT_MULT = 2.5, EARLY_CONS = 1, FIRST_VP = 2, FIRST_LAB_NANOS = 2, LAB_CANDIDATES = { "corlab", "corvp", "corap", "coravp", "coraap", "corgant" }, FRONT = 600, BLOCK_PITCH = 320, WAVE_SWAP = false, BLOCK_CONS = true, BLOCK_CON_UNITS = { "corcv" }, AIR_LABS = { coraap = true, corgant = true }, IDLE_LAB_T2 = true, BUILD_AHEAD = 0.5, NANO_UTIL_GATE = 0 },
    -- SPINE_CFG (user 2026-11-08: "The bot lab that makes cons for the spine got blocked. Just remove it and use air cons for the t3 labs in the spine"): no T2
    -- bot lab in the spine's candidates and no T2 bot con as a block resident; the T3 lab is an AIR_LABS lab (a T2 air con places it, like the T2 air plant).
    -- SPINE_CFG (user 2026-10-27): GUARD_NANOS false = nanos in the spine are left alone (no guard of a lab), they are only parked to the army share; REBUILD_NANOS replaces nanos the enemy killed
    -- everything else: the defaults in macro_runtime.lua (RAID_BOT's values)
})


-- [single-client shim] callin gate
do
    local sh = __MB_SHIM
    local T, vis = sh.T, sh.vis
    for _, name in ipairs({ "UnitCreated", "UnitFinished", "UnitFromFactory", "UnitIdle", "UnitCommand",
                            "UnitCmdDone", "UnitGiven", "UnitTaken", "UnitLoaded", "UnitUnloaded",
                            "UnitStockpileChanged", "UnitExperience", "UnitReverseBuilt" }) do
        local f = widget[name]
        if type(f) == "function" then
            widget[name] = function(self, u, d, team, ...)
                if team == T then return f(self, u, d, team, ...) end
            end
        end
    end
    for _, name in ipairs({ "UnitDamaged", "UnitDestroyed" }) do
        local f = widget[name]
        if type(f) == "function" then
            widget[name] = function(self, u, d, team, ...)
                if team == T or vis(u) == 3 then return f(self, u, d, team, ...) end
            end
        end
    end
    -- --profile: this widget's Lua time per callin, one [LUAMS] row per game-minute (the harness profiler cannot see these widgets in single mode)
    if sh.prof then
        local ms, calls, wname, lastRow = 0, 0, (widget.whInfo and widget.whInfo.name) or (widget.GetInfo and widget:GetInfo().name) or "?", 0
        local GT, DT = Spring.GetTimer, Spring.DiffTimers
        local per = {}
        for _, name in ipairs({ "GameFrame", "Update", "UnitCreated", "UnitFinished", "UnitFromFactory", "UnitIdle", "UnitCommand", "UnitCmdDone",
                                "UnitDestroyed", "UnitDamaged", "UnitEnteredLos", "UnitLeftLos", "UnitEnteredRadar", "UnitLeftRadar",
                                "FeatureCreated", "FeatureDestroyed", "RecvLuaMsg", "UnitGiven", "UnitTaken" }) do
            local f = widget[name]
            if type(f) == "function" then
                widget[name] = function(...)
                    local t = GT()
                    local a, b, c, d = f(...)
                    local dt = DT(GT(), t, true)
                    ms, calls = ms + dt, calls + 1
                    per[name] = (per[name] or 0) + dt
                    if name == "GameFrame" then
                        local n = select(2, ...)
                        if n and n - lastRow >= 1800 then
                            lastRow = n
                            local top = {}
                            for k, v in pairs(per) do top[#top + 1] = { k, v } end
                            table.sort(top, function(x, y) return x[2] > y[2] end)
                            local parts = {}
                            for i = 1, math.min(3, #top) do parts[#parts + 1] = string.format("%s=%.0f", top[i][1], top[i][2]) end
                            Spring.Echo(string.format("[LUAMS] frame=%d team=%d widget=%s ms=%.0f calls=%d | %s", n, T, (wname:gsub("%s", "_")), ms, calls,
                                table.concat(parts, " ")))
                            ms, calls, per = 0, 0, {}
                        end
                        -- one [SHIMMS] row per team per game-minute (whichever of the team's widgets gets here first)
                        local P = sh.P
                        if P and n and n - P.lastRow >= 1800 then
                            P.lastRow = n
                            local rec, unrec = P.rec, P.unrec
                            local gross, inner, nin, ncalls = 0, 0, 0, 0
                            local own = {}
                            for k, a in pairs(P.api) do
                                gross, inner, nin, ncalls = gross + a[1], inner + a[2], nin + a[4], ncalls + a[3]
                                local o = a[1] - a[2] - a[4] * unrec - a[3] * rec
                                if a[3] > 0 then own[#own + 1] = { k, o, a[3] } end
                                a[1], a[2], a[3], a[4] = 0, 0, 0, 0
                            end
                            local shimOwn = gross - inner - nin * unrec - ncalls * rec
                            local shimEng = inner - nin * rec
                            local engAll, engN, engs = P.innerMs - P.innerN * rec, P.innerN, {}
                            for k, e in pairs(P.eng) do
                                if e[2] > 0 then engs[#engs + 1] = { k, e[1] - e[2] * rec, e[2] } end
                                e[1], e[2] = 0, 0
                            end
                            local function top(list, fmt)
                                table.sort(list, function(x, y) return x[2] > y[2] end)
                                local parts = {}
                                for i = 1, math.min(4, #list) do
                                    parts[#parts + 1] = string.format(fmt, list[i][1], list[i][2], list[i][3])
                                end
                                return table.concat(parts, " ")
                            end
                            local wall = DT(GT(), P.rowT, true)
                            P.rowT = GT()
                            Spring.Echo(string.format("[SHIMMS] frame=%d team=%d wall_ms=%.0f shim_own_ms=%.0f shim_engine_ms=%.0f " ..
                                "other_engine_ms=%.0f shim_calls=%d vis_calls=%d engine_calls=%d | own: %s | engine: %s", n, T, wall,
                                shimOwn, shimEng, engAll - shimEng, ncalls, P.visN, engN,
                                top(own, "%s=%.0f/%d"), top(engs, "%s=%.0f/%d")))
                            P.innerMs, P.innerN, P.visN = 0, 0, 0
                        end
                    end
                    return a, b, c, d
                end
            end
        end
    end
end
