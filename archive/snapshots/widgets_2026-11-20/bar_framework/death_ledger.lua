-- bar_framework/death_ledger.lua  (2026-11-19, logging only: no orders)
-- Who loses value and who earns it, by army_broker role (the owner of the unit's orders when it died / when it killed).
--   lost[role]   = metal value of our units killed by the enemy while that role held them
--   killed[role] = metal value of enemy units our units of that role killed
-- Rows: "[DTH] m:ss role lost/killed ..." once a minute (cumulative, the biggest first), and one "[DTHL]" row per army loss
-- (role, unit, value, x, z, killer unit) so where units die can be mapped.  unit_runtime calls OnDestroyed for every death.
-- 2026-11-20: "[DTHS] m:ss role=lost/killed ..." the same ledger in combat-strength worth (bar_framework/combat_strength.lua: cost x
-- the arena-fitted strength index, so a median unit is worth its cost; unarmed units are worth 0) -- report only.
local M = {}

local ARMY, UQ, myTeam
local lost, killed, nLost, nKilled = {}, {}, {}, {}
local lostS, killedS = {}, {}
local nextLog = 0
local CS
do
    local ok, mod = pcall(VFS.Include, "LuaUI/Widgets/bar_framework/combat_strength.lua")
    if ok then CS = mod end
end
local function Worth(defID) return (CS and defID) and CS.Worth(defID) or 0 end

local function Value(defID)
    local d = defID and UnitDefs[defID]
    return d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
end

local function RoleKey(uid, defID)
    local r = ARMY and ARMY.RoleOf(uid) or nil
    local d = defID and UnitDefs[defID]
    local kind = d and (d.canFly and "air" or ((d.speed or 0) > 0 and "gnd" or "static")) or "?"
    return (r or "none") .. ":" .. kind
end

function M.Init(o)
    ARMY, UQ, myTeam = o.ARMY, o.UQ, o.teamID
    lost, killed, nLost, nKilled = {}, {}, {}, {}
    lostS, killedS = {}, {}
    nextLog = 0
end

local function IsArmy(defID)
    local d = defID and UnitDefs[defID]
    if not d or d.isBuilder or d.isFactory then return false end
    return d.weapons ~= nil and #d.weapons > 0 or d.canFly == true
end

function M.OnDestroyed(uid, defID, teamID, attackerID, attackerDefID, attackerTeam, frame)
    if teamID == myTeam then
        if not attackerTeam or attackerTeam == myTeam then return end
        local k = RoleKey(uid, defID)
        local v = Value(defID)
        lost[k] = (lost[k] or 0) + v
        nLost[k] = (nLost[k] or 0) + 1
        lostS[k] = (lostS[k] or 0) + Worth(defID)
        if IsArmy(defID) then
            local x, _, z = Spring.GetUnitPosition(uid)
            local ad = attackerDefID and UnitDefs[attackerDefID]
            Spring.Echo(string.format("[DTHL] %d %s %s %d %d %d %s", frame, k, UnitDefs[defID].name, v, x or -1, z or -1, ad and ad.name or "-"))
        end
    elseif attackerTeam == myTeam and attackerID then
        local k = RoleKey(attackerID, attackerDefID)
        local v = Value(defID)
        killed[k] = (killed[k] or 0) + v
        nKilled[k] = (nKilled[k] or 0) + 1
        killedS[k] = (killedS[k] or 0) + Worth(defID)
    end
end

function M.Update(frame)
    if frame < nextLog then return end
    nextLog = frame + 1800
    local keys, seen = {}, {}
    for k in pairs(lost) do if not seen[k] then seen[k] = true; keys[#keys + 1] = k end end
    for k in pairs(killed) do if not seen[k] then seen[k] = true; keys[#keys + 1] = k end end
    if #keys == 0 then return end
    table.sort(keys, function(a, b) return (lost[a] or 0) + (killed[a] or 0) > (lost[b] or 0) + (killed[b] or 0) end)
    local parts = {}
    for i = 1, math.min(#keys, 16) do
        local k = keys[i]
        parts[#parts + 1] = string.format("%s=%d/%d(%d/%d)", k, lost[k] or 0, killed[k] or 0, nLost[k] or 0, nKilled[k] or 0)
    end
    local sec = math.floor(frame / 30)
    Spring.Echo(string.format("[DTH] %d:%02d %s", math.floor(sec / 60), sec % 60, table.concat(parts, " ")))
    if CS then
        local ps = {}
        for i = 1, math.min(#keys, 16) do
            local k = keys[i]
            ps[#ps + 1] = string.format("%s=%d/%d", k, lostS[k] or 0, killedS[k] or 0)
        end
        Spring.Echo(string.format("[DTHS] %d:%02d %s", math.floor(sec / 60), sec % 60, table.concat(ps, " ")))
    end
end

return M
