-- combat_arena/path_out.lua -- real-engine PATHING test for the forward spine's lattice (user 2026-11-23: "test the new spine a little bit in
-- combat sim to make sure that units can path out of it fine").
--
-- Run:  python combat_arena/path_out.py          (or python combat_arena.py spike --referee combat_arena/path_out.lua)
-- One spectator game (cheat + godmode; the commanders are removed at frame 10).  Every CASE is a layout built by bar_framework/spine_grid.lua
-- (the spine's own model) -- or the user's blueprints/general/Demonstrative.lua as drawn, a control -- /given at its own spot, labs facing
-- +z (facing 0, the grid's +u).
--   PHASE 1 (door spawn): every ground lab gets N_SPAWN of its unit /given inside its yard, one every SPAWN_GAP_S, each MOVEd to a goal
--     GOAL_OUT past the layout's front edge.  A unit has EXITED once it is EXIT_PAD outside the layout's bounding box; it is then removed.
--     STUCK = still inside STUCK_S after it was given.  An "open" case (one lab of each kind alone on open ground) gives the baseline.
--   PHASE 2 (production): the T1 / T2 ground labs build their unit on REPEAT with the same goal as rally and every nano GUARDs its nearest lab,
--     for PROD_S; same exit / stuck rules from the frame a unit finished.
-- Rows: [PATH] {case, phase, lab, key, x, z, unit, made, exited, stuck, slow, med_s, max_s, bfs} (slow = still inside after STUCK_S but moving) -- bfs = what spine_grid.DoorPaths predicted.
--       [PATHSAY] text.  The game quits by itself.

function widget:GetInfo()
    return { name = "Combat Arena", desc = "forward spine pathing test (combat_arena/path_out.lua)", layer = 100, enabled = true }
end

local G = VFS.Include("LuaUI/Widgets/bar_framework/spine_grid.lua")

local UNIT_FOR = { corvp = "corlevlr", corlab = "corak", coravp = "corgol", coralab = "corsumo", corgant = "corjugg" }   -- (air labs: not tested)
local N_SPAWN, SPAWN_GAP_S, STUCK_S, GOAL_OUT, EXIT_PAD, STUCK_R = 5, 6, 60, 900, 40, 250
local PROD_S = 150
local ECO = { cormoho = 70, corafus = 9, coruwadvms = 4, coruwadves = 4 }
local ECO_AT = { [0] = { 2500, 600 }, [1] = { 9800, 600 } }

local floor, max, min = math.floor, math.max, math.min
local function Gy(x, z) return Spring.GetGroundHeight(x, z) or 0 end
local function Say(fmt, ...) Spring.Echo("[PATHSAY] " .. string.format(fmt, ...)) end
local function J(v)
    local t = type(v)
    if t == "number" then return (v ~= v or v == math.huge) and "null" or string.format("%.4g", v) end
    if t == "string" then return '"' .. v .. '"' end
    if t == "boolean" then return tostring(v) end
    if t == "table" then
        local ks = {}
        for k in pairs(v) do ks[#ks + 1] = k end
        table.sort(ks)
        local o = {}
        for _, k in ipairs(ks) do o[#o + 1] = '"' .. k .. '":' .. J(v[k]) end
        return "{" .. table.concat(o, ",") .. "}"
    end
    return "null"
end
local function Give(name, team, x, z) Spring.SendCommands(string.format("give 1 %s %d @%d,%d,%d", name, team, x, Gy(x, z), z)) end
local function Remove(list)
    if #list == 0 then return end
    Spring.SelectUnitArray(list)
    Spring.SendCommands("remove")
    Spring.SelectUnitArray({})
end

-- ── the cases (local lattice states; spine_grid.Items turns them into footprints) ──
local function T1() return { lab = "corvp", nanos = "corner" } end
local function NoLab(n) return { lab = false, nanos = n or "corner" } end
local STATES = {
    quad_t1 = { blocks = { [0] = { [0] = T1(), [1] = T1() }, [1] = { [0] = T1(), [1] = T1() } } },
    t2_swap = { blocks = { [0] = { [0] = NoLab(), [1] = NoLab() }, [1] = { [0] = T1(), [1] = T1() } }, lanes = { [0] = { [0] = "coravp" } } },
    t2_bot  = { blocks = { [0] = { [0] = NoLab("fill"), [1] = NoLab("fill") }, [1] = { [0] = T1(), [1] = T1() } }, lanes = { [0] = { [0] = "coralab" }, [1] = { [0] = "fill" } } },
    gantry  = { blocks = { [0] = { [0] = T1(), [1] = T1() }, [1] = { [0] = T1(), [1] = T1() } }, cross = { [0] = { [0] = "corgant" } } },
    gantry_fill = { blocks = { [0] = { [0] = NoLab("fill"), [1] = NoLab("fill") }, [1] = { [0] = NoLab("fill"), [1] = NoLab("fill") } },
                    cross = { [0] = { [0] = "corgant" } }, lanes = { [0] = { [0] = "fill" } } },
    chain   = { blocks = {
                    [0] = { [0] = NoLab("fill"), [1] = NoLab("fill") },
                    [1] = { [0] = T1(), [1] = T1() },
                    [2] = { [0] = NoLab("fill"), [1] = NoLab("fill") },
                    [3] = { [0] = NoLab("fill"), [1] = NoLab("fill") },
                    [4] = { [0] = T1(), [1] = T1() },
                    [5] = { [0] = T1(), [1] = T1() } },
                lanes = { [0] = { [0] = "coravp" }, [1] = { [0] = "fill" }, [3] = { [0] = "fill" }, [5] = { [0] = "fill" } },
                cross = { [2] = { [0] = "corgant" } } },
}
-- case list: name, team, spot (the lattice origin), source
local CASES = {
    { name = "open",         team = 0, x = 1500,  z = 3000 },
    { name = "quad_t1",      team = 0, x = 4000,  z = 3000 },
    { name = "t2_swap",      team = 0, x = 6500,  z = 3000 },
    { name = "t2_bot",       team = 0, x = 9000,  z = 3000 },
    { name = "gantry",       team = 1, x = 1500,  z = 7300 },
    { name = "gantry_fill",  team = 1, x = 4000,  z = 7300 },
    { name = "chain",        team = 1, x = 6500,  z = 6300 },
    { name = "demonstrative", team = 1, x = 10000, z = 7300 },
}

-- the "open" case: one lab of each ground kind, far apart, nothing round them
local function OpenItems()
    return {
        { n = "corvp", u = 0, v = -900, half = 48, lab = true, key = "open_corvp" },
        { n = "coravp", u = 0, v = 0, half = 72, lab = true, key = "open_coravp" },
        { n = "corgant", u = 0, v = 900, half = 96, lab = true, key = "open_corgant" },
    }
end
local function DemoItems()
    local bp = VFS.Include("LuaUI/Widgets/blueprints/general/Demonstrative.lua")
    local out, seen = {}, {}
    local HALF = { corhllt = 16, corvipe = 24, corflak = 24, corscreamer = 32 }
    for _, e in ipairs(bp.layout) do
        local k = e.n .. "@" .. e.x .. "," .. e.z
        if not seen[k] then           -- (the file has one nano twice)
            seen[k] = true
            local half = HALF[e.n] or G.Half(e.n)
            out[#out + 1] = { n = e.n, u = e.z, v = e.x, half = half, lab = UNIT_FOR[e.n] ~= nil or e.n == "coraap", key = k }
        end
    end
    return out
end

local cases = {}         -- built at frame 15
local units = {}         -- [uid] = { case, lab (key), t0, phase }
local labStat = {}       -- [caseName .. "/" .. key .. "/" .. phase] = { made, exited, stuck, times = {} , ...}
local phase, phaseF = "setup", 0
local done = false

local function Stat(c, it, ph)
    local k = c.name .. "/" .. it.key .. "/" .. ph
    local s = labStat[k]
    if not s then
        s = { case = c.name, key = it.key, lab = it.n, phase = ph, made = 0, exited = 0, stuck = 0, times = {}, x = floor(it.wx), z = floor(it.wz),
              unit = UNIT_FOR[it.n], bfs = c.bfs[it.key] }
        labStat[k] = s
    end
    return s
end

local function Build(c)
    local items
    if c.name == "open" then items = OpenItems()
    elseif c.name == "demonstrative" then items = DemoItems()
    else items = G.Items(G.New { ox = 0, oz = 0, dx = 0, dz = 1 }, STATES[c.name]) end
    local _, bfs = G.DoorPaths(items)
    c.items, c.bfs = items, bfs
    local u0, u1, v0, v1 = 1e18, -1e18, 1e18, -1e18
    for _, it in ipairs(items) do
        it.wx, it.wz = c.x + it.v, c.z + it.u          -- grid dx=0,dz=1: u = +z, v = +x (spine_grid.New's default across axis)
        u0, u1 = min(u0, it.wz - it.half), max(u1, it.wz + it.half)
        v0, v1 = min(v0, it.wx - it.half), max(v1, it.wx + it.half)
        Give(it.n, c.team, it.wx, it.wz)
    end
    c.box = { x0 = v0 - EXIT_PAD, x1 = v1 + EXIT_PAD, z0 = u0 - EXIT_PAD, z1 = u1 + EXIT_PAD }
    c.goal = { (v0 + v1) / 2, u1 + GOAL_OUT }
    local clashes = (c.name ~= "demonstrative" and c.name ~= "open") and #G.Clashes(items) or 0
    Say("case %s: %d items at (%d, %d), box %d..%d x %d..%d, clashes %d", c.name, #items, c.x, c.z, c.box.x0, c.box.x1, c.box.z0, c.box.z1, clashes)
end

local function Inside(c, x, z) return x > c.box.x0 and x < c.box.x1 and z > c.box.z0 and z < c.box.z1 end

local function MoveOut(uid, c)
    Spring.GiveOrderToUnit(uid, CMD.MOVE, { c.goal[1], Gy(c.goal[1], c.goal[2]), c.goal[2] }, 0)
end

-- PHASE 1: /give a unit in the lab's yard (just inside its door), then MOVE it out.  Units are tracked by spot: a /give returns no id, so
-- each is found by UnitCreated within 4 frames of the give near the spot.
local pendingGive = {}   -- list of { c, it, x, z, f }
local function DoorGive(c, it, f)
    local name = UNIT_FOR[it.n]
    local ud = name and UnitDefNames[name]
    if not ud then return end
    local uh = max(ud.xsize or 2, ud.zsize or 2) * 4
    local x, z = it.wx, it.wz + it.half - uh - 8
    Give(name, c.team, x, z)
    pendingGive[#pendingGive + 1] = { c = c, it = it, x = x, z = z, f = f }
end

local labsByID = {}      -- phase 2: [labUnitID] = { c, it }
local function StartProduction(f)
    for _, c in ipairs(cases) do
        local mine = Spring.GetUnitsInRectangle(c.box.x0, c.box.z0, c.box.x1, c.box.z1, c.team) or {}
        local labs, nanos = {}, {}
        for _, uid in ipairs(mine) do
            local d = UnitDefs[Spring.GetUnitDefID(uid)]
            if d and d.isFactory then
                local x, _, z = Spring.GetUnitPosition(uid)
                for _, it in ipairs(c.items) do
                    if it.lab and math.abs(it.wx - x) < 24 and math.abs(it.wz - z) < 24 then
                        local un = UNIT_FOR[it.n]
                        if un and it.n ~= "corgant" and UnitDefNames[un] then
                            labs[#labs + 1] = uid
                            labsByID[uid] = { c = c, it = it }
                            Spring.GiveOrderToUnit(uid, CMD.REPEAT, { 1 }, 0)
                            Spring.GiveOrderToUnit(uid, CMD.MOVE, { c.goal[1], Gy(c.goal[1], c.goal[2]), c.goal[2] }, 0)
                            for _ = 1, 3 do Spring.GiveOrderToUnit(uid, -UnitDefNames[un].id, {}, 0) end
                        end
                    end
                end
            elseif d and d.isBuilder and not d.canMove then
                nanos[#nanos + 1] = uid
            end
        end
        for _, n in ipairs(nanos) do
            local nx, _, nz = Spring.GetUnitPosition(n)
            local best, bd
            for _, lab in ipairs(labs) do
                local lx, _, lz = Spring.GetUnitPosition(lab)
                local d2 = (lx - nx) ^ 2 + (lz - nz) ^ 2
                if d2 < 400 * 400 and (not bd or d2 < bd) then best, bd = lab, d2 end
            end
            if best then Spring.GiveOrderToUnit(n, CMD.GUARD, { best }, 0) end
        end
    end
end

local function Report()
    local keys = {}
    for k in pairs(labStat) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
        local s = labStat[k]
        table.sort(s.times)
        local med = #s.times > 0 and s.times[floor((#s.times + 1) / 2)] or -1
        local mx = #s.times > 0 and s.times[#s.times] or -1
        Spring.Echo("[PATH] " .. J({ case = s.case, phase = s.phase, lab = s.lab, key = s.key, x = s.x, z = s.z, unit = s.unit or "",
            made = s.made, exited = s.exited, stuck = s.stuck, slow = s.slow or 0, med_s = med, max_s = mx, bfs = s.bfs == true }))
    end
end

function widget:GameFrame(f)
    if done then return end
    if f == 10 then Remove(Spring.GetAllUnits() or {}); return end
    if f == 15 then
        for team = 0, 1 do
            local ex, ez = ECO_AT[team][1], ECO_AT[team][2]
            local k = 0
            for _, name in ipairs({ "corafus", "coruwadvms", "coruwadves", "cormoho" }) do
                for _ = 1, ECO[name] or 0 do
                    local col, row = k % 14, floor(k / 14)
                    Give(name, team, ex + (col - 6.5) * 112, ez + row * 112)
                    k = k + 1
                end
            end
        end
        for _, c in ipairs(CASES) do
            local cc = { name = c.name, team = c.team, x = c.x, z = c.z }
            cases[#cases + 1] = cc
            Build(cc)
        end
        return
    end
    if f == 120 then phase, phaseF = "door", f; Say("phase door at frame %d", f) end
    if phase == "door" then
        local k = f - phaseF
        if k % (SPAWN_GAP_S * 30) == 0 and k / (SPAWN_GAP_S * 30) < N_SPAWN then
            for _, c in ipairs(cases) do
                for _, it in ipairs(c.items) do if it.lab and UNIT_FOR[it.n] then DoorGive(c, it, f) end end
            end
        end
        if k >= N_SPAWN * SPAWN_GAP_S * 30 + (3 * STUCK_S + 10) * 30 then
            -- stuck ones from phase 1 are removed before production
            local gone = {}
            for uid, u in pairs(units) do
                if u.phase == "door" then
                    if not u.counted then Stat(u.c, u.it, "door").stuck = Stat(u.c, u.it, "door").stuck + 1 end
                    gone[#gone + 1] = uid; units[uid] = nil
                end
            end
            Remove(gone)
            phase, phaseF = "prod", f
            StartProduction(f)
            Say("phase prod at frame %d", f)
        end
    end
    if phase == "prod" and f - phaseF >= PROD_S * 30 then
        local gone = {}
        for uid, u in pairs(units) do
            if u.t0 and not u.counted and f - u.t0 >= STUCK_S * 30 then
                local s = Stat(u.c, u.it, u.phase); s.stuck = s.stuck + 1
            end
            gone[#gone + 1] = uid
        end
        Report()
        done = true
        Say("DONE at frame %d", f)
        Spring.SendCommands("quitforce")
        return
    end
    -- exits / stuck, every 10 frames
    if f % 10 == 0 then
        local gone = {}
        for uid, u in pairs(units) do
            local x, _, z = Spring.GetUnitPosition(uid)
            if not x then units[uid] = nil
            elseif u.t0 and not u.counted then
                if not Inside(u.c, x, z) then
                    local s = Stat(u.c, u.it, u.phase)
                    s.exited = s.exited + 1
                    s.times[#s.times + 1] = (f - u.t0) / 30
                    u.counted = true
                    gone[#gone + 1] = uid; units[uid] = nil
                elseif f - u.t0 >= STUCK_S * 30 and not u.slow then
                    -- the tracker's stuck rule: still within STUCK_R of where it started.  A unit further on is only slow (a long chain)
                    local sx, sz = u.sx or x, u.sz or z
                    local s = Stat(u.c, u.it, u.phase)
                    if (x - sx) ^ 2 + (z - sz) ^ 2 < STUCK_R * STUCK_R then
                        s.stuck = s.stuck + 1
                        u.counted = true
                        gone[#gone + 1] = uid; units[uid] = nil
                    else
                        s.slow = (s.slow or 0) + 1
                        u.slow = true
                    end
                elseif u.slow and f - u.t0 >= 3 * STUCK_S * 30 then
                    local s = Stat(u.c, u.it, u.phase)
                    s.stuck = s.stuck + 1
                    u.counted = true
                    gone[#gone + 1] = uid; units[uid] = nil
                end
            end
        end
        Remove(gone)
    end
end

function widget:UnitCreated(uid, defID, team, builderID)
    if builderID and labsByID[builderID] then
        local L = labsByID[builderID]
        units[uid] = { c = L.c, it = L.it, phase = "prod" }
        Stat(L.c, L.it, "prod").made = Stat(L.c, L.it, "prod").made + 1
        return
    end
    if phase == "door" and not builderID then
        local x, _, z = Spring.GetUnitPosition(uid)
        if not x then return end
        for i, p in ipairs(pendingGive) do
            if math.abs(p.x - x) < 40 and math.abs(p.z - z) < 40 and UnitDefNames[UNIT_FOR[p.it.n]] and UnitDefNames[UNIT_FOR[p.it.n]].id == defID then
                table.remove(pendingGive, i)
                units[uid] = { c = p.c, it = p.it, phase = "door", t0 = Spring.GetGameFrame(), sx = x, sz = z }
                local s = Stat(p.c, p.it, "door"); s.made = s.made + 1
                MoveOut(uid, p.c)
                return
            end
        end
    end
end

function widget:UnitFinished(uid, defID, team)
    local u = units[uid]
    if u and u.phase == "prod" and not u.t0 then
        u.t0 = Spring.GetGameFrame()
        local x, _, z = Spring.GetUnitPosition(uid)
        u.sx, u.sz = x, z
    end
end
