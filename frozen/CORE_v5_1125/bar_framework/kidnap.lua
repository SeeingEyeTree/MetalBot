-- bar_framework/kidnap.lua  (the kidnapping tool, tools/kidnaping.lua; user 2026-11-23, KIDNAP_BOT)
--
-- "If an enemy unit is stunned it cannot move and a transport can pick it up.  The unit can be reclaimed by rez bots for full value while in the
-- transport."  User 2026-11-23: rez bots CAN reclaim a unit inside a transport (tested in game).
--
-- ONE STRIKE AT A TIME, NOT A TRICKLE (user 2026-11-23, after game 2: 412 Shurikens fed one by one into enemy fighters for 4 reclaims): "You need to
-- first establish air superiority ... then it needs to make shurikens, they prevent raids and normal ground units can kill the stunned units.  Only
-- when there is a saved up number of figs, shurikens and transports should it try and get active further out on the map, and when it does that it
-- needs to pull everything ... It stuns things, fills as many transports as it has and then pulls all the air units back."
--
--   BUILD (phase "build"), in order, each asked of the labs only once the one before is met (WG.LabOrders, normal tier):
--     1. fighters (kidnap:fig): FIG_N, or FIG_ENEMY_MULT x the enemy fighters seen (in fighters' cost), whichever is more;
--     2. Shurikens (kidnap:shuri): SHURI_N.  Until a strike they are area_defence's home air (they stop raids; STUN_KILL's ground units kill
--        what they stun);
--     3. transports (kidnap:trans / kidnap:heavy): TRANS_N light, HEAVY_N heavy once the enemy has T2 -- the kidnap pool (claimed through the
--        transport broker over air_lift), parked at home.
--   READY when all three are met, our fighters outweigh the enemy's known fighters AIRSUP_RATIO times, and a target exists: the enemy ground group
--     with the most carryable value for its distance whose ground AA is under TARGET_AA_RATIO x our Shurikens.
--   MUSTER: EVERY fighter, Shuriken and pool transport is reserved (army_broker Reserve: no other system can order them) and gathers at a point
--     MUSTER_FRAC of the way to the target, until MUSTER_MIN_FRAC of them are there (or MUSTER_MAX_S).
--   IN: fighters FIGHT over the target, Shurikens stun there (air_micro AssignStuns, value first, one keeper per stunned unit), transports wait
--     behind and each takes the most valuable stunned unit it can lift.
--   OUT once every transport is loaded (or no free one can lift what is stunned), or nothing new was stunned for LOAD_IDLE_S, or STRIKE_MAX_S,
--     or ABORT_LOSS of the fighters died, or the target is gone: everything flies home together; loaded transports go to the jail.
--   Back at home (HOME_R or OUT_MAX_S) the units are given back (Unreserve) and the cycle starts again (COOLDOWN_S).
--   JAIL: JAIL_R (600) outside our eco footprint, on the side away from the enemy (user: the map-edge jail was too far for the rez bots).
--     unit_query.enemies drops a unit our transport carries, so no defence chases it.  A rez_broker job "jail" (prio JAIL_REZ_PRIO, over wrecks)
--     sends up to JAIL_REZ_PER rez bots to RECLAIM each cargo; the labs are asked for rez bots while cargo waits and fewer than JAIL_REZ exist.
--   [KID] rows: every phase change, a summary per strike, and the state every LOG_EVERY.
--
--   local KID = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/kidnap.lua")
--   KID.Init{ ARMY, UQ, EI, MM, RB, WG, teamID, allyID, cfg }   KID.Offer(uid, defID) -> false (Shurikens stay area_defence's)
--   KID.Update(frame)     KID.OnDestroyed(uid, teamID)     KID.Owns(uid)     KID.Phase()

local M = {}
local ROLES = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")
local R = function(role) return ROLES.Get(role) end

M.CFG = {
    STRIKES         = true,   -- false (user 2026-11-23: "turn off the shuriken kidnapping for now"): no fighter / Shuriken saving and no strikes;
                              -- the transport pool only follows up spy blasts (BLAST_SNATCH) and the home snatch (HOME_SNATCH_R)
    FIG_N           = 20,     -- fighters saved up before a strike ...
    FIG_ENEMY_MULT  = 1.5,    -- ... or this x the enemy fighters seen (by value), whichever is more
    FIG_MAX         = 80,
    SHURI_N         = 20,     -- Shurikens saved up (all of ours count: they are home defence until the strike)
    START_INCOME    = 300,    -- m/s (latched once reached): no transport / fighter / Shuriken requests and no pool before this (eco_sim 2026-11-23: the 8
                              -- transports asked for from minute 1 took the air lab from the nano block's air cons -- income 357 vs 456 at 10:00,
                              -- 339 / 555 with KIDNAP off; the same gate as the spies, the only thing the pool follows up with STRIKES off)
    TRANS_N         = 8,      -- light transports in the pool
    HEAVY_N         = 2,      -- heavy transports once the enemy has T2 (they lift what a light one cannot)
    PRIO            = 20,     -- transport broker prio (air_lift is 10)
    AIRSUP_RATIO    = 1.2,    -- our fighters' value over the enemy's known fighters' value before a strike
    ENEMY_AIR_AGE   = 3600,   -- enemy fighters seen within this many frames count
    TARGET_AA_RATIO = 1.0,    -- a group whose ground AA (within AA_R) is over this x our Shurikens' value is not a target
    AA_R            = 900,
    TARGET_AGE      = 900,    -- frames a group sighting counts
    MUSTER_FRAC     = 0.25,   -- the muster point: this share of the way from our spawn to the target
    MUSTER_R        = 700,
    MUSTER_MIN_FRAC = 0.8,
    MUSTER_MAX_S    = 45,
    STUN_R          = 1200,   -- stun / pick-up radius round the target
    TRANS_BACK      = 600,    -- transports wait this far behind the target (toward home) until something is stunned
    STRIKE_MAX_S    = 75,     -- after the Shurikens reach the target
    TRAVEL_MAX_S    = 60,     -- from IN until they reach it (else out)
    FOLLOW_R        = 1500,
    STRIKE_MAX_FRAC = 0.6,    -- a strike target is at most this share of the way from our spawn to the enemy's (game 4: both strikes went into
                              -- the enemy base and lost 41% of the fighters there)
    POST_FRAC       = 0.6,    -- between strikes idle transports park this share of the way from our spawn toward the spies' groups (on our half;
                              -- game 4: from home they reached a mid-map blast as its 20 s stun ended -- 50 pick-ups aborted)   -- the target follows the nearest enemy ground group seen this close to it
    BLAST_SNATCH    = true,   -- between strikes, idle transports grab what a spy blast stunned on our half of the map (game 3: 13 blasts stunned
                              -- 86 units worth 20k, mostly on our side, and nothing picked them up); the blast keeps them stunned ~20 s
    HOME_SNATCH_R   = 2500,   -- ... and any enemy ground unit stunned this close to our eco (area_defence's Shurikens; user 2026-11-23: "many units
                              -- stunned at 12 min and transports doing nothing"); 0 = off
    LOAD_IDLE_S     = 10,     -- out when nothing new was stunned or loaded for this long (after LOAD_GRACE_S)
    LOAD_GRACE_S    = 15,
    ABORT_LOSS      = 0.4,    -- out when this share of the fighters' value died
    HOME_R          = 1500,   -- the strike is over when MOST units are this close to our spawn ...
    OUT_MAX_S       = 45,     -- ... or after this long
    COOLDOWN_S      = 30,
    MIN_CARGO       = 40,     -- metal: lighter stunned units are not worth a trip
    BLAST_R         = 450,    -- during a strike, pick-ups also round a spy blast this far from it
    PICKUP_TIMEOUT  = 20 * 30,
    JAIL_R          = 600,
    JAIL_EDGE       = 250,
    JAIL_EVERY      = 3600,
    JAIL_ARRIVE     = 250,
    JAIL_SPREAD     = 120,
    JAIL_REZ        = 3,
    JAIL_REZ_PER    = 2,
    JAIL_REZ_PRIO   = 70,
    LOG_EVERY       = 1800,
}

local CMD_MOVE, CMD_FIGHT, CMD_STOP, CMD_LOAD, CMD_UNLOAD, CMD_RECLAIM = 10, 16, 0, 75, 81, 90
local ROLE = "KIDNAP"
local O, C, AT, TB, AM
local trans = {}         -- [tid] = { state = "idle" | "pickup" | "carry" | "jail", cargo, cargoV, since, defID, ordF }
local taken = {}         -- [enemy uid] = tid
local jail, jailF = nil, -1e9
local jailers = {}       -- [rez uid] = cargo
local phase, phaseF = "build", 0
local strike             -- the strike under way: { target, fig = {[uid]=defID}, shuri = {...}, figV0, mx, mz, lastAct, n = {...} }
local cooldownUntil = 0
local stats = { strikes = 0, stuns = 0, loads = 0, reclaimed = 0, nReclaimed = 0, lost = 0, transLost = 0, figLost = 0, shuriLost = 0, aborted = 0 }
local logF = -1e9
M.want = {}

local function Clock(f) return string.format("%d:%02d", math.floor(f / 1800), math.floor(f / 30) % 60) end
local function Alive(id) return id ~= nil and Spring.GetUnitDefID(id) ~= nil end
local function Dist(ax, az, bx, bz) return math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2) end
local UV = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_value.lua")
local function Value(defID) return UV.Value(defID) end          -- unit_value.lua (user 2026-11-23)
local function Echo(frame, fmt, ...) Spring.Echo("[KID] " .. Clock(frame) .. " " .. string.format(fmt, ...)) end

local function Stunned(eid)
    if Spring.GetUnitIsStunned then
        local _, stunned = Spring.GetUnitIsStunned(eid)
        if stunned then return true end
    end
    local hp, mhp, para = Spring.GetUnitHealth(eid)
    return (mhp and para and mhp > 0 and para >= mhp) and true or false
end

function M.Init(o)
    O = o
    C = {}
    for k, v in pairs(M.CFG) do C[k] = v end
    for k, v in pairs(o.cfg or {}) do C[k] = v end
    M.C = C
    AT = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/air_transport.lua")
    TB = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/transport_broker.lua").Get(o.WG)
    local AMm = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/defence/air_micro.lua")
    AM = AMm.New{ ARMY = o.ARMY, UQ = o.UQ, EI = o.EI, allyID = o.allyID, airPack = nil, role = ROLE,
        base = function() return o.MM.Home() end,
        groupOf = function() return strike and strike.target end }
    AM.STUN.R = C.STUN_R
    if o.RB and o.RB.AddJob then
        o.RB.AddJob{ name = "jail", prio = C.JAIL_REZ_PRIO, urgent = false,
            find = function(bot)
                if not jail then return nil end
                local n = {}
                for rid, cargo in pairs(jailers) do
                    if Alive(rid) and Alive(cargo) then n[cargo] = (n[cargo] or 0) + 1 else jailers[rid] = nil end
                end
                local best, bd
                for tid, t in pairs(trans) do
                    if t.state == "jail" and Alive(t.cargo) and (n[t.cargo] or 0) < C.JAIL_REZ_PER then
                        local x, _, z = Spring.GetUnitPosition(tid)
                        local d = x and Dist(bot.x, bot.z, x, z)
                        if d and (not bd or d < bd) then best, bd = t.cargo, d end
                    end
                end
                if best then jailers[bot.uid] = best; return { kind = "jail", id = best } end       -- (rez_broker reads target fields: a table)
                return nil
            end,
            valid = function(bot, st)
                local id = st.target and st.target.id
                local ok = Alive(id) and taken[id] ~= nil and trans[taken[id]] ~= nil and trans[taken[id]].state == "jail"
                if not ok then jailers[bot.uid] = nil end
                return ok
            end,
            claim = function(bot, st) return { role = "REZ", cmd = CMD_RECLAIM, targetID = st.target.id } end,
        }
    end
    if o.WG then o.WG.Kidnap = M end
    Echo(0, "on: save up %d+ fighters (x%.1f the enemy's), then %d Shurikens, then %d + %d transports; strike when our fighters are %.1fx the enemy's; jail %d outside the eco",
        C.FIG_N, C.FIG_ENEMY_MULT, C.SHURI_N, C.TRANS_N, C.HEAVY_N, C.AIRSUP_RATIO, C.JAIL_R)
end

function M.Owns(uid) return strike ~= nil and (strike.fig[uid] ~= nil or strike.shuri[uid] ~= nil) end
function M.Phase() return phase end
function M.Jail() return jail end
function M.Stats() return stats end
function M.Offer() return false end

-- spy_bomb.lua's follow-up check: idle pool transports that would go for a stun at (x, z) and get there within `frames` (between strikes only on
-- our half of the map, like the snatch; during a strike's IN phase anywhere)
function M.ReadyTransports(x, z, frames)
    if not O or phase == "muster" or phase == "out" then return 0 end
    if phase == "build" then
        if not C.BLAST_SNATCH then return 0 end
        local hx, hz = O.MM.Home()
        local mx, mz = O.MM.MapSize()
        if not (hx and mx) or Dist(x, z, hx, hz) >= Dist(x, z, mx - hx, mz - hz) then return 0 end
    end
    local n = 0
    for tid, t in pairs(trans) do
        if t.state == "idle" then
            local tx, _, tz = Spring.GetUnitPosition(tid)
            local sp = (UnitDefs[t.defID] or {}).speed or 150
            if tx and Dist(tx, tz, x, z) / math.max(sp, 1) * 30 <= frames - 60 then n = n + 1 end
        end
    end
    return n
end         -- (the Shurikens stay area_defence's until a strike reserves them)

function M.OnDestroyed(uid)
    if strike then
        if strike.fig[uid] then strike.fig[uid] = nil; stats.figLost = stats.figLost + 1; strike.n.figLost = strike.n.figLost + 1 end
        if strike.shuri[uid] then strike.shuri[uid] = nil; stats.shuriLost = stats.shuriLost + 1; strike.n.shuriLost = strike.n.shuriLost + 1 end
    end
    if trans[uid] then
        local t = trans[uid]
        if t.cargo then taken[t.cargo] = nil end
        trans[uid] = nil
        stats.transLost = stats.transLost + 1
        if strike then strike.n.transLost = strike.n.transLost + 1 end
    end
    if O and O.ARMY then O.ARMY.Unreserve(uid) end
end

local function SetPhase(frame, p, fmt, ...)
    phase, phaseF = p, frame
    Echo(frame, "phase %s: " .. fmt, string.upper(p), ...)
end

-- ── our air ────────────────────────────────────────────────────────────────────

local function IsFighter(defID)
    local d = UnitDefs[defID]
    return d ~= nil and d.canFly == true and (d.transportCapacity or 0) == 0 and O.UQ.is_dedicated_aa and O.UQ.is_dedicated_aa(defID) and true or false
end

-- our finished fighters and Shurikens: { [uid] = defID } each, and their values
local function OurAir()
    local fig, shuri, fv, sv = {}, {}, 0, 0
    local stunner = R("stunner")
    for _, uid in ipairs(Spring.GetTeamUnits(O.teamID) or {}) do
        local d = Spring.GetUnitDefID(uid)
        if d and not Spring.GetUnitIsBeingBuilt(uid) then
            local ud = UnitDefs[d]
            if ud and ud.name == stunner then shuri[uid] = d; sv = sv + Value(d)
            elseif IsFighter(d) then fig[uid] = d; fv = fv + Value(d) end
        end
    end
    return fig, shuri, fv, sv
end

local function Count(t) local n = 0; for _ in pairs(t) do n = n + 1 end; return n end

-- enemy fighters (armed air that hits air) seen within ENEMY_AIR_AGE: value; within r of (x, z) when given
local function EnemyFighters(frame, x, z, r)
    local v = 0
    for _, rec in pairs(O.EI.Records() or {}) do
        local c = rec.c
        if c and c.air and c.armed and c.hitsAir and rec.x and frame - (rec.frame or -1e9) <= C.ENEMY_AIR_AGE
           and (not x or Dist(rec.x, rec.z, x, z) <= r) then
            v = v + (c.value or 0)
        end
    end
    return v
end

-- enemy ground AA round (x, z)
local function GroundAA(frame, x, z, r)
    local v = 0
    for _, rec in pairs(O.EI.Records() or {}) do
        local c = rec.c
        if c and c.hitsAir and c.armed and not c.air and rec.x and frame - (rec.frame or -1e9) <= 1800 and Dist(rec.x, rec.z, x, z) <= r then
            v = v + (c.value or 0)
        end
    end
    return v
end

-- ── the jail ───────────────────────────────────────────────────────────────────

local function EnemyBuildings()
    local out = {}
    for _, rec in pairs(O.EI.Records() or {}) do
        if rec.c and not rec.c.mobile and rec.x then out[#out + 1] = rec end
    end
    return out
end

-- JAIL_R outside our eco footprint, on the side away from the enemy: rays from our spawn every 15 degrees; on each, the first point JAIL_R past
-- the footprint (map_model BaseDist); the one farthest from the enemy's buildings wins (re-picked every JAIL_EVERY: the footprint grows)
local function PickJail(frame)
    local MM = O.MM
    local mx, mz = MM.MapSize()
    local hx, hz = MM.Home()
    if not (mx and hx) then return end
    local foes = EnemyBuildings()
    if #foes == 0 then foes = { { x = mx - hx, z = mz - hz } } end
    local function FoeDist(x, z)
        local best = math.huge
        for _, r in ipairs(foes) do best = math.min(best, Dist(x, z, r.x, r.z)) end
        return best
    end
    local e = C.JAIL_EDGE
    local best, bs
    for deg = 0, 345, 15 do
        local dx, dz = math.cos(math.rad(deg)), math.sin(math.rad(deg))
        for d = 128, math.max(mx, mz), 64 do
            local x, z = hx + dx * d, hz + dz * d
            if x < e or z < e or x > mx - e or z > mz - e then break end
            local bd = MM.BaseDist and MM.BaseDist(x, z) or d
            if bd >= C.JAIL_R then
                local s = FoeDist(x, z)
                if not bs or s > bs then best, bs = { x = x, z = z }, s end
                break
            end
        end
    end
    if best and (not jail or Dist(best.x, best.z, jail.x, jail.z) > 300) then
        jail = best
        Echo(frame, "jail at (%d, %d): %d outside our eco, %.0f from the enemy's buildings", best.x, best.z, C.JAIL_R, bs or 0)
    end
    jailF = frame
end

-- ── targets ────────────────────────────────────────────────────────────────────

local function LightTransportDef() return UnitDefNames and UnitDefNames[R("transport_air")] end

local function PickTarget(frame, shuriV)
    local hx, hz = O.MM.Home()
    local light = LightTransportDef()
    local recs = O.EI.Records() or {}
    local best, bs
    for _, g in ipairs(O.EI.Groups(frame, 450, C.TARGET_AGE) or {}) do
        if not g.air and g.armedValue > 0 then
            local carry = 0
            for _, uid in ipairs(g.uids or {}) do
                local rec = recs[uid]
                if rec and rec.c and not rec.c.air then
                    local ok = light and AT.CanCarry(light.id, rec.defID)
                    carry = carry + (rec.c.value or 0) * (ok and 1 or 0.4)
                end
            end
            local mx, mz = O.MM.MapSize()
            local ex, ez = (mx or 0) - hx, (mz or 0) - hz
            local reach = Dist(hx, hz, g.x, g.z) <= C.STRIKE_MAX_FRAC * Dist(hx, hz, ex, ez)
            if reach and GroundAA(frame, g.x, g.z, C.AA_R) <= C.TARGET_AA_RATIO * math.max(shuriV, 1) then
                local s = carry / (Dist(hx, hz, g.x, g.z) + 1500)
                if not bs or s > bs then best, bs = { x = g.x, z = g.z, value = carry, n = g.n }, s end
            end
        end
    end
    return best
end

-- ── transports ─────────────────────────────────────────────────────────────────

local function Order(tid, t, cmd, params)
    Spring.GiveOrderToUnit(tid, cmd, params, {})
    t.ordF = Spring.GetGameFrame()
end

local function Busy(tid)
    local tr = Spring.GetUnitIsTransporting and Spring.GetUnitIsTransporting(tid)
    if tr and #tr > 0 then return true end
    local cmds = Spring.GetUnitCommands and Spring.GetUnitCommands(tid, 1)
    local c1 = cmds and cmds[1]
    return c1 ~= nil and (c1.id == CMD_LOAD or c1.id == CMD_UNLOAD)
end

local function Heavy(defID) local d = UnitDefs[defID]; return d ~= nil and (d.transportMass or 0) > 1000 end

local function PoolCounts()
    local l, h = 0, 0
    for _, t in pairs(trans) do if Heavy(t.defID) then h = h + 1 else l = l + 1 end end
    return l, h
end

local function GrowPool(frame, wantL, wantH)
    local haveL, haveH = PoolCounts()
    if haveL >= wantL and haveH >= wantH then return haveL, haveH end
    local ferry, sink = {}, {}                -- (published as arrays of unit ids: look them up as sets)
    for _, id in ipairs((O.WG and O.WG.NcFerryTids) or {}) do ferry[id] = true end
    for k, v in pairs((O.WG and O.WG.SinkLiftTids) or {}) do if type(v) == "number" then sink[v] = true else sink[k] = true end end
    for _, tid in ipairs(Spring.GetTeamUnits(O.teamID) or {}) do
        local d = Spring.GetUnitDefID(tid)
        if not trans[tid] and TB.IsTransport(d) and not Spring.GetUnitIsBeingBuilt(tid) and not ferry[tid] and not sink[tid] then
            local own = TB.Owner(tid)
            local heavy = Heavy(d)
            local room = heavy and (haveH < wantH) or (not heavy and haveL < wantL)
            if room and (own == nil or own == "air_lift") and not Busy(tid) then
                if TB.Claim("kidnap", tid, C.PRIO, function(lost) local t = trans[lost]; if t and t.cargo then taken[t.cargo] = nil end; trans[lost] = nil end) then
                    trans[tid] = { state = "idle", defID = d, since = frame }
                    if heavy then haveH = haveH + 1 else haveL = haveL + 1 end
                end
            end
        end
    end
    return haveL, haveH
end

local function SetIdle(tid, t, frame)
    if t.cargo then taken[t.cargo] = nil end
    t.state, t.cargo, t.cargoV, t.since, t.ordF = "idle", nil, nil, frame, nil
end

local function RouteTo(frame, tid, x, z, tx, tz)
    local SR = O.WG and O.WG.SafeRoute
    if SR and SR.Next then
        local nx, nz = SR.Next(frame, x, z, tx, tz, "air", 200, tid)
        if nx then return nx, nz end
    end
    return tx, tz
end

local function MoveT(frame, tid, t, x, z, every)
    if t.ordF and frame - t.ordF < (every or 150) and t.postX and Dist(x, z, t.postX, t.postZ) < 200 then return end
    t.postX, t.postZ = x, z
    Order(tid, t, CMD_MOVE, { x, Spring.GetGroundHeight(x, z) or 0, z })
end

-- where idle transports wait: home, the muster point, or behind the target
local function IdlePost()
    local hx, hz = O.MM.Home()
    if strike and (phase == "muster") then return strike.mx, strike.mz end
    if strike and phase == "in" then
        local tx, tz = strike.target.x, strike.target.z
        local d = math.max(1, Dist(tx, tz, hx, hz))
        local k = math.max(0, d - C.TRANS_BACK) / d
        return hx + (tx - hx) * k, hz + (tz - hz) * k
    end
    -- between strikes: toward the spies' groups (where blasts come from), on our half
    local SP = O.WG and O.WG.SpyBomb
    local px, pz
    if SP and SP.ShadowCentre then px, pz = SP.ShadowCentre() end     -- (two values: not `SP and SP.ShadowCentre()`)
    if px then
        local mx, mz = O.MM.MapSize()
        local x, z = hx + (px - hx) * C.POST_FRAC, hz + (pz - hz) * C.POST_FRAC
        if mx and Dist(x, z, hx, hz) > Dist(x, z, mx - hx, mz - hz) then          -- past the middle: back to the middle
            local cx, cz = mx / 2, mz / 2
            x, z = hx + (cx - hx) * 0.9, hz + (cz - hz) * 0.9
        end
        return x, z
    end
    local ax, az = O.MM.Axis()
    return hx - (ax or 0) * 300, hz - (az or 0) * 300
end

local function StepTransports(frame)
    local wx, wz = IdlePost()
    local slot = 0
    for tid, t in pairs(trans) do
        if not Alive(tid) then trans[tid] = nil
        else
            local x, _, z = Spring.GetUnitPosition(tid)
            if t.state == "pickup" then
                local carrier = Alive(t.cargo) and Spring.GetUnitTransporter(t.cargo)
                if carrier == tid then
                    t.state, t.since = "carry", frame
                    stats.loads = stats.loads + 1
                    if strike then strike.n.loads, strike.n.loadV, strike.lastAct = strike.n.loads + 1, strike.n.loadV + (t.cargoV or 0), frame end
                    Echo(frame, "transport %d LOADED %s (%.0f)", tid, (UnitDefs[Spring.GetUnitDefID(t.cargo) or -1] or {}).name or "?", t.cargoV or 0)
                elseif not Alive(t.cargo) or frame - t.since > C.PICKUP_TIMEOUT or (not Stunned(t.cargo) and frame - t.since > 150) or phase == "out" then
                    stats.aborted = stats.aborted + 1
                    Order(tid, t, CMD_STOP, {})
                    SetIdle(tid, t, frame)
                end
            end
            if t.state == "carry" then
                if not Alive(t.cargo) then
                    stats.lost = stats.lost + 1
                    Echo(frame, "transport %d: its cargo died on the way to the jail", tid)
                    SetIdle(tid, t, frame)
                elseif jail and x then
                    if Dist(x, z, jail.x, jail.z) <= C.JAIL_ARRIVE then
                        t.state, t.since = "jail", frame
                        Echo(frame, "transport %d at the jail with its cargo", tid)
                    elseif not t.ordF or frame - t.ordF >= 150 then
                        local nx, nz = RouteTo(frame, tid, x, z, jail.x, jail.z)
                        Order(tid, t, CMD_MOVE, { nx, Spring.GetGroundHeight(nx, nz) or 0, nz })
                    end
                end
            end
            if t.state == "jail" then
                if not Alive(t.cargo) then
                    stats.reclaimed, stats.nReclaimed = stats.reclaimed + (t.cargoV or 0), stats.nReclaimed + 1
                    Echo(frame, "cargo of transport %d reclaimed at the jail (%.0f)", tid, t.cargoV or 0)
                    SetIdle(tid, t, frame)
                elseif Spring.GetUnitTransporter(t.cargo) ~= tid then
                    stats.lost = stats.lost + 1
                    Echo(frame, "transport %d: its cargo is no longer in it (dropped?) at the jail", tid)
                    SetIdle(tid, t, frame)
                elseif jail and (not t.ordF or frame - t.ordF >= 300) then
                    slot = slot + 1
                    local a = slot * 2.4
                    Order(tid, t, CMD_MOVE, { jail.x + math.cos(a) * C.JAIL_SPREAD, 0, jail.z + math.sin(a) * C.JAIL_SPREAD })
                end
            end
            if t.state == "idle" and x and wx then
                local nx, nz = RouteTo(frame, tid, x, z, wx, wz)
                MoveT(frame, tid, t, nx, nz, phase == "in" and 60 or 300)
            end
        end
    end
end

-- stunned enemy ground units round the target (and fresh spy blasts): the nearest free transport that can lift each goes for it
local function AssignPickups(frame, spots)
    local cands, seen = {}, {}
    for _, s in ipairs(spots) do
        for _, eid in ipairs(Spring.GetUnitsInCylinder(s.x, s.z, s.r) or {}) do
            if not seen[eid] then
                seen[eid] = true
                local defID = Spring.GetUnitDefID(eid)
                if defID and Spring.GetUnitAllyTeam(eid) ~= O.allyID and O.UQ.is_mobile(defID) and not O.UQ.is_air(defID)
                   and not taken[eid] and not Spring.GetUnitTransporter(eid) and Value(defID) >= C.MIN_CARGO and Stunned(eid) then
                    cands[#cands + 1] = { id = eid, defID = defID, v = Value(defID) }
                end
            end
        end
    end
    table.sort(cands, function(a, b) if a.v ~= b.v then return a.v > b.v end return a.id < b.id end)
    local liftable = 0
    for _, c in ipairs(cands) do
        local ex, _, ez = Spring.GetUnitPosition(c.id)
        local best, bd
        for tid, t in pairs(trans) do
            if t.state == "idle" and AT.CanCarry(t.defID, c.defID) then
                local x, _, z = Spring.GetUnitPosition(tid)
                local d = x and ex and Dist(x, z, ex, ez)
                if d and (not bd or d < bd) then best, bd = tid, d end
            end
        end
        if best then
            local t = trans[best]
            t.state, t.cargo, t.cargoV, t.since = "pickup", c.id, c.v, frame
            taken[c.id] = best
            stats.stuns = stats.stuns + 1
            if strike then strike.n.pickups, strike.lastAct = strike.n.pickups + 1, frame end
            Order(best, t, CMD_LOAD, { c.id })
        end
        for _, t in pairs(trans) do if t.state == "idle" and AT.CanCarry(t.defID, c.defID) then liftable = liftable + 1; break end end
    end
    return #cands, liftable
end

-- ── the strike ─────────────────────────────────────────────────────────────────

-- reserve for the strike: its current duty is dropped first (a held RETREAT / RAID claim would refuse ours), then only ROLE may order it
local function Reserve(set)
    for uid in pairs(set) do O.ARMY.Release(uid); O.ARMY.Reserve(uid, ROLE) end
end

local function EndStrike(frame)
    if not strike then return end
    for _, set in ipairs({ strike.fig, strike.shuri }) do
        for uid in pairs(set) do
            O.ARMY.Unreserve(uid)
            if O.ARMY.RoleOf(uid) == ROLE then O.ARMY.Release(uid) end
            AM.STUN.target[uid] = nil
        end
    end
    local n = strike.n
    Echo(frame, "strike %d OVER: %d pick-ups, %d loaded worth %.0f; lost %d fighters, %d Shurikens, %d transports (%ds)",
        stats.strikes, n.pickups, n.loads, n.loadV, n.figLost, n.shuriLost, n.transLost, (frame - strike.startF) / 30)
    strike = nil
    cooldownUntil = frame + C.COOLDOWN_S * 30
end

local function Claim(frame, uid, cmd, x, z)
    O.ARMY.Claim(O.ARMY.PRIO.RAID, uid, { role = ROLE, cmd = cmd, x = x, z = z }, frame)
end

local function Spread(i, n, r)
    local a = i * 2.4
    local rr = r * math.sqrt(i / math.max(1, n))
    return math.cos(a) * rr, math.sin(a) * rr
end

local function FigValue()
    local v = 0
    for uid, d in pairs(strike.fig) do if Alive(uid) then v = v + Value(d) end end
    return v
end

local function StepStrike(frame)
    local s = strike
    for _, set in ipairs({ s.fig, s.shuri }) do for uid in pairs(set) do if not Alive(uid) then set[uid] = nil end end end
    local hx, hz = O.MM.Home()
    local figs, shuris = {}, {}
    for uid in pairs(s.fig) do figs[#figs + 1] = uid end
    for uid in pairs(s.shuri) do shuris[#shuris + 1] = uid end
    table.sort(figs); table.sort(shuris)
    local all = #figs + #shuris
    if phase == "muster" then
        local near = 0
        for i, uid in ipairs(figs) do
            local ox, oz = Spread(i, #figs, 300)
            Claim(frame, uid, CMD_MOVE, s.mx + ox, s.mz + oz)
            local x, _, z = Spring.GetUnitPosition(uid)
            if x and Dist(x, z, s.mx, s.mz) <= C.MUSTER_R then near = near + 1 end
        end
        for i, uid in ipairs(shuris) do
            local ox, oz = Spread(i, #shuris, 250)
            Claim(frame, uid, CMD_MOVE, s.mx + ox, s.mz + oz)
            local x, _, z = Spring.GetUnitPosition(uid)
            if x and Dist(x, z, s.mx, s.mz) <= C.MUSTER_R then near = near + 1 end
        end
        if near >= C.MUSTER_MIN_FRAC * all or frame - phaseF >= C.MUSTER_MAX_S * 30 then
            s.lastAct, s.figV0 = frame, FigValue()
            for _, uid in ipairs(shuris) do O.ARMY.Release(uid) end        -- the stuns are RESPOND claims: drop the RAID muster claim first
            SetPhase(frame, "in", "%d of %d gathered; %d fighters, %d Shurikens, %d transports go at (%d, %d), %d units worth %.0f",
                near, all, #figs, #shuris, Count(trans), s.target.x, s.target.z, s.target.n or 0, s.target.value)
        end
        return
    end
    if phase == "in" then
        -- the target follows its group (the sighting was the group's last spot)
        local bestG, bd
        for _, g in ipairs(O.EI.Groups(frame, 450, 300) or {}) do
            if not g.air then
                local d = Dist(g.x, g.z, s.target.x, s.target.z)
                if d <= C.FOLLOW_R and (not bd or d < bd) then bestG, bd = g, d end
            end
        end
        if bestG then s.target.x, s.target.z = bestG.x, bestG.z end
        local tx, tz = s.target.x, s.target.z
        if not s.arrivedF then
            local sx, sz, n = 0, 0, 0
            for _, uid in ipairs(shuris) do
                local x, _, z = Spring.GetUnitPosition(uid)
                if x then sx, sz, n = sx + x, sz + z, n + 1 end
            end
            if n > 0 and Dist(sx / n, sz / n, tx, tz) <= C.STUN_R then
                s.arrivedF, s.lastAct = frame, frame
                Echo(frame, "strike %d at the target (%d, %d) after %ds", stats.strikes, tx, tz, (frame - phaseF) / 30)
            end
        end
        for i, uid in ipairs(figs) do                         -- the fighters sweep the air over the target
            local ox, oz = Spread(i, #figs, 400)
            Claim(frame, uid, CMD_FIGHT, tx + ox, tz + oz)
        end
        if #shuris > 0 then
            AM.AssignStuns(frame, shuris, AM.STUN, tx, tz, { stunCheck = true, aaFirst = true,
                rank = function(eid)
                    local d = Spring.GetUnitDefID(eid)
                    local light = LightTransportDef()
                    local v = Value(d)
                    if light and d and not AT.CanCarry(light.id, d) then v = v * 0.4 end
                    return -v
                end })
        end
        local spots = { { x = tx, z = tz, r = C.STUN_R } }
        for _, b in ipairs((O.WG and O.WG.SpyBlasts) or {}) do
            if frame <= (b.untilF or 0) and Dist(b.x, b.z, tx, tz) <= 2 * C.STUN_R then spots[#spots + 1] = { x = b.x, z = b.z, r = C.BLAST_R } end
        end
        local nCand, liftable = AssignPickups(frame, spots)
        local arrived = s.arrivedF
        local free, busy = 0, 0
        for _, t in pairs(trans) do
            if t.state == "idle" then free = free + 1 elseif t.state == "pickup" then busy = busy + 1 end
        end
        local why
        local figV = FigValue()
        if #shuris == 0 then why = "no Shurikens left"
        elseif free == 0 and busy == 0 then why = "every transport is loaded"
        elseif s.figV0 > 0 and figV < (1 - C.ABORT_LOSS) * s.figV0 then why = string.format("lost %.0f%% of the fighters", 100 * (1 - figV / s.figV0))
        elseif not arrived and frame - phaseF >= C.TRAVEL_MAX_S * 30 then why = "did not reach the target"
        elseif arrived and busy == 0 and nCand > 0 and liftable == 0 and free > 0 and frame - arrived > C.LOAD_GRACE_S * 30 then why = "nothing stunned a free transport can lift"
        elseif arrived and frame - arrived >= C.STRIKE_MAX_S * 30 then why = "time"
        elseif arrived and busy == 0 and frame - arrived >= C.LOAD_GRACE_S * 30 and frame - s.lastAct >= C.LOAD_IDLE_S * 30 then why = "nothing new stunned or loaded" end
        if why then SetPhase(frame, "out", "%s -- everything flies home", why) end
        return
    end
    if phase == "out" then
        local home = 0
        for i, uid in ipairs(figs) do
            local ox, oz = Spread(i, #figs, 400)
            Claim(frame, uid, CMD_MOVE, hx + ox, hz + oz)
            local x, _, z = Spring.GetUnitPosition(uid)
            if x and Dist(x, z, hx, hz) <= C.HOME_R then home = home + 1 end
        end
        for i, uid in ipairs(shuris) do
            AM.STUN.target[uid] = nil
            local ox, oz = Spread(i, #shuris, 350)
            Claim(frame, uid, CMD_MOVE, hx + ox, hz + oz)
            local x, _, z = Spring.GetUnitPosition(uid)
            if x and Dist(x, z, hx, hz) <= C.HOME_R then home = home + 1 end
        end
        if home >= 0.8 * all or frame - phaseF >= C.OUT_MAX_S * 30 then
            EndStrike(frame)
            SetPhase(frame, "build", "%d of %d units home; saving up again", home, all)
        end
    end
end

-- ── labs ───────────────────────────────────────────────────────────────────────

local function Requests(frame, nFig, nShuri, haveL, haveH, figWant, wantH)
    local LO = O.WG and O.WG.LabOrders
    if not LO then return end
    -- in order: fighters, then Shurikens, then transports (user: "the order of building things"); STRIKES off: transports only
    if not C.STRIKES then nFig, nShuri, figWant = math.huge, math.huge, 0 end
    if nFig < figWant then
        LO.Request("kidnap:fig", { picks = { R("fighter_t2"), R("fighter_t1") }, n = figWant - nFig, tier = "normal", require = false })
        M.step = "fighters"
    elseif nShuri < C.SHURI_N then
        LO.Request("kidnap:shuri", { picks = { R("stunner") }, n = C.SHURI_N - nShuri, tier = "normal", require = false })
        M.step = "Shurikens"
    elseif haveL < C.TRANS_N or haveH < wantH then
        if haveL < C.TRANS_N then LO.Request("kidnap:trans", { picks = { R("transport_air") }, n = C.TRANS_N - haveL, tier = "normal", held_ok = true, require = false }) end
        if haveH < wantH then LO.Request("kidnap:heavy", { picks = { R("transport_heavy"), R("transport_heavy_t1") }, n = wantH - haveH, tier = "normal", held_ok = true, require = false }) end
        M.step = "transports"
    else
        M.step = "saved"
    end
    local waiting = 0
    for _, t in pairs(trans) do if t.state == "jail" or t.state == "carry" then waiting = waiting + 1 end end
    if waiting > 0 and O.RB and O.RB.Status then
        local bots = (O.RB.Status() or {}).bots or 0
        if bots < C.JAIL_REZ then LO.Request("kidnap:rez", { picks = { R("rez_bot") }, n = C.JAIL_REZ - bots, tier = "normal", require = false }) end
    end
end

function M.Update(frame)
    if not O then return end
    if not jail or frame - jailF >= C.JAIL_EVERY then PickJail(frame) end
    local fig, shuri, figV, shuriV = OurAir()
    local nFig, nShuri = Count(fig), Count(shuri)
    local enemyFigV = EnemyFighters(frame)
    local figCost = Value(UnitDefNames and UnitDefNames[R("fighter_t1")] and UnitDefNames[R("fighter_t1")].id)
    local figWant = math.min(C.FIG_MAX, math.max(C.FIG_N, math.ceil(C.FIG_ENEMY_MULT * enemyFigV / math.max(figCost, 1))))
    local wantH = (O.EI.First and O.EI.First("t2")) and C.HEAVY_N or 0
    if not M.started then
        local _, _, _, inc = Spring.GetTeamResources(O.teamID, "metal")
        if (inc or 0) >= C.START_INCOME then M.started = frame; Echo(frame, "start (income %.0f)", inc) else return end
    end
    local haveL, haveH = GrowPool(frame, C.TRANS_N, wantH)
    M.want = { fig = figWant, shuri = C.SHURI_N, light = C.TRANS_N, heavy = wantH }
    if phase == "build" then
        Requests(frame, nFig, nShuri, haveL, haveH, figWant, wantH)
        local saved = nFig >= figWant and nShuri >= C.SHURI_N and haveL >= C.TRANS_N and haveH >= wantH
        local sup = figV >= C.AIRSUP_RATIO * enemyFigV
        if C.STRIKES and saved and sup and frame >= cooldownUntil then
            local target = PickTarget(frame, shuriV)
            if target then
                local hx, hz = O.MM.Home()
                stats.strikes = stats.strikes + 1
                strike = { target = target, fig = fig, shuri = shuri, startF = frame, lastAct = frame, figV0 = figV,
                           mx = hx + (target.x - hx) * C.MUSTER_FRAC, mz = hz + (target.z - hz) * C.MUSTER_FRAC,
                           n = { pickups = 0, loads = 0, loadV = 0, figLost = 0, shuriLost = 0, transLost = 0 } }
                Reserve(fig); Reserve(shuri)
                for _, t in pairs(trans) do if t.state == "idle" then t.ordF = nil end end
                SetPhase(frame, "muster", "strike %d: %d fighters (%.0f vs the enemy's %.0f), %d Shurikens, %d + %d transports gather at (%d, %d) for (%d, %d) worth %.0f",
                    stats.strikes, nFig, figV, enemyFigV, nShuri, haveL, haveH, strike.mx, strike.mz, target.x, target.z, target.value)
            elseif frame - (M.noTargetF or -1e9) >= 1800 then
                M.noTargetF = frame
                Echo(frame, "saved up, no target (none whose ground AA is under %.1fx our Shurikens' %.0f)", C.TARGET_AA_RATIO, shuriV)
            end
        end
    else
        -- units made during the strike stay with their usual owners; the strike's own units are in strike.fig / strike.shuri
        StepStrike(frame)
    end
    -- BLAST_SNATCH: between strikes, idle transports go for what a fresh spy blast stunned on our half of the map
    if phase == "build" and C.BLAST_SNATCH then
        local hx, hz = O.MM.Home()
        local mx, mz = O.MM.MapSize()
        local spots = {}
        for _, b in ipairs((O.WG and O.WG.SpyBlasts) or {}) do
            if frame <= (b.untilF or 0) - 60 and hx and mx and Dist(b.x, b.z, hx, hz) < Dist(b.x, b.z, mx - hx, mz - hz) then
                spots[#spots + 1] = { x = b.x, z = b.z, r = C.BLAST_R }
            end
        end
        -- stunned enemy ground units near our eco (the home Shurikens' work): a small spot on each
        if (C.HOME_SNATCH_R or 0) > 0 and O.MM.BaseDist then
            for uid, rec in pairs(O.EI.Records() or {}) do
                local c = rec.c
                if c and c.mobile and not c.air and rec.x and frame - (rec.frame or -1e9) <= 30 and not taken[uid]
                   and O.MM.BaseDist(rec.x, rec.z) <= C.HOME_SNATCH_R and Stunned(uid) then
                    spots[#spots + 1] = { x = rec.x, z = rec.z, r = 120 }
                end
            end
        end
        if #spots > 0 then
            local before = stats.stuns
            AssignPickups(frame, spots)
            if stats.stuns > before then Echo(frame, "snatch: %d transports sent to stunned units (spy blasts / near our eco)", stats.stuns - before) end
        end
    end
    StepTransports(frame)
    if frame - logF >= C.LOG_EVERY then
        logF = frame
        local st = {}
        for _, t in pairs(trans) do st[t.state] = (st[t.state] or 0) + 1 end
        Echo(frame, "%s (%s): fighters %d/%d (%.0f vs enemy %.0f), Shurikens %d/%d, transports %d/%d + %d/%d (idle %d, pickup %d, carry %d, jail %d); %d strikes, %d loads, reclaimed %d / %.0f, cargo lost %d, aborted %d; lost %d fighters, %d Shurikens, %d transports in strikes",
            phase, M.step or "-", nFig, figWant, figV, enemyFigV, nShuri, C.SHURI_N, haveL, C.TRANS_N, haveH, wantH, st.idle or 0, st.pickup or 0, st.carry or 0, st.jail or 0,
            stats.strikes, stats.loads, stats.nReclaimed, stats.reclaimed, stats.lost, stats.aborted, stats.figLost, stats.shuriLost, stats.transLost)
    end
end

return M
