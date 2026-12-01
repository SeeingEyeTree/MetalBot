-- bar_framework/line_transition/nano_cols/crews.lua
-- LEAPFROG CREWS (user 2026-11-21, LT.CFG.NC_LEAP; off = false): how the nano-column block STARTS and builds out in T1.  The block itself
-- (layout, retrofits, T2) is unchanged; only its T1 start is.  User: "the nano cols are way over building bp at least for the 60-80% army
-- share the bot needs ... it should start with nanos in trans and an air con: 3 nanos on a front and 1 air con.  You need way less nanos
-- overall and the ones that do get built have higher util ... keep transing nanos to make space for the buildings.  Leap frogging."
--
-- Phase "crews" (from the block's opening):
--   * the nano fronts are held (no nano rows); the first NC_LEAP.FRONTS build fronts (staffing order) are active, one T1 air con each;
--     one more front opens while every crew is working and the metal bank holds more than FRONT_S seconds of income (up to all of them)
--   * each active front has a CREW of nano turrets standing on still-empty nano-column spots beside the block it builds (a nano there
--     reaches the whole block on both sides).  As the front moves on (its block HOP_AT built), the crew's spots move to the next row and
--     an air transport carries the nanos there ONE AT A TIME, so the others keep working (leapfrog)
--   * crews are filled by PULLING finished line / spine nanos (their owner is told and builds them again; they are mostly building army by
--     then) until the crews hold PULL_UNTIL nanos; after that a short crew's front builds its next nano itself next to a standing crew
--   * the transports are ordered all at once when the block opens; more while nanos wait for a hop (up to TRANSPORTS_MAX)
--   * one more front opens as soon as MOST_FRAC of the crews work
--   * build fronts are paced by their crew (BuildForward: at most NC_BUILD_LEAD rows past the crew's row)
-- Phase "done" (FILL: income / t2lab / t2 / frame): the crews' nanos join the block's nano registry where they stand, the nano fronts start
-- filling the columns as before, the transports go to air_lift's pool.
-- Log rows "[NC] leap ...".

local LOG_NC = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/log.lua").On("NC")   -- [NC] rows are debug, off by default (2026-11-25; bar_framework/log.lua: METALBOT_LOG=NC / bot_testing --log NC turns them on)
local function LogNC(s) if LOG_NC then Spring.Echo(s) end end
local M = {}

function M.Install(X)
    local CB, Clock = X.CB, X.Clock
    local ROLES = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")
    local AT = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/air_transport.lua")
    local TBm = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/transport_broker.lua")

    local function Echo(T, fmt, ...) LogNC(string.format("[NC] %s leap: " .. fmt, Clock(T.frame or 0), ...)) end
    local function NanoDef() return UnitDefNames[ROLES.Get("nano")] end
    local function TransportDef() return UnitDefNames[ROLES.Get("transport_air")] end
    local function FName(f) return string.format("build %d%s", f.col, f.dir > 0 and "+" or "-") end
    local function Alive(id) return id and Spring.GetUnitDefID(id) ~= nil end

    local function Crews(nc) return nc and nc.leap and nc.leap.phase == "crews" end
    X.NcLeapCrews = Crews

    -- the transports the block holds (ferry + crews) for air_lift / sink_lift to leave alone
    function X.NcPublishTids(T, nc)
        if not T.WG then return end
        local out = {}
        for _, id in ipairs((nc.ferry and not nc.ferry.done and nc.ferry.tids) or {}) do out[#out + 1] = id end
        for _, id in ipairs((Crews(nc) and nc.leap.tids) or {}) do out[#out + 1] = id end
        T.WG.NcFerryTids = (#out > 0) and out or nil
        TBm.Get(T.WG).Sync("nano_cols", out, 50)            -- transport_broker: these are the block's (2026-11-22)
    end

    -- ── geometry ──────────────────────────────────────────────────────────────────────────────────────

    local function CrewCol(nc, f) return (f.col < nc.L.nc) and f.col or (f.col - 1) end
    local function SpotKey(i, q, k) return i .. ":" .. q .. ":" .. k end

    -- the block row a front's crew should stand at: the block it builds (the next one once HOP_AT of it is built), else its next block
    local function Progress(st)
        local b, n = 0, #st.queue
        for _, it in ipairs(st.queue) do if it.built then b = b + 1 end end
        return n > 0 and b / n or 0
    end
    local function TargetRow(T, nc, f)
        local K = T.CFG.NC_LEAP
        for _, st in ipairs(T.ncSessions.build or {}) do
            local info = st.nc
            if not st.done and info and info.front == f and info.kind == "build" and info.block then
                local r = info.block.r
                if Progress(st) >= (K.HOP_AT or 0.5) then
                    local nr = X.NcRowOfStep(f)
                    if nc.L.RowOK(nr) then return nr end
                end
                return r
            end
        end
        return X.NcRowOfStep(f)
    end

    -- is a spot free to stand a crew nano on (nothing there but, maybe, one of `mine`)?
    local function SpotFree(nc, it, mine)
        local ours = false
        for _, uid in ipairs(Spring.GetUnitsInCylinder(it.x, it.z, 40) or {}) do
            local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
            if mine and mine[uid] then ours = true
            elseif not (d and d.canFly) then return false end          -- an air con / transport hovering over it does not block it
        end
        if ours then return true end
        local nd = NanoDef()
        local y = Spring.GetGroundHeight(it.x, it.z) or 0
        return nd ~= nil and (Spring.TestBuildOrder(nd.id, it.x, y, it.z, 0) or 0) > 0
    end

    -- the CREW spots for front f at block row r: nano rows 4r+1, 4r+2, 4r, 4r+3 of its nano column, spots not held by another front
    local function PickSpots(T, nc, f, r, mine)
        local lp, i, need = nc.leap, CrewCol(nc, f), T.CFG.NC_LEAP.CREW or 3
        local out = {}
        for _, dq in ipairs({ 1, 2, 0, 3 }) do
            local q = 4 * r + dq
            if not (nc.radarRows and nc.radarRows[i .. ":" .. q]) then
                for k, it in ipairs(nc.L.NanoItems(i, q)) do
                    local key = SpotKey(i, q, k)
                    local owner = lp.spotOwner[key]
                    if (owner == nil or owner == f) and not lp.spotBad[key] and SpotFree(nc, it, mine) then
                        out[#out + 1] = { key = key, x = it.x, z = it.z, i = i, q = q }
                        if #out >= need then return out end
                    end
                end
            end
        end
        return out
    end

    -- ── pool ──────────────────────────────────────────────────────────────────────────────────────────

    local function CrewOf(nc, f)
        local out = {}
        for _, e in pairs(nc.leap.pool) do if e.front == f then out[#out + 1] = e end end
        return out
    end

    local function ActiveFronts(nc)
        local out = {}
        for _, f in ipairs(nc.fronts) do if f.kind == "build" and f.leap and not f.done then out[#out + 1] = f end end
        return out
    end

    -- the nanos the crews may PULL (user 2026-11-21: "just pull more nanos from the line, there is generally a lot of bp there ... pull nanos
    -- that are built from the spine or line since they should be able to replace quickly; make sure they know they were taken and replace
    -- them"): finished line nanos (not the air lab's own) and spine nanos, nearest the block first
    local function PullCandidates(T, nc)
        local nd = NanoDef()
        local ox, oz = nc.L.World(0, nc.L.width / 2)
        local out = {}
        for _, s in ipairs((T.L and T.L.nanos) or {}) do
            local uid = s.unitID
            if s.state == "nano" and uid and Alive(uid) and not nc.leap.pool[uid] and not Spring.GetUnitIsBeingBuilt(uid)
               and not (T.labNanoIDs and T.labNanoIDs[uid]) then
                out[#out + 1] = { id = uid, from = "line", d = (s.wx - ox) ^ 2 + (s.wz - oz) ^ 2 }
            end
        end
        local SP = T.spineMod
        if T.spineOn and SP and SP.NanoIDs then
            for _, uid in ipairs(SP.NanoIDs()) do
                if not nc.leap.pool[uid] and nd and Spring.GetUnitDefID(uid) == nd.id then
                    local x, _, z = Spring.GetUnitPosition(uid)
                    if x then out[#out + 1] = { id = uid, from = "spine", d = (x - ox) ^ 2 + (z - oz) ^ 2 } end
                end
            end
        end
        table.sort(out, function(a, b) return a.d < b.d end)
        return out
    end

    -- hand a pulled nano over: its owner forgets it and builds it again (the line frees the slot -- its nano floor rebuilds it; the spine
    -- re-queues the item), the nano broker drops its job
    local function TakeNano(T, nc, c)
        if c.from == "line" and T.crew and T.LC and T.LC.OnUnitDestroyed then T.LC.OnUnitDestroyed(T.crew, c.id)
        elseif c.from == "spine" and T.spineMod and T.spineMod.TakeNano then T.spineMod.TakeNano(c.id) end
        local NANO = T.BP and T.BP.NANO
        if NANO and NANO.Release then NANO.Release(c.id) end
        Spring.GiveOrderToUnit(c.id, AT.CMD_STOP, {}, {})
        nc.leap.pool[c.id] = { id = c.id, state = "idle", fails = 0, from = c.from }
        nc.leap.pulled = (nc.leap.pulled or 0) + 1
        Echo(T, "nano %d pulled from the %s (it is built again there)", c.id, c.from)
    end

    -- the line's finished nanos to fly out first (as nano_cols/ferry.lua picks them: away from the air lab, then nearest the block)
    local function PickLineNanos(T, nc, n)
        local nd = NanoDef()
        local lx, lz
        if T.airLabID then local x, _, z = Spring.GetUnitPosition(T.airLabID); lx, lz = x, z end
        local ox, oz = nc.L.World(0, 0)
        local cands = {}
        for _, s in ipairs((T.L and T.L.nanos) or {}) do
            if s.state == "nano" then
                for _, uid in ipairs(Spring.GetUnitsInCylinder(s.wx, s.wz, 30, T.teamID) or {}) do
                    if nd and Spring.GetUnitDefID(uid) == nd.id and not Spring.GetUnitIsBeingBuilt(uid) and not (T.labNanoIDs and T.labNanoIDs[uid]) then
                        local nearLab = lx and (s.wx - lx) ^ 2 + (s.wz - lz) ^ 2 <= (T.CFG.LINE_RECOVER_R or 700) ^ 2
                        cands[#cands + 1] = { id = uid, d = (nearLab and 1e9 or 0) + (s.wx - ox) ^ 2 + (s.wz - oz) ^ 2 }
                        break
                    end
                end
            end
        end
        table.sort(cands, function(a, b) return a.d < b.d end)
        local out = {}
        for k = 1, math.min(n, #cands) do out[k] = cands[k].id end
        return out
    end

    function X.NcLeapOpen(T, nc, frame)
        local K = T.CFG.NC_LEAP
        if not K then return false end
        nc.leap = { phase = "crews", pool = {}, spotOwner = {}, spotBad = {}, tids = {}, ordered = 0, orderF = -1e9, lastGrow = frame,
                    hops = 0, hopWaitS = 0, built = 0, startF = frame }
        local n = 0
        for _, f in ipairs(nc.fronts) do
            if f.kind == "build" and n < (K.FRONTS or 4) then f.leap = true; n = n + 1 end
        end
        -- the transports first, all at once at the head of the air lab's queue (user 2026-11-21: "order the transports before the block opens")
        nc.leap.want = math.max(K.TRANSPORTS or 2, K.CREW or 3)
        local td = TransportDef()
        if td and T.airLabID and Alive(T.airLabID) then
            for _ = 1, nc.leap.want do CB.OrderCon(T.WG, T.airLabID, td.id, frame, true) end
            nc.leap.ordered, nc.leap.orderF = nc.leap.want, frame
        end
        Echo(T, "crews start: %d build fronts, crews of %d, %d transports ordered, line / spine nanos pulled until the crews hold %d; fill on %s",
            n, K.CREW or 3, nc.leap.ordered, K.PULL_UNTIL or 8, (function()
                local F = K.FILL or {}
                return F.income and ("income " .. F.income) or (F.t2lab and "the first T2 lab") or (F.t2 and "T2") or (F.frame and ("frame " .. F.frame)) or "never"
            end)())
        return true
    end

    -- ── fronts.lua hooks ──────────────────────────────────────────────────────────────────────────────

    -- BuildForward's reach while the crews run: the row the front's crew stands at (in the front's steps); nil = not in crews phase
    function X.NcLeapReach(T, nc, f)
        if not Crews(nc) then return nil end
        local r = f.leapRow
        if r == nil then return 0 end
        return f.dir > 0 and r or (-r - 1)
    end

    local function CrewShort(T, nc, f)
        local n = #CrewOf(nc, f)
        for _, e in pairs(nc.leap.pool) do if not e.front then n = n + 1 end end     -- unassigned nanos will join a short crew
        return n + (f.crewBuilding and 1 or 0) < (T.CFG.NC_LEAP.CREW or 3)
    end

    -- Startable for a build front while the crews run: nil = use the normal rule (with this phase's cap of one con a front)
    function X.NcLeapStartable(T, nc, f)
        if not Crews(nc) then return nil end
        if not f.leap then return false end
        if f.active >= 1 then return false end
        if CrewShort(T, nc, f) and not f.crewBuilding and not nc.leap.pulling then return true end
        return nil
    end

    -- where a front's next crew nano is built: on its own spot when a crew nano stands within reach of it (no flight), else on a free
    -- nano-column spot next to the nearest crew (it assists; the transport flies the nano over), else alone on its own spot
    local function CrewBuildSpot(T, nc, f)
        local lp = nc.leap
        local own = PickSpots(T, nc, f, TargetRow(T, nc, f))
        local helpers = {}
        for _, e in pairs(lp.pool) do
            if e.state == "idle" and e.inPlace and Alive(e.id) then              -- a crew nano standing in the block assists
                local x, _, z = Spring.GetUnitPosition(e.id)
                if x then helpers[#helpers + 1] = { x = x, z = z } end
            end
        end
        for _, s in ipairs(own) do
            for _, h in ipairs(helpers) do
                if (s.x - h.x) ^ 2 + (s.z - h.z) ^ 2 <= 380 * 380 then return s end
            end
        end
        local best, bd
        for _, h in ipairs(helpers) do
            local a, c = nc.L.Local(h.x, h.z)
            local kind, i = nc.L.ColumnAt(c)
            if kind == "N" then
                local q0 = math.floor((a + 72 + 24) / 48)
                for dq = -3, 3 do
                    for k, it in ipairs(nc.L.NanoItems(i, q0 + dq)) do
                        local key = SpotKey(i, q0 + dq, k)
                        if not lp.spotOwner[key] and not lp.spotBad[key] and nc.L.RowOK(nc.L.RowOfNano(q0 + dq)) and SpotFree(nc, it) then
                            local d = (it.x - h.x) ^ 2 + (it.z - h.z) ^ 2
                            if d <= 380 * 380 and (not bd or d < bd) then best, bd = { key = key, x = it.x, z = it.z }, d end
                        end
                    end
                end
            end
        end
        if best then return best end
        if next(lp.pool) == nil then return own[1] end     -- no crew nano anywhere (all lost): the con builds one alone (~96 s)
        return nil                                         -- crews are on their way: build blocks meanwhile
    end

    -- Start for a leap build front: a crew nano session when the crew is short; nil = build a block as usual
    function X.NcLeapStartCrew(T, nc, f, conID)
        if not Crews(nc) or not CrewShort(T, nc, f) or f.crewBuilding or nc.leap.pulling then return nil end
        local s = CrewBuildSpot(T, nc, f)
        if not s then return nil end
        local st = X.NcNewSession(T, conID, { { role = "nano", x = s.x, z = s.z } }, s.x, s.z)
        st.nc = { front = f, kind = "crew", spot = s.key }
        nc.leap.spotOwner[s.key] = f
        f.crewBuilding = true
        Echo(T, "%s: con %d builds a crew nano at (%d, %d)", FName(f), conID, s.x, s.z)
        return st
    end

    function X.NcLeapSessionDone(T, nc, st)
        local info = st.nc
        if not (nc.leap and info and info.kind == "crew") then return false end
        info.front.crewBuilding = false
        if nc.leap.spotOwner[info.spot] == info.front then nc.leap.spotOwner[info.spot] = nil end
        return true
    end

    -- every nano finished in the block while the crews run is a crew nano (nothing else builds nanos then): it joins the pool
    function X.NcLeapUnitFinished(T, nc, unitID, defID)
        if not Crews(nc) then return false end
        local lp = nc.leap
        local td, nd = TransportDef(), NanoDef()
        if td and defID == td.id then
            local own = TBm.Get(T.WG).Owner(unitID)
            if #lp.tids < (lp.want or 0) and (own == nil or own == "nano_cols") then
                lp.tids[#lp.tids + 1] = unitID
                lp.ordered = math.max(0, lp.ordered - 1)
                Spring.GiveOrderToUnit(unitID, AT.CMD_STOP, {}, {})
                X.NcPublishTids(T, nc)
                Echo(T, "transport %d joins the crews (%d)", unitID, #lp.tids)
            end
            return false
        end
        if nd and defID == nd.id then
            local x, _, z = Spring.GetUnitPosition(unitID)
            local _, c = nc.L.Local(x or 0, z or 0)
            if c >= -200 and c <= nc.L.width + 200 then
                lp.pool[unitID] = { id = unitID, state = "idle", fails = 0 }
                lp.built = lp.built + 1
                return true
            end
        end
        return false
    end

    function X.NcLeapDestroyed(T, nc, unitID)
        local lp = nc and nc.leap
        if not lp then return end
        lp.pool[unitID] = nil
        for k = #lp.tids, 1, -1 do if lp.tids[k] == unitID then table.remove(lp.tids, k) end end
    end

    -- ── the fill: the crews end, the columns fill as before ───────────────────────────────────────────

    local function FillDue(T, nc, frame, res)
        local F = T.CFG.NC_LEAP.FILL or {}
        if F.income and (res.metalIncomeS or res.metalIncome or 0) >= F.income then return "income " .. F.income end
        if F.t2lab and ((nc.labsPlanned or 0) > 0 or CB.Count(T.CB, 2) > 0) then return "the first T2 lab / con" end
        if F.t2 and nc.t2 then return "T2" end
        if F.frame and frame >= F.frame then return "frame " .. F.frame end
        return nil
    end

    local function EndCrews(T, nc, why)
        local lp = nc.leap
        local nd, n = NanoDef(), 0
        for _, tid in ipairs(lp.tids) do if AT.Job(tid) then AT.Cancel(tid) end end
        for id, e in pairs(lp.pool) do
            if Alive(id) then
                local x, _, z = Spring.GetUnitPosition(id)
                if x and nd then
                    local before = nc.nanoN
                    X.NcNanoFinished(T, nc, id, nd.id, x, z)
                    if nc.nanoN > before then n = n + 1 end
                end
            end
        end
        for _, f in ipairs(nc.fronts) do f.leap, f.leapRow, f.crewBuilding = nil, nil, nil end
        lp.phase = "done"
        lp.tids = {}
        X.NcPublishTids(T, nc)
        Echo(T, "crews end (%s): %d crew nanos join the block's nanos, the nano columns fill from here; %d hops, mean wait %.0fs, %d crew nanos built",
            why, n, lp.hops, lp.hops > 0 and lp.hopWaitS / lp.hops or 0, lp.built)
    end

    -- ── per-update ────────────────────────────────────────────────────────────────────────────────────

    function X.NcLeapUpdate(T, nc, frame, res)
        if not Crews(nc) or frame % 30 ~= 0 then return end
        local lp, K = nc.leap, T.CFG.NC_LEAP
        res = res or T.lastRes or {}
        local why = FillDue(T, nc, frame, res)
        if why then EndCrews(T, nc, why); return end
        local need = K.CREW or 3

        -- moves that finished
        for _, job in ipairs(AT.Update(frame)) do
            local e = job.item
            if e and lp.pool[e.id] then
                if job.state == "done" then
                    e.state = "idle"
                    lp.hops = lp.hops + 1
                    lp.hopWaitS = lp.hopWaitS + (frame - (e.waitF or frame)) / 30
                    e.waitF = nil
                else
                    e.state, e.fails = "idle", e.fails + 1
                    if e.fails >= 3 and e.spot then lp.spotBad[e.spot] = true; e.fails = 0 end
                    Echo(T, "move of nano %d failed (%s)", e.id, tostring(job.why))
                end
            end
        end
        for id, e in pairs(lp.pool) do if not Alive(id) then lp.pool[id] = nil end end
        for k = #lp.tids, 1, -1 do if not Alive(lp.tids[k]) then table.remove(lp.tids, k) end end

        -- fronts: a finished one hands its crew back; open one more while every crew works and metal floats
        local fronts = ActiveFronts(nc)
        for _, e in pairs(lp.pool) do
            if e.front and (e.front.done or not e.front.leap) then e.front = nil end
        end
        -- one more front as soon as MOST crews work (user 2026-11-21): MOST_FRAC of the fronts building with >= CREW - 1 nanos in place
        local working = 0
        if frame - lp.lastGrow >= (K.GROW_EVERY or 900) then
            for _, f in ipairs(fronts) do
                local inPlace = 0
                for _, e in ipairs(CrewOf(nc, f)) do if e.state == "idle" and e.inPlace then inPlace = inPlace + 1 end end
                if f.active >= 1 and inPlace >= need - 1 then working = working + 1 end
            end
            if #fronts == 0 or working >= math.ceil((K.MOST_FRAC or 0.75) * #fronts) then
                for _, f in ipairs(nc.fronts) do
                    if f.kind == "build" and not f.leap and not f.done then
                        f.leap = true
                        lp.lastGrow = frame
                        Echo(T, "%s opens (%d fronts): %s", FName(f), #fronts + 1, #fronts == 0 and "no front left" or string.format("%d of %d crews work", working, #fronts))
                        fronts[#fronts + 1] = f
                        break
                    end
                end
            end
        end

        -- PULL: while the crews hold fewer than PULL_UNTIL nanos and a crew is short, take finished line / spine nanos -- one per transport that
        -- has nothing to carry (a pulled nano keeps working where it is until a transport is free for it anyway)
        local poolN, free, short = 0, 0, 0
        for _, e in pairs(lp.pool) do poolN = poolN + 1; if not e.front then short = short - 1 end end
        for _, f in ipairs(fronts) do short = short + math.max(0, need - #CrewOf(nc, f)) end
        for _, tid in ipairs(lp.tids) do if not AT.Job(tid) then free = free + 1 end end
        for _, e in pairs(lp.pool) do if e.state == "idle" and e.front and not e.inPlace then free = free - 1 end end
        local cands = (poolN < (K.PULL_UNTIL or 8)) and PullCandidates(T, nc) or {}
        lp.pulling = #cands > 0                     -- the crews build their own nanos only once nothing is pulled
        local k = 1
        while short > 0 and free > 0 and poolN < (K.PULL_UNTIL or 8) and cands[k] do
            TakeNano(T, nc, cands[k])
            k, short, free, poolN = k + 1, short - 1, free - 1, poolN + 1
        end

        -- assign free nanos to a short crew: the fullest one first (a hand-off needs 3 nanos, so one whole crew beats three thin ones), nearest
        for id, e in pairs(lp.pool) do
            if not e.front then
                local best, bs
                local x, _, z = Spring.GetUnitPosition(id)
                for _, f in ipairs(fronts) do
                    local n = #CrewOf(nc, f)
                    if n < need then
                        local cx, cz = nc.L.BlockCenter(f.col, TargetRow(T, nc, f))
                        local s = -n * 1e8 + ((x or cx) - cx) ^ 2 + ((z or cz) - cz) ^ 2
                        if not bs or s < bs then best, bs = f, s end
                    end
                end
                if best then e.front, e.inPlace = best, false; Echo(T, "nano %d joins the crew of %s", id, FName(best)) end
            end
        end

        -- each crew's spots and who stands on them
        local wanting = {}
        for _, f in ipairs(fronts) do
            local crew = CrewOf(nc, f)
            local r = TargetRow(T, nc, f)
            local mine = {}
            for _, e in ipairs(crew) do mine[e.id] = true end
            if f.spotRow ~= r or not f.spots then
                for key, owner in pairs(lp.spotOwner) do if owner == f then lp.spotOwner[key] = nil end end
                f.spots, f.spotRow = PickSpots(T, nc, f, r, mine), r
                for _, s in ipairs(f.spots) do lp.spotOwner[s.key] = f end
            end
            -- match standing nanos to spots
            local taken, placed, rowSum = {}, 0, 0
            for _, e in ipairs(crew) do
                e.inPlace = false
                if e.state == "idle" then
                    local x, _, z = Spring.GetUnitPosition(e.id)
                    for si, s in ipairs(f.spots) do
                        if not taken[si] and x and (x - s.x) ^ 2 + (z - s.z) ^ 2 <= 160 * 160 then
                            taken[si], e.inPlace, e.spot = true, true, s.key
                            placed = placed + 1
                            break
                        end
                    end
                end
            end
            if placed > 0 then f.leapRow = r end
            -- the nanos to move (the furthest first); at most one in the air while any of the crew still reaches the target block (leapfrog:
            -- the others keep building from where they stand)
            local moving, working = 0, 0
            local bx, bz = nc.L.BlockCenter(f.col, r)
            for _, e in ipairs(crew) do
                if e.state == "moving" then moving = moving + 1
                elseif e.state == "idle" then
                    local x, _, z = Spring.GetUnitPosition(e.id)
                    if x and (x - bx) ^ 2 + (z - bz) ^ 2 <= 430 * 430 then working = working + 1 end
                end
            end
            local maxAir = (working == 0) and need or 1
            -- the crew works for its front: every standing crew nano GUARDs the front's builder (a nano set down by a transport is idle in the
            -- engine -- it does not assist on its own; real game 2026-11-21: wind blocks waited 3 min beside an idle crew) and joins the running
            -- block session's nano list, so the placer hands frames to it
            local st
            for _, s2 in ipairs(T.ncSessions.build or {}) do
                if not s2.done and s2.nc and s2.nc.front == f and s2.builderID and Alive(s2.builderID) then st = s2; break end
            end
            if st then
                st.nanoUnitIDs = st.nanoUnitIDs or {}
                local have = {}
                for _, id in ipairs(st.nanoUnitIDs) do have[id] = true end
                for _, e in ipairs(crew) do
                    if e.state == "idle" then
                        if not have[e.id] then st.nanoUnitIDs[#st.nanoUnitIDs + 1] = e.id end
                        local q = Spring.GetUnitCommands(e.id, 1) or {}
                        if e.guard ~= st.builderID or #q == 0 then
                            Spring.GiveOrderToUnit(e.id, X.CMD_GUARD, { st.builderID }, {})
                            e.guard = st.builderID
                        end
                    end
                end
            end
            local free = {}
            for si, s in ipairs(f.spots) do if not taken[si] then free[#free + 1] = s end end
            local outs = {}
            for _, e in ipairs(crew) do
                if e.state == "idle" and not e.inPlace then
                    e.waitF = e.waitF or frame
                    local x, _, z = Spring.GetUnitPosition(e.id)
                    local cx, cz = nc.L.BlockCenter(f.col, r)
                    outs[#outs + 1] = { e = e, d = x and ((x - cx) ^ 2 + (z - cz) ^ 2) or 0 }
                end
            end
            table.sort(outs, function(a, b) return a.d > b.d end)
            for k, o in ipairs(outs) do
                if moving + k <= maxAir and free[k] then wanting[#wanting + 1] = { e = o.e, s = free[k], f = f } end
            end
        end

        -- transports: give the waiting moves to idle transports (longest wait first)
        table.sort(wanting, function(a, b) return (a.e.waitF or frame) < (b.e.waitF or frame) end)
        local w = 1
        for _, tid in ipairs(lp.tids) do
            if w > #wanting then break end
            if not AT.Job(tid) then
                local m = wanting[w]
                local job, err = AT.Move(tid, m.e.id, m.s.x, m.s.z, frame, { arrive = 160 })
                if job then
                    job.item = m.e
                    m.e.state, m.e.spot = "moving", m.s.key
                    Echo(T, "transport %d carries nano %d to %s row %d", tid, m.e.id, FName(m.f), m.f.spotRow)
                else
                    m.e.fails = m.e.fails + 1
                    Echo(T, "transport %d cannot carry nano %d: %s", tid, m.e.id, tostring(err))
                end
                w = w + 1
            end
        end

        -- how many transports: TRANSPORTS, one per two fronts, one more while a nano has waited 20 s
        local late = false
        for _, m in ipairs(wanting) do if frame - (m.e.waitF or frame) > 600 then late = true end end
        lp.want = math.min(K.TRANSPORTS_MAX or 8, math.max(K.TRANSPORTS or 2, math.ceil(#fronts / 2), #wanting + (late and 1 or 0)))
        if lp.ordered > 0 and frame - lp.orderF > 2700 then lp.ordered = 0 end
        if #lp.tids + lp.ordered < lp.want and frame - lp.orderF > 300 and T.airLabID and Alive(T.airLabID) then
            local td = TransportDef()
            if td then
                CB.OrderCon(T.WG, T.airLabID, td.id, frame, true)
                lp.ordered, lp.orderF = lp.ordered + 1, frame
                Echo(T, "transport ordered (%d + %d ordered, want %d)", #lp.tids, lp.ordered - 1, lp.want)
            end
        end

        if frame % (T.CFG.NC_LOG_EVERY or 1800) == 0 then
            local nanos, inPlace = 0, 0
            for _, e in pairs(lp.pool) do nanos = nanos + 1; if e.inPlace then inPlace = inPlace + 1 end end
            Echo(T, "status: %d fronts, %d crew nanos (%d in place), %d transports (want %d), %d hops (mean wait %.0fs), %d pulled, %d crew nanos built",
                #fronts, nanos, inPlace, #lp.tids, lp.want, lp.hops, lp.hops > 0 and lp.hopWaitS / lp.hops or 0, lp.pulled or 0, lp.built)
        end
    end

    -- NC_RADAR with crews: the radar goes in the middle of the nano row two rows behind the first crew that stands (that row stays the radar's)
    function X.NcLeapRadarSpot(T, nc)
        if not Crews(nc) then return nil end
        for _, f in ipairs(ActiveFronts(nc)) do
            local placed, s0 = 0, nil
            for _, e in ipairs(CrewOf(nc, f)) do if e.inPlace then placed = placed + 1 end end
            if placed >= (T.CFG.NC_RADAR_AFTER or 2) and f.spots and f.spots[1] then
                s0 = f.spots[1]
                local q = s0.q - 2 * f.dir
                local it = nc.L.NanoItems(s0.i, q)[2]
                if SpotFree(nc, it) then return { x = it.x, z = it.z, i = s0.i, q = q } end
            end
        end
        return nil
    end
end

return M
