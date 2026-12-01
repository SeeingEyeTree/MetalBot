-- bar_framework/spy_bomb.lua  (spy bots as EMP bombs; user 2026-11-23, KIDNAP_BOT -- the T2 step instead of Tzars)
--
-- "Spy bots cannot be seen unless there is an enemy unit right next to them.  When they self d after ~1 second they do a lot of emp damage to the
-- units around them.  You know the radius and the detonation time, and the velocity of the enemy units so you should be able to get decent hits."
-- (knowledge/game_mechanics.md 8: corspy 150 m / 9000 E, 450 hp, speed 62, cloak 15 / 40 E/s, decloaked within 75 of an enemy; its self-destruct
-- EMPs every unit round it, friend or foe.)
--
--   * DEFS at Init: the self-destruct countdown (UnitDefs selfDCountdown) and the self-destruct explosion's area of effect and paralyse time
--     (WeaponDefs), logged once as [SPY] defs -- nothing hard-coded except the fallbacks when a field is missing.
--   * Every spy is cloaked (CMD.CLOAK) and walks (MOVE, army_broker role SPY) to where its enemy ground group will be when it arrives (the group's
--     mean velocity x the walk time, at most LEAD_MAX ahead); at most PER_GROUP spies per group, groups worth >= MIN_VALUE, value / distance first.
--     No target: they wait at a stage STAGE_FRAC of the way to the enemy.
--   * Every CHECK frames (Fast) each spy predicts every unit round it at blast time (position + velocity x countdown) and sums what will be inside
--     EDGE x the radius: enemy value E, our value U (the spy left out).  It self-destructs (order 65, ONCE: a second order cancels it) when
--     E >= MIN_VALUE and E > OWN_MULT x U, and E is not still growing (or already >= GOOD_VALUE); when it is decloaked and losing health, half of
--     MIN_VALUE is enough.  It walks on INTO the enemies through the countdown (a MOVE at them; the prediction uses where it will be).
--   * DIVE: a spy with a follow-up where it stands walks into the best blast point within DIVE_R instead of stepping away (CFG comment).
--   * CRUSH: our armed ground units near a stunned enemy MOVE in round it, spread for flanking (CFG comment).
--   * Values are unit_value.lua's (metal + energy + build time, priced by what it takes to make one per second), not metal + energy / 70.
--   * Every blast is published in WG.SpyBlasts { x, z, frame, untilF (the stun ends), value } for kidnap.lua's transports and pack.
--   * LABS: LabOrders "spy:bots" (corspy, normal tier, require = true: the spine plans a T2 bot lab) from START_INCOME m/s.
--   * [SPY] rows: defs, targets, each blast (predicted value) and what it stunned (counted after the countdown), and a summary every LOG_EVERY.
--
--   local SPY = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/spy_bomb.lua")
--   SPY.Init{ ARMY, UQ, EI, MM, WG, teamID, allyID, cfg }   SPY.Take(uid, defID) -> bool   SPY.Update(frame)   SPY.Fast(frame)   SPY.OnDestroyed(uid)

local LOG_SPY = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/log.lua").On("SPY")   -- [SPY] rows are debug, off by default (2026-11-25; bar_framework/log.lua: METALBOT_LOG=SPY / bot_testing --log SPY turns them on)
local function LogSPY(s) if LOG_SPY then Spring.Echo(s) end end
local M = {}
local ROLES = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")

M.CFG = {
    -- EVERY (2026-11-25, user's game replayed in the engine: spy_bomb 15.8 s and 11.7 GB of garbage over 19 min, worst call 125 ms): targets,
    -- push and crush run this often (frames); a crushing unit is kept that long + 15
    EVERY        = 90,
    SPIES        = true,     -- false (CORE_v4, user 2026-11-23: "don't add spies to core v4 for now"): no spy bots asked for or owned -- CRUSH only
    NAMES        = nil,      -- { [unitname] = true }; nil = the spy_bot role (roles.lua)
    START_INCOME = 300,      -- m/s: no spies asked for under this (the Tzar element's old gate) ...
    START_FRAME  = 0,
    BASE         = 2,        -- want: this many ...
    INCOME_PER   = 150,      -- ... + one per this many m/s ...
    MAX          = 40,       -- ... at most; and at least one is always on order (user 2026-11-23: "continuous spy bot production")
    MIN_VALUE    = 1300,     -- value predicted inside the blast before it is worth a spy (unit_value.lua -- about one spy, 1389)
    GOOD_VALUE   = 3500,     -- blow at once at this, even if more is walking in
    OWN_MULT     = 1.0,      -- never when our value inside is over enemy value / this
    EDGE         = 1.0,      -- count units inside this share of the radius (engine test 2026-11-23, tests/engine/spy_radius_test.py: full EMP, 1.25x hp,
                             -- out to 179 and nothing at 220 -- no falloff inside the radius)
    PER_GROUP    = 2,
    LEAD_MAX     = 1500,
    STAGE_FRAC   = 0.35,
    CHECK        = 4,        -- frames between blast checks
    -- FOLLOW-UP (user 2026-11-23: "the spy bots are getting good connections but there is no follow up"): a spy blows only when something will use
    -- the stun -- our armed ground units worth FOLLOW_ARMY_V within FOLLOW_ARMY_R, or a kidnap transport that can be there before the stun ends
    -- (kidnap.lua ReadyTransports).  Otherwise it SHADOWS its group, cloaked, SHADOW_D behind it (toward our base).  About to be revealed (decloaked,
    -- under fire, or an enemy predicted within DECLOAK_R + REVEAL_MARGIN next second) it blows anyway (at REVEAL_FRAC x MIN_VALUE).
    FOLLOW_ARMY_R = 1200,
    FOLLOW_ARMY_V = 600,
    SHADOW_D     = 320,
    DECLOAK_R    = 75,
    REVEAL_MARGIN = 60,
    REVEAL_FRAC  = 0.33,     -- about to be revealed: blow if this x MIN_VALUE is inside ("if they are going to get revealed they should still try and stun")
    EVADE_D      = 220,      -- ... else step this far straight away from the closest enemy (user 2026-11-23: "the spy bots were just walking into units
    EVADE_S      = 2,        -- and getting revealed") and keep that order this many seconds
    STICKY       = 1.5,      -- a spy's current group scores this much more (no flip-flopping between groups)
    AOE          = nil,      -- blast radius override; nil = the weapon def's (180 for corspy: the engine test confirmed it -- stunned at 179, not at 220)
    -- ARMY COORDINATION (user 2026-11-23: "they were getting good hits but rarely was something in position to capitalize on it"):
    --   PUSH: while a spy in attack mode is within PUSH_SPY_R of its group, and for a blast's stun window, our armed ground units within PUSH_ARMY_R
    --   (area_defence's included: "it keeps the units close to the base ... have it always push out to attack the units if there is a spy bot near
    --   by") FIGHT at it, nearest first, until PUSH_MULT x the enemy value is sent (army_broker RAID, role SPY_PUSH; RETREAT still wins).
    --   ATTACK mode (walk into the group's path) when our army within PUSH_ARMY_R could follow up (or a transport); else
    --   ESCORT: ride ESCORT_LEAD ahead of one of our attacking raid groups (click_army), at most ESCORT_PER spies each; else SHADOW.
    PUSH         = true,
    PUSH_SPY_R   = 900,
    PUSH_ARMY_R  = 2500,
    PUSH_MULT    = 1.5,
    ESCORT       = true,
    ESCORT_LEAD  = 350,
    ESCORT_PER   = 2,
    -- DIVE (game 7, 11:30-12:00: three spies next to the enemy army with ours near never blew -- they held 350 ahead of a raid group and stepped
    -- AWAY from every enemy that came close, as the few units inside 180 were under MIN_VALUE): a spy with a follow-up where IT stands (our army
    -- within FOLLOW_ARMY_R, or transports) walks INTO the best blast point within DIVE_R (the predicted spot with the most enemy value inside the
    -- radius) instead of evading, re-aimed every DIVE_EVERY frames; Assign leaves it alone DIVE_HOLD_S.  It blows walking in: no STOP, a MOVE at
    -- the enemies it predicts inside, then the self-destruct (a MOVE does not cancel it) -- the prediction uses where the spy will be by then.
    DIVE         = true,
    DIVE_R       = 600,
    DIVE_EVERY   = 15,
    DIVE_HOLD_S  = 2,
    FOLLOW_CACHE = 15,       -- frames a spy's follow-up answer is reused
    -- CRUSH (user 2026-11-23: "when units are going to kill stunned units they move command in so they can get flanking damage and lasers do have
    -- some damage drop off at range ... if they are not killed in time they can't run away"): every stunned enemy ground unit (a spy blast's, a
    -- Shuriken's, any) with our armed ground units within PUSH_ARMY_R gets CRUSH_N of them (by its health: one per CRUSH_HP, CRUSH_MIN-CRUSH_MAX),
    -- each MOVEd to CRUSH_D from it at its own angle round it (flanking), army_broker RAID role SPY_CRUSH, while it stays stunned.
    CRUSH        = true,
    CRUSH_D      = 60,
    CRUSH_HP     = 600,
    CRUSH_MIN    = 2,
    CRUSH_MAX    = 6,
    CRUSH_TARGETS = 30,      -- at most this many stunned units handled a tick (most valuable first)
    AOE_FALLBACK = 300,
    COUNTDOWN_FALLBACK_S = 1,
    COUNTDOWN_S  = 0.5,      -- the blast's delay used for the prediction (the def says 0; in the engine test the spies were gone 0.33-0.63 s after
                             -- the order); nil = the def's
    PARA_FALLBACK_S = 10,
    LOG_EVERY    = 1800,
}

local CMD_MOVE, CMD_STOP, CMD_SELFD = 10, 0, 65
local CMD_CLOAK = (CMD and CMD.CLOAK) or 37382
local O, C
local spies = {}         -- [uid] = { defID, group = key, gx, gz, lastHp, lastV, selfdF, cloakF }
local DEF = {}           -- [defID] = { aoe, cdF, paraF }
local blasts = {}        -- WG.SpyBlasts
local pending = {}       -- blasts whose stun count is still to be logged
local stats = { blasts = 0, predicted = 0, stunned = 0, stunnedV = 0, made = 0, lost = 0 }
local logF = -1e9

local function Clock(f) return string.format("%d:%02d", math.floor(f / 1800), math.floor(f / 30) % 60) end
local function Alive(id) return id ~= nil and Spring.GetUnitDefID(id) ~= nil end
local function Dist(ax, az, bx, bz) return math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2) end
local UV = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_value.lua")
local function Value(defID) return UV.Value(defID) end          -- unit_value.lua (user 2026-11-23)
local function Echo(frame, fmt, ...) LogSPY("[SPY] " .. Clock(frame) .. " " .. string.format(fmt, ...)) end

local function Defs(defID)
    if DEF[defID] then return DEF[defID] end
    local d = UnitDefs[defID]
    local wname = d and (d.selfDExplosion or d.selfDExpl)
    local wd = wname and WeaponDefNames and WeaponDefNames[string.lower(wname)]
    local para = wd and wd.damages and wd.damages.paralyzeDamageTime
    local e = {
        aoe   = C.AOE or (wd and (wd.damageAreaOfEffect or wd.areaOfEffect)) or C.AOE_FALLBACK,
        cdF   = math.floor((C.COUNTDOWN_S or (d and d.selfDCountdown) or C.COUNTDOWN_FALLBACK_S) * 30),
        paraF = math.floor(((para and para > 0) and para or C.PARA_FALLBACK_S) * 30),
        speed = (d and d.speed) or 60,
        weapon = wname or "?", paralyzer = wd and wd.paralyzer or false,
    }
    DEF[defID] = e
    Echo(Spring.GetGameFrame(), "defs %s: self-destruct %s, radius %.0f%s, countdown %.1f s%s, paralyse %.0f s%s",
        d and d.name or "?", e.weapon, e.aoe, C.AOE and " (CONFIG)" or (wd and "" or " (FALLBACK)"), e.cdF / 30, (d and d.selfDCountdown) and "" or " (FALLBACK)",
        e.paraF / 30, para and "" or " (FALLBACK)")
    return e
end

function M.Init(o)
    O = o
    C = {}
    for k, v in pairs(M.CFG) do C[k] = v end
    for k, v in pairs(o.cfg or {}) do C[k] = v end
    if not C.NAMES then C.NAMES = { [ROLES.Get("spy_bot")] = true } end      -- (the role resolves to our faction's spy)
    M.C = C
    if o.WG then o.WG.SpyBlasts = blasts; o.WG.SpyBomb = M end
    for name in pairs(C.NAMES) do
        local ud = UnitDefNames and UnitDefNames[name]
        if ud then Defs(ud.id) end
    end
    Echo(0, "on: from %d m/s, %d + 1 per %d m/s (max %d); blast at >= %d predicted (%d at once), %d per group",
        C.START_INCOME, C.BASE, C.INCOME_PER, C.MAX, C.MIN_VALUE, C.GOOD_VALUE, C.PER_GROUP)
end

function M.Take(uid, defID)
    local d = UnitDefs[defID]
    if not (C.SPIES and d and C.NAMES[d.name]) then return false end
    spies[uid] = { defID = defID }
    stats.made = stats.made + 1
    Spring.GiveOrderToUnit(uid, CMD_CLOAK, { 1 }, {})
    return true
end
function M.Owns(uid) return spies[uid] ~= nil end

-- the mean position of the spies on a group (kidnap.lua parks its idle transports toward it); nil when none
function M.ShadowCentre()
    local sx, sz, n = 0, 0, 0
    for uid, s in pairs(spies) do
        if s.groupValue and not s.selfdF then
            local x, _, z = Spring.GetUnitPosition(uid)
            if x then sx, sz, n = sx + x, sz + z, n + 1 end
        end
    end
    if n == 0 then return nil end
    return sx / n, sz / n
end

function M.OnDestroyed(uid)
    local s = spies[uid]
    if not s then return end
    if not s.selfdF then stats.lost = stats.lost + 1 end
    spies[uid] = nil
end

-- ── targets ────────────────────────────────────────────────────────────────────

local function GroupVelocity(g)
    local vx, vz, n = 0, 0, 0
    for _, uid in ipairs(g.uids or {}) do
        local x, _, z = Spring.GetUnitVelocity(uid)          -- (not `f and f(uid)`: that keeps only the first value; game 2 errored here)
        if x and z then vx, vz, n = vx + x, vz + z, n + 1 end
    end
    if n == 0 then return 0, 0 end
    return vx / n, vz / n           -- elmos per frame
end

local function Stunned(u)
    local _, st = Spring.GetUnitIsStunned(u)
    if st then return true end
    local hp, mhp, para = Spring.GetUnitHealth(u)
    return (mhp and para and mhp > 0 and para >= mhp) and true or false
end

-- our armed mobile ground units (no builders, commanders, spies) within r of (x, z): their value and the list, nearest first
local function OurArmy(x, z, r)
    local v, list = 0, {}
    for _, u in ipairs(Spring.GetUnitsInCylinder(x, z, r, O.teamID) or {}) do
        local d = Spring.GetUnitDefID(u)
        local ud = d and UnitDefs[d]
        if ud and not ud.canFly and (ud.speed or 0) > 0 and not ud.isBuilder and O.UQ.has_weapons(d) and not C.NAMES[ud.name]
           and not (ud.customParams and ud.customParams.iscommander) and not Spring.GetUnitIsBeingBuilt(u) then
            local ux, _, uz = Spring.GetUnitPosition(u)
            if ux then
                v = v + Value(d)
                list[#list + 1] = { uid = u, d = Dist(ux, uz, x, z), v = Value(d) }
            end
        end
    end
    table.sort(list, function(a, b) if a.d ~= b.d then return a.d < b.d end return a.uid < b.uid end)
    return v, list
end

-- something will use a stun at (x, z): our armed ground units nearby, or a kidnap transport that gets there in time
local function FollowUp(frame, x, z, untilF)
    local v = 0
    for _, u in ipairs(Spring.GetUnitsInCylinder(x, z, C.FOLLOW_ARMY_R, O.teamID) or {}) do
        local d = Spring.GetUnitDefID(u)
        local ud = d and UnitDefs[d]
        if ud and not ud.canFly and (ud.speed or 0) > 0 and O.UQ.has_weapons(d) and not C.NAMES[ud.name]
           and not (ud.customParams and ud.customParams.iscommander) then
            v = v + Value(d)
            if v >= C.FOLLOW_ARMY_V then return "army" end
        end
    end
    local K = O.WG and O.WG.Kidnap
    if K and K.ReadyTransports and K.ReadyTransports(x, z, untilF - frame) > 0 then return "transports" end
    return nil
end

-- the group's visible members: centre and radius (the farthest member from the centre)
local function Shape(g)
    local sx, sz, n, pts = 0, 0, 0, {}
    for _, uid in ipairs(g.uids or {}) do
        local x, _, z = Spring.GetUnitPosition(uid)
        if x then sx, sz, n = sx + x, sz + z, n + 1; pts[#pts + 1] = { x, z } end
    end
    if n == 0 then return g.x, g.z, 200 end
    local cx, cz, r = sx / n, sz / n, 0
    for _, q in ipairs(pts) do r = math.max(r, Dist(q[1], q[2], cx, cz)) end
    return cx, cz, r
end

local function Assign(frame)
    -- (speed refactor 2026-11-25) everything below serves the spies; with none (SPIES = false: CORE_v5's crush only) the group pass and its ~6
    -- 2500-radius OurArmy cylinders per enemy group were pure waste (spy_bomb: 16 s and 11.7 GB by 19:00 in a real game)
    if next(spies) == nil then return end
    local groups = {}
    for _, g in ipairs(O.EI.Groups(frame, 450, 600) or {}) do
        if not g.air and g.value >= C.MIN_VALUE then
            local cx, cz, gr = Shape(g)
            g.cx, g.cz, g.gr = cx, cz, gr
            -- our army that could follow up a stun there: round the centre AND round a few members (a long group's centre can be far from our
            -- army on its edge -- game 7, 11:36: "our army near it 60" with our raid group next to its front)
            g.ours = OurArmy(cx, cz, C.PUSH_ARMY_R)
            local uids = g.uids or {}
            local step = math.max(1, math.floor(#uids / 4))
            for i = 1, #uids, step do
                local ux, _, uz = Spring.GetUnitPosition(uids[i])
                if ux then g.ours = math.max(g.ours, (OurArmy(ux, uz, C.PUSH_ARMY_R))) end
            end
            groups[#groups + 1] = g
        end
    end
    -- our attacking raid groups (click_army) for ESCORT
    local raids = {}
    if C.ESCORT and O.groups then
        for _, rg in ipairs(O.groups() or {}) do
            if rg.state == "attack" and rg.cx then raids[#raids + 1] = rg end
        end
    end
    local per, esc = {}, {}
    local hx, hz = O.MM.Home()
    local ax, az = O.MM.Axis()
    local mx, mz = O.MM.MapSize()
    local ids = {}
    for uid in pairs(spies) do ids[#ids + 1] = uid end
    table.sort(ids)
    for _, uid in ipairs(ids) do
        local s = spies[uid]
        local x, _, z = Spring.GetUnitPosition(uid)
        if x and not s.selfdF and not (s.evadeUntil and frame < s.evadeUntil) and not (s.diveUntil and frame < s.diveUntil) then
            local e = Defs(s.defID)
            -- the best enemy group: value, much more where our army is near (a stun there gets used), for the distance; sticky
            local best, bs
            for i, g in ipairs(groups) do
                if (per[i] or 0) < C.PER_GROUP then
                    local sc = g.value * (1 + 2 * math.min(1, g.ours / math.max(g.value, 1))) / (Dist(x, z, g.cx, g.cz) + 1000)
                    if s.gx and Dist(g.cx, g.cz, s.gx, s.gz) <= 800 then sc = sc * C.STICKY end
                    if not bs or sc > bs then best, bs = i, sc end
                end
            end
            local g = best and groups[best]
            local follow = g and (g.ours >= C.FOLLOW_ARMY_V or FollowUp(frame, g.cx, g.cz, frame + e.cdF + e.paraF))
            local tx, tz, mode, rgFor
            if g and follow then
                per[best] = (per[best] or 0) + 1
                -- ATTACK: stand where the group will walk (its centre led by its velocity x the walk time)
                local eta = Dist(x, z, g.cx, g.cz) / math.max(e.speed, 1) * 30
                local vx, vz = GroupVelocity(g)
                local lx, lz = vx * eta, vz * eta
                local l = math.sqrt(lx * lx + lz * lz)
                if l > C.LEAD_MAX then lx, lz = lx * C.LEAD_MAX / l, lz * C.LEAD_MAX / l end
                tx, tz, mode = g.cx + lx, g.cz + lz, "attack"
                s.gx, s.gz, s.gValue = g.cx, g.cz, g.value
            else
                -- ESCORT: just ahead of one of our attacking raid groups (the nearest with room)
                local rb, rd
                for i, rg in ipairs(raids) do
                    if (esc[i] or 0) < C.ESCORT_PER then
                        local d = Dist(x, z, rg.cx, rg.cz)
                        if not rd or d < rd then rb, rd = i, d end
                    end
                end
                if rb then
                    esc[rb] = (esc[rb] or 0) + 1
                    local rg = raids[rb]
                    local gx, gz = (rg.target and rg.target.x) or (mx and mx - hx) or rg.cx, (rg.target and rg.target.z) or (mz and mz - hz) or rg.cz
                    local d = math.max(1, Dist(rg.cx, rg.cz, gx, gz))
                    tx, tz, mode, rgFor = rg.cx + (gx - rg.cx) / d * C.ESCORT_LEAD, rg.cz + (gz - rg.cz) / d * C.ESCORT_LEAD, "escort", rg.id
                    s.gx, s.gz, s.gValue = nil, nil, nil
                elseif g then
                    -- SHADOW: outside the group (its radius + SHADOW_D) on our side, cloaked
                    per[best] = (per[best] or 0) + 1
                    local d = math.max(1, Dist(g.cx, g.cz, hx, hz))
                    local off = g.gr + C.SHADOW_D
                    tx, tz, mode = g.cx + (hx - g.cx) / d * off, g.cz + (hz - g.cz) / d * off, "shadow"
                    s.gx, s.gz, s.gValue = g.cx, g.cz, g.value
                elseif hx and mx then
                    local d = Dist(hx, hz, mx - hx, mz - hz) * C.STAGE_FRAC
                    tx, tz, mode = hx + (ax or 0) * d, hz + (az or 0) * d, "stage"
                    s.gx, s.gz, s.gValue = nil, nil, nil
                end
            end
            if mode ~= s.mode and frame - (s.tlogF or -1e9) >= 300 then
                s.tlogF = frame
                Echo(frame, "spy %d: %s at (%d, %d)%s", uid, mode or "-", tx or 0, tz or 0,
                    g and string.format(" (enemy group worth %.0f at (%d, %d), our army near it %.0f)", g.value, g.cx, g.cz, g.ours) or "")
            end
            s.mode, s.groupValue, s.escortOf = mode, s.gValue, rgFor
            if tx then
                tx = math.max(32, math.min((mx or tx) - 32, tx))
                tz = math.max(32, math.min((mz or tz) - 32, tz))
                O.ARMY.Claim(O.ARMY.PRIO.RAID, uid, { role = "SPY", cmd = CMD_MOVE, x = tx, z = tz }, frame)
            end
        end
        if x and not s.selfdF and frame - (s.cloakF or -1e9) >= 300 then     -- keep the cloak wanted (an engine decloak does not clear it, a STOP might)
            s.cloakF = frame
            Spring.GiveOrderToUnit(uid, CMD_CLOAK, { 1 }, {})
        end
    end
end

-- PUSH: our army near a spy that is on its group (attack mode, within PUSH_SPY_R) or a fresh blast FIGHTs there
local pushed = {}        -- [uid] = until frame
local function Push(frame)
    if not C.PUSH then return end
    local pts = {}
    for uid, s in pairs(spies) do
        if s.mode == "attack" and s.gx and not s.selfdF then
            local x, _, z = Spring.GetUnitPosition(uid)
            if x and Dist(x, z, s.gx, s.gz) <= C.PUSH_SPY_R then pts[#pts + 1] = { x = s.gx, z = s.gz, v = s.gValue or C.MIN_VALUE, untilF = frame + 90 } end
        end
    end
    if not C.CRUSH then              -- (with CRUSH the stunned units of a blast are walked onto one by one instead)
        for _, b in ipairs(blasts) do
            if frame <= b.untilF then pts[#pts + 1] = { x = b.x, z = b.z, v = math.max(b.value or 0, C.MIN_VALUE), untilF = b.untilF } end
        end
    end
    local n = 0
    for _, p in ipairs(pts) do
        local _, list = OurArmy(p.x, p.z, C.PUSH_ARMY_R)
        local sent = 0
        for _, u in ipairs(list) do
            if sent >= C.PUSH_MULT * p.v then break end
            if O.ARMY.Claim(O.ARMY.PRIO.RAID, u.uid, { role = "SPY_PUSH", cmd = O.ARMY.CMD_FIGHT or 16, x = p.x, z = p.z }, frame) then
                pushed[u.uid] = math.max(pushed[u.uid] or 0, p.untilF)
                sent, n = sent + u.v, n + 1
            end
        end
    end
    if n > 0 and frame - (M.pushLogF or -1e9) >= 300 then
        M.pushLogF = frame
        Echo(frame, "push: %d of our units attack at %d spy / blast point(s)", n, #pts)
    end
    stats.pushes = (stats.pushes or 0) + (n > 0 and 1 or 0)
end

-- CRUSH: our armed ground units MOVE in round each stunned enemy (flanking, full laser damage, no escape when the stun ends)
local function Crush(frame)
    if not C.CRUSH then return end
    local targets = {}
    for _, g in ipairs(O.EI.Groups(frame, 450, 600) or {}) do
        if not g.air then
            for _, u in ipairs(g.uids or {}) do
                if Stunned(u) and Alive(u) and Spring.GetUnitAllyTeam(u) ~= O.allyID and not Spring.GetUnitTransporter(u) then   -- (Stunned first: most are not, 1-2 engine calls instead of 5-6)
                    local d = Spring.GetUnitDefID(u)
                    local ud = d and UnitDefs[d]
                    local x, _, z = Spring.GetUnitPosition(u)
                    if ud and not ud.canFly and x then
                        local hp = Spring.GetUnitHealth(u)
                        targets[#targets + 1] = { uid = u, x = x, z = z, v = Value(d), hp = hp or ud.health or 0 }
                    end
                end
            end
        end
    end
    table.sort(targets, function(a, b) if a.v ~= b.v then return a.v > b.v end return a.uid < b.uid end)
    local used, n, nt = {}, 0, 0
    for i, t in ipairs(targets) do
        if i > C.CRUSH_TARGETS then break end
        local want = math.max(C.CRUSH_MIN, math.min(C.CRUSH_MAX, math.ceil(t.hp / C.CRUSH_HP)))
        local _, list = OurArmy(t.x, t.z, C.PUSH_ARMY_R)
        local got = {}
        for _, u in ipairs(list) do
            if #got >= want then break end
            if not used[u.uid] and not (O.Sweeping and O.Sweeping(u.uid)) then got[#got + 1] = u end   -- (click_army ECO_SWEEP raiders keep running)
        end
        if #got > 0 then
            nt = nt + 1
            -- the first one comes in from its own side; the others spread evenly round the target
            local fx, _, fz = Spring.GetUnitPosition(got[1].uid)
            local a0 = fx and math.atan2(fz - t.z, fx - t.x) or 0
            for k, u in ipairs(got) do
                local a = a0 + (k - 1) * 2 * math.pi / #got
                local tx, tz = t.x + math.cos(a) * C.CRUSH_D, t.z + math.sin(a) * C.CRUSH_D
                if O.ARMY.Claim(O.ARMY.PRIO.RAID, u.uid, { role = "SPY_CRUSH", cmd = CMD_MOVE, x = tx, z = tz, urgent = true, route = false }, frame) then
                    used[u.uid] = true
                    pushed[u.uid] = math.max(pushed[u.uid] or 0, frame + (C.EVERY or 30) + 15)      -- renewed each tick while the target stays stunned
                    n = n + 1
                end
            end
        end
    end
    if n > 0 then
        stats.crushTicks, stats.crushUnits = (stats.crushTicks or 0) + 1, (stats.crushUnits or 0) + n
        if frame - (M.crushLogF or -1e9) >= 300 then
            M.crushLogF = frame
            Echo(frame, "crush: %d of our units move in on %d stunned enemies (%d stunned in sight)", n, nt, #targets)
        end
    end
end

local function ReleasePushed(frame)
    for uid, untilF in pairs(pushed) do                 -- over: back to their usual owner (area_defence, click_army, ...)
        if frame > untilF or not Alive(uid) then
            local role = Alive(uid) and O.ARMY.RoleOf(uid)
            if role == "SPY_PUSH" or role == "SPY_CRUSH" then O.ARMY.Release(uid) end
            pushed[uid] = nil
        end
    end
end

-- ── the blast check ────────────────────────────────────────────────────────────

-- (x, z) the spy now (the decloak check), (bx, bz) where it will be when it blows (the value inside the radius)
local function Predict(x, z, bx, bz, e)
    local r = e.aoe * C.EDGE
    local enemyV, ownV, n, ids = 0, 0, 0, {}
    local nearest, nx, nz = math.huge, nil, nil     -- the closest enemy now or in a second (the decloak check), and where it is
    local reach = math.max(e.aoe, C.DECLOAK_R + C.REVEAL_MARGIN) + 200 + Dist(x, z, bx, bz)
    for _, u in ipairs(Spring.GetUnitsInCylinder(x, z, reach) or {}) do
        local defID = Spring.GetUnitDefID(u)
        -- air units are left out entirely (user 2026-11-23): the spy's EMP does not hit them and they do not decloak it
        local ud = defID and UnitDefs[defID]
        if ud and not ud.canFly and not C.NAMES[ud.name or ""] then
            local ux, _, uz = Spring.GetUnitPosition(u)
            local vx, _, vz = Spring.GetUnitVelocity(u)
            if ux and Spring.GetUnitAllyTeam(u) ~= O.allyID and not Spring.GetUnitTransporter(u) then
                local dn = math.min(Dist(ux + (vx or 0) * 30, uz + (vz or 0) * 30, x, z), Dist(ux, uz, x, z))
                if dn < nearest then nearest, nx, nz = dn, ux + (vx or 0) * 30, uz + (vz or 0) * 30 end
            end
            if ux then
                local px, pz = ux + (vx or 0) * e.cdF, uz + (vz or 0) * e.cdF
                if Dist(px, pz, bx, bz) <= r then
                    if Spring.GetUnitAllyTeam(u) == O.allyID then ownV = ownV + Value(defID)
                    elseif not Spring.GetUnitTransporter(u) and not Stunned(u) then          -- (user: "do not try and stun emped units")
                        enemyV, n = enemyV + Value(defID), n + 1
                        ids[#ids + 1] = u
                    end
                end
            end
        end
    end
    return enemyV, ownV, n, ids, nearest, nx, nz
end

-- the best blast point within r of (x, z): every visible enemy ground unit (not stunned, not carried) at where it will be after the spy's walk there +
-- the countdown; the point with the most value within 0.8 x the radius (walking margin), as the value-weighted centre of those units
local function BestPoint(x, z, e, r)
    local pts = {}
    for _, u in ipairs(Spring.GetUnitsInCylinder(x, z, r) or {}) do
        if Spring.GetUnitAllyTeam(u) ~= O.allyID then
            local d = Spring.GetUnitDefID(u)
            local ud = d and UnitDefs[d]
            if ud and not ud.canFly and not C.NAMES[ud.name or ""] and not Spring.GetUnitTransporter(u) and not Stunned(u) then
                local ux, _, uz = Spring.GetUnitPosition(u)
                local vx, _, vz = Spring.GetUnitVelocity(u)
                if ux then
                    local t = math.min(90, Dist(x, z, ux, uz) / math.max(e.speed, 1) * 30) + e.cdF
                    pts[#pts + 1] = { ux + (vx or 0) * t, uz + (vz or 0) * t, Value(d) }
                    if #pts >= 40 then break end
                end
            end
        end
    end
    local rr = (e.aoe * C.EDGE * 0.8) ^ 2
    local best, bi = 0, nil
    for i, p in ipairs(pts) do
        local v = 0
        for _, q in ipairs(pts) do if (p[1] - q[1]) ^ 2 + (p[2] - q[2]) ^ 2 <= rr then v = v + q[3] end end
        if v > best then best, bi = v, i end
    end
    if not bi then return 0 end
    local p, sx, sz, sv = pts[bi], 0, 0, 0
    for _, q in ipairs(pts) do
        if (p[1] - q[1]) ^ 2 + (p[2] - q[2]) ^ 2 <= rr then sx, sz, sv = sx + q[1] * q[3], sz + q[2] * q[3], sv + q[3] end
    end
    if sv <= 0 then return best, p[1], p[2] end
    return best, sx / sv, sz / sv
end

-- the spy's follow-up where it stands, cached FOLLOW_CACHE frames
local function SpyFollow(s, frame, x, z, untilF)
    if not s.followF or frame - s.followF >= C.FOLLOW_CACHE then
        s.followF, s.follow = frame, FollowUp(frame, x, z, untilF)
    end
    return s.follow
end

function M.Fast(frame)
    if not O then return end
    for uid, s in pairs(spies) do
        if not Alive(uid) then spies[uid] = nil
        elseif s.selfdF then
            if frame - s.selfdF > Defs(s.defID).cdF + 90 then s.selfdF = nil end        -- still alive long after: the order did not take
        else
            local x, _, z = Spring.GetUnitPosition(uid)
            if x then
                local e = Defs(s.defID)
                local svx, _, svz = Spring.GetUnitVelocity(uid)
                local bx, bz = x + (svx or 0) * e.cdF, z + (svz or 0) * e.cdF          -- it keeps walking through the countdown
                local ev, ov, n, ids, nearest, nx, nz = Predict(x, z, bx, bz, e)
                local hp = Spring.GetUnitHealth(uid)
                local hit = s.lastHp and hp and hp < s.lastHp - 1
                local cloaked = Spring.GetUnitIsCloaked and Spring.GetUnitIsCloaked(uid)
                local reveal = hit or not cloaked or nearest <= C.DECLOAK_R + C.REVEAL_MARGIN
                local need = reveal and C.MIN_VALUE * C.REVEAL_FRAC or C.MIN_VALUE
                local growing = s.lastV and ev > s.lastV + 1
                local follow = SpyFollow(s, frame, x, z, frame + e.cdF + e.paraF)
                local why = nil
                if ev >= need and ev > C.OWN_MULT * ov then
                    if reveal then why = "about to be revealed" .. (follow and (", " .. follow) or "")
                    elseif follow and (ev >= C.GOOD_VALUE or not growing) then why = follow end
                end
                local dived = false
                if why then
                    -- blow walking INTO the enemies predicted inside (user 2026-11-23): a MOVE at their centre, then the self-destruct (no STOP)
                    local cx, cz, cn = 0, 0, 0
                    for _, u in ipairs(ids) do
                        local ux, _, uz = Spring.GetUnitPosition(u)
                        if ux then cx, cz, cn = cx + ux, cz + uz, cn + 1 end
                    end
                    if cn > 0 then
                        O.ARMY.Claim(O.ARMY.PRIO.RAID, uid, { role = "SPY", cmd = CMD_MOVE, x = cx / cn, z = cz / cn, urgent = true, route = false }, frame)
                    end
                    Spring.GiveOrderToUnit(uid, CMD_SELFD, {}, {})
                    s.selfdF = frame
                    stats.blasts, stats.predicted = stats.blasts + 1, stats.predicted + ev
                    stats.why = stats.why or {}
                    local wk = reveal and "revealed" or why
                    stats.why[wk] = (stats.why[wk] or 0) + 1
                    local b = { x = bx, z = bz, frame = frame, untilF = frame + e.cdF + e.paraF, value = ev }
                    blasts[#blasts + 1] = b
                    pending[#pending + 1] = { x = bx, z = bz, r = e.aoe, at = frame + e.cdF + 15, pred = ev, n = n }
                    Echo(frame, "spy %d BLOWS at (%d, %d)%s: %d enemies worth %.0f predicted inside (ours %.0f); why: %s", uid, x, z,
                        s.mode == "dive" and " diving" or "", n, ev, ov, why)
                elseif follow and C.DIVE and frame - (s.diveF or -1e9) >= C.DIVE_EVERY then
                    -- a follow-up is here: walk into the best blast point near (revealed on the way is fine -- it blows in time)
                    local bv, px, pz = BestPoint(x, z, e, C.DIVE_R)
                    if bv >= C.MIN_VALUE and px then
                        local mx, mz = O.MM.MapSize()
                        px = math.max(32, math.min((mx or px) - 32, px))
                        pz = math.max(32, math.min((mz or pz) - 32, pz))
                        if s.mode ~= "dive" then
                            stats.dives = (stats.dives or 0) + 1
                            Echo(frame, "spy %d dives at (%d, %d): %.0f predicted there, %d away (follow-up %s)", uid, px, pz, bv, Dist(x, z, px, pz), follow)
                        end
                        O.ARMY.Claim(O.ARMY.PRIO.RAID, uid, { role = "SPY", cmd = CMD_MOVE, x = px, z = pz, urgent = true, route = false }, frame)
                        s.diveF, s.diveUntil, s.mode = frame, frame + C.DIVE_HOLD_S * 30, "dive"
                        dived = true
                    end
                end
                if why or dived or (s.diveUntil and frame < s.diveUntil) then
                    -- (blowing or diving: no evade)
                elseif nx and nearest <= C.DECLOAK_R + C.REVEAL_MARGIN + 40 and not (s.evadeUntil and frame < s.evadeUntil) then
                    -- an enemy is about to walk into it and the blast is not worth it: step straight away from it
                    local d = math.max(1, Dist(x, z, nx, nz))
                    local ex, ez = x + (x - nx) / d * C.EVADE_D, z + (z - nz) / d * C.EVADE_D
                    O.ARMY.Claim(O.ARMY.PRIO.RAID, uid, { role = "SPY", cmd = CMD_MOVE, x = ex, z = ez, urgent = true, route = false }, frame)
                    s.evadeUntil = frame + C.EVADE_S * 30
                    stats.evades = (stats.evades or 0) + 1
                end
                s.lastV, s.lastHp = ev, hp
            end
        end
    end
    -- what each blast really stunned
    for i = #pending, 1, -1 do
        local p = pending[i]
        if frame >= p.at then
            table.remove(pending, i)
            local n, v = 0, 0
            for _, u in ipairs(Spring.GetUnitsInCylinder(p.x, p.z, p.r + 50) or {}) do
                if Spring.GetUnitAllyTeam(u) ~= O.allyID then
                    local _, stunned = Spring.GetUnitIsStunned(u)
                    if stunned then n, v = n + 1, v + Value(Spring.GetUnitDefID(u)) end
                end
            end
            stats.stunned, stats.stunnedV = stats.stunned + n, stats.stunnedV + v
            Echo(frame, "blast at (%d, %d) stunned %d enemies worth %.0f (predicted %d worth %.0f)", p.x, p.z, n, v, p.n, p.pred)
        end
    end
end

function M.Update(frame)
    if not O then return end
    for i = #blasts, 1, -1 do if frame > blasts[i].untilF then table.remove(blasts, i) end end
    if frame - (O.lastF or -1e9) >= (C.EVERY or 30) then
        O.lastF = frame
        Assign(frame)
        Push(frame)
        Crush(frame)
    end
    ReleasePushed(frame)
    local LO = O.WG and O.WG.LabOrders
    local _, _, _, income = Spring.GetTeamResources(O.teamID, "metal")
    income = income or 0
    local have = 0
    for _ in pairs(spies) do have = have + 1 end
    if frame >= C.START_FRAME and income >= C.START_INCOME and not M.started then        -- once reached, for good (game 1: income dipped
        M.started = frame                                                                -- under the gate and the request kept being dropped)
        Echo(frame, "spies start (income %.0f)", income)
    end
    if LO and M.started and C.SPIES then
        local want = math.min(C.MAX, C.BASE + math.floor(math.max(0, income - C.START_INCOME) / C.INCOME_PER))
        -- renewed every tick (a request not renewed is dropped, and with it the spine's reason to keep the T2 bot lab), at least one always on order
        -- (at most MAX alive: with no group to go for they only wait at the stage)
        LO.Request("spy:bots", { picks = { ROLES.Get("spy_bot") }, n = (have < C.MAX) and math.max(1, want - have) or 0, tier = "normal", require = true })
        M.want = want
    end
    if frame - logF >= C.LOG_EVERY then
        logF = frame
        local modes = {}
        for _, sp in pairs(spies) do if sp.mode then modes[sp.mode] = (modes[sp.mode] or 0) + 1 end end
        local whys = {}
        for k, v in pairs(stats.why or {}) do whys[#whys + 1] = k .. " " .. v end
        table.sort(whys)
        Echo(frame, "%d spies (want %d, made %d, killed before blowing %d; attack %d, dive %d, escort %d, shadow %d, stage %d); %d blasts (%s): predicted %.0f, stunned %d enemies worth %.0f; %d dives, %d evades, %d push ticks, %d crush ticks (%d unit orders)",
            have, M.want or 0, stats.made, stats.lost, modes.attack or 0, modes.dive or 0, modes.escort or 0, modes.shadow or 0, modes.stage or 0, stats.blasts,
            table.concat(whys, ", "), stats.predicted, stats.stunned, stats.stunnedV, stats.dives or 0, stats.evades or 0, stats.pushes or 0,
            stats.crushTicks or 0, stats.crushUnits or 0)
    end
end

return M
