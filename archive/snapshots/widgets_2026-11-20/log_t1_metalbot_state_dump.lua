-- [single-client shim, team 1] added by single_client.py; see its docstring
do
    local T = 1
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
-- metalbot_state_dump.lua
-- Ground truth for the economy simulator (ecosim/, eco_sim.py). Installed by the harness next to the stats tracker,
-- one copy per team; each copy logs only its own team.
--
--   [UDEF] {json}                       once, team 0 only: one engine UnitDef (fields the bots read) per line
--   [UWDEF] {json}                      once, team 0 only: one WeaponDef the dumped units carry
--   [UMAP] {json}                       once: map size, wind min/max, start position, ground height, unit cap
--   [SNAP] res frame=F team=T m=.. ms=.. mi=.. mp=.. e=.. es=.. ei=.. ep=.. units=N
--   [SNAP] u frame=F team=T name,x,z,progress,cmd;name,x,z,progress,cmd;...   (UNITS_PER_LINE units per line)
--        progress 1 = finished; cmd = id of the first queued command (0 = idle; negative = build defID)
-- bot_testing.py parses these into result["snapshots"] / result["unit_defs"].

local SNAP_EVERY     = 1800    -- game frames between snapshots (1 game-minute)
local UNITS_PER_LINE = 60

function widget:GetInfo()
    return {
        name    = "State Dump T1",
        desc    = "Logs unit defs and per-minute own-unit snapshots for the economy simulator",
        author  = "MetalBot",
        layer   = 1001,
        enabled = true,
    }
end

local myTeam

-- minimal JSON encoder: tables with only 1..n keys become arrays
local function enc(v, depth)
    depth = depth or 0
    local t = type(v)
    if t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return "0" end
        if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
        return string.format("%.6g", v)
    elseif t == "boolean" then return v and "true" or "false"
    elseif t == "string" then
        return '"' .. v:gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"'
    elseif t == "table" then
        if depth > 4 then return "null" end
        local n = #v
        local isArr = true
        for k in pairs(v) do
            if type(k) ~= "number" or k < 1 or k > n or k ~= math.floor(k) then isArr = false; break end
        end
        local parts = {}
        if isArr then
            for i = 1, n do parts[i] = enc(v[i], depth + 1) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        for k, x in pairs(v) do
            local tx = type(x)
            if tx ~= "function" and tx ~= "userdata" then
                parts[#parts + 1] = enc(tostring(k)) .. ":" .. enc(x, depth + 1)
            end
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return "null"
end

local DEF_FIELDS = {
    "name", "id", "humanName", "translatedHumanName", "metalCost", "energyCost", "buildTime", "buildSpeed",
    "buildDistance", "reclaimSpeed", "repairSpeed", "resurrectSpeed", "speed", "canFly", "canMove", "isFactory",
    "isBuilder", "isBuilding", "isImmobile", "isStaticBuilder", "isMobileBuilder", "canResurrect", "canAssist",
    "canReclaim", "canRepair", "canCloak", "canStockpile", "cloakCost", "cloakCostMoving", "xsize", "zsize",
    "ysize", "radius", "height", "extractsMetal", "extractRange", "energyMake", "metalMake", "energyUpkeep", "metalUpkeep",
    "windGenerator", "tidalGenerator", "energyStorage", "metalStorage", "health", "radarRadius", "radarDistance",
    "jammerRadius", "sightDistance", "losRadius", "transportCapacity", "maxWeaponRange", "modCategories",
    "category", "targetable", "buildOptions", "customParams", "makesMetal", "isExtractor", "maxThisUnit",
}

local function DumpDefs()
    local wanted = {}
    for id, d in pairs(UnitDefs) do
        local name = d.name or ""
        if not name:find("_scav") and (name:sub(1, 3) == "cor" or name:sub(1, 3) == "arm" or name:sub(1, 3) == "leg") then
            local o = {}
            for _, f in ipairs(DEF_FIELDS) do
                local ok, v = pcall(function() return d[f] end)
                if ok and v ~= nil and type(v) ~= "function" and type(v) ~= "userdata" then o[f] = v end
            end
            o.id = id
            local ws = {}
            for i, w in ipairs(d.weapons or {}) do
                ws[i] = { weaponDef = w.weaponDef, onlyTargets = w.onlyTargets, badTargets = w.badTargets }
                if w.weaponDef then wanted[w.weaponDef] = true end
            end
            o.weapons = ws
            Spring.Echo("[UDEF] " .. enc(o))
        end
    end
    for wid in pairs(wanted) do
        local wd = WeaponDefs and WeaponDefs[wid]
        if wd then
            local o = { id = wid }
            for _, f in ipairs({ "name", "range", "canAttackGround", "type", "reload", "salvoSize", "projectiles",
                                 "interceptor", "targetable", "stockpile", "coverageRange", "customParams" }) do
                local ok, v = pcall(function() return wd[f] end)
                if ok and v ~= nil and type(v) ~= "function" and type(v) ~= "userdata" then o[f] = v end
            end
            local ok, dm = pcall(function() return wd.damages and wd.damages[0] end)
            if ok and dm then o.damage0 = dm end
            Spring.Echo("[UWDEF] " .. enc(o))
        end
    end
end

local function DumpMap()
    local sx, sy, sz = Spring.GetTeamStartPosition(myTeam)
    local o = {
        team = myTeam, mapSizeX = Game.mapSizeX, mapSizeZ = Game.mapSizeZ, windMin = Game.windMin,
        windMax = Game.windMax, tidal = Game.tidal, startX = sx, startZ = sz,
        groundHeight = sx and Spring.GetGroundHeight(sx, sz) or nil, maxUnits = Spring.GetTeamMaxUnits(myTeam),
        mapName = Game.mapName, gameVersion = Game.gameVersion,
    }
    if sx then o.metalAtStart = Spring.GetMetalAmount(math.floor(sx / 16), math.floor(sz / 16)) end
    Spring.Echo("[UMAP] " .. enc(o))
end

local function Snapshot(frame)
    local m, ms, mp, mi = Spring.GetTeamResources(myTeam, "metal")
    local e, es, ep, ei = Spring.GetTeamResources(myTeam, "energy")
    local units = Spring.GetTeamUnits(myTeam) or {}
    Spring.Echo(string.format("[SNAP] res frame=%d team=%d m=%.0f ms=%.0f mi=%.1f mp=%.1f e=%.0f es=%.0f ei=%.1f ep=%.1f units=%d",
        frame, myTeam, m or 0, ms or 0, mi or 0, mp or 0, e or 0, es or 0, ei or 0, ep or 0, #units))
    local parts = {}
    local function flush()
        if #parts > 0 then
            Spring.Echo(string.format("[SNAP] u frame=%d team=%d %s", frame, myTeam, table.concat(parts, ";")))
            parts = {}
        end
    end
    for i = 1, #units do
        local uid = units[i]
        local defID = Spring.GetUnitDefID(uid)
        local d = defID and UnitDefs[defID]
        if d then
            local x, _, z = Spring.GetUnitPosition(uid)
            local bb, prog = Spring.GetUnitIsBeingBuilt(uid)
            local cmds = Spring.GetUnitCommands(uid, 1)
            local cmd = (cmds and cmds[1] and cmds[1].id) or 0
            if d.isFactory then
                local fc = Spring.GetFactoryCommands(uid, 1)
                if fc and fc[1] then cmd = fc[1].id end
            end
            parts[#parts + 1] = string.format("%s,%.0f,%.0f,%.2f,%d", d.name, x or 0, z or 0, bb and (prog or 0) or 1, cmd)
            if #parts >= UNITS_PER_LINE then flush() end
        end
    end
    flush()
end

function widget:Initialize()
    myTeam = Spring.GetMyTeamID()
end

function widget:GameFrame(frame)
    if frame == 5 then
        DumpMap()
        if myTeam == 0 then DumpDefs() end
    end
    if frame > 0 and frame % SNAP_EVERY == 0 then Snapshot(frame) end
end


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
