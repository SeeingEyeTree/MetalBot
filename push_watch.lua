-- push_watch.lua -- replay analysis widget (2026-11-30, user: "check how the rez bots died ... Keeping the rez bots and pounders with the push
-- is what I want to check ... Check in 1 minute windows").  Loaded by `replay_logs.py --extra push_watch.lua` into a replay playback (a full-view
-- spectator: it sees both teams).  TEAM = the push's team.  Rows:
--   [PW] K f def x z adef d_pounder        a rez bot / Pounder / Lasher of TEAM died: killer, distance to the nearest live Pounder of TEAM
--   [PW] E f def value adef                an enemy unit killed by one of TEAM's Pounders / Lashers / rez bots (what the push killed)
--   [PW] S f pounders lashers rez rez_near rez_mid rez_far rez_hug cx cz   every PERIOD frames: TEAM's push units; rez bots by distance to the
--                                           nearest Pounder (near <= 400, mid <= 1200, far > 1200; hug = within 150 of one)
--   [PW] F f def:n ...                     every PERIOD frames: enemy armed units within FACE_R of TEAM's Pounder centre, by type
-- `python push_watch_report.py <log>` is not written yet: the session reads the rows directly.
function widget:GetInfo()
    return { name = "MetalBot Push Watch", desc = "replay analysis: the heavy push's Pounders, Lashers and rez bots", author = "MetalBot",
             date = "2026", license = "GNU GPL v3", layer = 0, enabled = true }
end

local TEAM, PERIOD, FACE_R = 0, 300, 1200
local NAMES = { pounder = "corlevlr", lasher = "cormist", rez = "cornecro" }
local kind = {}            -- defID -> "pounder" | "lasher" | "rez"
local armedDef = {}

function widget:Initialize()
    for k, n in pairs(NAMES) do local d = UnitDefNames[n]; if d then kind[d.id] = k end end
    for id, d in pairs(UnitDefs) do
        if d.weapons and #d.weapons > 0 and (d.speed or 0) > 0 and not d.isBuilder then armedDef[id] = true end
    end
end

local function Pounders()
    local out = {}
    for _, uid in ipairs(Spring.GetTeamUnits(TEAM) or {}) do
        local d = Spring.GetUnitDefID(uid)
        if d and kind[d] == "pounder" then
            local x, _, z = Spring.GetUnitPosition(uid)
            if x then out[#out + 1] = { x = x, z = z } end
        end
    end
    return out
end

local function NearestD(list, x, z)
    local best
    for _, p in ipairs(list) do
        local d = (p.x - x) ^ 2 + (p.z - z) ^ 2
        if not best or d < best then best = d end
    end
    return best and math.sqrt(best) or -1
end

function widget:UnitDestroyed(uid, defID, teamID, attackerID, attackerDefID, attackerTeam)
    local f = Spring.GetGameFrame()
    local ad = attackerDefID and UnitDefs[attackerDefID]
    if teamID == TEAM and kind[defID] then
        local x, _, z = Spring.GetUnitPosition(uid)
        if x then
            Spring.Echo(string.format("[PW] K %d %s %d %d %s %d", f, UnitDefs[defID].name, x, z, ad and ad.name or "-", NearestD(Pounders(), x, z)))
        end
    elseif teamID ~= TEAM and attackerTeam == TEAM and attackerDefID and kind[attackerDefID] then
        local d = UnitDefs[defID]
        Spring.Echo(string.format("[PW] E %d %s %d %s", f, d.name, (d.metalCost or 0), ad.name))
    end
end

function widget:GameFrame(f)
    if f % PERIOD ~= 0 then return end
    local P = Pounders()
    local nl, nr, near, mid, far, hug = 0, 0, 0, 0, 0, 0
    local cx, cz = 0, 0
    for _, p in ipairs(P) do cx, cz = cx + p.x, cz + p.z end
    if #P > 0 then cx, cz = cx / #P, cz / #P end
    for _, uid in ipairs(Spring.GetTeamUnits(TEAM) or {}) do
        local d = Spring.GetUnitDefID(uid)
        local k = d and kind[d]
        if k == "lasher" then nl = nl + 1
        elseif k == "rez" then
            nr = nr + 1
            local x, _, z = Spring.GetUnitPosition(uid)
            if x and #P > 0 then
                local dd = NearestD(P, x, z)
                if dd <= 150 then hug = hug + 1 end
                if dd <= 400 then near = near + 1 elseif dd <= 1200 then mid = mid + 1 else far = far + 1 end
            end
        end
    end
    Spring.Echo(string.format("[PW] S %d %d %d %d %d %d %d %d %d %d", f, #P, nl, nr, near, mid, far, hug, cx, cz))
    if #P > 0 then
        local face = {}
        for _, uid in ipairs(Spring.GetUnitsInCylinder(cx, cz, FACE_R) or {}) do
            local t = Spring.GetUnitTeam(uid)
            local d = Spring.GetUnitDefID(uid)
            if t and t ~= TEAM and d and armedDef[d] then local n = UnitDefs[d].name; face[n] = (face[n] or 0) + 1 end
        end
        local parts = {}
        for n, c in pairs(face) do parts[#parts + 1] = n .. ":" .. c end
        table.sort(parts)
        Spring.Echo(string.format("[PW] F %d %s", f, table.concat(parts, " ")))
    end
end
