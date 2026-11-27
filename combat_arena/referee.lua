-- combat_arena/referee.lua -- the arena referee (combat_arena.py injects ARENA below and loads this widget UNSHIMMED, so it has
-- the spectator host's full view and, with godmode, orders both teams' units).
--
-- The map is split into ARENA.cells; each cell runs scenarios one after another from one shared queue:
--   idle -> spawn (/give both sides; a round waits while the game holds > max_units units) -> settle (2 s)
--        -> fight (orders by level; ends when a side is gone, neither side can hurt the other, eco is gone, or fight_s)
--        -> log -> clear (remove every unit: select + /remove leaves no wreck; then air cons area-RECLAIM every wreck,
--           until the cell holds only the features it had at start; the cons are removed the same way) -> idle.
--   A cell that will not clear in CLEAR_LIMIT_S is dead: a {"kind":"dirty"} row, no more rounds there.
-- Commanders: the game is neverend and they start in the gap; they are removed on frame 10.
-- Power: without a commander a team has no energy, and energy weapons (Sumo lasers, ...) stop firing after a few shots.  Each team gets
-- POWER (advanced fusions + an energy storage) at ARENA.power -- the point in the gap farthest from every cell (>= ~1800 elmos from any
-- leashed unit; the longest ground weapon in the pool is the Tremor's 1470).  A power building that dies is logged ([ARS] POWER LOST).
--
-- Levels (the same logic drives both sides):
--   1  plain FIGHT at the enemy (attackers in an eco scenario: at the eco), re-issued every 3 s.
--   2  the bot's behaviours through behavior_host (one host per team): range_kite for armed ground units, demon_press for Demons;
--      units no behaviour claims FIGHT as in level 1; plus focus fire (SET_TARGET the lowest-hp enemy in reach, no more units on one
--      target than kill it in ~2 s).
--   3  TOOLS (tools/*.lua, `--set tools|counters`): each unit runs the behaviours its side spec names (spec.beh[name] = {behaviors,
--      cfg}) on a behaviour host of its own cell and team, with a cell-local ctx (NewHost: the calls the behaviours read -- Rank,
--      ThreatAt, Home, ...); units no behaviour claims FIGHT as in level 1; plus focus fire as in level 2.
--      The row also carries the scenario's set / tool_a / tool_b / ref / claim, and each side's beh_claims = {behaviour: units it ever
--      claimed} (0 = the behaviour never acted in the arena).
--
-- Rows (JSON after the tag, parsed by combat_arena.py):
--   [ARD] {"name", "cost", "hp", "speed", "air", "range", "dps_g", "dps_a", "para", "aoe", "vel", "acc", "turn", "mass",
--          "radius", "sight", "wtype", "static"}      per unit type, once
--   [ARENA] {"id", "kind", "level", "cell", "west", "secs", "reason", "a": SIDE, "b": SIDE}
--          SIDE = {"units": {name: n}, "alive": {name: n}, "hp": {name: sum of hp fractions alive}, "cost0", "cost1", "hpcost1",
--                  "static0", "static1", "eco0", "eco1", "dmg_taken", "dmg_dealt"}
--          (cost = metal + energy/70 of mobile units; static = armed buildings; eco = value_weights value of the eco buildings)
--   [ARENA] {"kind": "skip"|"dirty", ...}
--   [ARS] text progress lines.
function widget:GetInfo()
    return { name = "Combat Arena", desc = "arena referee (combat_arena.py)", layer = 100, enabled = true }
end

--[[__ARENA_CONFIG__]]
ARENA = ARENA or { cells = { { 144, 144, 5144, 5144 } }, fight_s = 120, max_units = 2600, scenarios = {} }

local CLEAR_LIMIT_S = 240     -- a cell that is not clean after this long is dead
local SETTLE_F = 60           -- frames between /give and the first order
local ORDER_EVERY = 90        -- level 1 FIGHT refresh
local HOST_EVERY = 10         -- level 2 behaviour tick
local FOCUS_EVERY = 15
local OVERKILL_S = 2
local LEASH_IN = 300          -- units this far inside the cell edge get pulled back
local MARGIN = 500            -- clear / count units and wrecks this far outside the cell too
local MAX_PER_TYPE = 400      -- units of one type on one side (the unit cap)
local CLEANER, CLEANERS = "coraca", 8
local CMD_SET_TARGET = 34923
local POWER = { corafus = 4, coruwadves = 1 }
local power = {}              -- [uid] = true
local ECO_NAMES = { cormex = true, corwin = true, corvp = true, cornanotc = true, corsolar = true, coradvsol = true,
                    cormoho = true, corfus = true, corlab = true, corap = true }

local VW
do
    local ok, mod = pcall(VFS.Include, "LuaUI/Widgets/bar_framework/value_weights.lua")
    if ok and mod then VW = mod.New() end
end
local BH
do
    local ok, mod = pcall(VFS.Include, "LuaUI/Widgets/bar_framework/behavior_host.lua")
    if ok and mod then BH = mod end
end

-- ---- small helpers --------------------------------------------------------------------------------------------------
local floor, sqrt, max, min = math.floor, math.sqrt, math.max, math.min
local function Say(fmt, ...) Spring.Echo(string.format("[ARS] " .. fmt, ...)) end
local function Gy(x, z) return Spring.GetGroundHeight(x, z) or 0 end

local function J(v)
    local t = type(v)
    if t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return "0" end
        if v == floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
        return string.format("%.4g", v)
    elseif t == "string" then return '"' .. v:gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"'
    elseif t == "boolean" then return v and "true" or "false"
    elseif t == "table" then
        if #v > 0 or next(v) == nil then
            if next(v) == nil then return "{}" end
            local o = {}
            for i = 1, #v do o[i] = J(v[i]) end
            return "[" .. table.concat(o, ",") .. "]"
        end
        local ks = {}
        for k in pairs(v) do ks[#ks + 1] = tostring(k) end
        table.sort(ks)
        local o = {}
        for _, k in ipairs(ks) do o[#o + 1] = J(k) .. ":" .. J(v[k] == nil and v[tonumber(k)] or v[k]) end
        return "{" .. table.concat(o, ",") .. "}"
    end
    return "null"
end
local function Row(t) Spring.Echo("[ARENA] " .. J(t)) end

local function RemoveUnits(list)
    if #list == 0 then return end
    Spring.SelectUnitArray(list)
    Spring.SendCommands("remove")
    Spring.SelectUnitArray({})
end

-- ---- unit stats -----------------------------------------------------------------------------------------------------
local VTOL_ARMOR = Game and Game.armorTypes and (Game.armorTypes.vtol or Game.armorTypes.VTOL)
local MEQ_E = (ARENA.meq and ARENA.meq.energy_per_metal) or 70      -- metal equivalent (meq.py): energy per metal, build time per metal
local MEQ_BT = (ARENA.meq and ARENA.meq.bt_per_metal) or 1e18
local info = {}            -- [defID] = stats
local said = {}

local function Info(defID)
    local s = info[defID]
    if s then return s end
    local d = UnitDefs[defID]
    if not d then return nil end
    s = { name = d.name, cost = (d.metalCost or 0) + (d.energyCost or 0) / MEQ_E + (d.buildTime or 0) / MEQ_BT, cost70 = (d.metalCost or 0) + (d.energyCost or 0) / 70, hp = d.health or 0,
          speed = d.speed or 0, air = d.canFly and true or false, static = not (d.canMove and (d.speed or 0) > 0),
          range = 0, range_g = 0, range_a = 0, dps_g = 0, dps_a = 0, para = 0, aoe = 0, vel = 0, acc = 0,
          turn = d.turnRate or 0, mass = d.mass or 0, radius = d.radius or 0, sight = d.sightDistance or d.losRadius or 0,
          wtype = "", builder = (d.isBuilder and (d.buildSpeed or 0) > 0) or false, eco = ECO_NAMES[d.name] or false }
    local bestDps = 0
    for _, w in ipairs(d.weapons or {}) do
        local wd = w.weaponDef and WeaponDefs[w.weaponDef]
        if wd then
            local only = w.onlyTargets or {}
            local hitsAir, hitsGnd
            if only.vtol then hitsAir = true else
                hitsAir = not (only.surface or only.notair)
                hitsGnd = wd.canAttackGround ~= false
            end
            if wd.type == "AircraftBomb" or wd.type == "TorpedoLauncher" then hitsAir = false end
            local dm = wd.damages or {}
            local dg = dm.default or dm[0] or 0
            local da = (VTOL_ARMOR and dm[VTOL_ARMOR]) or dg
            local shots = (wd.salvoSize or 1) * (wd.projectiles or 1) / max(0.1, wd.reload or 1)
            local r = wd.range or 0
            if wd.paralyzer then
                s.para = s.para + dg * shots
            else
                if hitsGnd then s.dps_g = s.dps_g + dg * shots; s.range_g = max(s.range_g, r) end
                if hitsAir then s.dps_a = s.dps_a + da * shots; s.range_a = max(s.range_a, r) end
            end
            s.range = max(s.range, r)
            local dps = dg * shots
            if dps > bestDps then
                bestDps = dps
                s.aoe, s.vel, s.acc, s.wtype = wd.damageAreaOfEffect or 0, wd.projectilespeed or 0, wd.accuracy or 0, wd.type or ""
            end
        end
    end
    s.armed = (s.dps_g + s.dps_a + s.para) > 0
    info[defID] = s
    return s
end

local function Announce(defID)
    local s = Info(defID)
    if s and not said[s.name] then
        said[s.name] = true
        Spring.Echo("[ARD] " .. J({ name = s.name, cost = s.cost70, meq = s.cost, hp = s.hp, speed = s.speed, air = s.air, range = s.range,
            range_g = s.range_g, range_a = s.range_a, dps_g = s.dps_g, dps_a = s.dps_a, para = s.para, aoe = s.aoe,
            vel = s.vel, acc = s.acc, turn = s.turn, mass = s.mass, radius = s.radius, sight = s.sight, wtype = s.wtype,
            static = s.static }))
    end
end

-- can a unit of stats s hurt a unit of stats t?
local function CanHurt(s, t)
    if t.air then return s.dps_a > 0 or (s.para > 0) end
    return s.dps_g > 0 or s.para > 0
end

-- ---- cells and scenarios -----------------------------------------------------------------------------------------------
local cells = {}
for i, c in ipairs(ARENA.cells) do
    cells[i] = { i = i, x0 = c[1], z0 = c[2], x1 = c[3], z1 = c[4], cx = (c[1] + c[3]) / 2, cz = (c[2] + c[4]) / 2,
                 state = "boot", base = {} }
end
local queue, qi, finished = ARENA.scenarios or {}, 1, false
local unitCell, unitSide = {}, {}     -- [uid] = cell, "a" | "b"   (fighters only, while a fight runs)
local unitDmg = {}                    -- [uid] = damage taken this fight (capped at max hp)
local hosts = {}
local nFights, startClock = 0, nil

local function CellOf(x, z)
    for _, c in ipairs(cells) do
        if x >= c.x0 - MARGIN and x <= c.x1 + MARGIN and z >= c.z0 - MARGIN and z <= c.z1 + MARGIN then return c end
    end
end
local function UnitsIn(c) return Spring.GetUnitsInRectangle(c.x0 - MARGIN, c.z0 - MARGIN, c.x1 + MARGIN, c.z1 + MARGIN) or {} end
local function FeaturesIn(c)
    local out = {}
    for _, f in ipairs(Spring.GetFeaturesInRectangle(c.x0 - MARGIN, c.z0 - MARGIN, c.x1 + MARGIN, c.z1 + MARGIN) or {}) do
        if not c.base[f] then out[#out + 1] = f end
    end
    return out
end
local function Clamp(c, x, z)
    return max(c.x0 + LEASH_IN, min(c.x1 - LEASH_IN, x)), max(c.z0 + LEASH_IN, min(c.z1 - LEASH_IN, z))
end

-- {name: count} for a side spec {budget, of} (or {units = {...}})
local function Comp(spec)
    if not spec then return {}, nil end
    if spec.units then return spec.units end
    if spec.shares then
        -- a tool side: budget x share / cost of each unit (tool_loader.Comp's rounding)
        local out, any = {}, false
        if (spec.budget or 0) <= 0 then return out end
        for name, share in pairs(spec.shares) do
            local ud = UnitDefNames[name]
            if not ud then return nil, "unknown unit " .. name end
            local n = floor(spec.budget * share / max(1, Info(ud.id).cost) + 0.5)
            if n >= 1 then out[name] = min(MAX_PER_TYPE, n); any = true end
        end
        if not any then return nil, string.format("budget %.0f buys no unit of the tool", spec.budget) end
        return out
    end
    local out, of = {}, spec.of or {}
    if #of == 0 or (spec.budget or 0) <= 0 then return out end
    local share = spec.budget / #of
    for _, name in ipairs(of) do
        local ud = UnitDefNames[name]
        if not ud then return nil, "unknown unit " .. name end
        local s = Info(ud.id)
        local n = floor(share / max(1, s.cost) + 0.5)
        if n < 1 then return nil, string.format("%s costs %.0f > share %.0f", name, s.cost, share) end
        out[name] = (out[name] or 0) + min(MAX_PER_TYPE, n)
    end
    return out
end

local function Count(t) local n = 0; for _, v in pairs(t or {}) do n = n + v end; return n end

local function Give(name, n, team, x, z)
    Spring.SendCommands(string.format("give %d %s %d @%d,%d,%d", n, name, team, x, Gy(x, z), z))
end

-- structures one at a time on a grid (a /give of N buildings stacks them)
local function GiveGrid(comp, team, x, z, dirx, spacing, cols)
    local k = 0
    cols = cols or 8
    local names = {}
    for name in pairs(comp) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        for _ = 1, comp[name] do
            local r, cidx = floor(k / cols), k % cols
            Give(name, 1, team, x + dirx * r * spacing, z + (cidx - (cols - 1) / 2) * spacing)
            k = k + 1
        end
    end
end

local function GiveSide(comp, team, x, z)
    local names = {}
    for name in pairs(comp) do names[#names + 1] = name end
    table.sort(names)
    for i, name in ipairs(names) do
        local off = (i - (#names + 1) / 2) * 500
        Give(name, comp[name], team, x, z + off)
    end
end

local function SideRange(comp)
    local r = 0
    for name in pairs(comp) do
        local ud = UnitDefNames[name]
        if ud then r = max(r, Info(ud.id).range) end
    end
    return r
end

local function Spawn(c, sc)
    local ca, ea = Comp(sc.a)
    local cb, eb = Comp(sc.b)
    local sa, ea2 = Comp(sc.a and sc.a.statics)
    local sb, eb2 = Comp(sc.b and sc.b.statics)
    local err = ea or eb or ea2 or eb2
    if not ca or not cb or not sa or not sb then
        Row({ kind = "skip", id = sc.id, why = err or "bad side" })
        return false
    end
    local eco = (sc.b and sc.b.eco) or {}
    local total = Count(ca) + Count(cb) + Count(sa) + Count(sb) + Count(eco)
    if total == 0 then Row({ kind = "skip", id = sc.id, why = "empty" }); return false end
    if #Spring.GetAllUnits() + total + CLEANERS > ARENA.max_units then return nil end   -- wait for room
    for _, comp in ipairs({ ca, cb, sa, sb, eco }) do
        for name in pairs(comp) do
            if not UnitDefNames[name] then Row({ kind = "skip", id = sc.id, why = "unknown unit " .. name }); return false end
            Announce(UnitDefNames[name].id)
        end
    end
    local sep = min(3600, max(SideRange(ca), SideRange(cb), SideRange(sa), SideRange(sb)) + 600)
    local dir = sc.west and 1 or -1          -- a's side is west (x smaller) when dir = 1
    local ax, bx = c.cx - dir * sep / 2, c.cx + dir * sep / 2
    if sc.kind == "sead" then
        -- the flak block (rows along x, away from the air) round the cell centre; the air starts sc.air_dist out
        local sp, rows = sc.b.spacing or 200, sc.b.rows or 4
        bx = c.cx - dir * (rows - 1) * sp / 2
        ax = c.cx - dir * (sc.air_dist or 3200)
        GiveGrid(sb, 1, bx, c.cz, dir, sp, sc.b.cols or 5)
    end
    if sc.kind == "eco" or sc.kind == "static" then
        -- the defender (b) holds the middle; its eco sits behind its statics
        bx = c.cx + dir * 400
        ax = bx - dir * sep
        GiveGrid(sb, 1, bx, c.cz, dir, 150)
        GiveGrid(eco, 1, bx + dir * 700, c.cz, dir, 170)
    end
    GiveSide(ca, 0, ax, c.cz)
    GiveSide(cb, 1, bx + ((sc.kind == "eco" or sc.kind == "static") and dir * 250 or 0), c.cz)
    GiveGrid(sa, 0, ax, c.cz, -dir, 150)
    c.sc, c.comp = sc, { a = ca, b = cb, sa = sa, sb = sb, eco = eco }
    c.ax, c.bx = ax, bx
    return true
end

-- ---- fight bookkeeping ---------------------------------------------------------------------------------------------------
local SIDE_TEAM = { a = 0, b = 1 }

local function Collect(c)
    c.units = { a = {}, b = {} }
    c.start = {}
    for _, uid in ipairs(UnitsIn(c)) do
        local team = Spring.GetUnitTeam(uid)
        local side = team == 0 and "a" or "b"
        local def = Spring.GetUnitDefID(uid)
        local s = def and Info(def)
        if s then
            local rec = { uid = uid, def = def, s = s, side = side }
            c.units[side][#c.units[side] + 1] = rec
            unitCell[uid], unitSide[uid], unitDmg[uid] = c, side, 0
            -- fire at will, manoeuvre (BAR's stock widgets put bombers on hold fire)
            Spring.GiveOrderToUnit(uid, CMD.FIRE_STATE, { 2 }, {})
            if not s.static then Spring.GiveOrderToUnit(uid, CMD.MOVE_STATE, { 2 }, {}) end
        end
    end
end

local function SideSummary(c, side, final)
    local out = { units = {}, alive = {}, hp = {}, cost0 = 0, cost1 = 0, hpcost1 = 0, static0 = 0, static1 = 0,
                  eco0 = 0, eco1 = 0, dmg_taken = 0, statics = {}, ecos = {} }
    for _, r in ipairs(c.units[side]) do
        local s = r.s
        local alive = Spring.GetUnitDefID(r.uid) ~= nil and not Spring.GetUnitIsDead(r.uid)
        local frac = 0
        if alive then
            local hp, mhp = Spring.GetUnitHealth(r.uid)
            frac = (hp and mhp and mhp > 0) and max(0, hp / mhp) or 0
        end
        out.dmg_taken = out.dmg_taken + (unitDmg[r.uid] or 0)
        if s.eco then
            out.ecos[s.name] = (out.ecos[s.name] or 0) + 1
            local v = VW and VW.Value(r.def) or s.cost
            out.eco0 = out.eco0 + v
            if alive then out.eco1 = out.eco1 + v end
        elseif s.static then
            out.statics[s.name] = (out.statics[s.name] or 0) + 1
            out.static0 = out.static0 + s.cost
            if alive then out.static1 = out.static1 + s.cost * frac end
        else
            out.units[s.name] = (out.units[s.name] or 0) + 1
            out.cost0 = out.cost0 + s.cost
            if alive then
                out.alive[s.name] = (out.alive[s.name] or 0) + 1
                out.hp[s.name] = (out.hp[s.name] or 0) + frac
                out.cost1 = out.cost1 + s.cost
                out.hpcost1 = out.hpcost1 + s.cost * frac
            end
        end
    end
    return out
end

local function Alive(c, side)
    local out = {}
    for _, r in ipairs(c.units[side]) do
        if Spring.GetUnitDefID(r.uid) and not Spring.GetUnitIsDead(r.uid) then out[#out + 1] = r end
    end
    return out
end

local function Centroid(list, filter)
    local sx, sz, n = 0, 0, 0
    for _, r in ipairs(list) do
        if not filter or filter(r) then
            local x, _, z = Spring.GetUnitPosition(r.uid)
            if x then sx, sz, n = sx + x, sz + z, n + 1 end
        end
    end
    if n == 0 then return nil end
    return sx / n, sz / n
end

local function AnyHurts(from, to)
    local hitA, hitG, hasA, hasG = false, false, false, false
    for _, r in ipairs(from) do
        local s = r.s
        if s.dps_a > 0 or s.para > 0 then hitA = true end
        if s.dps_g > 0 or s.para > 0 then hitG = true end
    end
    for _, t in ipairs(to) do
        if t.s.air then hasA = true else hasG = true end
    end
    return (hitA and hasA) or (hitG and hasG)
end

-- ---- orders --------------------------------------------------------------------------------------------------------------
local function TargetFor(c, side, aliveA, aliveB)
    local mine, foe = side == "a" and aliveA or aliveB, side == "a" and aliveB or aliveA
    if (c.sc.kind == "eco") and side == "a" then
        local x, z = Centroid(foe, function(r) return r.s.eco end)
        if x then return x, z end
    end
    if (c.sc.kind == "eco" or c.sc.kind == "static") and side == "b" then
        -- defenders answer attackers near what they defend, else hold in front of it
        local ax, az = Centroid(foe, function(r) return not r.s.static end)
        if ax and math.abs(ax - c.bx) < 2500 then return ax, az end
        return c.bx - (c.sc.west and 1 or -1) * 300, c.cz
    end
    return Centroid(foe, function(r) return true end)
end

local function Fight(uid, x, z)
    Spring.GiveOrderToUnit(uid, CMD.FIGHT, { x, Gy(x, z), z }, {})
end

local function Leash(c, list, f)
    for _, r in ipairs(list) do
        if not r.s.static then
            local x, _, z = Spring.GetUnitPosition(r.uid)
            if x and (x < c.x0 + LEASH_IN or x > c.x1 - LEASH_IN or z < c.z0 + LEASH_IN or z > c.z1 - LEASH_IN) then
                local tx, tz = Clamp(c, x, z)
                tx, tz = tx + (c.cx - tx) * 0.2, tz + (c.cz - tz) * 0.2
                Spring.GiveOrderToUnit(r.uid, CMD.MOVE, { tx, Gy(tx, tz), tz }, {})
                r.leashF = f
            end
        end
    end
end

local function Level1(c, f, aliveA, aliveB)
    for _, side in ipairs({ "a", "b" }) do
        local x, z = TargetFor(c, side, aliveA, aliveB)
        if x then
            for _, r in ipairs(side == "a" and aliveA or aliveB) do
                if not r.s.static and r.s.armed and (not r.leashF or f - r.leashF > 60) then Fight(r.uid, x, z) end
            end
        end
    end
end

-- level 2: behaviour hosts (one per team) + focus fire
local function EnemyList(team, x, z, r)
    local out = {}
    for _, uid in ipairs(Spring.GetUnitsInCylinder(x, z, r) or {}) do
        if Spring.GetUnitTeam(uid) ~= team and unitSide[uid] then
            local def = Spring.GetUnitDefID(uid)
            local s = def and Info(def)
            if s then
                local ex, _, ez = Spring.GetUnitPosition(uid)
                local vx, _, vz = Spring.GetUnitVelocity(uid)
                out[#out + 1] = { uid = uid, x = ex, z = ez, range = s.range_g > 0 and s.range_g or s.range, value = s.cost,
                                  mobile = not s.static, vx = (vx or 0) * 30, vz = (vz or 0) * 30, speed = s.speed, s = s }
            end
        end
    end
    return out
end

local function HostFor(team)
    local h = hosts[team]
    if h or not BH then return h end
    h = BH.New({})
    local ctx = {
        EnemiesNear = function(x, z, r) return EnemyList(team, x, z, r) end,
        Clamp = function(x, z)
            local c = CellOf(x, z)
            if not c then return x, z end
            return Clamp(c, x, z)
        end,
        Range = function(def) local s = Info(def); return s and (s.range_g > 0 and s.range_g or s.range) or 0 end,
        Speed = function(def) local s = Info(def); return s and s.speed or 0 end,
        Value = function(def) local s = Info(def); return s and s.cost or 0 end,
    }
    hosts[team] = { host = h, ctx = ctx }
    return hosts[team]
end

local function AssignBehaviours(c)
    if not BH then return end
    for _, side in ipairs({ "a", "b" }) do
        local H = HostFor(SIDE_TEAM[side])
        for _, r in ipairs(c.units[side]) do
            local s = r.s
            if not s.static and not s.air and s.armed and s.dps_g > 0 then
                local beh = (s.name == "cordemon") and "demon_press" or "range_kite"
                local ctl = c.sc.ctl and c.sc.ctl[side]       -- scenario ctl = {a = "group_kite" | {name=, cfg=}, b = "fight"}; "fight" = no behaviour
                if ctl then beh = type(ctl) == "table" and ctl.name or ctl end
                if beh ~= "fight" then
                    H.host:Assign(r.uid, beh, type(ctl) == "table" and ctl.cfg and { [beh] = ctl.cfg } or nil)
                    r.beh = beh
                end
            end
        end
    end
end

-- level 3: a behaviour host per cell and team, with a ctx built from what is in the cell (the bot's ctx calls, cell-local:
-- the arena has no enemy_intel, click_army or map model).  Calls a behaviour needs that are not here make it fail (logged [BH]).
local function Pos(uid) local x, _, z = Spring.GetUnitPosition(uid); return x, z end
local function NewHost(c, team, side)
    local foeSide = side == "a" and "b" or "a"
    local function Foes() return Alive(c, foeSide) end
    local function ThreatAt(x, z, air)
        local t = 0
        for _, r in ipairs(Foes()) do
            local s = r.s
            if s.armed and ((air and s.dps_a > 0) or (not air and s.dps_g > 0)) then
                local ex, ez = Pos(r.uid)
                local reach = (air and s.range_a or s.range_g) + (s.static and 100 or 300)
                if ex and (ex - x) ^ 2 + (ez - z) ^ 2 <= reach * reach then t = t + s.cost end
            end
        end
        return t
    end
    local function Home() return (side == "a" and c.ax or c.bx), c.cz end
    local function FoeAt()
        local x, z = Centroid(Foes())
        if x then return x, z end
        return (side == "a" and c.bx or c.ax), c.cz
    end
    -- targets as click_army's Rank returns them: {uid, x, z, value, mobile, defID}, best value / (distance + 600) first
    local function Rank(frame, x, z, k, value, avoid)
        local out = {}
        for _, r in ipairs(Foes()) do
            local ex, ez = Pos(r.uid)
            if ex and r.uid ~= avoid then
                local v = (VW and r.s.eco and VW.Value(r.def)) or r.s.cost
                out[#out + 1] = { uid = r.uid, x = ex, z = ez, value = v, mobile = not r.s.static, defID = r.def,
                                  eco = r.s.eco, factory = false, score = v / (sqrt((ex - (x or ex)) ^ 2 + (ez - (z or ez)) ^ 2) + 600) }
            end
        end
        table.sort(out, function(p, q) if p.score ~= q.score then return p.score > q.score end return p.uid < q.uid end)
        while k and #out > k do table.remove(out) end
        return out
    end
    local ctx = {
        shared = {},
        EnemiesNear = function(x, z, r) return EnemyList(team, x, z, r) end,
        Clamp = function(x, z) return Clamp(c, x, z) end,
        Range = function(def) local s = Info(def); return s and (s.range_g > 0 and s.range_g or s.range) or 0 end,
        Speed = function(def) local s = Info(def); return s and s.speed or 0 end,
        Sight = function(def) local s = Info(def); return s and s.sight or 0 end,
        Axis = function()
            local hx = Home()
            local ex = FoeAt()
            return (ex >= hx) and 1 or -1, 0
        end,
        Home = Home,
        Foe = FoeAt,
        EnemyBase = FoeAt,
        Rank = Rank,
        TopTargets = function(frame, x, z, k, avoid) return Rank(frame, x, z, k, nil, avoid) end,
        Commander = function() return nil end,
        ThreatAt = function(frame, x, z) return ThreatAt(x, z, false) end,
        AirThreatAt = function(frame, x, z) return ThreatAt(x, z, true) end,
        ArmedValueNear = function(frame, x, z, r, skip)
            local t = 0
            for _, e in ipairs(Foes()) do
                if e.s.armed and e.uid ~= skip then
                    local ex, ez = Pos(e.uid)
                    if ex and (ex - x) ^ 2 + (ez - z) ^ 2 <= r * r then t = t + e.s.cost end
                end
            end
            return t
        end,
        Cluster = function()
            local sx, sz, v = 0, 0, 0
            for _, e in ipairs(Foes()) do
                if e.s.armed and not e.s.static then
                    local ex, ez = Pos(e.uid)
                    if ex then sx, sz, v = sx + ex * e.s.cost, sz + ez * e.s.cost, v + e.s.cost end
                end
            end
            if v <= 0 then return nil end
            return sx / v, sz / v, v
        end,
        TargetsNear = function(x, z, r)
            local out = {}
            for _, e in ipairs(EnemyList(team, x, z, r)) do
                if e.mobile then
                    local hp, mhp, para = Spring.GetUnitHealth(e.uid)
                    out[#out + 1] = { id = e.uid, hp = hp or 0, mhp = mhp or 1, para = para or 0, value = e.value }
                end
            end
            return out
        end,
        Friends = function()
            local out = {}
            for _, r in ipairs(Alive(c, side)) do
                if r.s.armed and not r.s.static then
                    local x, z = Pos(r.uid)
                    if x then out[#out + 1] = { uid = r.uid, x = x, z = z, value = r.s.cost } end
                end
            end
            return out
        end,
        BlipsNear = function() return {} end,
        Alive = function(uid) return Spring.GetUnitDefID(uid) ~= nil and not Spring.GetUnitIsDead(uid) end,
        Release = function() end,
        Hunting = function() return false end,
        Defending = function() return false end,
        RoleOf = function() return "arena" end,
        Log = function(frame, fmt, ...) Say("cell %d %s: " .. fmt, c.i, side, ...) end,
    }
    return { host = BH.New({}), ctx = ctx }
end

local function AssignTool(c)
    c.hosts, c.claimed = {}, { a = {}, b = {} }
    if not BH then return end
    for _, side in ipairs({ "a", "b" }) do
        local beh = (c.sc[side] or {}).beh
        if beh and next(beh) then
            local team = SIDE_TEAM[side]
            local H = NewHost(c, team, side)
            c.hosts[team] = H
            for _, r in ipairs(c.units[side]) do
                local b = beh[r.s.name]
                if b and b.behaviors and #b.behaviors > 0 and H.host:Assign(r.uid, b.behaviors, b.cfg) then r.beh = b.behaviors[1] end
            end
        end
    end
end

local function Focus(c, f, list, foes)
    -- foes sorted by hp left; each unit takes the weakest it can hurt in reach, not past the overkill cap
    local fl = {}
    for _, e in ipairs(foes) do
        local hp = Spring.GetUnitHealth(e.uid)
        local x, _, z = Spring.GetUnitPosition(e.uid)
        if hp and x then fl[#fl + 1] = { r = e, hp = hp, x = x, z = z, dps = 0 } end
    end
    table.sort(fl, function(p, q) return p.hp < q.hp end)
    for _, r in ipairs(list) do
        local s = r.s
        if s.armed and not s.static then
            local x, _, z = Spring.GetUnitPosition(r.uid)
            if x then
                local pick
                for _, e in ipairs(fl) do
                    local reach = (e.r.s.air and s.range_a or s.range_g) + 30
                    if CanHurt(s, e.r.s) and e.dps * OVERKILL_S < e.hp
                        and (x - e.x) ^ 2 + (z - e.z) ^ 2 <= reach * reach then
                        pick = e
                        break
                    end
                end
                if pick then
                    pick.dps = pick.dps + (pick.r.s.air and s.dps_a or s.dps_g)
                    if r.focus ~= pick.r.uid then
                        Spring.GiveOrderToUnit(r.uid, CMD_SET_TARGET, { pick.r.uid }, {})
                        r.focus = pick.r.uid
                    end
                end
            end
        end
    end
end

local function Level2(c, f, aliveA, aliveB, hostTick)
    local hs = c.hosts or hosts
    if hostTick then
        local acted = {}
        for team, H in pairs(hs) do
            for uid, name in pairs(H.host:Update(f, H.ctx) or {}) do acted[uid] = name end
        end
        if c.claimed then
            for uid, name in pairs(acted) do
                local side = unitSide[uid]
                if side then
                    local t = c.claimed[side][name] or {}
                    c.claimed[side][name] = t
                    t[uid] = true
                end
            end
        end
        for _, side in ipairs({ "a", "b" }) do
            local x, z = TargetFor(c, side, aliveA, aliveB)
            for _, r in ipairs(side == "a" and aliveA or aliveB) do
                if not r.s.static and r.s.armed then
                    if acted[r.uid] then
                        r.kited = true
                    elseif x and (r.kited or not r.lastFight or f - r.lastFight >= ORDER_EVERY)
                        and (not r.leashF or f - r.leashF > 60) then
                        Fight(r.uid, x, z)
                        r.kited, r.lastFight = false, f
                    end
                end
            end
        end
    else
        for _, H in pairs(hs) do H.host:Update(f, H.ctx, true) end
    end
    if f % FOCUS_EVERY == 0 then
        Focus(c, f, aliveA, aliveB)
        Focus(c, f, aliveB, aliveA)
    end
end

-- ---- the cell state machine ----------------------------------------------------------------------------------------------
local SEAD --[[__SEAD__]]

local function EndFight(c, f, reason)
    local row = { id = c.sc.id, kind = c.sc.kind, level = c.sc.level, cell = c.i, west = c.sc.west,
                  secs = (f - c.t0) / 30, f0 = c.t0, f1 = f, cx = c.cx, cz = c.cz, reason = reason, a = SideSummary(c, "a"), b = SideSummary(c, "b") }
    row.a.dmg_dealt, row.b.dmg_dealt = row.b.dmg_taken, row.a.dmg_taken
    for _, k in ipairs({ "set", "tool_a", "tool_b", "ref", "claim", "variant", "mult", "flak", "rep" }) do row[k] = c.sc[k] end
    if c.sead then row.sead = SEAD.Row(c, f); SEAD.Stop(c) end
    if c.claimed then
        for _, side in ipairs({ "a", "b" }) do
            local bc = {}
            for _, names in pairs((c.sc[side] or {}).beh or {}) do
                for _, n in ipairs(names.behaviors or {}) do bc[n] = 0 end
            end
            for name, set in pairs(c.claimed[side]) do
                local n = 0
                for _ in pairs(set) do n = n + 1 end
                bc[name] = n
            end
            row[side].beh_claims = bc
        end
    end
    Row(row)
    c.hosts, c.claimed = nil, nil
    nFights = nFights + 1
    for _, side in ipairs({ "a", "b" }) do
        for _, r in ipairs(c.units[side]) do
            unitCell[r.uid], unitSide[r.uid], unitDmg[r.uid] = nil, nil, nil
            for _, H in pairs(hosts) do if H.host:Has(r.uid) then H.host:Remove(r.uid) end end
        end
    end
    c.state, c.t0 = "clear", f
    c.cleaners = nil
end

local function StepFight(c, f)
    local aliveA, aliveB = Alive(c, "a"), Alive(c, "b")
    local lvl = c.sc.level or 1
    if f % 30 == 0 then
        local reason
        local armedB = false
        for _, r in ipairs(aliveB) do if r.s.armed then armedB = true end end
        local ecoLeft = false
        for _, r in ipairs(aliveB) do if r.s.eco then ecoLeft = true end end
        if #aliveA == 0 then reason = "a_dead"
        elseif #aliveB == 0 then reason = "b_dead"
        elseif c.sc.kind == "eco" and not ecoLeft and not armedB then reason = "b_dead"
        elseif not AnyHurts(aliveA, aliveB) and not AnyHurts(aliveB, aliveA) then reason = "stalemate"
        elseif f - c.t0 >= (c.sc.fight_s or ARENA.fight_s) * 30 then reason = "timeout"
        elseif c.sead then reason = SEAD.Done(c, f) end
        if reason then EndFight(c, f, reason); return end
        if c.sc.kind ~= "sead" then
            Leash(c, aliveA, f)
            Leash(c, aliveB, f)
        end
    end
    if c.sead then SEAD.Step(c, f) end
    if c.sead and c.sead.active then
        -- side a is the SEAD controller's; side b is static
    elseif lvl == 1 then
        if (f - c.t0) % ORDER_EVERY == 0 then Level1(c, f, aliveA, aliveB) end
    else
        Level2(c, f, aliveA, aliveB, (f - c.t0) % HOST_EVERY == 0)
    end
end

local function StepClear(c, f)
    local dt = f - c.t0
    if dt == 1 then
        local list = UnitsIn(c)
        -- and this fight's units that left the cell (aircraft)
        local seen = {}
        for _, uid in ipairs(list) do seen[uid] = true end
        for _, side in ipairs({ "a", "b" }) do
            for _, r in ipairs((c.units or {})[side] or {}) do
                if not seen[r.uid] and Spring.GetUnitDefID(r.uid) and not Spring.GetUnitIsDead(r.uid) then list[#list + 1] = r.uid end
            end
        end
        RemoveUnits(list)
        return
    end
    if dt < 20 or dt % 30 ~= 0 then return end
    local feats = FeaturesIn(c)
    local units = UnitsIn(c)
    if #feats == 0 then
        if #units > 0 then RemoveUnits(units); return end
        Say("cell %d clean after %.0fs%s", c.i, dt / 30, c.cleaners and " (wrecks reclaimed)" or "")
        c.state, c.cleaners = "idle", nil
        return
    end
    if dt > CLEAR_LIMIT_S * 30 then
        local names = {}
        for _, ft in ipairs(feats) do
            local fd = FeatureDefs[Spring.GetFeatureDefID(ft) or -1]
            local n = fd and fd.name or "?"
            names[n] = (names[n] or 0) + 1
        end
        Row({ kind = "dirty", cell = c.i, features = #feats, names = names, id = c.sc and c.sc.id })
        RemoveUnits(units)
        c.state = "dead"
        Say("cell %d DEAD: %d features left after %ds", c.i, #feats, CLEAR_LIMIT_S)
        return
    end
    if not c.cleaners then
        Give(CLEANER, CLEANERS, 0, c.cx, c.cz)
        c.cleaners = f
        return
    end
    if (f - c.cleaners) % 300 == 30 then
        local r = sqrt(2) * ((c.x1 - c.x0) / 2 + MARGIN) + 50
        local cl = {}
        for _, uid in ipairs(units) do
            local s = Info(Spring.GetUnitDefID(uid) or -1)
            if s and s.builder then cl[#cl + 1] = uid end
        end
        if f - c.cleaners < 60 * 30 then
            for _, uid in ipairs(cl) do Spring.GiveOrderToUnit(uid, CMD.RECLAIM, { c.cx, Gy(c.cx, c.cz), c.cz, r }, {}) end
        else
            -- area reclaim leaves some features (BAR's smart area reclaim filters by type): reclaim each one by id
            for i, ft in ipairs(feats) do
                local uid = cl[(i - 1) % max(1, #cl) + 1]
                if uid then
                    Spring.GiveOrderToUnit(uid, CMD.RECLAIM, { ft + Game.maxUnits }, i <= #cl and {} or { "shift" })
                end
            end
        end
    end
end

local function NextScenario(c, f)
    if qi > #queue then return end
    local sc = queue[qi]
    local ok = Spawn(c, sc)
    if ok == nil then return end           -- no room yet
    qi = qi + 1
    if ok then c.state, c.t0 = "settle", f end
end

function widget:GameFrame(f)
    if finished then return end
    if f == 10 then
        RemoveUnits(Spring.GetAllUnits() or {})       -- the commanders
        return
    end
    if f == 12 then
        local px, pz = (ARENA.power or {})[1] or 6144, (ARENA.power or {})[2] or 6144
        for team = 0, 1 do
            local k = 0
            for _, name in ipairs({ "corafus", "coruwadves" }) do
                for _ = 1, POWER[name] do
                    local x = px + (team == 0 and -1 or 1) * (80 + 130 * (k % 2))
                    local z = pz + (floor(k / 2) - 1) * 130
                    Give(name, 1, team, x, z)
                    k = k + 1
                end
            end
        end
        return
    end
    if f == 40 then
        for _, uid in ipairs(Spring.GetAllUnits() or {}) do power[uid] = true end
        local e0 = select(1, Spring.GetTeamResources(0, "energy")) or 0
        Say("power: %d buildings, team 0 energy %.0f", #Spring.GetAllUnits(), e0)
        for _, c in ipairs(cells) do
            for _, ft in ipairs(Spring.GetFeaturesInRectangle(c.x0 - MARGIN, c.z0 - MARGIN, c.x1 + MARGIN, c.z1 + MARGIN) or {}) do
                c.base[ft] = true
            end
            c.state = "idle"
        end
        startClock = Spring.GetTimer()
        Say("arena: %d cells, %d scenarios, %d units left after commander removal", #cells, #queue, #Spring.GetAllUnits())
        return
    end
    if f < 40 then return end
    local busy = false
    for _, c in ipairs(cells) do
        if c.state == "idle" then NextScenario(c, f)
        elseif c.state == "settle" then
            if f - c.t0 >= SETTLE_F then
                Collect(c)
                if (c.sc.level or 1) == 2 then AssignBehaviours(c) end
                if (c.sc.level or 1) == 3 then AssignTool(c) end
                c.state, c.t0 = "fight", f
                if SEAD and c.sc.kind == "sead" then SEAD.Start(c, f) end
                local aliveA, aliveB = Alive(c, "a"), Alive(c, "b")
                if (c.sc.level or 1) == 1 and not (c.sead and c.sead.active) then Level1(c, f, aliveA, aliveB) end
            end
        elseif c.state == "fight" then StepFight(c, f)
        elseif c.state == "clear" then StepClear(c, f) end
        if c.state ~= "idle" and c.state ~= "dead" then busy = true end
    end
    if f % 1800 == 0 then
        Say("frame %d: %d/%d scenarios started, %d fights logged, %d units, %.0fs wall", f, qi - 1, #queue, nFights,
            #Spring.GetAllUnits(), startClock and Spring.DiffTimers(Spring.GetTimer(), startClock) or 0)
    end
    local alive = false
    for _, c in ipairs(cells) do if c.state ~= "dead" then alive = true end end
    if not alive and not finished then
        for i = qi, #queue do Row({ kind = "skip", id = queue[i].id, why = "every cell is dead" }) end
        qi = #queue + 1
    end
    if qi > #queue and not busy then
        finished = true
        Say("DONE: %d fights in %d frames", nFights, f)
        Spring.SendCommands("quitforce")
    end
end

function widget:UnitDestroyed(uid, defID, team)
    if SEAD then SEAD.Destroyed(uid) end
    if power[uid] then
        power[uid] = nil
        Say("POWER LOST: %s of team %d", (UnitDefs[defID] or {}).name or "?", team)
    end
end

function widget:UnitDamaged(uid, defID, team, damage, paralyzer, weaponDefID, projectileID, attackerID, attackerDefID)
    if SEAD then SEAD.Damaged(uid, defID, team, damage, paralyzer, weaponDefID, projectileID, attackerID, attackerDefID) end
    if paralyzer or not unitSide[uid] then return end
    local s = Info(defID)
    local cur = unitDmg[uid] or 0
    unitDmg[uid] = min(s and s.hp or 1e9, cur + (damage or 0))
end
