-- combat_arena/sead.lua -- SEAD group controller for the arena's `--set sead` (combat_arena.py inlines this file into referee.lua as
-- `local SEAD = (function() <this file> end)()`, so it sees the referee's locals: Info, Gy, J, Say).
--
-- Side a = Stilettos (armstil, EMP bombers) + Blizzards (armpnix, strategic bombers) + 2 T2 air scouts (armawac, radar plane); side b = a flak block.
-- Phases:
--   scout   the scouts orbit just outside flak range on both flanks; a flak is "found" once side a has had it in LOS
--           or radar (GetUnitLosState raw bits 1 / 2 / 4: a radar dot of a building is its position).  If some are still unseen after SCOUT_DIVE_S one scout flies across the block.  The
--           strike starts when all are found or after SCOUT_MAX_S.  Bombers wait on the ground at the spawn.
--   strike  waves.  A wave = a set of planes, a pass direction along x, a lattice of entry points (lateral spacing D = 1.15 r sqrt2 for
--           flak AoE radius r: no circle of radius r covers 3 lattice points) at the edge of flak range, and an arrival frame.  Each
--           plane goes to a hold point LEAD_S of its own speed behind its entry point (faster planes start further back) and is
--           released, with one straight MOVE, when its straight-line time to the entry point matches the wave's arrival frame and its
--           heading is within TURN of the bearing (the 120-degree arc).  No corrections in flight.
--           Stilettos: ATTACK their assigned flak at the entry point; after the drop they fly straight on, out the far side.
--           Blizzards: arrive BLIZ_LAG_S after the Stilettos; at the entry point they ATTACK the stunned flak with the most stun left in
--           their lane's column (a carpet along x covers the column), else any stunned flak ahead, else fly through.
--           Planes past the far side are "ready"; a new wave is planned from that side once enough are ready (and reloaded).
--   Every turn order keeps the goal inside +-TURN of the plane's heading (a wider goal becomes a waypoint on an arc).
-- A `fight` control scenario runs passively: the referee's Level 1 FIGHT drives it, this file only measures.
-- Measures (row.sead): flak found / killed, time to kill all, losses by type and phase, hits per flak shot (formation check), stun
-- cover, drops, arrival spread per wave.
local M = {}
local sqrt, abs, floor, ceil, max, min = math.sqrt, math.abs, math.floor, math.ceil, math.max, math.min
local atan2, cos, sin, pi = math.atan2, math.cos, math.sin, math.pi
local SCOUT, STIL, BLIZ = "armawac", "armstil", "armpnix"   -- armawac = T2 radar plane
local TICK = 5
local LEAD_S = 8             -- straight run from the hold point to the entry point
local BLIZ_LAG_S = 3         -- Blizzards arrive this long after the Stilettos
local TURN = 60 * pi / 180   -- orders stay inside +-60 degrees of the heading
local SCOUT_DIVE_S, SCOUT_MAX_S = 40, 60
local MIN_D = 140            -- lattice spacing floor (elmos)
local RACE_LEN = 1000
local ORBIT = true            -- orbit-strike while the block is suppressed
local SUPPRESS_FRAC = 0.15
local ORBIT_R = 900
local EXIT_OUT = 1300         -- exit point this far past flak range (planes circle there while they reload)
local BLIZ_PICK_R = 1250      -- a hunting Blizzard commits to a stunned flak this close
local ARR_SLACK_S = 18        -- after arming: time for a circling plane to come round to its entry bearing
local FORM_R, FORM_FRAC, FORM_MAX_S = 600, 0.9, 45
local REL_ARC = 30 * pi / 180   -- release only when the heading is this close to the bearing to the entry point
local DEBUG_DMG = 0           -- echo the first few plane-damage callins (argument check)
local READY_FRAC, READY_WAIT_S = 0.6, 15
local VTOL = Game and Game.armorTypes and (Game.armorTypes.vtol or Game.armorTypes.VTOL)

local ClusterShots           -- defined below M.Damaged
local cellState = {}         -- [cell index] = S
local byUid = {}             -- [uid] = { S = S, p = plane } | { S = S, flak = rec }
local factsSaid = false

local function Pos(uid) local x, _, z = Spring.GetUnitPosition(uid); return x, z end
local function Alive(uid) return Spring.GetUnitDefID(uid) ~= nil and not Spring.GetUnitIsDead(uid) end
local function Heading(uid)
    local vx, _, vz = Spring.GetUnitVelocity(uid)
    if vx and vx * vx + vz * vz > 0.01 then
        local l = sqrt(vx * vx + vz * vz)
        return vx / l, vz / l
    end
    local h = Spring.GetUnitHeading(uid)
    if h then local a = h / 32768 * pi; return sin(a), cos(a) end
    return 1, 0
end
local function Angle(hx, hz, bx, bz)   -- signed angle from heading h to direction b
    return atan2(hx * bz - hz * bx, hx * bx + hz * bz)
end

-- ---- engine facts --------------------------------------------------------------------------------------------------------
local function Weapons(name)
    local ud = UnitDefNames[name]
    local out = {}
    if not ud then return out end
    for i, w in ipairs(ud.weapons or {}) do
        local wd = w.weaponDef and WeaponDefs[w.weaponDef]
        if wd then
            local dm = wd.damages or {}
            local only = w.onlyTargets or {}
            out[#out + 1] = { idx = i, id = wd.id, name = wd.name, type = wd.type, range = wd.range or 0, aoe = wd.damageAreaOfEffect or 0,
                reload = wd.reload or 0, salvo = wd.salvoSize or 1, proj = wd.projectiles or 1, para = wd.paralyzer and true or false,
                para_time = dm.paralyzeDamageTime, dmg = dm.default or dm[0] or 0, dmg_vtol = VTOL and dm[VTOL] or nil,
                edge = wd.edgeEffectiveness, air = (only.vtol or not (only.surface or only.notair)) and true or false }
        end
    end
    return out
end

local function UnitFacts(name)
    local ud = UnitDefNames[name]
    if not ud then return nil end
    return { name = name, human = ud.humanName, hp = ud.health, speed = ud.speed, turn = ud.turnRate, sight = ud.sightDistance or ud.losRadius,
             meq = Info(ud.id).cost, weapons = Weapons(name) }
end

local function Facts(flakName)
    local F = { flak = UnitFacts(flakName), stil = UnitFacts(STIL), bliz = UnitFacts(BLIZ), scout = UnitFacts(SCOUT) }
    -- the flak's AA weapon: the air-hitting weapon with the largest AoE
    local aa
    for _, w in ipairs(F.flak.weapons) do
        if w.air and not w.para and (not aa or w.aoe > aa.aoe) then aa = w end
    end
    F.flak_range, F.flak_r = aa and aa.range or 800, (aa and aa.aoe or 100) / 2
    F.flak_wid = aa and aa.id
    for _, w in ipairs(F.stil.weapons) do if w.para and not F.stil_w then F.stil_w = w end end
    for _, w in ipairs(F.bliz.weapons) do if w.dmg > 0 and (not F.bliz_w or w.dmg > F.bliz_w.dmg) then F.bliz_w = w end end
    local sw = F.stil_w or {}
    F.emp_one_shot = (sw.dmg or 0) >= (F.flak.hp or 1e9)
    F.emp_ratio = (sw.dmg or 0) / max(1, F.flak.hp or 1)
    F.D_aoe = 1.15 * F.flak_r * sqrt(2)          -- no flak burst covers 3 planes
    F.D = max(F.D_aoe, MIN_D)                    -- but planes cannot fly closer than MIN_D
    return F
end

-- ---- stun ----------------------------------------------------------------------------------------------------------------
local function StunLeft(S, uid)
    local _, mhp, para = Spring.GetUnitHealth(uid)
    if not mhp or not para or para <= mhp then return 0 end
    return (para - mhp) / S.decay
end

-- ---- orders --------------------------------------------------------------------------------------------------------------
local function ClampCell(S, x, z)
    local c = S.c
    return max(c.x0 + 400, min(c.x1 - 400, x)), max(c.z0 + 400, min(c.z1 - 400, z))
end

local function Move(uid, x, z, shift)
    Spring.GiveOrderToUnit(uid, CMD.MOVE, { x, Gy(x, z), z }, shift and { "shift" } or {})
end

-- MOVE toward (gx, gz) inside the +-TURN arc of the heading; a goal outside it becomes a waypoint 2 s of speed along the arc edge
local function Steer(S, p, gx, gz)
    local x, z = Pos(p.uid)
    if not x then return end
    gx, gz = ClampCell(S, gx, gz)
    local hx, hz = Heading(p.uid)
    local bx, bz = gx - x, gz - z
    local bl = sqrt(bx * bx + bz * bz)
    if bl < 1 then return end
    local ang = Angle(hx, hz, bx / bl, bz / bl)
    if abs(ang) <= TURN then
        Move(p.uid, gx, gz)
        p.turning = false
    else
        local a = (ang > 0 and 1 or -1) * TURN
        local wx, wz = hx * cos(a) - hz * sin(a), hx * sin(a) + hz * cos(a)
        local L = max(300, p.v * 2)
        local tx, tz = ClampCell(S, x + wx * L, z + wz * L)
        Move(p.uid, tx, tz)
        p.turning = true
    end
end

-- ---- geometry --------------------------------------------------------------------------------------------------------------
local function Block(S)
    local xmin, xmax, zmin, zmax = 1e9, -1e9, 1e9, -1e9
    local n = 0
    for _, r in ipairs(S.flak) do
        if Alive(r.uid) then
            xmin, xmax, zmin, zmax = min(xmin, r.x), max(xmax, r.x), min(zmin, r.z), max(zmax, r.z)
            n = n + 1
        end
    end
    if n == 0 then return nil end
    return { xmin = xmin, xmax = xmax, zmin = zmin, zmax = zmax, cx = (xmin + xmax) / 2, cz = (zmin + zmax) / 2 }
end

-- entry point x for lattice row j of a pass in direction pd (+1 = toward +x)
local function EntryX(S, B, pd, j)
    local edge = S.F.flak_range + 100
    if pd > 0 then return B.xmin - edge - j * S.F.D * 1.0 end
    return B.xmax + edge + j * S.F.D * 1.0
end

local function TReach(S, p, hx, hz)   -- seconds from now to the hold point then the entry point (straight + a rough turn)
    local x, z = Pos(p.uid)
    if not x then return 0 end
    local dx, dz = hx - x, hz - z
    local d = sqrt(dx * dx + dz * dz)
    local ax, az = Heading(p.uid)
    local turn = d > 1 and abs(Angle(ax, az, dx / d, dz / d)) / pi * 6 or 0
    return d / max(1, p.v) + turn + LEAD_S
end

-- ---- waves -------------------------------------------------------------------------------------------------------------------
local function Columns(S)
    -- distinct flak z values (the block's columns), each with its alive flak
    local cols = {}
    local tol = (S.spacing or 200) / 2
    for _, r in ipairs(S.flak) do
        if Alive(r.uid) then
            local hit
            for _, col in ipairs(cols) do if abs(col.z - r.z) < tol then hit = col end end
            if not hit then hit = { z = r.z, flak = {} }; cols[#cols + 1] = hit end
            hit.flak[#hit.flak + 1] = r
        end
    end
    table.sort(cols, function(a, b) return a.z < b.z end)
    return cols
end

local function NewWave(S, kind, pd, f)
    S.waves = S.waves + 1
    local w = { id = S.waves, kind = kind, pd = pd, f = f, planes = {}, entries = {} }
    S.waveList[#S.waveList + 1] = w
    return w
end

-- Stiletto wave: planes P, targets T (flak recs, one per plane, may repeat), pass direction pd
local function PlanStil(S, w, P, T, B)
    local n = #P
    local D = S.F.D
    local ncol = max(1, floor((B.zmax - B.zmin + 2 * D) / D) + 1)
    ncol = min(ncol, n)
    local nrow = ceil(n / ncol)
    local slots = {}
    for j = 0, nrow - 1 do
        for i = 1, ncol do
            if #slots < n then slots[#slots + 1] = { z = B.cz + (i - (ncol + 1) / 2) * D, j = j } end
        end
    end
    table.sort(slots, function(a, b) if a.z ~= b.z then return a.z < b.z end return a.j < b.j end)
    table.sort(T, function(a, b)
        local za, zb = floor(a.z / 10), floor(b.z / 10)
        if za ~= zb then return za < zb end
        if a.x ~= b.x then return a.x * w.pd < b.x * w.pd end   -- front first
        return a.uid < b.uid
    end)
    -- planes: order by lateral position so neighbours get neighbouring slots (fewer crossing paths)
    table.sort(P, function(a, b) local _, az = Pos(a.uid); local _, bz = Pos(b.uid); return (az or 0) < (bz or 0) end)
    for k, p in ipairs(P) do
        local s = slots[k]
        local ex = EntryX(S, B, w.pd, s.j)
        p.E = { x = ex, z = s.z }
        p.H = { x = ex - w.pd * p.v * LEAD_S, z = s.z }
        p.H.x, p.H.z = ClampCell(S, p.H.x, p.H.z)
        p.target = T[k]
        p.wave, p.pd, p.state, p.leg = w, w.pd, "stage", nil
        p.orderF = nil
        w.planes[#w.planes + 1] = p
    end
end

-- Blizzard wave: lanes over the columns, more Blizzards to columns with more (stunned) flak; several in a column are staggered in depth
local function PlanBliz(S, w, P, B, weights)
    local cols = Columns(S)
    if #cols == 0 then return end
    local D = S.F.D
    local wsum = 0
    for i, col in ipairs(cols) do col.w = (weights and weights[i]) or #col.flak; wsum = wsum + col.w end
    -- largest-remainder split of #P over the columns
    local quota, given = {}, 0
    for i, col in ipairs(cols) do quota[i] = floor(#P * col.w / max(1e-9, wsum)); given = given + quota[i] end
    local order = {}
    for i = 1, #cols do order[i] = i end
    table.sort(order, function(a, b) return cols[a].w > cols[b].w end)
    local k = 1
    while given < #P do quota[order[k]] = quota[order[k]] + 1; given = given + 1; k = k % #cols + 1 end
    local pi_ = 1
    for i, col in ipairs(cols) do
        for j = 0, quota[i] - 1 do
            local p = P[pi_]
            pi_ = pi_ + 1
            local ex = EntryX(S, B, w.pd, j * 1.2)
            p.E = { x = ex, z = col.z }
            p.H = { x = ex - w.pd * p.v * (LEAD_S + (w.lag or 0)), z = col.z }
            p.H.x, p.H.z = ClampCell(S, p.H.x, p.H.z)
            p.col = col.z
            p.wave, p.pd, p.state, p.leg = w, w.pd, "stage", nil
            p.orderF = nil
            w.planes[#w.planes + 1] = p
        end
    end
end

-- a wave forms first (every plane to its hold point), then is armed: the arrival frame is set from where the planes are then
local function SetArrival(S, w, f)
    w.arrF, w.armBy = nil, f + FORM_MAX_S * 30
    for _, p in ipairs(w.planes) do p.arrF = 1e12 end
end

local function ArmWaves(S, f)
    for _, w in ipairs(S.waveList) do
        if not w.arrF and not w.leader then
            local group = { w }
            if w.partner then group[2] = w.partner end
            local n, near = 0, 0
            for _, g in ipairs(group) do
                for _, p in ipairs(g.planes) do
                    if Alive(p.uid) and p.state == "stage" then
                        n = n + 1
                        local x, z = Pos(p.uid)
                        local along = (p.H.x - x) * p.pd    -- 0 at H, RACE_LEN at the back of the racetrack
                        if x and abs(z - p.H.z) < FORM_R and along > -FORM_R and along < RACE_LEN + FORM_R then near = near + 1 end
                    end
                end
            end
            if n == 0 or near >= FORM_FRAC * n or f >= w.armBy then
                local function Arm(g, minF)
                    local worst = 0
                    for _, p in ipairs(g.planes) do
                        local x, z = Pos(p.uid)
                        if x and p.state == "stage" then worst = max(worst, sqrt((x - p.E.x) ^ 2 + (z - p.E.z) ^ 2) / max(1, p.v)) end
                    end
                    g.arrF = max(minF or 0, f + floor((worst + ARR_SLACK_S) * 30))
                    g.armF, g.formed = f, n > 0 and near / n or 0
                    for _, p in ipairs(g.planes) do p.arrF = g.arrF end
                end
                Arm(w)
                if w.partner then Arm(w.partner, w.arrF + (w.partner.lag or 0) * 30) end
            end
        end
    end
end

-- the first strike: all Stilettos + all Blizzards, Blizzards BLIZ_LAG_S behind
local function PlanShock(S, f)
    local B = Block(S)
    if not B then return end
    local pd = S.dir
    local stil, bliz = {}, {}
    for _, p in pairs(S.planes) do
        if Alive(p.uid) then
            if p.kind == "stil" then stil[#stil + 1] = p elseif p.kind == "bliz" then bliz[#bliz + 1] = p end
        end
    end
    local found = {}
    for _, r in ipairs(S.flak) do if r.found and Alive(r.uid) then found[#found + 1] = r end end
    if #found == 0 then for _, r in ipairs(S.flak) do if Alive(r.uid) then found[#found + 1] = r end end end
    -- targets: every found flak floor/ceil(N / F) times, extras (or, if N < F, the only ones) front row first
    table.sort(found, function(a, b) if a.x ~= b.x then return a.x * pd < b.x * pd end return a.uid < b.uid end)
    local T = {}
    if #stil > 0 then
        local q = floor(#stil / #found)
        for _, r in ipairs(found) do for _ = 1, q do T[#T + 1] = r end end
        local k = 1
        while #T < #stil do T[#T + 1] = found[k]; k = k + 1 end
        local w = NewWave(S, "stil", pd, f)
        PlanStil(S, w, stil, T, B)
        SetArrival(S, w, f)
        if #bliz > 0 then
            local wb = NewWave(S, "bliz", pd, f)
            wb.lag = BLIZ_LAG_S
            PlanBliz(S, wb, bliz, B)
            SetArrival(S, wb, f)
            w.partner, wb.leader = wb, w
        end
    elseif #bliz > 0 then
        local wb = NewWave(S, "bliz", pd, f)
        PlanBliz(S, wb, bliz, B)
        SetArrival(S, wb, f)
    end
    for _, p in pairs(S.planes) do if p.state == "stage" then Steer(S, p, p.H.x, p.H.z); p.orderF = f end end
end

local function Reloaded(S, p, f, within)
    local wi = (p.kind == "stil" and S.F.stil_w or S.F.bliz_w)
    wi = wi and wi.idx or 1
    local rf = Spring.GetUnitWeaponState(p.uid, wi, "reloadState")
    return not rf or rf <= f + (within or 0) * 30
end

-- later waves, from the ready pools
local function PlanFollowUps(S, f)
    local B = Block(S)
    if not B then return end
    local aliveK = { stil = 0, bliz = 0 }
    local ready = { stil = { [1] = {}, [-1] = {} }, bliz = { [1] = {}, [-1] = {} } }
    local oldest = { stil = { [1] = f, [-1] = f }, bliz = { [1] = f, [-1] = f } }
    for _, p in pairs(S.planes) do
        if p.kind ~= "scout" and Alive(p.uid) then
            aliveK[p.kind] = aliveK[p.kind] + 1
            if p.state == "ready" and Reloaded(S, p, f, 6) then
                local side = p.nextPd
                local list = ready[p.kind][side]
                list[#list + 1] = p
                oldest[p.kind][side] = min(oldest[p.kind][side], p.readyF or f)
            end
        end
    end
    local flak = {}
    for _, r in ipairs(S.flak) do if Alive(r.uid) and r.found then r.stun = StunLeft(S, r.uid); flak[#flak + 1] = r end end
    if #flak == 0 then return end
    for _, pd in ipairs({ 1, -1 }) do
        local P = ready.stil[pd]
        if #P > 0 and (#P >= max(1, ceil(READY_FRAC * aliveK.stil)) or f - oldest.stil[pd] >= READY_WAIT_S * 30) then
            -- targets: least stun left first (unstunned first), front first; spread one each, then repeat
            table.sort(flak, function(a, b)
                local sa, sb = floor(a.stun / 2), floor(b.stun / 2)
                if sa ~= sb then return sa < sb end
                if a.x ~= b.x then return a.x * pd < b.x * pd end
                return a.uid < b.uid
            end)
            local T = {}
            local k = min(#flak, #P)
            while #T < #P do for i = 1, k do if #T < #P then T[#T + 1] = flak[i] end end end
            local w = NewWave(S, "stil", pd, f)
            PlanStil(S, w, P, T, B)
            SetArrival(S, w, f)
            for _, p in ipairs(w.planes) do Steer(S, p, p.H.x, p.H.z); p.orderF = f end
        end
        local PB = ready.bliz[pd]
        if #PB > 0 then
            local cols = Columns(S)
            local weights, any = {}, false
            for i, col in ipairs(cols) do
                local s = 0
                for _, r in ipairs(col.flak) do local st = StunLeft(S, r.uid); if st > 8 then s = s + 1; any = true end end
                weights[i] = s
            end
            if any and (#PB >= max(1, ceil(READY_FRAC * aliveK.bliz)) or f - oldest.bliz[pd] >= READY_WAIT_S * 30) then
                local w = NewWave(S, "bliz", pd, f)
                PlanBliz(S, w, PB, B, weights)
                SetArrival(S, w, f)
                for _, p in ipairs(w.planes) do Steer(S, p, p.H.x, p.H.z); p.orderF = f end
            end
        end
    end
end

-- ---- per-plane state --------------------------------------------------------------------------------------------------------
local function Ahead(p, r, maxAng)
    local x, z = Pos(p.uid)
    if not x then return false end
    local hx, hz = Heading(p.uid)
    local dx, dz = r.x - x, r.z - z
    local d = sqrt(dx * dx + dz * dz)
    return d > 1 and abs(Angle(hx, hz, dx / d, dz / d)) <= maxAng, d
end

local function ExitPoint(S, p)
    local B = Block(S) or { xmin = S.c.cx, xmax = S.c.cx }
    local far = p.pd > 0 and (B.xmax + S.F.flak_range + EXIT_OUT) or (B.xmin - S.F.flak_range - EXIT_OUT)
    local x, z = Pos(p.uid)
    return ClampCell(S, far, z or p.E.z)
end

-- the block is suppressed when at most SUPPRESS_FRAC of the alive flak are awake (stun left < 3 s)
local function Suppressed(S)
    local alive, awake = 0, 0
    for _, r in ipairs(S.flak) do
        if Alive(r.uid) then
            alive = alive + 1
            if StunLeft(S, r.uid) < 3 then awake = awake + 1 end
        end
    end
    return alive > 0 and awake <= max(1, floor(SUPPRESS_FRAC * alive)), alive, awake
end

local function GoExit(S, p, f, noOrbit)
    if p.claim then S.blizClaims[p.claim] = max(0, (S.blizClaims[p.claim] or 1) - 1); p.claim = nil end
    if not noOrbit and ORBIT and Suppressed(S) then
        -- nothing (much) shoots: stay over the block, re-stun the flak about to wake / bomb the stunned ones
        p.state, p.orbitF, p.orderF = "orbit", f, nil
        S.orbits = S.orbits + 1
        return
    end
    p.X = { }
    p.X.x, p.X.z = ExitPoint(S, p)
    Move(p.uid, p.X.x, p.X.z)
    p.state, p.exitF = "exit", f
end

local function PickStil(S, p)
    local t = p.target
    if t and Alive(t.uid) and StunLeft(S, t.uid) < 6 then return t end
    local best, bd
    for _, r in ipairs(S.flak) do
        if r.found and Alive(r.uid) and StunLeft(S, r.uid) < 4 then
            local ok, d = Ahead(p, r, TURN)
            if ok and (not bd or d < bd) then best, bd = r, d end
        end
    end
    return best
end

local function BlizNeed(S, uid)   -- Blizzard passes to kill this flak (70% of a salvo lands)
    local hp = Spring.GetUnitHealth(uid) or 0
    local w = S.F.bliz_w or { dmg = 266, salvo = 5 }
    return max(1, ceil(hp / (w.dmg * w.salvo * 0.7)))
end

local function PickBliz(S, p)
    -- the stunned flak to finish: a part-claimed one first (pairs), in the lane's column first, most stun left
    local best, bs
    for _, r in ipairs(S.flak) do
        if Alive(r.uid) then
            local st = StunLeft(S, r.uid)
            local claims = S.blizClaims[r.uid] or 0
            if st > 2 and claims < BlizNeed(S, r.uid) then
                local inCol = p.col and abs(r.z - p.col) < (S.spacing or 200) / 2
                local ok = Ahead(p, r, inCol and TURN or TURN * 0.75)
                if ok then
                    local score = st + (inCol and 100 or 0) + (claims > 0 and 200 or 0)
                    if not bs or score > bs then best, bs = r, score end
                end
            end
        end
    end
    if best then S.blizClaims[best.uid] = (S.blizClaims[best.uid] or 0) + 1; p.claim = best.uid end
    return best
end

local function StepPlane(S, p, f)
    local x, z = Pos(p.uid)
    if not x then return end
    local st = p.state
    if st == "stage" then
        -- hold: a racetrack on the lane, H (front) <-> H - pd * RACE_LEN (back), so the plane keeps flying and faces the entry once a lap
        p.leg = p.leg or "front"
        local gx = p.leg == "front" and p.H.x or p.H.x - p.pd * RACE_LEN
        local dx, dz = gx - x, p.H.z - z
        if dx * dx + dz * dz < 250 * 250 then
            p.leg = p.leg == "front" and "back" or "front"
            gx = p.leg == "front" and p.H.x or p.H.x - p.pd * RACE_LEN
            Steer(S, p, gx, p.H.z)
            p.orderF = f
        elseif (p.turning and f - (p.orderF or 0) >= 30) or f - (p.orderF or 0) >= 90 then
            Steer(S, p, gx, p.H.z)
            p.orderF = f
        end
        -- release: the straight line to the entry point fits the arrival frame and lies inside the arc (and roughly along the pass)
        local ex, ez = p.E.x - x, p.E.z - z
        local d = sqrt(ex * ex + ez * ez)
        local hx, hz = Heading(p.uid)
        local okArc = d > 1 and abs(Angle(hx, hz, ex / d, ez / d)) <= REL_ARC and abs(Angle(p.pd, 0, ex / d, ez / d)) <= pi / 4
        local tEst = d / max(1, p.v)
        if (okArc and f + tEst * 30 >= p.arrF - 15) or f >= p.arrF then
            Move(p.uid, p.E.x, p.E.z)
            Move(p.uid, p.E.x + p.pd * 2000, p.E.z, true)   -- and straight on
            p.state, p.relF, p.lateRelease = "run", f, not okArc
            p.planErr = (f + tEst * 30 - p.arrF) / 30
        end
    elseif st == "run" then
        if (x - p.E.x) * p.pd >= -80 then
            p.entryF = f
            local w = p.wave
            w.entries[#w.entries + 1] = f
            local t = p.kind == "stil" and PickStil(S, p) or nil
            if p.kind == "bliz" then
                p.state, p.huntF = "hunt", f          -- straight on down the lane, picking a stunned flak once one is in reach
            elseif t then
                Spring.GiveOrderToUnit(p.uid, CMD.ATTACK, { t.uid }, {})
                p.state, p.attackF, p.atk = "attack", f, t
                p.reload0 = select(1, Spring.GetUnitWeaponState(p.uid, (p.kind == "stil" and S.F.stil_w or S.F.bliz_w or {}).idx or 1, "reloadState")) or 0
            else
                S.skips = S.skips + 1
                GoExit(S, p, f)
            end
        elseif f - p.relF > 45 * 30 then
            GoExit(S, p, f)
        end
    elseif st == "hunt" then
        local t = PickBliz(S, p)
        if t then
            local _, d = Ahead(p, t, pi)
            if d and d <= BLIZ_PICK_R then
                Spring.GiveOrderToUnit(p.uid, CMD.ATTACK, { t.uid }, {})
                p.state, p.attackF, p.atk = "attack", f, t
                p.reload0 = select(1, Spring.GetUnitWeaponState(p.uid, (S.F.bliz_w or {}).idx or 1, "reloadState")) or 0
                return
            end
            -- not in reach yet: give the claim back
            S.blizClaims[t.uid] = max(0, (S.blizClaims[t.uid] or 1) - 1); p.claim = nil
        end
        local B = Block(S)
        if not B or (x - (p.pd > 0 and B.xmax or B.xmin)) * p.pd > 0 or f - p.huntF > 20 * 30 then
            S.skips = S.skips + 1
            GoExit(S, p, f)
        end
    elseif st == "attack" then
        local wi = ((p.kind == "stil" and S.F.stil_w) or S.F.bliz_w or {}).idx or 1
        local rf = Spring.GetUnitWeaponState(p.uid, wi, "reloadState") or 0
        if not p.dropF and rf > (p.reload0 or 0) and rf > f then
            -- dropped
            if p.kind == "stil" then S.drops.stil = S.drops.stil + 1 else S.drops.bliz = S.drops.bliz + 1 end
            p.dropF = f
        end
        if p.dropF then
            -- a Blizzard keeps its course while the carpet falls; a Stiletto goes on through at once
            if p.kind == "stil" or f - p.dropF >= 45 then p.dropF = nil; GoExit(S, p, f) end
            return
        end
        local t = p.atk
        local hx, hz = Heading(p.uid)
        local passed = t and ((t.x - x) * hx + (t.z - z) * hz) < -300
        if not t or not Alive(t.uid) or passed or f - p.attackF > 25 * 30 then
            local why = (not t or not Alive(t.uid)) and "gone" or passed and "overflown" or "slow"
            S.aborts[p.kind .. "_" .. why] = (S.aborts[p.kind .. "_" .. why] or 0) + 1
            -- target gone, overflown (the bomber would loop back over the flak) or too long: go on through
            GoExit(S, p, f)
            return
        end
        if p.kind == "stil" and StunLeft(S, t.uid) > 12 then
            local nt = PickStil(S, p)
            if nt and nt ~= t then Spring.GiveOrderToUnit(p.uid, CMD.ATTACK, { nt.uid }, {}); p.atk = nt
            elseif not nt then GoExit(S, p, f) end
        end
    elseif st == "orbit" then
        local sup = Suppressed(S)
        if not sup then GoExit(S, p, f, true); return end
        local B = Block(S)
        if not B then return end
        local t
        if Reloaded(S, p, f, 0) then
            if p.kind == "bliz" then
                t = PickBliz(S, p)
            else
                -- the flak that wakes first and no other orbiting Stiletto is going for
                local bs
                for _, r in ipairs(S.flak) do
                    if Alive(r.uid) and (S.stilClaims[r.uid] or -1e9) < f - 8 * 30 then
                        local st_ = StunLeft(S, r.uid)
                        if st_ < 10 and (not bs or st_ < bs) then t, bs = r, st_ end
                    end
                end
            end
        end
        if t then
            local ok, d = Ahead(p, t, TURN)
            if ok and d <= BLIZ_PICK_R then
                Spring.GiveOrderToUnit(p.uid, CMD.ATTACK, { t.uid }, {})
                if p.kind == "stil" then S.stilClaims[t.uid] = f end
                p.state, p.attackF, p.atk = "attack", f, t
                p.reload0 = select(1, Spring.GetUnitWeaponState(p.uid, ((p.kind == "stil" and S.F.stil_w) or S.F.bliz_w or {}).idx or 1, "reloadState")) or 0
                return
            end
            if p.claim then S.blizClaims[p.claim] = max(0, (S.blizClaims[p.claim] or 1) - 1); p.claim = nil end
            if not p.orderF or f - p.orderF >= 20 then
                -- come round at the target from ORBIT_R out, inside the turning arc
                local dx, dz = t.x - x, t.z - z
                local dl = max(1, sqrt(dx * dx + dz * dz))
                if dl < ORBIT_R then Steer(S, p, t.x + (dx / dl) * ORBIT_R, t.z + (dz / dl) * ORBIT_R) else Steer(S, p, t.x, t.z) end
                p.orderF = f
            end
        elseif not p.orderF or f - p.orderF >= 30 then
            -- reloading: circle the block ORBIT_R out
            local dx, dz = x - B.cx, z - B.cz
            local a = atan2(dz, dx) + 0.8
            Steer(S, p, B.cx + ORBIT_R * cos(a), B.cz + ORBIT_R * sin(a))
            p.orderF = f
        end
    elseif st == "exit" then
        local dx, dz = p.X.x - x, p.X.z - z
        if (x - p.X.x) * p.pd >= -250 or dx * dx + dz * dz < 300 * 300 or f - p.exitF > 30 * 30 then
            p.state, p.readyF, p.nextPd = "ready", f, -p.pd
        end
    end
end

-- ---- scouts --------------------------------------------------------------------------------------------------------------------
local function StepScouts(S, f)
    local B = Block(S)
    if not B then return end
    local rad = sqrt(((B.xmax - B.xmin) / 2) ^ 2 + ((B.zmax - B.zmin) / 2) ^ 2)
    local R, sight = S.F.flak_range, S.F.scout.sight or 1000
    local stand = (sight >= R + 250) and (R + 150) or (sight > R + 20 and sight - 20) or max(200, sight - 100)
    local ring = rad + stand
    local th0 = atan2(0, -S.dir)          -- toward the attackers
    local i = 0
    for _, p in pairs(S.planes) do
        if p.kind == "scout" and Alive(p.uid) then
            i = i + 1
            local sgn = (i % 2 == 1) and -1 or 1
            local x, z = Pos(p.uid)
            if S.phase == "scout" and not S.dived and f - S.t0 >= SCOUT_DIVE_S * 30 and S.nfound < #S.flak and i == 1 then
                S.dived = f
                Move(p.uid, B.cx, B.cz)
                Move(p.uid, B.cx + S.dir * (rad + R + 600), B.cz, true)
                p.diving = true
            elseif not p.diving or (p.diving and f - S.dived > 25 * 30) then
                p.diving = false
                local a1, a2 = th0 + sgn * 25 * pi / 180, th0 + sgn * 80 * pi / 180
                p.leg = p.leg or 1
                local a = p.leg == 1 and a1 or a2
                local tx, tz = B.cx + ring * cos(a), B.cz + ring * sin(a)
                local dx, dz = tx - x, tz - z
                if dx * dx + dz * dz < 250 * 250 then p.leg = 3 - p.leg; p.orderF = nil end
                if not p.orderF or f - p.orderF >= 60 then Steer(S, p, tx, tz); p.orderF = f end
            end
        end
    end
end

local function UpdateFound(S, f)
    for _, r in ipairs(S.flak) do
        if not r.found and Alive(r.uid) then
            local los = Spring.GetUnitLosState(r.uid, S.allyA, true)
            if type(los) == "number" and (los % 2 == 1 or floor(los / 2) % 2 == 1 or floor(los / 4) % 2 == 1) then
                r.found, r.foundF = true, f
                S.nfound = S.nfound + 1
            elseif type(los) == "table" and (los.los or los.radar or los.prevLos) then
                r.found, r.foundF = true, f
                S.nfound = S.nfound + 1
            end
        end
    end
end

-- ---- stun bookkeeping ------------------------------------------------------------------------------------------------------------
local function SampleStun(S, f)
    local alive, stunned = 0, 0
    for _, r in ipairs(S.flak) do
        if Alive(r.uid) then
            alive = alive + 1
            local _, mhp, para = Spring.GetUnitHealth(r.uid)
            para = para or 0
            local isSt = mhp and para > mhp
            if isSt then stunned = stunned + 1 end
            if isSt and not r.wasStunned then S.stunEvents = S.stunEvents + 1 end
            r.wasStunned = isSt
            -- learn the paralysis decay rate from samples with no hit in between
            if r.para0 and para < r.para0 and (r.lastParaHitF or -1e9) < f - 30 then
                local rate = (r.para0 - para) / ((f - r.paraF) / 30)
                if rate > 0 then
                    S.decayN = S.decayN + 1
                    S.decay = S.decayN == 1 and rate or (0.85 * S.decay + 0.15 * rate)
                end
            end
            r.para0, r.paraF = para, f
        end
    end
    if S.phase == "strike" then
        S.flakS, S.stunS = S.flakS + alive, S.stunS + stunned
        local ns, nb = 0, 0
        for _, p in pairs(S.planes) do
            if Alive(p.uid) then if p.kind == "stil" then ns = ns + 1 elseif p.kind == "bliz" then nb = nb + 1 end end
        end
        if #S.timeline < 300 then S.timeline[#S.timeline + 1] = { floor((f - S.t0) / 30), alive, stunned, ns, nb } end
    end
end

-- ---- API ------------------------------------------------------------------------------------------------------------------------
function M.Start(c, f)
    local sc = c.sc
    local flakName = sc.flak or "corflak"
    local F = Facts(flakName)
    if not factsSaid then
        factsSaid = true
        Spring.Echo("[ARS] SEAD facts " .. J(F))
    end
    local allyA = select(6, Spring.GetTeamInfo(0))
    local S = { c = c, t0 = f, F = F, active = (sc.ctl and sc.ctl.a) == "sead", dir = sc.west and 1 or -1, phase = "scout",
                allyA = allyA, flak = {}, planes = {}, nfound = 0, waves = 0, waveList = {}, spacing = sc.b and sc.b.spacing or 200,
                decay = (F.flak.hp or 1000) / 20, decayN = 0, drops = { stil = 0, bliz = 0 }, blizClaims = {}, stilClaims = {}, orbits = 0, aborts = {}, skips = 0, stunEvents = 0,
                flakS = 0, stunS = 0, shots = {}, pend = {}, nShot = 0, timeline = {}, flakDmg = 0, flakDmgN = 0, flakDmgStunned = 0, paraHits = {}, deaths = {}, flakDeadF = nil }
    for _, r in ipairs(c.units.b) do
        if r.s.static and r.s.armed then
            local x, z = Pos(r.uid)
            local rec = { uid = r.uid, x = x, z = z }
            S.flak[#S.flak + 1] = rec
            byUid[r.uid] = { S = S, flak = rec }
        end
    end
    for _, r in ipairs(c.units.a) do
        local kind = r.s.name == SCOUT and "scout" or r.s.name == STIL and "stil" or r.s.name == BLIZ and "bliz" or nil
        if kind then
            local p = { uid = r.uid, kind = kind, v = r.s.speed, state = "idle", meq = r.s.cost }
            S.planes[r.uid] = p
            byUid[r.uid] = { S = S, p = p }
            if S.active and kind ~= "scout" then Spring.GiveOrderToUnit(r.uid, CMD.FIRE_STATE, { 0 }, {}) end
            if S.active and CMD.IDLEMODE then Spring.GiveOrderToUnit(r.uid, CMD.IDLEMODE, { 0 }, {}) end   -- fly, do not land when idle
        end
    end
    if not S.active then S.phase = "strike" end
    cellState[c.i] = S
    c.sead = S
end

function M.Step(c, f)
    local S = c.sead
    if not S or f % TICK ~= 0 then return end
    if f % 15 == 0 then UpdateFound(S, f) end
    if f % 30 == 0 then SampleStun(S, f); ClusterShots(S, f) end
    if not S.active then return end
    StepScouts(S, f)
    if S.phase == "scout" then
        if S.nfound >= #S.flak or f - S.t0 >= SCOUT_MAX_S * 30 then
            S.phase, S.strikeF, S.foundS = "strike", f, (f - S.t0) / 30
            PlanShock(S, f)
        end
        return
    end
    for _, p in pairs(S.planes) do
        if p.kind ~= "scout" and Alive(p.uid) then StepPlane(S, p, f) end
    end
    if f % 30 == 0 then PlanFollowUps(S, f); ArmWaves(S, f) end
end

-- end the fight early: no Blizzards left (Stilettos can only stun)
function M.Done(c, f)
    local S = c.sead
    if not S then return nil end
    local bliz = 0
    for _, p in pairs(S.planes) do if p.kind == "bliz" and Alive(p.uid) then bliz = bliz + 1 end end
    if bliz == 0 then return "no_blizzards" end
    return nil
end

function M.Damaged(uid, defID, team, damage, paralyzer, weaponDefID, projectileID, attackerID, attackerDefID)
    local e = byUid[uid]
    if not e then return end
    local S = e.S
    local f = Spring.GetGameFrame()
    if e.p and DEBUG_DMG > 0 then
        DEBUG_DMG = DEBUG_DMG - 1
        Spring.Echo(string.format("[ARS] SEAD dmg uid=%s dmg=%.0f para=%s wd=%s proj=%s att=%s attdef=%s flakwd=%s", tostring(uid), damage or -1,
            tostring(paralyzer), tostring(weaponDefID), tostring(projectileID), tostring(attackerID), tostring(attackerDefID), tostring(S.F.flak_wid)))
    end
    if e.p then
        -- a plane hit by flak (widgets get no attacker / projectile): kept with its position; same-frame hits within one burst's
        -- diameter are one shot (ClusterShots) -- the formation check
        if not paralyzer and (damage or 0) > 0 then
            local x, y, z = Spring.GetUnitPosition(uid)
            if x then S.pend[#S.pend + 1] = { f = f, uid = uid, x = x, y = y, z = z } end
        end
    elseif e.flak and not paralyzer and (damage or 0) > 0 then
        S.flakDmg, S.flakDmgN = S.flakDmg + damage, S.flakDmgN + 1
        if StunLeft(S, uid) > 0 then S.flakDmgStunned = S.flakDmgStunned + damage end
    elseif e.flak and paralyzer then
        e.flak.lastParaHitF = f
        local key = projectileID and projectileID > 0 and ("p" .. projectileID) or ("a" .. tostring(attackerID) .. "f" .. f)
        S.paraHits[key] = true
    end
end

function M.Destroyed(uid)
    local e = byUid[uid]
    if not e then return end
    local S = e.S
    local f = Spring.GetGameFrame()
    if e.p then
        local p = e.p
        local phase = (p.state == "idle" or p.state == "stage") and "staging" or p.state == "run" and "approach"
                      or p.state == "attack" and "over_target" or p.state == "orbit" and "orbit" or "after"
        local k = p.kind .. "_" .. phase
        S.deaths[k] = (S.deaths[k] or 0) + 1
        p.deadF = f
    elseif e.flak then
        e.flak.deadF = f
        S.flakDeadF = f
    end
    byUid[uid] = nil
end

ClusterShots = function(S, upTo)
    local keep, byF = {}, {}
    for _, h in ipairs(S.pend) do
        if h.f < upTo then byF[h.f] = byF[h.f] or {}; table.insert(byF[h.f], h) else keep[#keep + 1] = h end
    end
    S.pend = keep
    local d2 = (2 * S.F.flak_r + 20) ^ 2
    for _, hits in pairs(byF) do
        local used = {}
        for a = 1, #hits do
            if not used[a] then
                used[a] = true
                local set, n = { [hits[a].uid] = true }, 1
                for b = a + 1, #hits do
                    local ha, hb = hits[a], hits[b]
                    if not used[b] and (ha.x - hb.x) ^ 2 + (ha.y - hb.y) ^ 2 + (ha.z - hb.z) ^ 2 <= d2 then
                        used[b] = true
                        if not set[hb.uid] then set[hb.uid] = true; n = n + 1 end
                    end
                end
                S.nShot = S.nShot + 1
                S.shots[tostring(n)] = (S.shots[tostring(n)] or 0) + 1
            end
        end
    end
end

local function Spread(list)
    if #list == 0 then return nil end
    local lo, hi, s = 1e18, -1e18, 0
    for _, v in ipairs(list) do lo, hi, s = min(lo, v), max(hi, v), s + v end
    local m = s / #list
    local ss = 0
    for _, v in ipairs(list) do ss = ss + (v - m) ^ 2 end
    return { n = #list, range_s = (hi - lo) / 30, sd_s = sqrt(ss / #list) / 30, mean_f = m }
end

function M.Row(c, f)
    local S = c.sead
    if not S then return nil end
    ClusterShots(S, 1e12)
    local hist, maxHits, nShots = S.shots, 0, S.nShot
    for k in pairs(hist) do maxHits = max(maxHits, tonumber(k)) end
    local lost, n0 = { stil = 0, bliz = 0, scout = 0 }, { stil = 0, bliz = 0, scout = 0 }
    local lostN = { stil = 0, bliz = 0, scout = 0 }
    for _, p in pairs(S.planes) do
        n0[p.kind] = n0[p.kind] + 1
        if not Alive(p.uid) then lost[p.kind] = lost[p.kind] + p.meq; lostN[p.kind] = lostN[p.kind] + 1 end
    end
    local killed = 0
    for _, r in ipairs(S.flak) do if not Alive(r.uid) then killed = killed + 1 end end
    local waves = {}
    for _, w in ipairs(S.waveList) do
        local sp = Spread(w.entries)
        local errs, late = {}, 0
        for _, p in ipairs(w.planes) do
            if p.planErr then errs[#errs + 1] = p.planErr * 30 end
            if p.lateRelease then late = late + 1 end
        end
        waves[#waves + 1] = { id = w.id, kind = w.kind, pd = w.pd, planes = #w.planes, start_s = (w.f - S.t0) / 30,
                              arr_s = w.arrF and (w.arrF - S.t0) / 30, form_s = w.armF and (w.armF - w.f) / 30, formed = w.formed, entry = sp, late_release = late,
                              arr_lag_s = sp and w.arrF and (sp.mean_f - w.arrF) / 30 }
    end
    local stilShock, blizShock
    for _, w in ipairs(S.waveList) do
        if w.kind == "stil" and not stilShock then stilShock = w end
        if w.kind == "bliz" and not blizShock then blizShock = w end
    end
    local blizLag
    if stilShock and blizShock and #stilShock.entries > 0 and #blizShock.entries > 0 then
        blizLag = (Spread(blizShock.entries).mean_f - Spread(stilShock.entries).mean_f) / 30
    end
    local np = 0
    for _ in pairs(S.paraHits) do np = np + 1 end
    return {
        flak = S.F.flak.name, control = S.active and "sead" or "fight", n_flak = #S.flak, found = S.nfound, found_s = S.foundS,
        flak_killed = killed, all_dead = killed == #S.flak, t_all_dead = (killed == #S.flak and S.flakDeadF) and (S.flakDeadF - S.t0) / 30 or nil,
        planes = n0, lost_n = lostN, lost_meq = lost, lost_meq_total = lost.stil + lost.bliz + lost.scout,
        deaths = S.deaths, hits_per_shot = hist, max_hits = maxHits, flak_shots_hit = nShots,
        stun_cover = S.flakS > 0 and S.stunS / S.flakS or 0, stun_events = S.stunEvents, para_projectiles_hit = np,
        drops = S.drops, skips = S.skips, orbits = S.orbits, aborts = S.aborts, flak_dmg = S.flakDmg, flak_dmg_hits = S.flakDmgN, flak_dmg_on_stunned = S.flakDmgStunned, timeline = S.timeline, waves = waves, n_waves = S.waves, bliz_lag_s = blizLag, decay_per_s = S.decay,
        lattice_D = S.F.D, lattice_D_aoe = S.F.D_aoe, flak_r = S.F.flak_r, flak_range = S.F.flak_range, emp_ratio = S.F.emp_ratio,
    }
end

function M.Stop(c)
    local S = c.sead
    if not S then return end
    for uid, e in pairs(byUid) do if e.S == S then byUid[uid] = nil end end
    cellState[c.i] = nil
    c.sead = nil
end

return M
