-- bar_framework/transport_broker.lua  (one owner for every air transport we have)
-- User 2026-11-22: "add a transport broker ... I want to start using transports more and having one system that handles it is good."
-- Before this, four systems each kept their own transports and told the others to keep off through WG lists: the nano-col ferry and leapfrog
-- crews (WG.NcFerryTids), the metal sink's lift / convoy (WG.SinkLiftTids) and the army's air lift (air_lift.lua: every transport nobody listed).
-- The broker is the one place that says whose a transport is, like con_broker for cons and army_broker for combat units:
--   * OWNERSHIP: Claim / Release / Owner / Owned.  A transport has at most one owner; a claim by a second owner is refused unless its prio is
--     higher (then the old owner loses it and is told through its onLost callback).  Lost / dead transports drop out by themselves.
--   * FREE POOL: Free(filter) lists finished transports nobody owns; Take(owner, opts) claims the best one (can carry the cargo, nearest).
--   * CARRY: Carry(uid, x, z, prio, key) is the front door for "fly this unit there" from any widget: it goes to the air lift's job queue
--     (WG.AirLift.Request, air_lift.lua -- the pool that flies the jobs, re-routes round enemy fighters and asks the labs for more).
--   * LOG: [TB] rows every LOG_EVERY frames (who holds how many), and every claim / release that changes hands at a higher prio.
-- The state lives in WG (WG.TransportBroker), so the macro widget (ferry, crews, sink) and the unit widget (air lift) share one broker.
--
--   local TB = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/transport_broker.lua").Get(WG)
--   TB.Claim(owner, tid, prio, onLost) -> bool      TB.Release(owner, tid)       TB.Owner(tid) -> owner, prio
--   TB.Owned(owner) -> { tid, ... }                 TB.Sync(owner, list, prio)   -- the owner's set is exactly `list` (claims new, releases gone)
--   TB.Free(filter) -> { tid, ... }                 TB.Take(owner, { prio, cargoDefID, heavy, x, z }) -> tid or nil
--   TB.IsTransport(defID) -> bool                   TB.Carry(uid, x, z, prio, key) -> bool   TB.Busy(uid) -> bool   TB.Cancel(uid)
--   TB.Update(frame)                                 -- drop the dead, log; any widget may call it (it runs once per frame)

local M = {}

M.CFG = { LOG_EVERY = 1800 }

local function Clock(f) return string.format("%d:%02d", math.floor(f / 1800), math.floor(f / 30) % 60) end
local function Alive(id) return id ~= nil and Spring.GetUnitDefID(id) ~= nil end

local function New(WG)
    local B = { owner = {}, prio = {}, lost = {}, lastF = -1, logF = -1e9, moves = 0 }

    function B.IsTransport(defID)
        local d = defID and UnitDefs[defID]
        return d ~= nil and d.canFly == true and (d.transportCapacity or 0) > 0
    end

    function B.Owner(tid) return B.owner[tid], B.prio[tid] end

    function B.Claim(owner, tid, prio, onLost)
        if not (owner and Alive(tid)) then return false end
        prio = prio or 0
        local cur = B.owner[tid]
        if cur == owner then B.prio[tid] = prio; if onLost then B.lost[tid] = onLost end; return true end
        if cur and (B.prio[tid] or 0) >= prio then return false end
        if cur then
            local f = B.lost[tid]
            B.moves = B.moves + 1
            Spring.Echo(string.format("[TB] %s transport %d: %s (prio %d) takes it from %s (prio %d)", Clock(Spring.GetGameFrame()), tid,
                tostring(owner), prio, tostring(cur), B.prio[tid] or 0))
            if f then pcall(f, tid, owner) end
        end
        B.owner[tid], B.prio[tid], B.lost[tid] = owner, prio, onLost
        return true
    end

    function B.Release(owner, tid)
        if B.owner[tid] == owner then B.owner[tid], B.prio[tid], B.lost[tid] = nil, nil, nil end
    end

    function B.Owned(owner)
        local out = {}
        for tid, o in pairs(B.owner) do if o == owner and Alive(tid) then out[#out + 1] = tid end end
        table.sort(out)
        return out
    end

    -- the owner holds exactly `list` (a module that keeps its own tid list calls this whenever the list changes)
    function B.Sync(owner, list, prio)
        local keep = {}
        for _, tid in ipairs(list or {}) do keep[tid] = true; B.Claim(owner, tid, prio) end
        for tid, o in pairs(B.owner) do if o == owner and not keep[tid] then B.Release(owner, tid) end end
    end

    function B.Free(filter)
        local out = {}
        for _, tid in ipairs(Spring.GetTeamUnits(Spring.GetMyTeamID()) or {}) do
            local d = Spring.GetUnitDefID(tid)
            if B.IsTransport(d) and not B.owner[tid] and not Spring.GetUnitIsBeingBuilt(tid) and (not filter or filter(tid, d)) then
                out[#out + 1] = tid
            end
        end
        table.sort(out)
        return out
    end

    -- the free transport that can carry opts.cargoDefID (and is heavy if opts.heavy), nearest (opts.x, opts.z); claimed for owner
    function B.Take(owner, opts)
        opts = opts or {}
        local AT = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/air_transport.lua")
        local best, bd
        for _, tid in ipairs(B.Free()) do
            local d = Spring.GetUnitDefID(tid)
            local ok = not opts.cargoDefID or AT.CanCarry(d, opts.cargoDefID)
            if ok and opts.heavy ~= nil then ok = ((UnitDefs[d].transportMass or 0) > 1000) == opts.heavy end
            if ok then
                local dd = 0
                if opts.x then
                    local x, _, z = Spring.GetUnitPosition(tid)
                    dd = x and ((x - opts.x) ^ 2 + (z - opts.z) ^ 2) or 1e18
                end
                if not bd or dd < bd then best, bd = tid, dd end
            end
        end
        if best and B.Claim(owner, best, opts.prio) then return best end
        return nil
    end

    -- fly a unit to (x, z): the air lift's job queue (air_lift.lua runs in the unit controller; nil while it is off)
    function B.Carry(uid, x, z, prio, key)
        local L = WG and WG.AirLift
        if not (L and L.Request) then return false end
        L.Request(uid, x, z, prio, key)
        return true
    end
    function B.Busy(uid) local L = WG and WG.AirLift; return L ~= nil and L.Busy ~= nil and L.Busy(uid) end
    function B.Cancel(uid) local L = WG and WG.AirLift; if L and L.Cancel then L.Cancel(uid) end end

    function B.Update(frame)
        if frame == B.lastF then return end
        B.lastF = frame
        for tid in pairs(B.owner) do if not Alive(tid) then B.owner[tid], B.prio[tid], B.lost[tid] = nil, nil, nil end end
        if frame - B.logF >= M.CFG.LOG_EVERY then
            B.logF = frame
            local by, n = {}, 0
            for _, o in pairs(B.owner) do by[o] = (by[o] or 0) + 1; n = n + 1 end
            local free = #B.Free()
            if n + free > 0 then
                local parts = {}
                for o, c in pairs(by) do parts[#parts + 1] = tostring(o) .. "=" .. c end
                table.sort(parts)
                Spring.Echo(string.format("[TB] %s transports: %d owned (%s), %d free, %d changed hands", Clock(frame), n, table.concat(parts, " "), free, B.moves))
            end
        end
    end

    return B
end

-- the broker for this team (one per WG: the macro and unit widgets share it)
function M.Get(WG)
    if not WG then return New(nil) end
    if not WG.TransportBroker then WG.TransportBroker = New(WG) end
    return WG.TransportBroker
end

return M
