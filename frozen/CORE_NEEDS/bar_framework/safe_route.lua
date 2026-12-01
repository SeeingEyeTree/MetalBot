-- bar_framework/safe_route.lua
-- Long routes round known enemy positions (user 2026-11-09: "units that go far across the map will sometimes just walk or fly over the enemy and
-- die.  Have an opt-in helper where the units will steer around, remember enemy locations and spotted units to try and get to their destination").
-- unit_runtime option SAFE_ROUTE (nil = off; {} or a cfg table = on).  click_army's LegPoint only turns one ~1k leg; this plans the whole trip.
--
-- THE COST GRID: CELL-elmo cells over the map, one layer per domain ("ground", "air"), rebuilt every REFRESH frames from enemy_intel's records
-- (the same reach rules as EI.ThreatAt):
--   * buildings count while remembered (weapon range + STATIC_REACH);
--   * mobile units at full value for FRESH frames after they were seen, fading to 0 by FADE (their position goes stale): "remember spotted units";
--   * moving radar dots (EI.BlipValue) at BLIP_W;
--   * where our units were killed (NoteDeath, from unit_runtime's UnitDestroyed): their value round DEATH_R, fading over DEATH_TTL;
--   * ground layer: weapons that hit ground; air layer: AA (dedicated 1, other anti-air NONSPEC_AA).
-- THE ROUTE: A* over the 8-neighbour grid.  A step costs its length x (1 + W x excess / strength), excess = the cell's threat above FREE x the
-- mover's strength -- relative to the mover, so a big group walks through a trickle and a lone unit goes round it.  A cell above BLOCK x strength
-- is closed, except the start cell and within GOAL_R of the goal (the fight at the target is the target's).  String-pulled to a few corners.
--
-- USAGE
--   SR.Init{ EI = EI, MM = MM, cfg = {...} }      SR.Update(frame) every frame (rebuilds on its own period)
--   SR.Next(frame, x, z, tx, tz, domain, strength) -> wx, wz, routed   the point to head for now (tx, tz when short or nothing in the way)
--   SR.NoteDeath(x, z, value, air, frame)
-- Published as WG.SafeRoute.  [ROUTE] rows log new detours.

local M = {}

M.CFG = {
    CELL          = 384,
    REFRESH       = 60,       -- frames between grid rebuilds
    FRESH         = 900,      -- a mobile record at full weight this long after it was seen ...
    FADE          = 2700,     -- ... then linearly to 0 by this age
    STATIC_REACH  = 200,
    MOBILE_REACH  = 350,
    BLIP_W        = 0.5,
    BLIP_R        = 600,
    BLIP_MEMORY   = 450,
    DEATH_R       = 500,
    DEATH_TTL     = 3600,     -- 2 min
    DEATH_MULT    = 1.0,
    NONSPEC_AA    = 0.35,
    FREE          = 0.3,      -- threat under this x strength costs nothing
    W             = 4.0,
    BLOCK         = 1.5,      -- threat over this x strength closes the cell
    MIN_STRENGTH  = 150,
    GOAL_R        = 1200,
    MIN_DIST      = 2000,     -- shorter trips go straight
    BROKER_MIN    = 2500,     -- unit_runtime: the broker routes a single unit's MOVE / FIGHT this far away (click_army's groups route themselves)
    ROUTE_MIN     = 2500,     -- click_army: a group routes to a target this far away
    REPLAN        = 150,      -- frames a cached route is kept
    MAX_PLANS     = 4,        -- A* runs per frame at most (the rest keep their old route or go straight)
    MAX_EXPAND    = 4000,
    ARRIVE        = 350,      -- a corner this close is passed: head for the next one
    LOG_DETOUR    = 0.08,     -- log a route at least this much longer than the straight line
    LOG_EVERY     = 300,
}

local CFG, EI, MM = M.CFG, nil, nil
local W, H, CELL = 0, 0, 384
local layer = { ground = {}, air = {} }
local builtF = -1e9
local deaths = {}
local cache = {}           -- [key] = { pts, f }
local plansF, plansN = -1, 0
local logF = -1e9
local stats = { plans = 0, routed = 0, straight = 0, failed = 0 }

function M.Init(o)
    o = o or {}
    EI, MM = o.EI, o.MM
    for k, v in pairs(o.cfg or {}) do CFG[k] = v end
    CELL = CFG.CELL
    W = math.max(1, math.ceil((Game and Game.mapSizeX or 12288) / CELL))
    H = math.max(1, math.ceil((Game and Game.mapSizeZ or 12288) / CELL))
end

local function Idx(cx, cz) return cz * W + cx end
local function CellOf(x, z)
    local cx, cz = math.floor(x / CELL), math.floor(z / CELL)
    if cx < 0 then cx = 0 elseif cx >= W then cx = W - 1 end
    if cz < 0 then cz = 0 elseif cz >= H then cz = H - 1 end
    return cx, cz
end
local function Centre(cx, cz) return (cx + 0.5) * CELL, (cz + 0.5) * CELL end
local function Dist(ax, az, bx, bz) local dx, dz = ax - bx, az - bz; return math.sqrt(dx * dx + dz * dz) end

local function Stamp(t, x, z, r, v)
    if v <= 0 then return end
    local r2 = (r + CELL * 0.5) ^ 2
    local x0, z0 = CellOf(x - r, z - r)
    local x1, z1 = CellOf(x + r, z + r)
    for cz = z0, z1 do
        for cx = x0, x1 do
            local px, pz = Centre(cx, cz)
            if (px - x) ^ 2 + (pz - z) ^ 2 <= r2 then
                local i = Idx(cx, cz)
                t[i] = (t[i] or 0) + v
            end
        end
    end
end

local function Rebuild(frame)
    local g, a = {}, {}
    if EI then
        for _, rec in pairs(EI.Records()) do
            local c = rec.c
            if c and c.armed then
                local w = 1
                if c.mobile then
                    local age = frame - (rec.frame or frame)
                    if age > CFG.FADE then w = 0
                    elseif age > CFG.FRESH then w = 1 - (age - CFG.FRESH) / (CFG.FADE - CFG.FRESH) end
                end
                if w > 0 then
                    local r = (c.range or 0) + (c.mobile and CFG.MOBILE_REACH or CFG.STATIC_REACH)
                    if c.hitsGnd then Stamp(g, rec.x, rec.z, r, c.value * w) end
                    local aw = c.aaOnly and 1 or (c.hitsAir and CFG.NONSPEC_AA or 0)
                    if aw > 0 then Stamp(a, rec.x, rec.z, r, c.value * w * aw) end
                end
            end
        end
        if EI.Blips and EI.BlipValue then
            for uid, b in pairs(EI.Blips()) do
                if frame - b.frame <= CFG.BLIP_MEMORY then
                    local v = EI.BlipValue(uid)
                    if v > 0 then Stamp(g, b.x, b.z, CFG.BLIP_R, v * CFG.BLIP_W) end
                end
            end
        end
    end
    local keep = {}
    for _, d in ipairs(deaths) do
        local age = frame - d.f
        if age < CFG.DEATH_TTL then
            keep[#keep + 1] = d
            Stamp(d.air and a or g, d.x, d.z, CFG.DEATH_R, d.v * CFG.DEATH_MULT * (1 - age / CFG.DEATH_TTL))
        end
    end
    deaths = keep
    layer.ground, layer.air = g, a
    builtF = frame
end

-- drop routes nobody asked for in a while
local function Prune(frame)
    for k, c in pairs(cache) do if frame - c.f > 4 * CFG.REPLAN then cache[k] = nil end end
end

function M.Update(frame)
    if frame - builtF >= CFG.REFRESH then Rebuild(frame) end
    if frame % 900 == 0 then Prune(frame) end
end

function M.NoteDeath(x, z, value, air, frame)
    if x and value and value > 0 then deaths[#deaths + 1] = { x = x, z = z, v = value, air = air and true or false, f = frame } end
end

-- the cost multiplier of a cell for this mover; nil = closed
local function Mult(t, i, strength, open)
    local v = t[i]
    if not v then return 1 end
    if not open and v > CFG.BLOCK * strength then return nil end
    local ex = v - CFG.FREE * strength
    if ex <= 0 then return 1 end
    return 1 + CFG.W * ex / strength
end

-- the worst multiplier along a straight segment (nil: crosses a closed cell), sampled every half cell; cells near the goal are open
local function SegMax(t, ax, az, bx, bz, strength, gx, gz)
    local d = Dist(ax, az, bx, bz)
    local n = math.max(1, math.ceil(d / (CELL * 0.5)))
    local worst = 1
    for k = 0, n do
        local f = k / n
        local x, z = ax + (bx - ax) * f, az + (bz - az) * f
        local cx, cz = CellOf(x, z)
        local open = k == 0 or Dist(x, z, gx, gz) <= CFG.GOAL_R
        local m = Mult(t, Idx(cx, cz), strength, open)
        if not m then return nil end
        if m > worst then worst = m end
    end
    return worst
end

-- binary heap of { f, i }
local function Push(h, f, i)
    local n = #h + 1
    h[n] = { f, i }
    while n > 1 do
        local p = math.floor(n / 2)
        if h[p][1] <= h[n][1] then break end
        h[p], h[n] = h[n], h[p]
        n = p
    end
end
local function Pop(h)
    local n = #h
    if n == 0 then return nil end
    local top = h[1]
    h[1] = h[n]; h[n] = nil
    n = n - 1
    local i = 1
    while true do
        local l, r, s = 2 * i, 2 * i + 1, i
        if l <= n and h[l][1] < h[s][1] then s = l end
        if r <= n and h[r][1] < h[s][1] then s = r end
        if s == i then break end
        h[s], h[i] = h[i], h[s]
        i = s
    end
    return top[1], top[2]
end

local NB = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }

-- A* from (x, z) to (tx, tz).  Returns a list of points (the last is the goal), or nil (no way through).
-- noBlock: no cell is closed (the least-threat way when every way is closed -- a lone unit sent deep into enemy ground).
function M.Route(x, z, tx, tz, domain, strength, noBlock)
    local t = layer[domain] or layer.ground
    strength = math.max(CFG.MIN_STRENGTH, strength or 0)
    local sx, sz = CellOf(x, z)
    local gx, gz = CellOf(tx, tz)
    local si, gi = Idx(sx, sz), Idx(gx, gz)
    local open, g, came, closed = {}, { [si] = 0 }, {}, {}
    Push(open, 0, si)
    local expand = 0
    local found = false
    while true do
        local _, i = Pop(open)
        if not i then break end
        if i == gi then found = true; break end
        if not closed[i] then
            closed[i] = true
            expand = expand + 1
            if expand > CFG.MAX_EXPAND then break end
            local cx, cz = i % W, math.floor(i / W)
            local m0 = Mult(t, i, strength, true) or 1
            for _, d in ipairs(NB) do
                local nx, nz = cx + d[1], cz + d[2]
                if nx >= 0 and nx < W and nz >= 0 and nz < H then
                    local ni = Idx(nx, nz)
                    if not closed[ni] then
                        local px, pz = Centre(nx, nz)
                        local m = Mult(t, ni, strength, noBlock or Dist(px, pz, tx, tz) <= CFG.GOAL_R)
                        if m then
                            local len = (d[1] ~= 0 and d[2] ~= 0) and CELL * 1.4142 or CELL
                            local ng = g[i] + len * 0.5 * (m0 + m)
                            if not g[ni] or ng < g[ni] then
                                g[ni], came[ni] = ng, i
                                Push(open, ng + Dist(px, pz, tx, tz), ni)
                            end
                        end
                    end
                end
            end
        end
    end
    if not found then return nil end
    local cells = {}
    local i = gi
    while i do cells[#cells + 1] = i; i = came[i] end
    -- cells run goal -> start: make the points start -> goal
    local raw = { { x, z } }
    for k = #cells - 1, 2, -1 do
        local c = cells[k]
        raw[#raw + 1] = { Centre(c % W, math.floor(c / W)) }
    end
    raw[#raw + 1] = { tx, tz }
    -- string pulling: from each anchor, the farthest point whose straight segment is no worse than the path it replaces
    local pts = {}
    local a = 1
    while a < #raw do
        local best = a + 1
        local pathWorst = 1
        for b = a + 1, #raw do
            local bc = { CellOf(raw[b][1], raw[b][2]) }
            local mb = Mult(t, Idx(bc[1], bc[2]), strength, true) or 1
            if mb > pathWorst then pathWorst = mb end
            local s = SegMax(t, raw[a][1], raw[a][2], raw[b][1], raw[b][2], strength, tx, tz)
            if s and s <= pathWorst + 0.01 then best = b end
        end
        pts[#pts + 1] = raw[best]
        a = best
    end
    return pts
end

local function Length(x, z, pts)
    local L, px, pz = 0, x, z
    for _, p in ipairs(pts) do L = L + Dist(px, pz, p[1], p[2]); px, pz = p[1], p[2] end
    return L
end

local function Clock(frame) local s = math.floor(frame / 30); return string.format("%d:%02d", math.floor(s / 60), s % 60) end

-- The point to head for now on the way from (x, z) to (tx, tz).  Returns wx, wz, routed (true when it is a detour corner).
-- id (optional, a unit or group key): the mover keeps its route for REPLAN frames wherever it walks (without one, routes are shared per start cell).
function M.Next(frame, x, z, tx, tz, domain, strength, id)
    if not (x and tx) or Dist(x, z, tx, tz) < CFG.MIN_DIST then return tx, tz, false end
    domain = (domain == "air") and "air" or "ground"
    local t = layer[domain]
    strength = math.max(CFG.MIN_STRENGTH, strength or 0)
    -- nothing in the way: straight
    local s = SegMax(t, x, z, tx, tz, strength, tx, tz)
    if s and s <= 1.0001 then stats.straight = stats.straight + 1; return tx, tz, false end
    local scx, scz = CellOf(x, z)
    local gcx, gcz = CellOf(tx, tz)
    local bucket = math.floor(math.log(strength) / math.log(2))
    local key = (id and tostring(id) or (scx .. "," .. scz)) .. ":" .. domain .. ">" .. gcx .. "," .. gcz .. ":" .. bucket
    local c = cache[key]
    if not c or frame - c.f > CFG.REPLAN then
        if plansF ~= frame then plansF, plansN = frame, 0 end
        if plansN >= CFG.MAX_PLANS then
            if not c then return tx, tz, false end
        else
            plansN = plansN + 1
            stats.plans = stats.plans + 1
            local pts = M.Route(x, z, tx, tz, domain, strength)
            if not pts then          -- every way is closed: the least-threat one (game 2026-11-09: half the plans failed and went straight)
                stats.failed = stats.failed + 1
                pts = M.Route(x, z, tx, tz, domain, strength, true)
            end
            c = { pts = pts, f = frame }
            cache[key] = c
            if pts and #pts > 1 then
                local straight = Dist(x, z, tx, tz)
                local L = Length(x, z, pts)
                if L > straight * (1 + CFG.LOG_DETOUR) and frame - logF >= CFG.LOG_EVERY then
                    logF = frame
                    Spring.Echo(string.format("[ROUTE] %s %s strength %d: (%d,%d) -> (%d,%d) straight %d, route %d (+%d%%) via %d corner(s); first (%d,%d)  [plans %d, failed %d]",
                        Clock(frame), domain, strength, x, z, tx, tz, straight, L, math.floor((L / straight - 1) * 100), #pts - 1,
                        pts[1][1], pts[1][2], stats.plans, stats.failed))
                end
            end
        end
    end
    local pts = c.pts
    if not pts then return tx, tz, false end
    -- the next corner not yet passed
    for k, p in ipairs(pts) do
        if k == #pts then return p[1], p[2], k > 1 end
        if Dist(x, z, p[1], p[2]) > CFG.ARRIVE then
            stats.routed = stats.routed + 1
            local wx, wz = p[1], p[2]
            if MM and MM.Clamp then wx, wz = MM.Clamp(wx, wz, 150) end
            return wx, wz, true
        end
    end
    return tx, tz, false
end

-- the threat value a mover of this domain meets at a point (for other planners)
function M.ThreatAt(x, z, domain)
    local cx, cz = CellOf(x, z)
    return (layer[domain] or layer.ground)[Idx(cx, cz)] or 0
end

function M.Stats() return stats end

return M
