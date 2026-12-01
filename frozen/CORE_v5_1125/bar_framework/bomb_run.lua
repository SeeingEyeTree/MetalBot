-- bar_framework/bomb_run.lua  (LINE_BOMB)
-- Flies the T1 bombing run from stances/T1_bombing_run.lua:
--   "The fighters should fight ahead of the bombers to clear out any enemy fighters and scout for targets.  The bombers
--    should spread their bombs on mexes and wind, about 4 per target area, so if 2 of them die the target still dies.
--    Hit as much of the eco as possible while making sure it dies when hit."
--
-- RALLY   bombers and fighters wait at home (no orders: they idle on the pads / over the labs).  Launch when LAUNCH_MIN
--         bombers are up, or LAUNCH_FLOOR of them once the raid has waited LAUNCH_WAIT frames, AND a target exists.
-- STRIKE  every tick: enemy economy (mex, wind, nanos, labs...) is grouped into bombing points (CLUSTER_R); the top
--         K = bombers / PER_TARGET points get PER_TARGET bombers each (an ATTACK on the point; the broker re-states it
--         every heartbeat, which sends the next pass).  Points that are flattened drop out and their bombers move to the
--         next best.  Fighters FIGHT at the best point (they arrive first: they are faster).
--         A point is only chosen where the enemy AA (enemy_intel ThreatAt "air") is under AA_MAX x the wave's value.
-- RETURN  the wave ends when it is spent (SPENT_FRAC of its value left), timed out, or out of targets; survivors go home and
--         rally for the next wave (RELAUNCH_MIN).
--
-- Orders go through army_broker (role "BOMBRUN" at RAID priority).  Log rows are "[BR]".  Nothing here builds anything.

local M = {}
local BC = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/bot_config.lua")   -- Apply(): merge overrides + one [CFG] log row

M.CFG = {
    EVERY         = 30,
    -- POINTS_EVERY (2026-11-25, user's game replayed: bomb_run 43 s over 19 min, worst call 194 ms -- the bombing points compare every known
    -- enemy building with every other and check the AA at each): the points are re-planned at most this often (frames)
    POINTS_EVERY  = 150,
    LAUNCH_MIN    = 20,       -- bombers up before the first wave goes
    LAUNCH_FLOOR  = 12,       -- ...or this many once the raid has waited LAUNCH_WAIT
    LAUNCH_WAIT   = 2700,     -- frames (90 s) after the plan says BOMB
    RELAUNCH_MIN  = 10,
    COOLDOWN      = 450,
    FIGHTER_MIN   = 3,        -- fighters that fly with the wave (fewer stay home)
    PER_TARGET    = 4,        -- bombers on each bombing point
    MAX_POINTS    = 8,
    CLUSTER_R     = 200,      -- eco this close together is one bombing point (bomb AOE is 168)
    POINT_SEP     = 320,      -- two chosen points are at least this far apart
    AA_MAX        = 0.60,     -- AA value allowed at a point, x the wave's value
    SPENT_FRAC    = 0.35,
    RUN_FRAMES    = 4500,
    RETURN_FRAMES = 450,
    DIST_SCALE    = 6000,
    BP_WEIGHT     = 4, ECO_BONUS = 150, VALUE_WEIGHT = 0.15,
    MIN_POINT     = 60,       -- a point worth less than this is not worth a pass
    SCOUT_FIGHTERS = 2,       -- fighters sent over the enemy economy before launch, to give the bombers eyes
    MARGIN        = 300,
    MIN_LAUNCH_DAMAGE = 700,  -- known damage value over all bombing points before a wave leaves
    LAUNCH_BLIND  = 1800,
    COMMIT_AA     = 1.6,      -- a wave in flight tolerates this x AA_MAX (it is committed)
    NO_TARGET_GRACE = 900,    -- frames a wave keeps its last points when the intel finds none
    -- Grouping (AIR_TIMING, user 2026-10-25: "bombers should never attack in a stream ... always group up and get a large number"):
    LAUNCH_NOW_MIN = 1,       -- "launch now" (plan.launch) still needs this many bombers (AIR_TIMING 20)
    GATHER_R      = nil,      -- only bombers within this of the station count toward a launch and go in the wave (nil = all)
    FIXED_WAVE    = false,    -- a wave is the bombers it launched with; bombers built during it rally at the station for the next one
    AA_PENALTY    = 1,        -- weight of a point's AA in its score (score / (1 + AA_PENALTY x aa / cap)); higher = undefended eco first
    ALL_FIGHTERS  = false,    -- (AIR_TIMING) a launch and a wave out take EVERY fighter as the escort -- home guards and air-raid
                              -- responders too (user 2026-10-25: "when a bombing run goes out all of the fighters should go with it");
                              -- they are released when the wave ends
    -- Eyes for the bombers (AIR_TIMING, user 2026-10-26: "add a few air scouts into the bombing run and have a few fighters look for
    -- targets if there are not many enemy fighters ... the scouts and fighters can find the best target for the bombers"):
    WAVE_SCOUTS_MIN = 0,      -- a launch takes WAVE_SCOUTS_MIN..MAX air scouts (from the scout pool); they fly ahead, one over each of
    WAVE_SCOUTS_MAX = 0,      -- the top bombing points, so the points are re-picked on fresh intel.  0 = no wave scouts.
    SCOUT_LEAD      = 600,    -- ...this far past their point, on the far side from home
    PRE_SCOUTS      = 0,      -- before a launch, this many of those scouts look over the enemy economy when the picture is thin
    SPOT_FIGHTERS   = 0,      -- before a launch, this many fighters fly over the enemy economy to find targets ...
    SPOT_AIR_MAX    = 600,    -- ...only while the enemy air we know of is worth less than this (not many enemy fighters)
    RALLY_FIGHTERS = true,    -- false (unit_runtime / AIR_TIMING): between waves the fighters are left to the air wing (hunts, cover);
                              -- a launch still takes every free fighter as the escort
    -- OPPORTUNE (2026-11-24, user: "have the bombers be opportunistic.  They can drop bombs on the way to their main target.  You know what the
    -- reload time is and the distance to the main target so you can attack command shift move attach the main"): a striking bomber whose bomb
    -- is loaded and that is still far from its point first ATTACKs the best enemy eco building inside CORRIDOR of its straight line there, no
    -- nearer the point than its reload x speed x SAFETY (it has reloaded when it gets there) and under the wave's AA cap, with the point queued
    -- behind it (shift).  While it reloads it flies straight at the point.  nil = off.  { CORRIDOR = 400, SAFETY = 1.2, AHEAD_MIN = 300, MIN_VALUE = 40 }
    -- GROUND (2026-11-26): armed enemy ground units seen just now count as candidates at GROUND x their value (eco ranks above them)
    OPPORTUNE     = nil,
    -- BANK_MAX_S (2026-11-26, CORE_T1G_AIR, user: "only bank the t2 air for max 75 seconds ... they need to get value"): a rallying wave launches
    -- once its oldest bomber has waited this long at the station, with whatever stands -- past LAUNCH_MIN / RELAUNCH_MIN, the goal's hold and
    -- the blind check -- as long as a bombing point (or the goal's target) is known.  nil = off.
    BANK_MAX_S    = nil,
    -- WAVE_SCOUT_NAMES (2026-11-26, CORE_T1G_AIR: "you will want t2 scouts with the bombing run"): wave scouts are only these types
    -- ({ corawac = true }), taken from any job but a retreat.  nil = any air scout in the scout pool (as before).
    WAVE_SCOUT_NAMES = nil,
    -- BANK_STANCE_FLAG (2026-11-26, CORE_T1G_AIR game 1: bombers from the prep stance's small share went out 6-9 at a time on the 75 s rule, every
    -- fighter with them, ~200 fighters lost before the all-in): BANK_MAX_S applies only while the current stance's plan has this flag
    -- ("air_allin"); before that the waves wait as usual (the goal's hold).  nil = always.
    BANK_STANCE_FLAG = nil,
    STATION_BACK  = nil,      -- (2026-11-26) the bank this far behind the eco footprint, away from the enemy (nil = 10% of the way toward the enemy)
    LAND          = false,    -- (2026-11-26) banked bombers land at their own spot round the station and are not re-ordered until the wave
    LAND_SPACING  = 90,
    SCOUTED_R     = nil,      -- (2026-11-26) an enemy unit this close to the bank launches the wave at once with what stands (nil = off)
    -- NO_RETURN (2026-11-26, user: "Bombers can't run away they just have to try and get as much damage done as they can"): a wave in flight never
    -- turns home because it lost value (SPENT_FRAC) or took long (RUN_FRAMES) -- it ends only with no bombers or no targets left -- and its
    -- bombers are never pulled out to heal (unit_runtime's hurt-unit RETREAT skips M.InWave units).  false = as before.
    NO_RETURN     = false,
    ENERGY_BIAS   = nil,      -- (2026-11-26) x on the damage value of enemy energy producers (see DamageValue)
    KILL_FRAME_MAX = 25,      -- (2026-11-26) deaths credited to a wave in one frame at most (a mass self-destruct is not bombing)
    KILL_R        = 450,      -- (2026-11-26) a death this close to a bomber of the wave in flight is credited to the wave
    BIG_WAVE      = 20,       -- (2026-11-26) a wave of at least this many bombers counts as a big wave (Summary.bigWaves: the timing attack has gone)
    BANK_MIN      = nil,      -- (game 2: a 75 s bank launched 1 bomber with every fighter) the bank rule needs at least this many bombers (nil = 1)
}
local CFG = M.CFG

local CMD_MOVE, CMD_FIGHT, CMD_ATTACK = 10, 16, 20

local MM, UQ, EI, ARMY
local bombersSet, combat, guards
local scoutsSet = {}          -- the unit controller's scout pool (air scouts go with the waves)
local S = nil

local function Alive(uid) return Spring.GetUnitDefID(uid) ~= nil end
local function Dist(ax, az, bx, bz) local dx, dz = ax - bx, az - bz; return math.sqrt(dx * dx + dz * dz) end
local function Value(defID)
    local d = defID and UnitDefs[defID]
    return d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
end
local function Log(frame, fmtStr, ...)
    local sec = math.floor(frame / 30)
    Spring.Echo(string.format("[BR] %d:%02d " .. fmtStr, math.floor(sec / 60), sec % 60, ...))
end

local function Fresh()
    return { mode = "rally", t0 = 0, lastEnd = -1e9, waves = 0, wave = nil, bombStart = nil,
             lostBombers = 0, lostFighters = 0, kills = 0, killValue = 0, killEnergy = 0, bigWaves = 0, points = {}, assign = {}, scouts = {} }
end

M.NIL_OPTIONS = { "ECO_BONUS", "VALUE_WEIGHT", "OPPORTUNE", "BANK_MAX_S", "WAVE_SCOUT_NAMES", "BANK_STANCE_FLAG", "BANK_MIN", "STATION_BACK", "SCOUTED_R", "ENERGY_BIAS" }   -- options whose default is nil on purpose (bot_config.lua does not warn about them)
function M.Init(o)
    MM, UQ, EI, ARMY = o.MM, o.UQ, o.EI, o.ARMY
    bombersSet, combat, guards = o.bombers, o.combat, o.guards or {}
    scoutsSet = o.scouts or {}
    BC.Apply("bomb_run", CFG, o.cfg, o.label, M.NIL_OPTIONS)
    S = Fresh()
end

function M.Mode() return S and S.mode or "rally" end
-- a bomber (or escort) of the wave in flight
function M.InWave(uid) return S ~= nil and S.mode == "strike" and S.wave ~= nil and S.wave.members ~= nil and S.wave.members[uid] == true end
function M.Waves() return S and S.waves or 0 end
function M.Status() return S end
-- a plain summary for WG.MetalBot.bomb (the bomb_* signals): waves flown, big waves (>= BIG_WAVE bombers), the mode, the last wave's result
function M.Summary(frame)
    if not S then return nil end
    local lw = S.lastWave
    return { frame = frame, waves = S.waves, bigWaves = S.bigWaves or 0, mode = S.mode,
             lastRatio = lw and lw.ratio or nil, lastKill = lw and lw.kill or nil, lastBombers = lw and lw.bombers or nil, lastEnd = lw and lw.endF or nil }
end

-- Units ------------------------------------------------------------------------------------------------------
local function Free(uid)
    local role = ARMY.RoleOf(uid)
    -- BOMBER_WAIT: endgame.Strike parks every bomber behind the base (HOME_GUARD priority) until a commander is seen; a run
    -- (RAID priority) takes them from there.  Without it no bomber was ever free in a CORE game (2026-10-25).
    return role == nil or role == "BOMBRUN" or role == "AIRWING" or role == "LINE" or role == "MUSTER" or role == "HOME_GUARD" or role == "BLOB"
        or role == "BOMBER_WAIT" or role == "BOMBRUN_EYES"
end

-- fighters, bombers: arrays of {uid, x, z, hp, v}
-- Roles an ALL_FIGHTERS escort takes a fighter from (RAID priority beats them); a retreating fighter is left alone.
local ESCORT_FROM = { HOME_GUARD = true, AIR_DEF = true, RESPOND = true, AA_SCREEN = true, AA_ESCORT = true, AIR_SCREEN = true }   -- (AIR_SCREEN: fighter_screen.lua)
local function Gather(allFighters)
    local fighters, bombers = {}, {}
    local function add(list, uid, defID)
        local x, _, z = Spring.GetUnitPosition(uid)
        if not x then return end
        local hp, mhp = Spring.GetUnitHealth(uid)
        list[#list + 1] = { uid = uid, x = x, z = z, hp = (hp and mhp and mhp > 0) and hp / mhp or 1, v = Value(defID) }
    end
    for uid, defID in pairs(combat) do
        if UQ.is_air(defID) and UQ.is_dedicated_aa(defID) and Alive(uid) then
            if allFighters then
                if Free(uid) or ESCORT_FROM[ARMY.RoleOf(uid) or ""] then add(fighters, uid, defID) end
            elseif not guards[uid] and Free(uid) then
                add(fighters, uid, defID)
            end
        end
    end
    for uid in pairs(bombersSet) do
        local defID = Spring.GetUnitDefID(uid)
        if defID and Free(uid) then add(bombers, uid, defID) end
    end
    return fighters, bombers
end

local function SumV(list) local v = 0; for _, u in ipairs(list) do v = v + u.v end; return v end

local function Claim(frame, uid, cmd, x, z, targetID)
    ARMY.Claim(ARMY.PRIO.RAID, uid, { role = "BOMBRUN", cmd = cmd, x = x, z = z, targetID = targetID, opts = {} }, frame)
end

-- OPPORTUNE: reload (s) and speed (elmo/s) of a bomber type
local bomberMemo = {}
local function BomberStats(defID)
    local m = bomberMemo[defID]
    if m == nil then
        local d = UnitDefs[defID]
        local reload = 0
        for _, w in ipairs((d and d.weapons) or {}) do
            local wd = WeaponDefs and WeaponDefs[w.weaponDef]
            if wd and (wd.reload or 0) > reload then reload = wd.reload end
        end
        m = { reload = reload, speed = (d and d.speed) or 0 }
        bomberMemo[defID] = m
    end
    return m
end
local function BombReady(uid, frame)
    if not Spring.GetUnitWeaponState then return true end
    local r = Spring.GetUnitWeaponState(uid, 1, "reloadState")
    return not r or r <= frame
end
-- the best eco building on the way from (bx, bz) to the point p (nil when none fits)
local function EnRoute(frame, b, p, aaCap, cands)
    local O = CFG.OPPORTUNE
    local defID = Spring.GetUnitDefID(b.uid)
    if not defID then return nil end
    local st = BomberStats(defID)
    local dx, dz = p.x - b.x, p.z - b.z
    local D = math.sqrt(dx * dx + dz * dz)
    local keep = st.reload * st.speed * (O.SAFETY or 1.2)
    if D <= keep + (O.AHEAD_MIN or 300) or D < 1 then return nil end
    local ux, uz = dx / D, dz / D
    local best, bv
    for _, t in ipairs(cands) do
        local tx, tz = t.x - b.x, t.z - b.z
        local along = tx * ux + tz * uz
        if along >= (O.AHEAD_MIN or 300) and along <= D - keep then
            local lat = math.abs(tx * -uz + tz * ux)
            if lat <= (O.CORRIDOR or 400) and t.dv >= (O.MIN_VALUE or 40) and (not bv or t.dv > bv) and EI.ThreatAt(frame, t.x, t.z, "air") <= aaCap then
                best, bv = t, t.dv
            end
        end
    end
    return best
end

-- GOAL TARGET (2026-11-23, goal_system ACT / CORE_T1G): plan.target = { kind = "commander", x, z, uid } replaces the eco points with ONE point on
-- that unit (every bomber ATTACKs it, on the unit itself while it is in view, else its last position), under the same AA cap.  Returns a
-- points list like M.Points, or nil when there is no such target.
local function TargetPoints(frame, plan, aaCap)
    local t = plan and plan.target
    if not t or not t.x then return nil end
    local x, z, uid = t.x, t.z, t.uid
    if uid then
        local ux, _, uz = Spring.GetUnitPosition(uid)
        if ux then x, z = ux, uz else uid = nil end
    end
    local aa = EI.ThreatAt(frame, x, z, "air")
    if aa > aaCap then return {} end
    return { { x = x, z = z, damage = t.value or 1000, aa = aa, score = 1, uid = uid, goal = t.kind or "target" } }
end

-- Targets ----------------------------------------------------------------------------------------------------
-- ENERGY_BIAS (2026-11-26, CORE_T1G_AIR, user: "Eco is made up of m, e, bp ... you only need to cripple one to slow everything down. e and bp are the
-- most concentrated so easiest to bomb.  Try targeting buildings that produce energy as highest bias"): an energy producer's damage value
-- (winds, solars, fusions, AFUS, tidals) is multiplied by ENERGY_BIAS, so the waves concentrate on one facet of the enemy eco.  nil = off.
local energyDef = {}
local function MakesEnergy(defID)
    local v = energyDef[defID]
    if v == nil then
        local d = defID and UnitDefs[defID]
        v = d ~= nil and ((d.energyMake or 0) > 0 or (d.windGenerator or 0) > 0 or (d.tidalGenerator or 0) > 0) and not d.canMove and true or false
        energyDef[defID] = v
    end
    return v
end
local function DamageValue(t)
    local v = (t.bp or 0) * CFG.BP_WEIGHT + (t.eco and CFG.ECO_BONUS or 0) + (t.value or 0) * CFG.VALUE_WEIGHT
    if CFG.ENERGY_BIAS and t.defID and MakesEnergy(t.defID) then v = v * CFG.ENERGY_BIAS end
    return v
end

-- Bombing points: value-weighted cluster centres of STATIC enemy economy, best first, at least POINT_SEP apart, each
-- under the AA cap.  Returns { {x, z, damage, aa, score}, ... } (at most `want`).
function M.Points(frame, want, aaCap)
    local pc = S and S.ptsCache
    if pc and frame - pc.f < (CFG.POINTS_EVERY or 0) and pc.want == want and math.abs(pc.cap - aaCap) <= 0.25 * math.max(pc.cap, 1) then return pc.out end
    local out = M.PointsNow(frame, want, aaCap)
    if S then S.ptsCache = { f = frame, want = want, cap = aaCap, out = out } end
    return out
end
function M.PointsNow(frame, want, aaCap)
    local hx, hz = MM.Home()
    local pts = {}
    for _, t in ipairs(EI.RaidTargets(frame)) do
        if not t.mobile then pts[#pts + 1] = t end
    end
    -- (speed refactor 2026-11-25) neighbours from a CLUSTER_R bucket grid, not every pair (O(P^2) over enemy eco: hundreds of winds).  The
    -- neighbour indices are sorted, so each sum adds the same values in the same order as the old full loop (bit-identical points).
    local R = CFG.CLUSTER_R
    local cell, dvOf = {}, {}
    for i, t in ipairs(pts) do
        local k = math.floor(t.x / R) * 65536 + math.floor(t.z / R)
        local l = cell[k]
        if not l then l = {}; cell[k] = l end
        l[#l + 1] = i
        dvOf[i] = DamageValue(t)
    end
    local near = {}
    local cands = {}
    for _, c in ipairs(pts) do
        local sum, sx, sz = 0, 0, 0
        local n = 0
        local gx, gz = math.floor(c.x / R), math.floor(c.z / R)
        for ix = gx - 1, gx + 1 do
            for iz = gz - 1, gz + 1 do
                local l = cell[ix * 65536 + iz]
                if l then
                    for q = 1, #l do
                        local j = l[q]
                        local t = pts[j]
                        if Dist(c.x, c.z, t.x, t.z) <= R then n = n + 1; near[n] = j end
                    end
                end
            end
        end
        for q = #near, n + 1, -1 do near[q] = nil end
        table.sort(near)
        for q = 1, n do
            local j = near[q]
            local t, dv = pts[j], dvOf[j]
            sum, sx, sz = sum + dv, sx + t.x * dv, sz + t.z * dv
        end
        if sum >= CFG.MIN_POINT then
            local x, z = sx / sum, sz / sum
            local aa = EI.ThreatAt(frame, x, z, "air")
            if aa <= aaCap then
                cands[#cands + 1] = { x = x, z = z, damage = sum, aa = aa,
                                      score = sum / (1 + Dist(hx, hz, x, z) / CFG.DIST_SCALE) / (1 + CFG.AA_PENALTY * aa / math.max(aaCap, 1)) }
            end
        end
    end
    table.sort(cands, function(a, b) return a.score > b.score end)
    local out = {}
    for _, c in ipairs(cands) do
        local ok = true
        for _, o in ipairs(out) do
            if Dist(o.x, o.z, c.x, c.z) < CFG.POINT_SEP then ok = false; break end
        end
        if ok then out[#out + 1] = c end
        if #out >= want then break end
    end
    return out
end

-- Spread n bombers over the points, PER_TARGET each, the rest on the best points.  Sticky: a bomber keeps the point it
-- had when one is still in the list within CLUSTER_R.  Returns uid -> point index.
local function Assign(bombers, points)
    local counts, out = {}, {}
    for i = 1, #points do counts[i] = 0 end
    local pending = {}
    for _, b in ipairs(bombers) do
        local old = S.assign[b.uid]
        local keep
        if old then
            for i, p in ipairs(points) do
                if Dist(old.x, old.z, p.x, p.z) <= CFG.CLUSTER_R and counts[i] < CFG.PER_TARGET * 1.5 then keep = i; break end
            end
        end
        if keep then out[b.uid] = keep; counts[keep] = counts[keep] + 1 else pending[#pending + 1] = b end
    end
    for _, b in ipairs(pending) do
        local best, bestC
        for i = 1, #points do
            local c = counts[i]
            -- fill each point to PER_TARGET (best first) before stacking more on the best ones
            local key = (c < CFG.PER_TARGET) and (c * 100 + i) or (1e6 + c * 100 + i)
            if not bestC or key < bestC then best, bestC = i, key end
        end
        if best then out[b.uid] = best; counts[best] = counts[best] + 1 end
    end
    return out
end

local function Station()
    -- STATION_BACK (2026-11-26, CORE_T1G_AIR): the bank sits this far BEHIND the eco footprint (away from the enemy), not 10% toward it
    if CFG.STATION_BACK and MM.Base then
        local bx, bz = MM.Base()
        local hx, hz = MM.Home()
        local fx, fz = MM.Foe()
        if bx and fx then
            local dx, dz = fx - hx, fz - hz
            local l = math.max(1, math.sqrt(dx * dx + dz * dz))
            local r = (MM.BaseRadius() or 0) * 0.5 + CFG.STATION_BACK
            return MM.Clamp(bx - dx / l * r, bz - dz / l * r, CFG.MARGIN)
        end
    end
    local x, z = MM.PointAt(0.10 * MM.Dist(), 0)
    return MM.Clamp(x, z, CFG.MARGIN)
end

-- LAND (2026-11-26, CORE_T1G_AIR, user: "keep the bombers further back and have them land ... if the unit is on the ground it is harder to
-- spot"): a banked bomber is set to land when idle (once) and gets one MOVE to its own spot on a grid round the station, never re-stated
-- (army_broker spec.noHeartbeat), so it lands there and stays down until the wave's ATTACK lifts it.
local landSet = {}
local function Park(frame, b, stx, stz, k)
    if not landSet[b.uid] and CMD.IDLEMODE then
        Spring.GiveOrderToUnit(b.uid, CMD.IDLEMODE, { 1 }, {})
        landSet[b.uid] = true
    end
    local cols, sp = 8, CFG.LAND_SPACING or 90
    local i = (k - 1) % cols - (cols - 1) / 2
    local j = math.floor((k - 1) / cols)
    local x, z = MM.Clamp(stx + i * sp, stz + j * sp, CFG.MARGIN)
    ARMY.Claim(ARMY.PRIO.RAID, b.uid, { role = "BOMBRUN", cmd = CMD_MOVE, x = x, z = z, opts = {}, noHeartbeat = true }, frame)
end
local function ParkAll(frame, bombers, stx, stz)
    table.sort(bombers, function(a, b) return a.uid < b.uid end)
    for k, b in ipairs(bombers) do Park(frame, b, stx, stz, k) end
end

local function GoHome(frame, list)
    local hx, hz = MM.Home()
    for _, u in ipairs(list) do Claim(frame, u.uid, CMD_MOVE, hx, hz) end
end

local function Release(list)
    for _, u in ipairs(list) do
        local r = ARMY.RoleOf(u.uid)
        if r == "BOMBRUN" or r == "BOMBRUN_EYES" then ARMY.Release(u.uid) end
    end
end

-- Air scouts free for the wave (the scout pool: unarmed scouting aircraft; scout_net / the scout planner give them up to RAID priority).
local SCOUT_FROM = { SCOUT = true, SCOUT_CALL = true, BOMBRUN_EYES = true }
local function AirScouts()
    local out = {}
    for uid, defID in pairs(scoutsSet or {}) do
        local named = CFG.WAVE_SCOUT_NAMES and UnitDefs[defID] and CFG.WAVE_SCOUT_NAMES[UnitDefs[defID].name]
        if Alive(uid) and UQ.is_air(defID) and (not CFG.WAVE_SCOUT_NAMES or named) then
            local r = ARMY.RoleOf(uid)
            -- (WAVE_SCOUT_NAMES: a named type is taken from any job but a retreat -- the scout net's creep / watch posts too)
            if r == nil or SCOUT_FROM[r] or (named and r ~= "RETREAT") then
                local x, _, z = Spring.GetUnitPosition(uid)
                if x then out[#out + 1] = { uid = uid, x = x, z = z } end
            end
        end
    end
    table.sort(out, function(a, b) return a.uid < b.uid end)
    return out
end

-- Send a list of eyes (scouts / spotting fighters) over the points, one per point, SCOUT_LEAD past it (away from home).
local function SendEyes(frame, list, pts)
    if #list == 0 then return end
    local hx, hz = MM.Home()
    for i, u in ipairs(list) do
        local p = pts and pts[(i - 1) % math.max(#pts, 1) + 1]
        local x, z
        if p then
            local dx, dz = p.x - hx, p.z - hz
            local d = math.max(1, math.sqrt(dx * dx + dz * dz))
            x, z = p.x + dx / d * CFG.SCOUT_LEAD, p.z + dz / d * CFG.SCOUT_LEAD
        else
            x, z = MM.Foe()
        end
        x, z = MM.Clamp(x, z, CFG.MARGIN)
        ARMY.Claim(ARMY.PRIO.RAID, u.uid, { role = "BOMBRUN_EYES", cmd = CMD_MOVE, x = x, z = z, opts = {} }, frame)
    end
end
function M.ScoutRoom() return S and S.scoutRoom or 0 end

local function ReleaseScouts()
    if not (S and S.wave and S.wave.scouts) then return end
    for uid in pairs(S.wave.scouts) do
        if ARMY.RoleOf(uid) == "BOMBRUN_EYES" then ARMY.Release(uid) end
    end
end

local function EndWave(frame, why, fighters, bombers)
    ReleaseScouts()
    -- wave feedback (2026-11-26, user: "there needs to be some kind of feedback for how much damage the bombing run got"): what this wave killed
    -- near its points (eco / build power / labs / cons), against what it launched with; M.Summary / WG.MetalBot.bomb / the bomb_* signals
    local w = S.wave
    if w then
        local kill = S.killValue - (w.kill0 or 0)
        local armyKill = (S.killArmy or 0) - (w.killA0 or 0)
        S.lastWave = { id = S.waves, bombers = w.bombers or 0, value = w.startValue or 0, kill = kill, energyKill = S.killEnergy - (w.killE0 or 0), armyKill = armyKill,
                       ratio = kill / math.max(1, w.startValue or 1), endF = frame, secs = math.floor((frame - S.t0) / 30), why = why }
        if (w.bombers or 0) >= (CFG.BIG_WAVE or 20) then S.bigWaves = (S.bigWaves or 0) + 1 end
        Log(frame, "wave %d result: %d bombers (%d value) killed %d eco value (%d of it energy) + %d army = %.2fx its value (eco only)", S.waves, w.bombers or 0,
            w.startValue or 0, kill, S.lastWave.energyKill, armyKill, S.lastWave.ratio)
    end
    Log(frame, "wave %d ends after %ds (%s): %d bombers + %d fighters left", S.waves, math.floor((frame - S.t0) / 30), why,
        #bombers, #fighters)
    S.mode, S.t0, S.lastEnd, S.assign, S.noPts = "return", frame, frame, {}, nil
end

-- Update (every EVERY frames) --------------------------------------------------------------------------------
-- plan = WG.BombPlan (phase_plan.View) or nil.  plan.launch (unit_runtime: the bomber burst is over): launch now with every bomber
-- that stands, without waiting for LAUNCH_MIN or for more intel (any known point will do); once -- later waves wait for RELAUNCH_MIN.
function M.Update(frame, plan)
    if not (S and MM and UQ and EI and ARMY and MM.Ready()) then return end
    if frame % CFG.EVERY ~= 0 then return end
    local fighters, bombers = Gather(CFG.ALL_FIGHTERS)     -- (the rally releases them, the return brings them all home)
    local stx, stz = Station()
    -- FIXED_WAVE: while a wave is out (or coming home) only its own bombers are the wave; the rest keep rallying at the station
    if CFG.FIXED_WAVE and S.mode ~= "rally" and S.wave and S.wave.members then
        local own = {}
        for _, b in ipairs(bombers) do
            if S.wave.members[b.uid] then own[#own + 1] = b elseif not CFG.LAND then Claim(frame, b.uid, CMD_MOVE, stx, stz) end
        end
        if CFG.LAND then
            local rest = {}
            for _, b in ipairs(bombers) do if not S.wave.members[b.uid] then rest[#rest + 1] = b end end
            ParkAll(frame, rest, stx, stz)
        end
        bombers = own
    end
    local fv, bv = SumV(fighters), SumV(bombers)

    if plan and plan.bomb and not S.bombStart then S.bombStart = frame end

    if S.mode == "return" then
        GoHome(frame, fighters); GoHome(frame, bombers)
        if frame - S.t0 > CFG.RETURN_FRAMES then
            Release(fighters); Release(bombers)
            S.mode = "rally"
        end
        return
    end

    if S.mode == "strike" then
        local wave = S.wave
        local age = frame - S.t0
        local now = fv + bv
        local why
        if #bombers == 0 then why = "no bombers"
        elseif not CFG.NO_RETURN and now < CFG.SPENT_FRAC * wave.startValue then why = "spent"
        elseif not CFG.NO_RETURN and age > CFG.RUN_FRAMES then why = "time" end
        local pts
        if not why then
            -- The AA cap is fixed by the wave as launched: a wave that loses its escorts on the way must not decide the
            -- targets became too dangerous and turn back before it has dropped anything (first real run: 6 fighters shot down,
            -- cap fell, "no targets", 14 bombers went home having bombed nothing).
            local aaCap = CFG.AA_MAX * wave.startValue * CFG.COMMIT_AA
            -- (a goal wave follows the goal's fresh target; once the goal drops it -- dead, or another posture -- the eco points)
            pts = (wave.goal and plan and plan.target and TargetPoints(frame, plan, aaCap))
                  or M.Points(frame, math.max(1, math.min(CFG.MAX_POINTS, math.floor(#bombers / CFG.PER_TARGET + 0.5))), aaCap)
            if #pts == 0 and #(S.points or {}) > 0 and (S.noPts or frame) - frame > -CFG.NO_TARGET_GRACE then
                S.noPts = S.noPts or frame
                pts = S.points            -- keep bombing where we were going; the picture may just have flickered
            elseif #pts == 0 then why = "no targets"
            else S.noPts = nil end
        end
        if why then EndWave(frame, why, fighters, bombers); GoHome(frame, fighters); GoHome(frame, bombers); return end
        local who = Assign(bombers, pts)
        S.assign = {}
        local oppCands                         -- (built on first use: only a bomber that is ready to drop needs it)
        local function OppCands()
            if not oppCands then
                oppCands = {}
                local GW = CFG.OPPORTUNE.GROUND      -- (2026-11-26, user: "make sure that opportunistic bombing can target combat ground units ... Eco is
                                                     -- still more important"): armed enemy ground units (fresh sightings) count, at GROUND x their value
                for _, t in ipairs(EI.RaidTargets(frame)) do
                    if not t.mobile then oppCands[#oppCands + 1] = { x = t.x, z = t.z, uid = t.uid, dv = DamageValue(t) } end
                end
                if GW and EI.ArmedRecords then
                    local fresh = math.min(EI.POSITION_FRESH or 300, 300)   -- (10 s: a unit seen longer ago has moved off the line)
                    -- a ground unit is worth the CLUMP under one bomb (every armed ground unit within CLUMP_R, grid-hashed), x GROUND: a lone Brute never
                    -- beat a wind, an army of them on the way does
                    local CR = CFG.OPPORTUNE.CLUMP_R or 160
                    local cells, gl = {}, {}
                    for _, rec in ipairs(EI.ArmedRecords()) do
                        local c = rec.c
                        if c and c.mobile and not c.air and frame - (rec.frame or -1e9) <= fresh then
                            local k = math.floor(rec.x / CR) .. ":" .. math.floor(rec.z / CR)
                            cells[k] = (cells[k] or 0) + (c.value or 0)
                            gl[#gl + 1] = { rec = rec, cx = math.floor(rec.x / CR), cz = math.floor(rec.z / CR) }
                        end
                    end
                    for _, g in ipairs(gl) do
                        local v = 0
                        for dx = -1, 1 do for dz = -1, 1 do v = v + (cells[(g.cx + dx) .. ":" .. (g.cz + dz)] or 0) end end
                        oppCands[#oppCands + 1] = { x = g.rec.x, z = g.rec.z, uid = g.rec.uid, dv = v * GW, mobile = true }
                    end
                end
            end
            return oppCands
        end
        if CFG.OPPORTUNE then S.opp = S.opp or {} end
        local nOpp, nOppG = 0, 0
        for _, b in ipairs(bombers) do
            local i = who[b.uid]
            local p = pts[i]
            if p then
                S.assign[b.uid] = p
                local t
                if CFG.OPPORTUNE and BombReady(b.uid, frame) then
                    local old = S.opp[b.uid]
                    if old and Alive(old.uid or -1) then t = EnRoute(frame, b, p, CFG.AA_MAX * wave.startValue * CFG.COMMIT_AA, { old }) end
                    t = t or EnRoute(frame, b, p, CFG.AA_MAX * wave.startValue * CFG.COMMIT_AA, OppCands())
                end
                if t then
                    S.opp[b.uid] = t
                    nOpp = nOpp + 1
                    if t.mobile then nOppG = (nOppG or 0) + 1; S.oppGround = (S.oppGround or 0) + 1 end
                    local tid = (t.uid and Spring.GetUnitPosition(t.uid)) and t.uid or nil
                    ARMY.Claim(ARMY.PRIO.RAID, b.uid, { role = "BOMBRUN", cmd = CMD_ATTACK, x = t.x, z = t.z, targetID = tid, opts = {},
                        queue = { { cmd = CMD_ATTACK, x = p.x, z = p.z, targetID = p.uid } }, qkey = "opp:" .. tostring(p.uid or (p.x .. ":" .. p.z)) }, frame)
                else
                    if S.opp then S.opp[b.uid] = nil end
                    Claim(frame, b.uid, CMD_ATTACK, p.x, p.z, p.uid)
                end
            end
        end
        if nOpp > 0 and frame >= (S.nextOppLog or 0) then
            S.nextOppLog = frame + 600
            Log(frame, "wave %d: %d bombers drop on the way first (%d of them on ground units; eco / army on their line, reloaded before their point)", S.waves, nOpp, nOppG)
        end
        S.points = pts
        local lead = pts[1]
        for _, f in ipairs(fighters) do Claim(frame, f.uid, CMD_FIGHT, lead.x, lead.z) end
        if wave.scouts then                                   -- the wave's scouts keep the points in sight
            local eyes = {}
            for uid in pairs(wave.scouts) do if Alive(uid) then eyes[#eyes + 1] = { uid = uid } end end
            SendEyes(frame, eyes, pts)
        end
        if frame >= (S.nextLog or 0) then
            S.nextLog = frame + 600
            Log(frame, "wave %d: %d bombers on %d points (best (%d,%d) damage %d aa %d), %d fighters | lost B %d F %d | killed %d (value %d)",
                S.waves, #bombers, #pts, lead.x, lead.z, lead.damage, lead.aa, #fighters, S.lostBombers, S.lostFighters,
                S.kills, S.killValue)
        end
        return
    end

    -- RALLY -----------------------------------------------------------------------------------------------
    local active = plan and (plan.bomb or S.waves > 0)
    if not active then
        -- not our moment (or the raid was dropped): leave the units to everyone else
        Release(fighters); Release(bombers)
        return
    end
    if CFG.LAND then ParkAll(frame, bombers, stx, stz)
    else for _, b in ipairs(bombers) do Claim(frame, b.uid, CMD_MOVE, stx, stz) end end

    -- eyes: a couple of fighters over the enemy economy until the bombers know where to go
    local pts = TargetPoints(frame, plan, CFG.AA_MAX * math.max(bv + fv, 1)) or M.Points(frame, CFG.MAX_POINTS, CFG.AA_MAX * math.max(bv + fv, 1))
    local fx, fz = MM.Foe()
    if CFG.RALLY_FIGHTERS then
        for i, f in ipairs(fighters) do
            if #pts == 0 and i <= CFG.SCOUT_FIGHTERS and fx then
                Claim(frame, f.uid, CMD_MOVE, fx, fz)
            else
                Claim(frame, f.uid, CMD_FIGHT, stx, stz)
            end
        end
    else
        -- SPOT_FIGHTERS: a few fighters look over the enemy economy while enemy air is weak; the rest stay with the air wing
        local spot = {}
        if CFG.SPOT_FIGHTERS > 0 and (EI.AirValue and EI.AirValue(frame) or 0) < CFG.SPOT_AIR_MAX then
            for i = 1, math.min(CFG.SPOT_FIGHTERS, #fighters) do spot[#spot + 1] = fighters[i] end
        end
        local spotSet = {}
        for _, f in ipairs(spot) do spotSet[f.uid] = true end
        local rest = {}
        for _, f in ipairs(fighters) do if not spotSet[f.uid] then rest[#rest + 1] = f end end
        Release(rest)
        SendEyes(frame, spot, pts)
    end
    -- the wave scouts: how many more the labs should make, and PRE_SCOUTS of them looking ahead while the picture is thin
    local scouts = AirScouts()
    S.scoutRoom = (CFG.WAVE_SCOUTS_MAX > 0) and math.max(0, CFG.WAVE_SCOUTS_MAX - #scouts) or 0
    do
        local dmgK = 0
        for _, p in ipairs(pts) do dmgK = dmgK + p.damage end
        local pre = {}
        if CFG.PRE_SCOUTS > 0 and dmgK < CFG.MIN_LAUNCH_DAMAGE * 3 then
            for i = 1, math.min(CFG.PRE_SCOUTS, #scouts) do pre[#pre + 1] = scouts[i] end
        end
        SendEyes(frame, pre, pts)
        for i = #pre + 1, #scouts do
            if ARMY.RoleOf(scouts[i].uid) == "BOMBRUN_EYES" then ARMY.Release(scouts[i].uid) end
        end
    end

    local need = (S.waves == 0) and CFG.LAUNCH_MIN or CFG.RELAUNCH_MIN
    if S.waves == 0 and S.bombStart and frame - S.bombStart >= CFG.LAUNCH_WAIT then need = CFG.LAUNCH_FLOOR end
    -- a wave that leaves blind (run 3: one 156-damage point known, 30 bombers flew, the eco was found on the way) waits for
    -- intel: the fighters over the enemy economy find it; after LAUNCH_BLIND frames more it goes anyway
    local dmg = 0
    for _, p in ipairs(pts) do dmg = dmg + p.damage end
    local blind = dmg < CFG.MIN_LAUNCH_DAMAGE and not (S.bombStart and frame - S.bombStart >= CFG.LAUNCH_WAIT + CFG.LAUNCH_BLIND)
    local now = plan.launch and not S.launched and S.waves == 0   -- the burst is over: the first wave goes with what stands (later: RELAUNCH_MIN)
    if now then need, blind = math.max(1, CFG.LAUNCH_NOW_MIN or 1), false end
    -- goal_system: plan.need = the wave the goal sized for its target; plan.hold = not yet (keep rallying); a goal target is never "blind"
    if plan.need then need = plan.need end
    if plan.target then blind = false end
    -- BANK_MAX_S: the oldest bomber at the station has waited long enough -> go with what stands
    local bankFull = false
    local bankOn = CFG.BANK_MAX_S ~= nil
    if bankOn and CFG.BANK_STANCE_FLAG then
        -- BANK_STANCE_FLAG: the bank limit only while the current stance's plan has this flag (an all-in); off -> the clock restarts
        local sp = plan.stancePlan       -- unit_runtime: the current stance's plan (the widget's WG.Strategy; a module's WG is not the team's in --server single)
        bankOn = (sp and sp[CFG.BANK_STANCE_FLAG]) and true or false
        if not bankOn then S.bankSince = nil end
    end
    if bankOn then
        S.bankSince = S.bankSince or {}
        local oldest, live = nil, {}
        for _, b in ipairs(bombers) do
            S.bankSince[b.uid] = S.bankSince[b.uid] or frame
            live[b.uid] = true
            if not oldest or S.bankSince[b.uid] < oldest then oldest = S.bankSince[b.uid] end
        end
        for uid in pairs(S.bankSince) do if not live[uid] then S.bankSince[uid] = nil end end
        -- (plan.fullWave, 2026-11-27: the needs' bombing run banks a full wave sized by income -- the 75 s clock flew 1-23 bomber waves before it, game 6;
        -- a scouted bank still goes at once, below)
        if oldest and frame - oldest >= CFG.BANK_MAX_S * 30 and (#pts > 0) and #bombers >= (CFG.BANK_MIN or 1) and not plan.fullWave then
            bankFull, need, blind = true, 1, false
        end
        -- SCOUTED_R (2026-11-26, user: "if bombers are scouted the bombers go to bomb whatever the number. It is better to go with fewer bombers
        -- than to give extra time for them to build aa"): an enemy unit within SCOUTED_R of the bank -> go now with what stands
        if CFG.SCOUTED_R and #bombers > 0 and #pts > 0 then
            local myAlly = Spring.GetUnitAllyTeam(bombers[1].uid)
            for _, uid in ipairs(Spring.GetUnitsInCylinder(stx, stz, CFG.SCOUTED_R) or {}) do
                local at = Spring.GetUnitAllyTeam(uid)
                if at and myAlly and at ~= myAlly then
                    S.scoutedF = frame
                    break
                end
            end
        end
        if S.scoutedF and frame - S.scoutedF < 90 and #bombers > 0 and #pts > 0 then
            bankFull, need, blind = true, 1, false
            S.scoutedWhy = true
        end
    end
    if plan.hold and not bankFull then
        if frame >= (S.nextHoldLog or 0) then
            S.nextHoldLog = frame + 900
            Log(frame, "rally: %d / %d bombers, %d fighters, holding for the goal (%s)", #bombers, need, #fighters, tostring(plan.why or "-"))
        end
        return
    end
    -- GATHER_R: only the bombers that stand at the station go (the wave arrives together, not as a stream)
    if CFG.GATHER_R then
        local ready = {}
        for _, b in ipairs(bombers) do if Dist(b.x, b.z, stx, stz) <= CFG.GATHER_R then ready[#ready + 1] = b end end
        bombers, bv = ready, SumV(ready)
    end
    if #bombers >= need and frame - S.lastEnd >= CFG.COOLDOWN and #pts > 0 and not blind then
        if CFG.ALL_FIGHTERS then fighters = Gather(true); fv = SumV(fighters) end      -- every fighter goes with the wave
        S.waves = S.waves + 1
        if plan.launch then S.launched = true end
        local members = {}
        for _, b in ipairs(bombers) do members[b.uid] = true end
        local waveScouts = nil
        if CFG.WAVE_SCOUTS_MAX > 0 then
            local sc = AirScouts()
            if #sc >= CFG.WAVE_SCOUTS_MIN then
                waveScouts = {}
                local take = {}
                for i = 1, math.min(CFG.WAVE_SCOUTS_MAX, #sc) do waveScouts[sc[i].uid] = true; take[#take + 1] = sc[i] end
                SendEyes(frame, take, pts)
            end
        end
        S.mode, S.t0, S.wave = "strike", frame, { startValue = fv + bv, bombers = #bombers, fighters = #fighters, members = members,
                                                  kill0 = S.killValue, killE0 = S.killEnergy, killA0 = S.killArmy or 0,
                                                  scouts = waveScouts, goal = plan.target }
        S.nextLog = 0
        local nSc = 0
        for _ in pairs(waveScouts or {}) do nSc = nSc + 1 end
        S.bankSince, S.scoutedF = nil, nil
        local why = S.scoutedWhy and " (scouted)" or nil
        S.scoutedWhy = nil
        Log(frame, "LAUNCH wave %d%s: %d bombers (%d value) + %d fighters + %d scouts; %d bombing points, best (%d,%d) damage %d aa %d",
            S.waves, why or bankFull and " (bank full)" or now and " (launch now)" or "", #bombers, bv, #fighters, nSc, #pts, pts[1].x, pts[1].z, pts[1].damage, pts[1].aa)
        for _, f in ipairs(fighters) do Claim(frame, f.uid, CMD_FIGHT, pts[1].x, pts[1].z) end
        local who = Assign(bombers, pts)
        for _, b in ipairs(bombers) do
            local p = pts[who[b.uid]]
            if p then S.assign[b.uid] = p; Claim(frame, b.uid, CMD_ATTACK, p.x, p.z, p.uid) end
        end
    end
end

-- A unit died.  Count our losses; credit enemy economy killed near a bombing point.
function M.OnDestroyed(uid, defID, isMine, frame, x, z)
    if not S then return end
    if isMine then
        if UQ.is_bomber(defID) then S.lostBombers = S.lostBombers + 1
        elseif UQ.is_air(defID) and UQ.is_dedicated_aa(defID) then S.lostFighters = S.lostFighters + 1 end
        S.assign[uid] = nil
        return
    end
    if S.mode ~= "strike" or not x then return end
    -- (2026-11-26: a wave's drops on the way were never credited -- only deaths near its planned points counted, and game 11's wave 1 read 0) a death
    -- near a planned point OR within KILL_R of a bomber of the wave in flight is the wave's; eco / build power / labs / cons as eco, armed units as army
    local near = false
    for _, p in ipairs(S.points or {}) do
        if Dist(x, z, p.x, p.z) <= CFG.CLUSTER_R * 1.5 then near = true; break end
    end
    if not near and S.wave and S.wave.members then
        local R = CFG.KILL_R or 450
        for uid in pairs(S.wave.members) do
            local bx, _, bz = Spring.GetUnitPosition(uid)
            if bx and Dist(x, z, bx, bz) <= R then near = true; break end
        end
    end
    if not near then return end
    -- (games 13 / 15: the end-of-game self-destruct credited 0.8-0.9M of "kills" to the last wave) at most KILL_FRAME_MAX deaths a frame are credited
    if S.killFrame ~= frame then S.killFrame, S.killFrameN = frame, 0 end
    S.killFrameN = S.killFrameN + 1
    if S.killFrameN > (CFG.KILL_FRAME_MAX or 25) then return end
    local c = EI.Class(defID)
    if c and (c.eco or c.bp > 0 or c.factory or c.builder) then
        S.kills = S.kills + 1
        S.killValue = S.killValue + math.floor(c.value)
        if MakesEnergy(defID) then S.killEnergy = S.killEnergy + math.floor(c.value) end
    elseif c and c.armed then
        S.killArmy = (S.killArmy or 0) + math.floor(c.value or 0)
    end
end

return M
