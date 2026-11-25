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
-- unit_controller.lua -- CORE: the unit rules are bar_framework/unit_runtime.lua (CORE's / RAID_BOT's unit controller, moved there
-- unchanged on 2026-10-25).  The strategy (stances, plan.army, share) comes from WG.Strategy, so a variant needs no code here.
-- Overrides: the header of unit_runtime.lua.

function widget:GetInfo()
    return {
        name    = "Unit Controller T0",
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
    AREA_DEFENCE = { THREATS = { FORT_R = 1200 } },   -- 2026-11-19 FORT_R: a threat next to enemy armed static is held off out of its reach, not charged
      -- (ARMY = { GROUP_NEAR_R = 2000 }, raid-group units near our eco borrowed too, was tried 2026-11-19: ledger 1.04, the borrowed army traded 0.81 -- off)   -- 2026-11-19 FORT_R: a threat next to enemy armed static is held off out of its reach, not charged
    -- PROXY_ARMY (user 2026-11-08, the proxy base): when the macro side picks a proxy spot, 2 raid groups stop raiding and take it (clear scouts, hold a
    -- line in front of it); the nanos are flown in once they hold it.  area_defence then defends the spot as an area of its own (its own walls, a third of the air).
    -- Once 6 T2 defences stand there and its threats have been covered for 2 minutes, the groups raid again from there.
    PROXY_ARMY = { GROUPS = 2, RELEASE_STATIC = 6 },      -- (GROUPS is not used with CLICK_ARMY.PROXY_FROM_NEW: the proxy group is new units, not raid groups)
    -- LRPC (user 2026-11-08): the proxy's Basilisks shoot shields, then build power, fusions / AFUS, labs; kills out of sight are confirmed by the wreck
    -- or the radar dot (bar_framework/lrpc_fire.lua, kill_confirm.lua).
    LRPC = {},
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
                   PROXY_FROM_NEW = true, PROXY_DIVERT = true,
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
    SUPPORT = { raid = { aa = { when_air = true, n_t1 = 12, n_t2 = 6, n_arty = 2, n_arty_air = 6, MOVE = true },
                         -- user 2026-11-02 ("the quakers did exactly what I wanted ... they just might not be the right unit"): "stopping power" -- 2 Tzars per
                         -- group (support/stop.lua: support/arty.lua's behaviour, SET_TARGET on the densest clump in range; heavy transports lift them).
                         -- The Quaker element is kept: arty = { n = 5, groups = 3, from_income = 300 } in place of stop brings it back.
                         stop = { n = 2, groups = 3, from_income = 300 } } },
                -- (home = { t1stop, stop }, user 2026-11-02: the Pounder / Tzar home groups, is now AREA_DEFENCE's wall)
    SUPPORT_FIRST = true, AIR_LIFT = true, SUPPORT_OFF_GRACE_S = 120,
    -- SAFE_ROUTE (user 2026-11-09, bar_framework/safe_route.lua): long trips go round remembered enemy positions, radar dots and where we lost units --
    -- click_army's groups and every far MOVE / FIGHT the broker sends.  { } = its defaults.
    SAFE_ROUTE = {},
    RETREAT_DEEP = { FRAC = 0.6 },
    -- (RETREAT_AWAY = { R = 900, D = 700 }, a retreating unit steps away from the nearest armed enemy, tried 2026-11-19: retreat losses did not fall -- off)   -- 2026-11-19: the same for the hurt-unit pull-back (units in no attack group)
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
