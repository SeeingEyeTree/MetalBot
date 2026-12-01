-- bar_framework/lab_util.lua  (how much of a lab's possible output its build power uses)
-- User 2026-11-22 (KPF 27): "A lab can only start a new unit after the first one is done and moves out of the way, so even if you have 100 nanos on
-- one lab you cannot make use of them ... you don't want to build a second t2 air lab until the first one is at least 50% max util."
--   util = min(1, (lab BP + BP of everything assisting its build) / (build time of the unit it builds / floor))
-- floor = the shortest time per unit the pad allows (the unit must roll / fly out): measured, see M.Floor below.
-- An idle lab is 0.  Example: a T2 air lab on T2 fighters (buildtime ~10500) needs 10500 / 1.5 = 7000 BP to be saturated: the lab's 600 + 32
-- nanos at 200 (only ~37 nano spots are in reach of one lab).  The same formula is in metalbot_stats_tracker.lua (fields lab_util / lab_util_t2air); keep the two the same.
--
--   local LU = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/lab_util.lua")
--   LU.Now(labID, teamID) -> util, bp, need, defID        (an instantaneous sample)
--   local U = LU.New{ teamID, TARGET_S, TAU_S }   U.Sample(frame, labIDs)   U.Util(labID) -> smoothed util (nil until sampled)   U.Age(labID, frame)

-- FLOOR_AIR / FLOOR_GROUND (2026-11-22, real-engine sweep combat_arena/lab_sweep.lua, knowledge/combat/lab_sweep.md): the fastest a lab rolls units
-- out however many nanos help -- T1 fighter ~1.0 s, T2 fighter <= 1.5 s, Incisor ~2.0 s.  A unit's floor is FLOOR_AIR if it flies, else FLOOR_GROUND;
-- TARGET_S (a number) overrides both (the old flat 2.5 s).
local M = { TARGET_S = nil, FLOOR_AIR = 1.5, FLOOR_GROUND = 2.0, ASSIST_R = 700 }
function M.Floor(d, targetS) if targetS then return targetS end; return (d and d.canFly) and M.FLOOR_AIR or M.FLOOR_GROUND end

local function BS(defID) local d = defID and UnitDefs[defID]; return (d and (d.buildSpeed or d.workerTime)) or 0 end

function M.Now(labID, teamID, targetS)
    local built = Spring.GetUnitIsBuilding(labID)    -- the unit id under construction
    if not built then return 0, 0, 0, nil end
    local uDef = Spring.GetUnitDefID(built)
    local d = uDef and UnitDefs[uDef]
    if not d then return 0, 0, 0, nil end
    local need = (d.buildTime or 0) / M.Floor(d, targetS or M.TARGET_S)
    if need <= 0 then return 0, 0, 0, uDef end
    local bp = BS(Spring.GetUnitDefID(labID))
    local x, _, z = Spring.GetUnitPosition(labID)
    if x then
        for _, uid in ipairs(Spring.GetUnitsInCylinder(x, z, M.ASSIST_R, teamID) or {}) do
            if uid ~= labID and Spring.GetUnitIsBuilding(uid) == built then bp = bp + BS(Spring.GetUnitDefID(uid)) end
        end
    end
    return math.min(1, bp / need), bp, need, uDef
end

function M.New(o)
    local U = { teamID = o.teamID, targetS = o.TARGET_S, tau = (o.TAU_S or 60) * 30, avg = {}, f = {}, first = {}, busy = {}, bpAvg = {} }
    function U.Sample(frame, ids)
        for _, id in ipairs(ids) do
            local last = U.f[id]
            if not last or frame - last >= 30 then
                local u, bp, need = M.Now(id, U.teamID, U.targetS)
                local b = (need or 0) > 0 and 1 or 0
                if U.avg[id] == nil then U.avg[id] = u; U.first[id] = frame; U.busy[id] = b; U.bpAvg[id] = (b == 1) and u or nil
                else
                    local a = math.min(1, (frame - last) / U.tau)
                    U.avg[id] = U.avg[id] + a * (u - U.avg[id])
                    U.busy[id] = U.busy[id] + a * (b - U.busy[id])
                    if b == 1 then U.bpAvg[id] = U.bpAvg[id] and (U.bpAvg[id] + a * (u - U.bpAvg[id])) or u end
                end
                U.f[id] = frame
            end
        end
    end
    function U.Util(id) return U.avg[id] end
    function U.Busy(id) return U.busy[id] end          -- share of the time it was building (60 s average)
    function U.Fed(id) return U.bpAvg[id] end          -- utilization while building: < 1 = short of build power, Busy < 1 = short of orders
    function U.Age(id, frame) return U.first[id] and (frame - U.first[id]) or 0 end     -- frames since the first sample
    return U
end

return M
