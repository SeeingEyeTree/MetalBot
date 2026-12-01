-- bar_framework/enemy_intel.lua
-- What we have learned about the enemy, remembered for longer than one glance.
--
-- WHY THIS EXISTS
-- ---------------
-- game_mechanics 6.2: the map is static and known, so scouting is not about terrain.
-- It is about finding the enemy and tracking their army and production.  The threat
-- map already keeps contacts, but only for 40 s and only to answer "is something
-- attacking us right now".  Several decisions need a longer memory:
--
--   * AA posture (7.3): "scale up reactively once the enemy is seen investing in air".
--     A bomber wing seen three minutes ago is still out there.
--   * Raiders (7): where is their economy, and what defends it?
--   * Endgame (9): when did we last see anything that can fight, and where was their
--     commander?
--
-- Nothing here gives orders.  It is a memory with queries on top.
--
-- A unit is forgotten when it is seen to die, when it has not been seen for a while
-- (mobile units move, so their memory is short), or -- for buildings -- when the spot
-- it stood on is in line of sight and it is not there.
--
-- USAGE
--   local EI = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/enemy_intel.lua")
--   EI.Init{ UQ = UQ, MM = MM, allyID = myAllyID }
--   EI.Scan(frame)                    -- every ~90 frames
--   EI.OnDestroyed(unitID)            -- from widget:UnitDestroyed, enemy units only
--   local v = EI.AirValue(frame)

local UQS = VFS and VFS.Include and VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_query.lua") or nil   -- the per-frame unit snapshot (C5); nil when loaded bare
-- the enemy units / our own units, from the shared per-frame snapshot when unit_query is there (C5), else a direct engine walk
local function EnemyList(team, ally)
    if UQS then return UQS.enemies(team, ally) end
    local out = {}
    for _, uid in ipairs(Spring.GetAllUnits and Spring.GetAllUnits() or {}) do
        if Spring.GetUnitAllyTeam(uid) ~= ally then out[#out + 1] = uid end
    end
    return out
end
local function OwnIds(team) return UQS and UQS.snapshot(team).ids or (Spring.GetTeamUnits(team) or {}) end

local M = {}

-- ── Tunables ──────────────────────────────────────────────────────────────────

M.MOBILE_MEMORY    = 9000    -- 5 min, the stats tracker's MEMORY_FRAMES
M.STATIC_MEMORY    = 54000   -- 30 min: buildings do not walk away
M.POSITION_FRESH   = 900     -- a mobile unit's position is only trusted for 30 s
M.NONSPECIALIST_AA = 0.35    -- same discount the threat map uses for weapons that
                             -- merely may shoot upward
M.MOBILE_REACH     = 400     -- a mobile unit threatens its weapon range plus this
M.STATIC_REACH     = 150     -- ...a turret only its range plus this
-- Radar dots (2026-10-26, for the user's radar-creep vision: "it would just be radar dots but you could give a dot a value based on the unit
-- comp that has been seen of the enemy or the speed it moves").  A radar-only contact (no unit type) is kept as a BLIP with its measured
-- speed.  A ground blip that has moved is worth the count-weighted mean value of the enemy's mobile armed ground types seen so far that
-- are fast enough to move that fast (max speed >= BLIP_SPEED_FIT x its speed); with no such type, the mean of the whole seen comp; with
-- nothing seen yet, BLIP_DEFAULT.  A blip that never moved counts 0 (likely a building); one high above the ground is air (not counted).
-- BLIPS: blips count in ArmyValue(frame, "ground"), so GroundValue, the push / burst ratios and match_enemy see the dots.
M.BLIPS            = true
M.BLIP_MEMORY      = 450     -- frames a blip lasts after its last radar sighting
M.BLIP_DEFAULT     = 150
M.BLIP_MOVING      = 12      -- elmos/s: a blip that once went faster than this has moved (not a building)
M.BLIP_SPEED_FIT   = 0.85    -- a seen type fits a blip when its max speed >= this x the blip's speed
M.BLIP_AIR_HEIGHT  = 60      -- a blip this far above the ground is flying
-- BLIP_SCOUT_SPEED (nil = off; user 2026-10-29, the BM_akumar6 game: 3 Rovers on radar, before any armed type was seen, were worth
-- 3 x BLIP_DEFAULT = 450 of "army" and ended the opening raid): a moving dot this fast that no seen armed type can keep up with is a
-- scout, worth BLIP_SCOUT_VALUE -- not the mean of the comp, not BLIP_DEFAULT.  Bots set it through unit_runtime ENEMY_INTEL.
M.BLIP_SCOUT_SPEED = nil
M.BLIP_SCOUT_VALUE = 0

-- ── State ─────────────────────────────────────────────────────────────────────

local UQ, MM
local myAllyID

local seen      = {}      -- [unitID] = record, see Note()
local version   = 0       -- bumped on every change to `seen` (M.Version: callers cache what they derive from it)
local classes   = {}      -- [defID]  = class table, see Class()
local lastArmed = -1e9    -- last frame an armed mobile enemy was actually in view
local commander = nil     -- record of the enemy commander, if ever seen
local firsts    = {}      -- once-only events: air, t2, airlab, t2airlab
local blips     = {}      -- [unitID] = { x, z, frame, speed, moved, air }: radar-only contacts (see BLIPS)
local comp      = {}      -- [defID]  = { n, value, speed }: enemy mobile armed ground types seen (once per unit), for blip values
local compSeen  = {}      -- [unitID] = true: already counted in comp

function M.Init(opts)
    UQ, MM   = opts.UQ, opts.MM
    myAllyID = opts.allyID
end

-- ── Classification ────────────────────────────────────────────────────────────

local function TechLevel(d)
    local t = d.customParams and tonumber(d.customParams.techlevel)
    return t or 1
end

-- The metal + energy/70 cost game_mechanics 2.3 uses to put both on one scale.
local function Value(d)
    return (d.metalCost or 0) + (d.energyCost or 0) / 70
end

local function Class(defID)
    local c = classes[defID]
    if c then return c end
    local d = UnitDefs[defID]
    if not d then return nil end
    local armed  = UQ.has_weapons(defID)
    local mobile = (d.speed or 0) > 0
    c = {
        mobile    = mobile,
        air       = d.canFly == true,
        armed     = armed,
        commander = UQ.is_commander(defID),
        factory   = d.isFactory == true,
        builder   = d.isBuilder == true and not d.isFactory,
        scout     = UQ.is_scout(defID),
        hitsAir   = armed and UQ.can_hit_air(defID),
        hitsGnd   = armed and UQ.can_hit_ground(defID),
        aaOnly    = armed and UQ.is_dedicated_aa(defID),
        range     = UQ.max_weapon_range(defID),
        value     = Value(d),
        tech      = TechLevel(d),
        interceptor = 0,
        -- Damage-value inputs for bar_framework/click_army.lua: how much build power / income
        -- killing this unit takes away.
        bp        = d.buildSpeed or 0,
        radarR    = d.radarRadius or 0,        -- radar / jammer reach (structures only matter: see RadarCovers)
        jamR      = d.jammerRadius or 0,
        shield    = not mobile and d.customParams ~= nil and d.customParams.shield_power ~= nil,   -- a shield generator (proxy LRPC targets)
        mex       = (d.extractsMetal or 0) > 0,      -- Facts mexes / mexesT2 (signals enemy_income_est, eco_ratio)
        eco       = (d.extractsMetal or 0) > 0 or (d.energyMake or 0) > 0
                    or (d.windGenerator or 0) > 0 or (d.tidalGenerator or 0) > 0,
    }
    for i = 1, #(d.weapons or {}) do
        local w  = d.weapons[i]
        local wd = w and w.weaponDef and WeaponDefs and WeaponDefs[w.weaponDef]
        if wd and wd.interceptor and wd.interceptor ~= 0 then
            c.interceptor = math.max(c.interceptor, wd.coverageRange or wd.range or 2000)
        end
    end
    -- A nuke launcher: stockpiles a targetable missile that is not itself an interceptor.
    if d.canStockpile and not mobile and (d.metalCost or 0) >= 1500 then
        for i = 1, #(d.weapons or {}) do
            local w  = d.weapons[i]
            local wd = w and w.weaponDef and WeaponDefs and WeaponDefs[w.weaponDef]
            if wd and wd.targetable and wd.targetable ~= 0 and not (wd.interceptor and wd.interceptor ~= 0) then
                c.silo = true
            end
        end
    end
    -- An air factory is one that builds anything that flies.
    if c.factory then
        for _, opt in ipairs(d.buildOptions or {}) do
            local od = UnitDefs[opt]
            if od and od.canFly then c.airFactory = true; break end
        end
    end
    classes[defID] = c
    return c
end
M.Class = Class

-- ── Observation ───────────────────────────────────────────────────────────────

local function Firsts(c, frame)
    if c.air and c.armed and not firsts.air then firsts.air = frame end
    if c.tech >= 2 and not firsts.t2 then firsts.t2 = frame end
    if c.airFactory and not firsts.airlab then firsts.airlab = frame end
    if c.airFactory and c.tech >= 2 and not firsts.t2airlab then firsts.t2airlab = frame end
end

local function NoteBlip(uid, x, y, z, frame)
    local b = blips[uid]
    local gy = y and Spring.GetGroundHeight and Spring.GetGroundHeight(x, z)
    local air = (y and gy and y > gy + M.BLIP_AIR_HEIGHT) or false
    if not b then
        blips[uid] = { x = x, z = z, frame = frame, speed = 0, moved = false, air = air }
        return
    end
    local dt = frame - b.frame
    if dt > 0 then
        local sp = math.sqrt((x - b.x) ^ 2 + (z - b.z) ^ 2) / dt * 30
        b.speed = (b.speed > 0) and (0.5 * b.speed + 0.5 * sp) or sp
        if sp >= M.BLIP_MOVING then b.moved = true end
    end
    b.x, b.z, b.frame, b.air = x, z, frame, air
end

local function Note(uid, defID, x, z, frame, y)
    local rec = seen[uid]
    local c = defID and Class(defID)
    if c then
        blips[uid] = nil
        if c.mobile and c.armed and not c.air and not c.scout and not c.commander and not compSeen[uid] then
            compSeen[uid] = true
            local d = UnitDefs[defID]
            local e = comp[defID]
            if not e then e = { n = 0, value = c.value, speed = (d and d.speed) or 0 }; comp[defID] = e end
            e.n = e.n + 1
        end
    end
    if not rec then
        if not c then                     -- an unidentified blip we never saw up close: a radar dot (BLIPS)
            if M.BLIPS then NoteBlip(uid, x, y, z, frame) end
            return
        end
        rec = { uid = uid, defID = defID, c = c, firstFrame = frame }
        seen[uid] = rec
        Firsts(c, frame)
    elseif c and rec.defID ~= defID then
        rec.defID, rec.c = defID, c
    end
    rec.x, rec.z, rec.frame = x, z, frame
    version = version + 1
    if rec.c.commander then commander = rec end
    -- The commander is armed, but it is not an army: seeing it is exactly what the
    -- endgame wants, and counting it would keep "an armed enemy was just seen" true
    -- for as long as it is in view.
    if rec.c.mobile and rec.c.armed and not rec.c.scout and not rec.c.commander and defID then
        lastArmed = frame
    end
end

-- Remember everything we can see now.  Radar-only blips report no def; for a unit we
-- already know that is still enough to say it is alive and roughly where.
function M.Scan(frame)
    if not myAllyID then return end
    local all = EnemyList(Spring.GetMyTeamID(), myAllyID)          -- one GetAllUnits walk per frame, shared (C5)
    local visible = {}
    for i = 1, #all do
        local uid = all[i]
        do
            local x, y, z = Spring.GetUnitPosition(uid)
            if x then
                Note(uid, Spring.GetUnitDefID(uid), x, z, frame, y)
                visible[uid] = true
            end
        end
    end
    M.Expire(frame, visible)
end

-- Forget what is too old to trust, and buildings whose spot we can see is empty.
function M.Expire(frame, visible)
    version = version + 1
    local los = Spring.IsPosInLos
    for uid, rec in pairs(seen) do
        local age = frame - rec.frame
        if rec.c.mobile then
            if age > M.MOBILE_MEMORY then seen[uid] = nil end
        elseif age > M.STATIC_MEMORY then
            seen[uid] = nil
        elseif visible and not visible[uid] and los and myAllyID
               and los(rec.x, 0, rec.z, myAllyID) then
            seen[uid] = nil
        end
    end
    if commander and not seen[commander.uid] then commander = nil end
    for uid, b in pairs(blips) do
        if frame - b.frame > M.BLIP_MEMORY then blips[uid] = nil end
    end
end

function M.OnDestroyed(unitID)
    version = version + 1
    seen[unitID] = nil
    blips[unitID] = nil
    if commander and commander.uid == unitID then commander = nil end
end

-- ── Queries ───────────────────────────────────────────────────────────────────

function M.Records() return seen end
function M.First(kind) return firsts[kind] end
function M.LastArmedFrame() return lastArmed end

-- The enemy commander's last known position: x, z, frame, unitID -- or nil.
function M.Commander()
    if not commander then return nil end
    return commander.x, commander.z, commander.frame, commander.uid
end

-- Remembered value of armed enemy units in a channel.  Scouts are left out: they are
-- not something an army has to be built against.
function M.ArmyValue(frame, channel, maxAge)
    maxAge = maxAge or M.MOBILE_MEMORY
    local v = 0
    local list = M.ArmedRecords()                       -- (armed only, same order: speed refactor 2026-11-25; defined below)
    for i = 1, #list do
        local rec = list[i]
        local c = rec.c
        if c.mobile and c.armed and not c.scout and not c.commander
           and frame - rec.frame <= maxAge
           and (channel == nil or (channel == "air") == c.air) then
            v = v + c.value
        end
    end
    if M.BLIPS and channel ~= "air" then v = v + M.BlipGroundValue(frame) end
    return v
end

-- What a radar dot is worth (BLIPS above): by the enemy comp seen and the dot's speed.  0 for a dot that never moved, or flies.
function M.BlipValue(uid)
    local b = blips[uid]
    if not b or b.air or not b.moved then return 0 end
    local fitN, fitV, allN, allV = 0, 0, 0, 0
    for _, e in pairs(comp) do
        allN, allV = allN + e.n, allV + e.n * e.value
        if e.speed >= M.BLIP_SPEED_FIT * b.speed then fitN, fitV = fitN + e.n, fitV + e.n * e.value end
    end
    if fitN > 0 then return fitV / fitN end
    if M.BLIP_SCOUT_SPEED and b.speed >= M.BLIP_SCOUT_SPEED then return M.BLIP_SCOUT_VALUE end   -- faster than any armed type seen: a scout
    if allN > 0 then return allV / allN end
    return M.BLIP_DEFAULT
end

-- A radar dot's likely type (user 2026-10-30: "if you have mostly seen gators and brutes and you see units moving at those speeds it
-- is a pretty good guess"): of the enemy's armed ground types seen so far (comp: counts and max speeds), the most common one fast
-- enough to move at the dot's measured speed.  Returns { defID, name, value, speed }, or with no type that fits { value = BlipValue,
-- speed = the dot's speed, name = "?" }; nil for a dot that never moved, flies, or is a scout (BlipValue 0).
function M.GuessType(uid)
    local b = blips[uid]
    if not b or b.air or not b.moved then return nil end
    local best, bestN
    for defID, e in pairs(comp) do
        if e.speed > 0 and e.speed >= M.BLIP_SPEED_FIT * b.speed and (not bestN or e.n > bestN) then best, bestN = defID, e.n end
    end
    if best then
        local d = UnitDefs[best]
        return { defID = best, name = d and d.name or "?", value = comp[best].value, speed = comp[best].speed }
    end
    local v = M.BlipValue(uid)
    if v <= 0 then return nil end
    return { value = v, speed = b.speed, name = "?" }
end

-- The ground value of the radar dots on the map now (fresh blips).
function M.BlipGroundValue(frame)
    local v = 0
    for uid, b in pairs(blips) do
        if frame - b.frame <= M.BLIP_MEMORY then v = v + M.BlipValue(uid) end
    end
    return v
end
function M.Blips() return blips end

function M.AirValue(frame)    return M.ArmyValue(frame, "air") end
function M.GroundValue(frame) return M.ArmyValue(frame, "ground") end

-- Enemy factories we know about.
function M.Labs()
    local out = { total = 0, air = 0, ground = 0, t2 = 0, t2air = 0 }
    local list = M.FactoryRecords()                     -- (factories only: speed refactor 2026-11-25)
    for i = 1, #list do
        local rec = list[i]
        local c = rec.c
        if c.factory then
            out.total = out.total + 1
            if c.airFactory then out.air = out.air + 1 else out.ground = out.ground + 1 end
            if c.tech >= 2 then
                out.t2 = out.t2 + 1
                if c.airFactory then out.t2air = out.t2air + 1 end
            end
        end
    end
    return out
end

-- Value of the enemy air units that can hit the ground (Shurikens, Wasps, bombers, gunships; not fighters that only shoot air) last seen
-- within `radius` of (x, z) and no more than `maxAge` frames ago (user 2026-10-31: the raids' air-pressure signal, click_army AirPressure).
function M.AirGroundNear(frame, x, z, radius, maxAge)
    local total, r2 = 0, radius * radius
    for _, rec in pairs(seen) do
        local c = rec.c
        if c.air and c.armed and c.hitsGnd and not c.scout and frame - rec.frame <= maxAge then
            local dx, dz = rec.x - x, rec.z - z
            if dx * dx + dz * dz <= r2 then total = total + c.value end
        end
    end
    return total
end

-- The nearest enemy air unit that can hit the ground (as AirGroundNear) last seen within `radius` of (x, z) and no more than `maxAge` frames
-- ago -> its x, z, value, unit id (nil when none).  2026-11-22 (KPF 9): ground AA moves toward bombers / gunships, not only at the 8-bomber rush.
function M.AirGroundNearest(frame, x, z, radius, maxAge)
    local best, bd, r2 = nil, nil, radius * radius
    for id, rec in pairs(seen) do
        local c = rec.c
        if c.air and c.armed and c.hitsGnd and not c.scout and frame - rec.frame <= maxAge then
            local dx, dz = rec.x - x, rec.z - z
            local d = dx * dx + dz * dz
            if d <= r2 and (not bd or d < bd) then best, bd = id, d end
        end
    end
    if not best then return nil end
    local rec = seen[best]
    return rec.x, rec.z, rec.c.value, best
end

-- How dangerous is this spot, in value, for a unit of the given channel?  Turrets
-- count within their weapon range; mobile units only if seen recently, since their
-- remembered position goes stale fast.
-- (speed refactor 2026-11-25) the armed records, rebuilt once per `version` in pairs(seen) order: ThreatAt was a walk over EVERY record
-- (buildings, winds ...) and is called per candidate / bomber / group / target.  Any change to `seen` bumps `version`, so between rebuilds
-- pairs(seen) visits the armed ones in exactly this order and the sums are bit-identical to the old full walk.
local armedV, armedList = -1, {}
local function ArmedRecords()
    if armedV ~= version then
        armedV = version
        local n = 0
        for _, rec in pairs(seen) do
            if rec.c.armed then n = n + 1; armedList[n] = rec end
        end
        for i = #armedList, n + 1, -1 do armedList[i] = nil end
    end
    return armedList
end
M.ArmedRecords = ArmedRecords
local facV, facList = -1, {}
function M.FactoryRecords()            -- the factory records, same rule (pairs(seen) order, rebuilt per version)
    if facV ~= version then
        facV = version
        local n = 0
        for _, rec in pairs(seen) do
            if rec.c.factory then n = n + 1; facList[n] = rec end
        end
        for i = #facList, n + 1, -1 do facList[i] = nil end
    end
    return facList
end
function M.ThreatAt(frame, x, z, channel)
    local total = 0
    local list = ArmedRecords()
    for i = 1, #list do
        local rec = list[i]
        local c = rec.c
        do                       -- (armed only: the commander included, it defends its base)
            local w = 0
            if channel == "air" then
                if c.aaOnly then w = 1 elseif c.hitsAir then w = M.NONSPECIALIST_AA end
            elseif c.hitsGnd then
                w = 1
            end
            if w > 0 then
                local reach
                if c.mobile then
                    if frame - rec.frame <= M.POSITION_FRESH then reach = c.range + M.MOBILE_REACH end
                else
                    reach = c.range + M.STATIC_REACH
                end
                if reach then
                    local dx, dz = rec.x - x, rec.z - z
                    if dx * dx + dz * dz <= reach * reach then total = total + c.value * w end
                end
            end
        end
    end
    return total
end

-- Would an enemy anti-nuke intercept a missile aimed here?
function M.AntiNukeCovers(x, z)
    for _, rec in pairs(seen) do
        local r = rec.c.interceptor
        if r and r > 0 then
            local dx, dz = rec.x - x, rec.z - z
            if dx * dx + dz * dz <= r * r then return true end
        end
    end
    return false
end

-- Things worth raiding: unarmed structures, factories and builders.  Returns a list
-- of {uid, x, z, value, factory, builder}.
function M.Version() return version end

-- (speed refactor 2026-11-25) the raid-target records (eco, factories, builders; no commander), pairs(seen) order, rebuilt per version
local ecoV, ecoList = -1, {}
function M.EcoRecords()
    if ecoV ~= version then
        ecoV = version
        local n = 0
        for _, rec in pairs(seen) do
            local c = rec.c
            if ((not c.mobile and not c.armed) or c.factory or c.builder) and not c.commander then n = n + 1; ecoList[n] = rec end
        end
        for i = #ecoList, n + 1, -1 do ecoList[i] = nil end
    end
    return ecoList
end
function M.RaidTargets(frame)
    local out = {}
    local list = M.EcoRecords()
    for i = 1, #list do
        local rec = list[i]
        local c = rec.c
        if not c.mobile or frame - rec.frame <= M.POSITION_FRESH then
            out[#out + 1] = { uid = rec.uid, x = rec.x, z = rec.z, value = c.value,
                              factory = c.factory, builder = c.builder,
                              bp = c.bp, eco = c.eco, mobile = c.mobile, defID = rec.defID }
        end
    end
    return out
end

-- Value-weighted centre of the enemy army seen within maxAge frames: x, z, value.
function M.ArmyCentroid(frame, maxAge)
    maxAge = maxAge or 1800
    local sx, sz, v = 0, 0, 0
    for _, rec in pairs(seen) do
        local c = rec.c
        if c.mobile and c.armed and not c.scout and frame - rec.frame <= maxAge then
            sx, sz, v = sx + rec.x * c.value, sz + rec.z * c.value, v + c.value
        end
    end
    if v <= 0 then return nil end
    return sx / v, sz / v, v
end

local countV, countN = -1, 0
function M.Count()                                     -- (cached per version: speed refactor 2026-11-25)
    if countV == version then return countN end
    local n = 0
    for _ in pairs(seen) do n = n + 1 end
    countV, countN = version, n
    return n
end

-- ── Facts for strategy hooks (game_state.lua) ────────────────────────────────

-- Does an enemy radar we know of (a structure; mobile radars move) see this spot?
function M.RadarCovers(x, z)
    for _, rec in pairs(seen) do
        local r = rec.c.radarR
        if r and r > 0 and not rec.c.mobile then
            local dx, dz = rec.x - x, rec.z - z
            if dx * dx + dz * dz <= r * r then return true end
        end
    end
    return false
end

-- The most valuable enemy economy structures seen (mex, generators, factories-excluded): { {uid,x,z,value}, ... } best first.
function M.EcoTargets(n)
    local out = {}
    for uid, rec in pairs(seen) do
        local c = rec.c
        if c.eco and not c.mobile and not c.armed then
            out[#out + 1] = { uid = uid, x = rec.x, z = rec.z, value = c.value }
        end
    end
    table.sort(out, function(a, b) if a.value ~= b.value then return a.value > b.value end return a.uid < b.uid end)
    while n and #out > n do table.remove(out) end
    return out
end

-- Clusters of the enemy's armed mobile ground units seen within maxAge: { {x, z, value, n, density}, ... } densest first.
-- density = value per 100x100 elmos of the cluster's radius, a rough "worth one big area weapon" number.
function M.Blobs(frame, radius, maxAge)
    radius, maxAge = radius or 300, maxAge or 900
    local pts = {}
    for _, rec in pairs(seen) do
        local c = rec.c
        if c.mobile and c.armed and not c.scout and not c.commander and not c.air and frame - rec.frame <= maxAge then
            pts[#pts + 1] = { x = rec.x, z = rec.z, v = c.value, uid = rec.uid }
        end
    end
    table.sort(pts, function(a, b) return a.uid < b.uid end)
    local out, used = {}, {}
    for i, p in ipairs(pts) do
        if not used[i] then
            local sx, sz, sv, n = 0, 0, 0, 0
            for j, q in ipairs(pts) do
                if not used[j] and (p.x - q.x) ^ 2 + (p.z - q.z) ^ 2 <= radius * radius then
                    used[j] = true
                    sx, sz, sv, n = sx + q.x * q.v, sz + q.z * q.v, sv + q.v, n + 1
                end
            end
            if sv > 0 then out[#out + 1] = { x = sx / sv, z = sz / sv, value = sv, n = n, density = sv / (radius * radius / 10000) } end
        end
    end
    table.sort(out, function(a, b) return a.value > b.value end)
    return out
end

-- Groups of the enemy's mobile units (air included; scouts and the commander left out) seen within maxAge:
-- { {x, z, value, armedValue, n, air, range, hitsAir, tech, lastSeen, uids}, ... } most valuable first.
-- Seeds are the most valuable units not already inside a seed's radius; every unit joins the nearest seed
-- in reach and each centre is then the value-weighted mean of its members, so the result does not depend on
-- unit-id order the way Blobs does.  air = most of the group's value flies.  range = longest weapon in it.
function M.Groups(frame, radius, maxAge)
    radius, maxAge = radius or 450, maxAge or 1800
    local pts = {}
    for _, rec in pairs(seen) do
        local c = rec.c
        if c.mobile and not c.scout and not c.commander and (c.armed or c.builder)
           and frame - rec.frame <= maxAge then
            pts[#pts + 1] = { x = rec.x, z = rec.z, v = c.value, c = c, uid = rec.uid, f = rec.frame }
        end
    end
    table.sort(pts, function(a, b) if a.v ~= b.v then return a.v > b.v end return a.uid < b.uid end)
    local seeds = {}
    for _, p in ipairs(pts) do
        local near = false
        for _, s in ipairs(seeds) do
            if (p.x - s.x) ^ 2 + (p.z - s.z) ^ 2 <= radius * radius then near = true; break end
        end
        if not near then seeds[#seeds + 1] = { x = p.x, z = p.z } end
    end
    local out = {}
    for i, s in ipairs(seeds) do
        out[i] = { sx = 0, sz = 0, value = 0, armedValue = 0, n = 0, airValue = 0, range = 0, hitsAir = false,
                   tech = 1, lastSeen = -1e9, uids = {} }
    end
    for _, p in ipairs(pts) do
        local best, bestD = nil, radius * radius
        for i, s in ipairs(seeds) do
            local d = (p.x - s.x) ^ 2 + (p.z - s.z) ^ 2
            if d <= bestD then best, bestD = i, d end
        end
        local g = best and out[best]
        if g then
            local c = p.c
            g.sx, g.sz, g.value, g.n = g.sx + p.x * p.v, g.sz + p.z * p.v, g.value + p.v, g.n + 1
            if c.armed then g.armedValue = g.armedValue + p.v end
            if c.air then g.airValue = g.airValue + p.v end
            g.range = math.max(g.range, c.range or 0)
            g.hitsAir = g.hitsAir or (c.armed and c.hitsAir) or false
            g.tech = math.max(g.tech, c.tech or 1)
            g.lastSeen = math.max(g.lastSeen, p.f)
            g.uids[#g.uids + 1] = p.uid
        end
    end
    local res = {}
    for _, g in ipairs(out) do
        if g.value > 0 then
            res[#res + 1] = { x = g.sx / g.value, z = g.sz / g.value, value = g.value, armedValue = g.armedValue,
                              n = g.n, air = g.airValue * 2 > g.value, range = g.range, hitsAir = g.hitsAir,
                              tech = g.tech, lastSeen = g.lastSeen, uids = g.uids }
        end
    end
    table.sort(res, function(a, b) if a.value ~= b.value then return a.value > b.value end return a.x < b.x end)
    return res
end

-- Plain numbers for hooks: what the enemy has that we have to plan around.
function M.Facts(frame)
    local f = { antiNuke = 0, aaStatic = 0, aaMobile = 0, aaDedicated = 0, radars = 0, jammers = 0,
                ecoValue = 0, ecoStructs = 0, staticDef = 0, t2Units = 0, airFactories = 0, mexes = 0, mexesT2 = 0 }
    for _, rec in pairs(seen) do
        local c = rec.c
        if c.interceptor and c.interceptor > 0 then f.antiNuke = f.antiNuke + 1 end
        if c.armed and c.hitsAir and not c.scout then
            local w = c.aaOnly and 1 or M.NONSPECIALIST_AA
            if c.mobile then
                if frame - rec.frame <= M.MOBILE_MEMORY then f.aaMobile = f.aaMobile + c.value * w end
            else
                f.aaStatic = f.aaStatic + c.value * w
            end
            if c.aaOnly then f.aaDedicated = f.aaDedicated + c.value end
        end
        if c.radarR > 0 and not c.mobile then f.radars = f.radars + 1 end
        if c.jamR > 0 then f.jammers = f.jammers + 1 end
        if c.eco and not c.mobile and not c.armed then f.ecoValue, f.ecoStructs = f.ecoValue + c.value, f.ecoStructs + 1 end
        if c.armed and not c.mobile then f.staticDef = f.staticDef + c.value end
        if c.mex then if c.tech >= 2 then f.mexesT2 = f.mexesT2 + 1 else f.mexes = f.mexes + 1 end end
        if c.mobile and c.tech >= 2 and c.armed then f.t2Units = f.t2Units + 1 end
        if c.airFactory then f.airFactories = f.airFactories + 1 end
    end
    f.aaValue = f.aaStatic + f.aaMobile
    return f
end

-- Has the enemy been located yet?  Latches true the first time any enemy unit, lab or the commander is seen (`known` can fall back to 0
-- after the 5-minute memory runs out).  Strategy hooks use it: spend a fixed share until the enemy is known (user 2026-10-26).
local located = false
function M.Located()
    if located then return true end
    if next(seen) ~= nil then located = true end
    return located
end

-- Plain numbers for other widgets (WG.MetalBot.intel); tables of unit records stay here.
function M.Summary(frame)
    local labs = M.Labs()
    local cx, cz, cf = M.Commander()
    local silos = 0
    for _, rec in pairs(seen) do if rec.c.silo then silos = silos + 1 end end
    return {
        silos        = silos,
        airValue     = M.AirValue(frame),
        groundValue  = M.GroundValue(frame),
        labs         = labs.total,
        airLabs      = labs.air,
        t2Labs       = labs.t2,
        t2AirLabs    = labs.t2air,
        firstAir     = firsts.air,
        firstT2      = firsts.t2,
        lastArmed    = lastArmed,
        commanderX   = cx, commanderZ = cz, commanderFrame = cf,
        known        = M.Count(),
        located      = M.Located(),
        frame        = frame,
        facts        = M.Facts(frame),
    }
end

return M
