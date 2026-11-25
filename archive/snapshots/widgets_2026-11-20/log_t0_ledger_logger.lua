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
-- ledger_logger.lua   (2026-10-25)
-- Three ledgers that say where a bot's improvements are, for ledger_report.py.  A general widget (like metalbot_stats_tracker.lua and
-- human_control_logger.lua): it only reads, issues no orders, and works for a bot, a person or both.  Rows go to the infolog AND to
-- <BAR data>/LuaUI/Config/metalbot_ledger_<date>.log (the infolog is overwritten on each launch).
--
--   [LED] init     team start_x start_z map
--   [LED] spend    every SPEND_EVERY frames (30 s): WHERE THE INCOME WENT and why the rest did not go.
--                    m_inc m_pull m_bank(fraction of storage) e_inc e_pull e_fill    the team's resources
--                    cap=<units>/<max>  labs_busy/labs_idle  cons_idle  nano_idle  bp_use (share of all build power in use)
--                    to_<kind>=<metal/s>   the metal rate the builders are putting into each kind of thing:
--                      army_ground army_air   combat units        bp    constructors, labs, nanos, decoy commanders, rez bots
--                      eco   mexes, energy, storage               defence   armed structures      other   the rest   commander
--                    explained = sum of the to_ rates; unexplained = m_pull - explained (what the builders' own numbers miss)
--                    why = spending (pull is >= 90% of income, or the bank is not filling) | unit_cap | idle_labs | energy |
--                          build_power (all builders busy: more BP would spend more) | idle_builders | nothing_to_build
--   [LED] fight    one row per fight (events closer than FIGHT_GAP frames): what each side LOST, in value_weights terms
--                    lost_<cat> killed_<cat> (cat = army eco bp defence commander other, metal-equivalent), ratio = killed / lost,
--                    top_lost / top_killed = name:count,...  x z = where   dur = seconds   n_lost n_killed
--   [LED] value    every minute: the cumulative lost_ / killed_ totals by category
--   [LED] scout    one row per arrival WAVE at the base (an enemy within ARRIVE_R of our start; waves are WAVE_GAP frames apart):
--                    lead_s = seconds between that unit first being seen (LOS or radar) and reaching ARRIVE_R of home (0 = a surprise),
--                    seen_d = how far away it was when first seen, seen_by = los | radar | both, unit = its type (? = radar blip),
--                    n = units in the wave, surprise = 1 when lead_s < SURPRISE_S
-- What a unit is worth: bar_framework/value_weights.lua (eco = cost + 60 s of income, build power the most, commander 25k).
-- Limits: a kill is only logged when the unit died in LOS (the callin does not fire for radar-only deaths); an enemy that is never seen
-- is never in the scout ledger.  Test: tests/test_ledger_logger.lua.

local widget = widget
local Spring = Spring

function widget:GetInfo()
    return {
        name    = "Ledger Logger T0",
        desc    = "Spend, fight and scouting-lead ledgers (value-weighted)",
        author  = "MetalBot",
        date    = "2026",
        license = "GNU GPL, v3 or later",
        layer   = 100001,
        enabled = true
    }
end

local SPEND_EVERY = 900       -- frames between spend rows (30 s)
local VALUE_EVERY = 1800      -- frames between cumulative value rows (1 min)
local FIGHT_GAP   = 150       -- frames of quiet that end a fight
local SCAN_EVERY  = 30        -- frames between enemy scans (scout ledger)
local ARRIVE_R    = 1800      -- an enemy this close to our start has "arrived"
local WAVE_GAP    = 600       -- frames without an arrival that close a wave
local SURPRISE_S  = 5         -- a lead under this many seconds is a surprise

local floor, sqrt, fmt = math.floor, math.sqrt, string.format
local VW = VFS.Include("LuaUI/Widgets/bar_framework/value_weights.lua").New()

local myTeam, myAlly = 0, 0
local startX, startZ = 0, 0
local IV                -- idle army (see IdleStep)
local IV_INIT = false   -- the [LED] init row is out (ReadStart logs a later-found home as its own row)
local frame = 0
local logFile
local CATS = { "army", "eco", "bp", "defence", "commander", "other" }

-- ── output ────────────────────────────────────────────────────────────────────

local function Stamp(f) local s = floor(f / 30); return fmt("f=%d t=%d:%02d", f, floor(s / 60), s % 60) end

local function Out(line)
    Spring.Echo(line)
    if logFile then logFile:write(line, "\n"); logFile:flush() end
end

local function OpenLog()
    local ok, f = pcall(io.open, "LuaUI/Config/metalbot_ledger_" .. os.date("%Y%m%d_%H%M%S") .. ".log", "w")
    if ok and f then logFile = f end
end

local nameCache = {}
local function DefName(defID)
    local n = nameCache[defID]
    if not n then
        local d = defID and UnitDefs[defID]
        n = d and d.name or "?"
        nameCache[defID] = n
    end
    return n
end

local function IsAlly(team)
    if team == nil then return false end
    if team == myTeam then return true end
    if Spring.AreTeamsAllied then
        local ok, r = pcall(Spring.AreTeamsAllied, team, myTeam)
        if ok then return r and true or false end
    end
    return false
end

local function Top(counts, n)
    local arr = {}
    for k, c in pairs(counts) do arr[#arr + 1] = { k, c } end
    table.sort(arr, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end return a[1] < b[1] end)
    local out = {}
    for i = 1, math.min(n, #arr) do out[i] = arr[i][1] .. ":" .. arr[i][2] end
    return #out > 0 and table.concat(out, ",") or "-"
end

local function ZeroCats() local t = {}; for _, c in ipairs(CATS) do t[c] = 0 end return t end

-- ── fight ledger ──────────────────────────────────────────────────────────────

local totals = { lost = ZeroCats(), killed = ZeroCats() }
local fight       -- the fight in progress, or nil
local seen = {}   -- scout ledger: [enemy unitID] = { f = first frame seen, d = distance to home then, by = "los"|"radar"|"both", def = defID or nil, arrived = bool }

local function NewFight(f) return { f0 = f, f1 = f, lost = ZeroCats(), killed = ZeroCats(), lostN = {}, killedN = {}, nl = 0, nk = 0, sx = 0, sz = 0, n = 0 } end

local function FlushFight(f, force)
    if not fight then return end
    if not force and f - fight.f1 < FIGHT_GAP then return end
    local fi = fight
    fight = nil
    local lv, kv = 0, 0
    for _, c in ipairs(CATS) do lv = lv + fi.lost[c]; kv = kv + fi.killed[c] end
    local parts = {}
    for _, c in ipairs(CATS) do
        parts[#parts + 1] = fmt("lost_%s=%d killed_%s=%d", c, fi.lost[c], c, fi.killed[c])
    end
    Out(fmt("[LED] fight %s dur=%d x=%d z=%d n_lost=%d n_killed=%d lost=%d killed=%d ratio=%.2f %s top_lost=%s top_killed=%s",
        Stamp(fi.f0), floor((fi.f1 - fi.f0) / 30), fi.n > 0 and fi.sx / fi.n or 0, fi.n > 0 and fi.sz / fi.n or 0, fi.nl, fi.nk,
        lv, kv, lv > 0 and kv / lv or (kv > 0 and 99 or 0), table.concat(parts, " "), Top(fi.lostN, 5), Top(fi.killedN, 5)))
end

local function Progress(unitID)
    local ok, being, prog = pcall(Spring.GetUnitIsBeingBuilt, unitID)
    if ok and being then return prog or 0 end
    return 1
end

function widget:UnitDestroyed(unitID, unitDefID, unitTeam, attackerID, attackerDefID, attackerTeam)
    seen[unitID] = nil
    if not unitDefID then return end
    local mine, theirs = IsAlly(unitTeam), not IsAlly(unitTeam)
    -- our own losses to an enemy; reclaims, decay and self-destruct (no attacker, or one of ours) are not losses
    local byEnemy = attackerTeam ~= nil and not IsAlly(attackerTeam)
    local byUs = attackerTeam ~= nil and IsAlly(attackerTeam)
    local lostSide = mine and byEnemy
    local killSide = theirs and byUs
    if not (lostSide or killSide) then return end
    local v, cat = VW.Value(unitDefID, Progress(unitID))
    if v <= 0 then return end
    if not fight then fight = NewFight(frame) end
    fight.f1 = frame
    local x, _, z = Spring.GetUnitPosition(unitID)
    if x then fight.sx, fight.sz, fight.n = fight.sx + x, fight.sz + z, fight.n + 1 end
    local name = DefName(unitDefID)
    if lostSide then
        fight.lost[cat] = fight.lost[cat] + v; totals.lost[cat] = totals.lost[cat] + v
        fight.nl = fight.nl + 1; fight.lostN[name] = (fight.lostN[name] or 0) + 1
    else
        fight.killed[cat] = fight.killed[cat] + v; totals.killed[cat] = totals.killed[cat] + v
        fight.nk = fight.nk + 1; fight.killedN[name] = (fight.killedN[name] or 0) + 1
    end
end

local function ValueRow(f)
    local parts = {}
    for _, c in ipairs(CATS) do
        parts[#parts + 1] = fmt("lost_%s=%d killed_%s=%d", c, totals.lost[c], c, totals.killed[c])
    end
    Out(fmt("[LED] value %s %s", Stamp(f), table.concat(parts, " ")))
end

-- ── spend ledger ──────────────────────────────────────────────────────────────

local function Res(kind)
    local cur, stor, pull, inc, exp = Spring.GetTeamResources(myTeam, kind)
    return cur or 0, stor or 1, pull or 0, inc or 0, exp or 0
end

-- number of orders in a unit's queue (GetUnitCommands(id, 0) returns the count; some versions return a table)
local function QueueLen(uid)
    local ok, q = pcall(Spring.GetUnitCommands, uid, 0)
    if not ok or q == nil then return 0 end
    if type(q) == "number" then return q end
    return #q
end

local function FactoryHasQueue(uid)
    if not Spring.GetRealBuildQueue then return QueueLen(uid) > 0 end
    local ok, q = pcall(Spring.GetRealBuildQueue, uid)
    if not ok or q == nil then return QueueLen(uid) > 0 end
    return #q > 0
end

local function SpendKind(d)
    local cat = VW.Category(d)
    if cat == "army" then return d.canFly and "army_air" or "army_ground" end
    return cat
end

local SPEND_KINDS = { "army_ground", "army_air", "bp", "eco", "defence", "commander", "other" }

local function SpendRow(f)
    local mCur, mStor, mPull, mInc = Res("metal")
    local eCur, eStor, ePull, eInc = Res("energy")
    local to = {}
    for _, k in ipairs(SPEND_KINDS) do to[k] = 0 end
    local labsBusy, labsIdle, consIdle, nanoIdle, nBuilders = 0, 0, 0, 0, 0
    local bpAll, bpUsed = 0, 0
    for _, uid in ipairs(Spring.GetTeamUnits(myTeam) or {}) do
        local defID = Spring.GetUnitDefID(uid)
        local d = defID and UnitDefs[defID]
        if d and (d.isBuilder or d.isFactory) and (d.buildSpeed or 0) > 0 and not Spring.GetUnitIsBeingBuilt(uid) then
            nBuilders = nBuilders + 1
            local tgt = Spring.GetUnitIsBuilding(uid)
            local power = 0
            if tgt then
                power = Spring.GetUnitCurrentBuildPower and Spring.GetUnitCurrentBuildPower(uid) or 1
                local td = UnitDefs[Spring.GetUnitDefID(tgt) or -1]
                if td and (td.buildTime or 0) > 0 then
                    local k = SpendKind(td)
                    to[k] = to[k] + power * d.buildSpeed * (td.metalCost or 0) / td.buildTime
                end
            end
            bpAll = bpAll + d.buildSpeed
            bpUsed = bpUsed + power * d.buildSpeed
            if d.isFactory then
                if tgt then labsBusy = labsBusy + 1
                elseif not FactoryHasQueue(uid) then labsIdle = labsIdle + 1 end
            elseif not tgt and QueueLen(uid) == 0 then
                if (d.speed or 0) > 0 then consIdle = consIdle + 1 else nanoIdle = nanoIdle + 1 end
            end
        end
    end
    local explained = 0
    for _, k in ipairs(SPEND_KINDS) do explained = explained + to[k] end
    local units, cap = 0, 0
    if Spring.GetTeamUnitCount then units = Spring.GetTeamUnitCount(myTeam) or 0 end
    if Spring.GetTeamMaxUnits then cap = Spring.GetTeamMaxUnits(myTeam) or 0 end
    local bankFrac = mStor > 0 and mCur / mStor or 0
    local eFill = eStor > 0 and eCur / eStor or 0
    local bpUse = bpAll > 0 and bpUsed / bpAll or 0
    local why = "spending"
    if mPull < 0.9 * mInc and bankFrac >= 0.5 then
        if cap > 0 and units >= 0.97 * cap then why = "unit_cap"
        elseif labsIdle > 0 then why = "idle_labs"
        elseif eFill < 0.02 then why = "energy"
        elseif bpUse >= 0.85 then why = "build_power"
        elseif consIdle + nanoIdle > 0.3 * math.max(1, nBuilders) then why = "idle_builders"
        else why = "nothing_to_build" end
    end
    local parts = {}
    for _, k in ipairs(SPEND_KINDS) do parts[#parts + 1] = fmt("to_%s=%.0f", k, to[k]) end
    local iv = IV and IV.t.last
    Out(fmt("[LED] spend %s m_inc=%.0f m_pull=%.0f m_bank=%.2f e_inc=%.0f e_pull=%.0f e_fill=%.2f cap=%d/%d labs_busy=%d labs_idle=%d cons_idle=%d nano_idle=%d bp_use=%.2f %s explained=%.0f unexplained=%.0f why=%s army_idle=%.2f army_eff=%.0f wasted=%.0f",
        Stamp(f), mInc, mPull, bankFrac, eInc, ePull, eFill, units, cap, labsBusy, labsIdle, consIdle, nanoIdle, bpUse,
        table.concat(parts, " "), explained, mPull - explained, why, iv and iv.idleFrac or 0, iv and iv.eff or 0, iv and iv.wasted or 0))
end

-- ── idle army (bar_framework/idle_value.lua, user 2026-10-29) ─────────────────
-- Every IDLE_EVERY frames: which of our mobile armed units are within 15 s of a comparable amount of VISIBLE enemy value (armed units, eco,
-- build power); idle ones lose worth with an 80 s time constant.  The spend row carries army_idle (share of army value idle now),
-- army_eff (army value with the decay) and wasted (army value lost to idling so far).  This widget has no enemy memory, so an enemy
-- field out of sight does not count (the bot's own signal, unit_runtime NET.iv, uses enemy_intel's memory).
local IDLE_EVERY = 60
IV = nil
do
    local ok, m = pcall(VFS.Include, "LuaUI/Widgets/bar_framework/idle_value.lua")
    if ok and type(m) == "table" then IV = { mod = m, t = m.New() } end
end
local function UnitWorth(d) return (d.metalCost or 0) + (d.energyCost or 0) / 70 end
local function IdleStep(f)
    if not IV then return end
    local own, enemy = {}, {}
    for _, uid in ipairs(Spring.GetTeamUnits(myTeam) or {}) do
        local defID = Spring.GetUnitDefID(uid)
        local d = defID and UnitDefs[defID]
        if d and (d.speed or 0) > 0 and not d.isBuilder and d.weapons and #d.weapons > 0 and not (d.customParams and d.customParams.iscommander) then
            local x, _, z = Spring.GetUnitPosition(uid)
            if x then own[#own + 1] = { id = uid, x = x, z = z, v = UnitWorth(d), speed = d.speed } end
        end
    end
    for _, uid in ipairs(Spring.GetAllUnits() or {}) do
        local team = Spring.GetUnitTeam(uid)
        if team ~= nil and not IsAlly(team) then
            local defID = Spring.GetUnitDefID(uid)
            local d = defID and UnitDefs[defID]
            local x, _, z = Spring.GetUnitPosition(uid)
            if d and x then enemy[#enemy + 1] = { x = x, z = z, v = UnitWorth(d) } end
        end
    end
    IV.mod.Update(IV.t, f, own, enemy)
end

-- ── scouting lead ─────────────────────────────────────────────────────────────

local wave            -- the arrival wave in progress: { rec = the first unit's record, name, f0 (first arrival), f (latest), n }

local function LosBy(uid)
    local ok, st = pcall(Spring.GetUnitLosState, uid, myAlly, false)
    if not ok or type(st) ~= "table" then return "los" end
    local los, radar = st.los or st.inLos, st.radar or st.inRadar
    if los and radar then return "both" elseif los then return "los" elseif radar then return "radar" end
    return "los"
end

local function FlushWave(f, force)
    if not wave then return end
    if not force and f - wave.f < WAVE_GAP then return end
    local w = wave
    wave = nil
    local lead = math.max(0, (w.f0 - w.rec.f) / 30)
    Out(fmt("[LED] scout %s lead_s=%.0f seen_d=%d seen_by=%s unit=%s n=%d surprise=%d", Stamp(w.f0), lead, w.rec.d, w.rec.by,
        w.name, w.n, lead < SURPRISE_S and 1 or 0))
end

local function ScanEnemies(f)
    FlushWave(f)
    for _, uid in ipairs(Spring.GetAllUnits() or {}) do
        local team = Spring.GetUnitTeam(uid)
        if team ~= nil and not IsAlly(team) then
            local x, _, z = Spring.GetUnitPosition(uid)
            if x then
                local dx, dz = x - startX, z - startZ
                local dist = sqrt(dx * dx + dz * dz)
                local rec = seen[uid]
                if not rec then
                    rec = { f = f, d = dist, by = LosBy(uid), def = Spring.GetUnitDefID(uid) }
                    seen[uid] = rec
                end
                if not rec.arrived and dist <= ARRIVE_R then
                    local d = rec.def and UnitDefs[rec.def]
                    -- a radar blip (type unknown) counts; so does any armed or mobile enemy, but not a structure or a wreck
                    if (not d) or ((d.speed or 0) > 0) then
                        rec.arrived = true
                        if not wave then
                            wave = { rec = rec, f0 = f, f = f, n = 0, name = d and DefName(rec.def) or "?" }
                        end
                        wave.n, wave.f = wave.n + 1, f
                    end
                end
            end
        end
    end
end

-- ── callins ───────────────────────────────────────────────────────────────────

-- The start position.  In a game where players pick their start (every game against a person) it is not known at Initialize, so it is read
-- again at GameStart and, while still unknown, every scan (2026-10-29: home stayed (0, 0) and the scout ledger was empty in such games).
local function ReadStart()
    if startX > 0 or not Spring.GetTeamStartPosition then return end
    local x, _, z = Spring.GetTeamStartPosition(myTeam)
    if x and x > 0 then
        startX, startZ = x, z
        if IV_INIT then Out(fmt("[LED] home team=%d start_x=%d start_z=%d", myTeam, startX, startZ)) end   -- found after the init row
    end
end

function widget:Initialize()
    myTeam = Spring.GetMyTeamID(); myAlly = Spring.GetMyAllyTeamID()
    OpenLog()
    ReadStart()
    Out(fmt("[LED] init team=%d start_x=%d start_z=%d map=%s", myTeam, startX, startZ, tostring(Game and Game.mapName or "?")))
    IV_INIT = true
end

function widget:GameStart() ReadStart() end

function widget:GameFrame(f)
    frame = f
    if fight and f - fight.f1 >= FIGHT_GAP then FlushFight(f) end
    if f > 0 and f % IDLE_EVERY == 0 then
        local ok, err = pcall(IdleStep, f)
        if not ok then Out("[LED] error idle: " .. tostring(err)) end
    end
    if f > 0 and f % SPEND_EVERY == 0 then
        local ok, err = pcall(SpendRow, f)
        if not ok then Out("[LED] error spend: " .. tostring(err)) end
    end
    if f > 0 and f % VALUE_EVERY == 0 then ValueRow(f) end
    if f % SCAN_EVERY == 0 then
        ReadStart()
        local ok, err = pcall(ScanEnemies, f)
        if not ok then Out("[LED] error scout: " .. tostring(err)) end
    end
end

function widget:Shutdown()
    FlushFight(frame, true)
    FlushWave(frame, true)
    ValueRow(frame)
    if logFile then logFile:close(); logFile = nil end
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
