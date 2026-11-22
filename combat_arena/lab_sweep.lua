-- combat_arena/lab_sweep.lua -- real-engine lab throughput sweep (user 2026-11-22, KPF 27 / KPF 44):
-- "give a team a bunch of mexes and afus and then create different set ups to find a reasonable utilization number.  Give 1 lab with X nanos
-- around it, 5, 10, 15, 20 ect.  Then 2 air labs with X nanos around them ... put the lab on repeat for the unit and test how well adding more
-- nanos scales ... check the unit bp and speed and nano lab ratio.  Make sure to self d the units so they don't slow the sim down."
--
-- Run:  python combat_arena.py spike --referee combat_arena/lab_sweep.lua      (or python lab_sweep.py, which also writes the table)
-- One spectator game (cheat + godmode, both teams' "bots" are no-ops).  The commanders are removed at frame 10; each team then gets its own eco
-- (ECO: T2 mexes, advanced fusions, storage) far from its test spot.  Team 0 runs the ONE-lab setups, team 1 the TWO-lab setups, at the same
-- time, one setup after another:
--   spawn the lab(s) + N nano turrets in rings round them (never in a ground lab's exit lane), every nano GUARDs its nearest lab, the lab
--   builds the unit on REPEAT with a rally point RALLY elmos out; a finished unit is removed (/remove: no wreck, no explosion) once it is
--   CLEAR_R from its lab or CLEAR_S after it finished -- so the time a unit needs to roll / fly off the pad still counts;
--   WARM_S warm-up, then units finished in MEASURE_S are counted; then everything of the setup is removed and the next starts.
-- Rows ([LABS] + JSON): unit, lab, labs, nanos, nano_bp, lab_bp, bp_per_lab, build_time, speed, size, n (finished in the window, all labs),
--   secs, s_per_unit (per lab), bp_s (build_time / bp_per_lab: the time if only build power limited), util (bp_s / s_per_unit),
--   stall_m / stall_e (share of the window with that resource under 2% of storage: a stalled row is not a valid measure), m_inc, e_inc.
-- [LABSAY] text lines.

function widget:GetInfo()
    return { name = "Combat Arena", desc = "lab throughput sweep (combat_arena.py spike)", layer = 100, enabled = true }
end

local UNITS = {                  -- lab : unit (the T2 air lab first: KPF 27)
    { lab = "coraap", unit = "corvamp" },     -- T2 air lab, T2 fighter
    { lab = "corap",  unit = "corveng" },     -- T1 air lab, T1 fighter
    { lab = "corvp",  unit = "corgator" },    -- T1 vehicle plant, Incisor
    { lab = "coravp", unit = "correap" },     -- T2 vehicle plant, Tiger
}
local NANOS = { 0, 2, 5, 10, 15, 20, 25, 30, 40, 50 }
local NANO = "cornanotc"
local WARM_S, MEASURE_S, SETTLE_F = 15, 45, 45
local RALLY, CLEAR_R, CLEAR_S = 900, 450, 20
local ECO = { cormoho = 70, corafus = 9, cormmkr = 0, coruwadvms = 4, coruwadves = 4 }
local SPOT = { [0] = { 3000, 6144 }, [1] = { 9300, 6144 } }       -- test spots
local ECO_AT = { [0] = { 3000, 1800 }, [1] = { 9300, 1800 } }    -- eco blocks, far from the spots

local floor, sqrt, max, min = math.floor, math.sqrt, math.max, math.min
local function Gy(x, z) return Spring.GetGroundHeight(x, z) or 0 end
local function Say(fmt, ...) Spring.Echo("[LABSAY] " .. string.format(fmt, ...)) end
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

-- the setups: team 0 one lab each, team 1 two labs each, the same unit / nano lists
local queues = { [0] = {}, [1] = {} }
for _, u in ipairs(UNITS) do
    for _, n in ipairs(NANOS) do
        queues[0][#queues[0] + 1] = { lab = u.lab, unit = u.unit, labs = 1, nanos = n }
        queues[1][#queues[1] + 1] = { lab = u.lab, unit = u.unit, labs = 2, nanos = n }
    end
end

local st = { [0] = { qi = 0, state = "wait" }, [1] = { qi = 0, state = "wait" } }
local born = {}          -- [uid] = { f, lab }  units our labs made
local finished = false

-- nano spots round the lab(s): square rings, 56 apart, outside the labs' footprints, out of a ground lab's exit lane, within reach of a lab
local function NanoSpots(labXs, lz, half, ground, reach, n)
    local out, used = {}, {}
    local x0, x1 = labXs[1] - half, labXs[#labXs] + half
    for ring = 1, 12 do
        local m = 16 + 56 * ring
        for gx = floor((x0 - m) / 56), floor((x1 + m) / 56) + 1 do
            for gz = floor((lz - half - m) / 56), floor((lz + half + m) / 56) + 1 do
                local x, z = gx * 56 + 28, gz * 56 + 28
                local key = gx .. ":" .. gz
                local inLab, inLane, near = false, false, false
                for _, lx in ipairs(labXs) do
                    if math.abs(x - lx) < half + 32 and math.abs(z - lz) < half + 32 then inLab = true end
                    if ground and math.abs(x - lx) < half and z > lz then inLane = true end
                    if sqrt((x - lx) ^ 2 + (z - lz) ^ 2) <= reach then near = true end
                end
                if not used[key] and not inLab and not inLane and near then
                    used[key] = true
                    out[#out + 1] = { x = x, z = z, d = sqrt((x - (x0 + x1) / 2) ^ 2 + (z - lz) ^ 2) }
                end
            end
        end
        if #out >= n * 1.5 + 8 then break end
    end
    table.sort(out, function(a, b) if a.d ~= b.d then return a.d < b.d end; if a.x ~= b.x then return a.x < b.x end; return a.z < b.z end)
    local pick = {}
    for i = 1, min(n, #out) do pick[i] = out[i] end
    return pick, #out
end

local function Start(team, f)
    local s = st[team]
    s.qi = s.qi + 1
    local sc = queues[team][s.qi]
    if not sc then s.state = "done"; return end
    local ld, ud, nd = UnitDefNames[sc.lab], UnitDefNames[sc.unit], UnitDefNames[NANO]
    if not (ld and ud and nd) then Say("team %d: skip %s/%s (no def)", team, sc.lab, sc.unit); return end
    local half = max(ld.xsize or 6, ld.zsize or 6) * 4
    local sx, sz = SPOT[team][1], SPOT[team][2]
    local labXs = {}
    if sc.labs == 1 then labXs = { sx } else labXs = { sx - half - 24, sx + half + 24 } end
    local ground = not ld.canFly and not (ud.canFly)
    local reach = (nd.buildDistance or 400) + half * 0.7
    local spots, room = NanoSpots(labXs, sz, half, ground, reach, sc.nanos)
    for _, lx in ipairs(labXs) do Give(sc.lab, team, lx, sz) end
    for _, p in ipairs(spots) do Give(NANO, team, p.x, p.z) end
    s.sc, s.t0, s.state, s.labXs, s.lz, s.room = sc, f, "settle", labXs, sz, room
    s.n, s.stM, s.stE, s.samples, s.mInc, s.eInc = 0, 0, 0, 0, 0, 0
    s.placed = #spots
end

local function Mine(team)
    local s = st[team]
    local out = {}
    for _, uid in ipairs(Spring.GetUnitsInCylinder(SPOT[team][1], SPOT[team][2], 1500, team) or {}) do out[#out + 1] = uid end
    return out
end

local function Setup(team, f)
    local s = st[team]
    local sc = s.sc
    local ld, ud, nd = UnitDefNames[sc.lab], UnitDefNames[sc.unit], UnitDefNames[NANO]
    s.labs, s.nanoIDs = {}, {}
    for _, uid in ipairs(Mine(team)) do
        local d = Spring.GetUnitDefID(uid)
        if d == ld.id then s.labs[#s.labs + 1] = uid elseif d == nd.id then s.nanoIDs[#s.nanoIDs + 1] = uid end
    end
    table.sort(s.labs)
    for _, lab in ipairs(s.labs) do
        local lx, _, lz = Spring.GetUnitPosition(lab)
        Spring.GiveOrderToUnit(lab, CMD.REPEAT, { 1 }, 0)
        Spring.GiveOrderToUnit(lab, CMD.MOVE, { lx, Gy(lx, lz + RALLY), lz + RALLY }, 0)    -- the rally point
        for _ = 1, 5 do Spring.GiveOrderToUnit(lab, -ud.id, {}, 0) end
    end
    for _, n in ipairs(s.nanoIDs) do
        local nx, _, nz = Spring.GetUnitPosition(n)
        local best, bd
        for _, lab in ipairs(s.labs) do
            local lx, _, lz = Spring.GetUnitPosition(lab)
            local d = (lx - nx) ^ 2 + (lz - nz) ^ 2
            if not bd or d < bd then best, bd = lab, d end
        end
        if best then Spring.GiveOrderToUnit(n, CMD.GUARD, { best }, 0) end
    end
end

local function Finish(team, f)
    local s = st[team]
    local sc = s.sc
    local ld, ud, nd = UnitDefNames[sc.lab], UnitDefNames[sc.unit], UnitDefNames[NANO]
    local labBP = (ld.buildSpeed or 0)
    local nanoBP = #s.nanoIDs * (nd.buildSpeed or 0)
    local nl = max(1, #s.labs)
    local bpPer = labBP + nanoBP / nl
    local secs = MEASURE_S
    local spu = s.n > 0 and secs * nl / s.n or nil
    local bpS = (ud.buildTime or 0) / bpPer
    local p = max(1, s.samples)
    Spring.Echo("[LABS] " .. J({
        unit = sc.unit, lab = sc.lab, labs = #s.labs, nanos = #s.nanoIDs, want_nanos = sc.nanos, room = s.room,
        nano_bp = nanoBP, lab_bp = labBP, bp_per_lab = bpPer, build_time = ud.buildTime or 0, speed = ud.speed or 0,
        size = max(ud.xsize or 0, ud.zsize or 0) * 8, metal = ud.metalCost or 0, energy = ud.energyCost or 0,
        n = s.n, secs = secs, s_per_unit = spu or -1, bp_s = bpS, util = spu and min(1, bpS / spu) or 0,
        stall_m = s.stM / p, stall_e = s.stE / p, m_inc = s.mInc / p, e_inc = s.eInc / p }))
    Remove(Mine(team))
    for uid, b in pairs(born) do if b.team == team then born[uid] = nil end end
    s.state, s.t0 = "gap", f
end

function widget:GameFrame(f)
    if finished then return end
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
        return
    end
    if f == 300 then
        for team = 0, 1 do
            local m, ms, _, mi = Spring.GetTeamResources(team, "metal")
            local e, es, _, ei = Spring.GetTeamResources(team, "energy")
            Say("team %d eco: metal %.0f/%.0f +%.1f/s, energy %.0f/%.0f +%.0f/s", team, m or 0, ms or 0, mi or 0, e or 0, es or 0, ei or 0)
            st[team].state = "gap"; st[team].t0 = f
        end
        return
    end
    if f < 300 then return end
    local busy = false
    for team = 0, 1 do
        local s = st[team]
        if s.state == "gap" and f - s.t0 >= 60 then Start(team, f)
        elseif s.state == "settle" and f - s.t0 >= SETTLE_F then
            Setup(team, f); s.state, s.t0 = "warm", f
        elseif s.state == "warm" and f - s.t0 >= WARM_S * 30 then
            s.state, s.t0, s.n = "measure", f, 0
        elseif s.state == "measure" then
            if f % 30 == 0 then
                local m, ms, _, mi = Spring.GetTeamResources(team, "metal")
                local e, es, _, ei = Spring.GetTeamResources(team, "energy")
                s.samples = s.samples + 1
                if (m or 0) < 0.02 * (ms or 1) then s.stM = s.stM + 1 end
                if (e or 0) < 0.02 * (es or 1) then s.stE = s.stE + 1 end
                s.mInc, s.eInc = s.mInc + (mi or 0), s.eInc + (ei or 0)
            end
            if f - s.t0 >= MEASURE_S * 30 then Finish(team, f) end
        end
        if s.state ~= "done" then busy = true end
    end
    -- remove units that left the pad
    if f % 15 == 0 then
        local gone = {}
        for uid, b in pairs(born) do
            local x, _, z = Spring.GetUnitPosition(uid)
            if not x then born[uid] = nil
            elseif b.fin then
                local lx, _, lz = Spring.GetUnitPosition(b.lab)
                if not lx or (x - lx) ^ 2 + (z - lz) ^ 2 > CLEAR_R ^ 2 or f - b.fin > CLEAR_S * 30 then gone[#gone + 1] = uid; born[uid] = nil end
            end
        end
        Remove(gone)
    end
    if f % 1800 == 0 then Say("frame %d: team 0 setup %d/%d, team 1 setup %d/%d", f, st[0].qi, #queues[0], st[1].qi, #queues[1]) end
    if not busy then
        finished = true
        Say("DONE at frame %d", f)
        Spring.SendCommands("quitforce")
    end
end

function widget:UnitCreated(uid, defID, team, builderID)
    if builderID and (team == 0 or team == 1) then
        local s = st[team]
        for _, lab in ipairs(s.labs or {}) do
            if lab == builderID then born[uid] = { lab = lab, team = team }; break end
        end
    end
end

function widget:UnitFinished(uid, defID, team)
    local b = born[uid]
    if not b then return end
    b.fin = Spring.GetGameFrame()
    local s = st[team]
    if s.state == "measure" then s.n = s.n + 1 end
end
