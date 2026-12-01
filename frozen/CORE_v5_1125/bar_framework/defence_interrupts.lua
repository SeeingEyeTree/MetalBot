-- bar_framework/defence_interrupts.lua -- DEFENCE INTERRUPTS (user 2026-11-23, with the forward spine; macro side, macro_runtime DEFENCE_INTERRUPTS)
--
-- The forward spine spreads build power out toward the enemy, and the nano columns sit further from the production.  When the units cannot hold a
-- raid there, a con on standby drops static defence where it stands -- a Twin Guard (T1) or a Viper pop-up (T2), AA (Thistle / flak) against air --
-- and every nano in reach builds it with it at HIGH builder priority, so it is up in seconds.
--
-- WHEN (area_defence publishes each threat in mb.defence.list: target ex/ez, arrival t, need = 1.2 x value, built = what reaches it in time):
--   * SHORTFALL, JUST IN TIME: need - built - our static in reach > 0, and the threat arrives within build_s + MARGIN_S (build_s = the defence's build
--     time / the con's + nanos' build power in reach: with 8 nanos a Twin Guard is ~3 s).  If the units think they can win, nothing is built.
--   * PROXIMITY (always): an enemy within NEAR_T1 (600) of the building it heads for -- NEAR_T2 (800) when a T2 con stands by (it builds a Viper).
--   * AIR: enemy air-to-ground near the area (mb.defence.airs): AA worth AA_PER_VALUE x its value, less the AA in reach.
-- No cap on count or on live buildings: as many as cover the shortfall.
-- HOW: the standby con nearest the target (the spine's block / pool cons, or the cons held for the nano columns), the defence it can build, a spot
--   in its build range (no walking) on the threat side, never on the spine's lattice or the nano columns' strip.  CMD.INSERT at the front of its
--   queue (it resumes after) -- this overrides whatever it did, reclaiming included.  The frame: every spine / nano-column nano in reach repairs it
--   at nano_broker DEFEND (beats any reclaim claim) and HIGH priority.
-- LATER: a building is reclaimed (by the nearest nano) only while the metal bank is near zero (RECLAIM_BANK of storage, pulling more than income)
--   and no threat is within RECLAIM_SAFE_R; never while its area has a threat (WG.DefenceInterrupts.Protected).
-- Rows: [DINT].
--
--   DI.Init{ cfg, teamID, Clock, WG, trans = fn -> line_transition state }   DI.Update(frame, res)   DI.OnCreated / OnFinished / OnDestroyed

local BT = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/build_tree.lua")
local BPR = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/build_priority.lua")
local ROLES = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")

local M = {}

M.CFG = {
    EVERY        = 15,       -- frames between ticks
    MARGIN_S     = 6,        -- fire when the threat arrives within the build time + this
    NEAR_T1      = 600,      -- an enemy this close to the building it heads for fires an interrupt whatever the shortfall ...
    NEAR_T2      = 800,      -- ... this close when a con that can build the T2 pop-up stands by
    T2_INCOME    = 400,      -- the T2 pop-up only from this metal income
    STATIC_WORTH = 2.0,      -- a static defence counts this x its metal cost against a threat (it out-trades mobile units of its cost)
    COVER_R      = 550,      -- our armed static this close to the target counts as cover
    NANO_R       = 400,      -- nanos this close to the frame help build it (cornanotc's reach)
    SEARCH_R     = 420,      -- spots are looked for this far round the target
    SPOT_PAD     = 40,       -- spots keep this far from each other and from the lattice
    MAX_WALK     = 400,
    MAX_PER_CON  = 2,        -- user 2026-11-23: a builder has at most this many interrupt builds queued (game 2: one had 5 Twin Guards, then its grid)
    CON_R        = 700,      -- only a con this close to the target answers (game 2: a con was pulled across the base to build far from the raid)      -- a spot outside the con's build range is taken only this far from it (game 1, 2026-11-23: a con walked 1300)
    NANO_BONUS   = 60,       -- a spot scores this much closer per nano that reaches it (game 1: most frames had 0-2 nanos, 14-26 s per Twin Guard)
    ORDER_TTL_S  = 20,       -- an order with no frame after this long is dropped (the spot rests)
    AA_PER_VALUE = 0.5,      -- AA worth this x the enemy air-to-ground value near the area
    AA_NAMES     = false,    -- (2026-11-27, user: "have a con place an Eradicator down and have all the nanos work on it if there are air units flying
                             -- towards the spine grid") the AA picks, best first, e.g. { "corerad", "corrl" }; a T2+ one only from T2_INCOME.  false = flak, then Thistle
    AA_COVER_R   = 700,
    NC_CONS      = 2,        -- T1 air cons held (con_broker owner "dint") for the nano columns while they stand
    RECLAIM_BANK = 0.02,     -- a building may be reclaimed while the metal bank is under this share of storage ...
    RECLAIM_SAFE_R = 1500,   -- ... and no threat is this close
    RECLAIM_EVERY_S = 10,
    -- FAR_AIR (Part 3): area_defence's mb.defence.farThreat (a raid on the nano columns the ground cannot reach in time) -> the spine holds FAR_LABS
    -- slots as T1 air labs (slot_spine WantTemp) and they make Shurikens (and a T2 air lab Wasps) for it, at lab_orders' high tier
    FAR_LABS     = 2,
    FAR_LAB      = "corap",
    FAR_HOLD_S   = 60,       -- the labs stay this long after the last far raid
    FAR_UNITS    = 6,        -- air units asked for at a time while the raid is on
    LOG_EVERY    = 900,
}

local S

local function Clock(f) return string.format("%d:%02d", math.floor(f / 1800), math.floor(f / 30) % 60) end
local function Log(fmt, ...) Spring.Echo(string.format("[DINT] %s " .. fmt, Clock(S.frame or 0), ...)) end
local function Alive(uid) return uid ~= nil and Spring.GetUnitDefID(uid) ~= nil end
local function Dist(ax, az, bx, bz) local dx, dz = ax - bx, az - bz; return math.sqrt(dx * dx + dz * dz) end
local function Half(d) return math.max(d.xsize or 2, d.zsize or 2) * 4 end

function M.Init(o)
    local C = {}
    for k, v in pairs(M.CFG) do C[k] = v end
    for k, v in pairs(o.cfg or {}) do
        if M.CFG[k] == nil then Spring.Echo("[DINT] option '" .. tostring(k) .. "' is not a defence_interrupts option (typo?)") end
        C[k] = v
    end
    S = { C = C, teamID = o.teamID, WG = o.WG, trans = o.trans, frame = 0,
          orders = {},      -- list of { con, defID, x, z, f, tid, site, kind }
          frames = {},      -- [frameID] = { order, nanos = {uid...} }
          built = {},       -- [uid] = { f, site, defID }
          bad = {},         -- ["x:z"] = frame until which a spot rests
          held = {},        -- [conID] = true: the nano columns' standby cons
          done = {},        -- [threat id] = frame of its last interrupt (log)
          stats = { orders = 0, built = 0, lost = 0, reclaimed = 0, nanoHelps = 0 } }
    if o.WG then
        o.WG.DefenceInterrupts = {
            Protected = function(uid) return M.Protected(uid) end,
            Owns = function(uid) return S.built[uid] ~= nil end,
            Stats = function() return S.stats end,
        }
    end
    Spring.Echo("[DINT] defence interrupts on")
end

-- ── what we have ──────────────────────────────────────────────────────────────

local function T() return S.trans and S.trans() or nil end
local function Spine() local t = T(); return t and t.spineMod end
local function NC() return S.WG and S.WG.NanoCols end

-- Which site a target point belongs to: "spine" (on the forward spine's lattice), "nc" (the nano columns), or nil
local function SiteOf(area, x, z)
    if area == "spine" then return "spine" elseif area == "nanocols" then return "nc" end
    local SS = Spine()
    if SS and SS.OnLattice and SS.OnLattice(x, z, 120) then return "spine" end
    local nc = NC()
    if nc and nc.OnStrip and nc.OnStrip(x, z, 150) then return "nc" end
    return nil
end

local function OnKeepOut(x, z)
    local SS = Spine()
    if SS and SS.OnLattice and SS.OnLattice(x, z, S.C.SPOT_PAD, true) then return true end      -- (and where it will grow)
    local nc = NC()
    if nc and nc.OnStrip and nc.OnStrip(x, z, S.C.SPOT_PAD) then return true end
    return false
end

-- Our nanos that can help at (x, z): the spine's and the nano columns'
local function NanosNear(x, z, r)
    local out, seen = {}, {}
    local SS = Spine()
    local ids = (SS and SS.NanoIDs and SS.NanoIDs()) or {}
    local nc = NC()
    for _, uid in ipairs((nc and nc.Members and nc.Members()) or {}) do ids[#ids + 1] = uid end
    for _, uid in ipairs(ids) do
        if not seen[uid] then
            seen[uid] = true
            local ux, _, uz = Spring.GetUnitPosition(uid)
            if ux and Dist(ux, uz, x, z) <= r and not Spring.GetUnitIsBeingBuilt(uid) then out[#out + 1] = uid end
        end
    end
    return out
end

-- Standby cons for a site: the spine's own (its block residents and pool) for the spine; the held air cons (and the spine's) for the nano columns
local function Cons(site)
    local out = {}
    local SS = Spine()
    local st = SS and SS.State and SS.State()
    if st and st.cons then for uid in pairs(st.cons) do if Alive(uid) then out[#out + 1] = uid end end end
    if site == "nc" then for uid in pairs(S.held) do if Alive(uid) then out[#out + 1] = uid end end end
    return out
end

-- The defence a con builds here: the T2 pop-up if it can and income allows, else the Twin Guard; AA: flak if it can, else the Thistle
local function DefFor(conID, kind, income)
    local cd = Spring.GetUnitDefID(conID)
    if not cd then return nil end
    local names
    if kind == "aa" and S.C.AA_NAMES then
        -- AA_NAMES: the bot's list, best first; the income gate only for a T2+ building (an Eradicator is a T1 con's)
        for _, n in ipairs(S.C.AA_NAMES) do
            local d = UnitDefNames[n]
            if d and BT.CanBuild(cd, d.id) and ((BT.Tier(d) or 1) < 2 or (income or 0) >= S.C.T2_INCOME) then return d end
        end
        return nil
    end
    if kind == "aa" then names = { ROLES.Get("aa_heavy"), ROLES.Get("aa_light") }
    else names = { ROLES.Get("def_t2_popup"), ROLES.Get("hllt") } end
    for i, n in ipairs(names) do
        local d = UnitDefNames[n]
        if d and BT.CanBuild(cd, d.id) and (i == #names or (income or 0) >= S.C.T2_INCOME) then return d end
    end
    return nil
end

-- Our armed static (and our orders not yet framed) near (x, z), in metal-eq: kind "aa" counts what hits air, else what hits ground
local function StaticCover(x, z, r, kind)
    local v = 0
    for _, uid in ipairs(Spring.GetUnitsInCylinder(x, z, r, S.teamID) or {}) do
        local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
        if d and (d.speed or 0) == 0 and not d.isFactory and d.weapons and #d.weapons > 0 then
            local air = false
            for _, w in ipairs(d.weapons) do
                local wd = WeaponDefs and w.weaponDef and WeaponDefs[w.weaponDef]
                if (w.onlyTargets and w.onlyTargets.vtol) or (wd and wd.canAttackGround == false) then air = true end
            end
            if (kind == "aa") == air or (kind ~= "aa" and not air) then v = v + (d.metalCost or 0) * S.C.STATIC_WORTH end
        end
    end
    for _, o in ipairs(S.orders) do
        if not o.frameID and o.kind == kind and Dist(o.x, o.z, x, z) <= r then v = v + o.worth end
    end
    return v
end

-- ── spots ─────────────────────────────────────────────────────────────────────

local function Snap(x, z, d)
    local h = Half(d)
    local function S16(v, odd) return math.floor((v - (odd and 8 or 0)) / 16 + 0.5) * 16 + (odd and 8 or 0) end
    local oddX, oddZ = ((d.xsize or 2) % 4) ~= 0, ((d.zsize or 2) % 4) ~= 0
    return S16(x, oddX), S16(z, oddZ), h
end

-- A spot for `d` near (tx, tz) on the side of (fx, fz): inside the con's build range when there is one ("no walking"), else the nearest to the con
local function FindSpot(d, conID, tx, tz, fx, fz, taken, nanos)
    local C = S.C
    local npos = {}
    for _, n in ipairs(nanos or {}) do local x, _, z = Spring.GetUnitPosition(n); if x then npos[#npos + 1] = { x, z } end end
    local nreach = C.NANO_R + Half(d) - 8
    local cx, _, cz = Spring.GetUnitPosition(conID)
    if not cx then return nil end
    local cd = UnitDefs[Spring.GetUnitDefID(conID)]
    local reach = (cd and cd.buildDistance or 128) + Half(d) - 8
    local ux, uz = 0, 0
    if fx then
        local dd = Dist(fx, fz, tx, tz)
        if dd > 1 then ux, uz = (fx - tx) / dd, (fz - tz) / dd end
    end
    local best, bestS
    local function Try(x, z)
        local sx, sz = Snap(x, z, d)
        local key = sx .. ":" .. sz
        if S.bad[key] and S.frame < S.bad[key] then return end
        if sx < 64 or sz < 64 or sx > Game.mapSizeX - 64 or sz > Game.mapSizeZ - 64 then return end
        for _, p in ipairs(taken) do if math.abs(p.x - sx) < Half(d) + p.h + 8 and math.abs(p.z - sz) < Half(d) + p.h + 8 then return end end
        if OnKeepOut(sx, sz) then return end
        local y = Spring.GetGroundHeight(sx, sz) or 0
        if Spring.TestBuildOrder(d.id, sx, y, sz, 0) == 0 then return end
        local dc = Dist(sx, sz, cx, cz)
        if dc > reach + C.MAX_WALK then return end
        if Dist(sx, sz, tx, tz) > C.SEARCH_R + 96 then return end          -- near the target, not wherever the con stands
        local toward = (ux ~= 0 or uz ~= 0) and -((sx - tx) * ux + (sz - tz) * uz) or 0       -- prefer the threat side
        local nn = 0
        for _, p in ipairs(npos) do if Dist(sx, sz, p[1], p[2]) <= nreach then nn = nn + 1 end end
        local score = Dist(sx, sz, tx, tz) + 0.5 * toward - C.NANO_BONUS * math.min(nn, 12) + (dc <= reach and 0 or (2000 + dc))
        if not bestS or score < bestS then best, bestS = { x = sx, z = sz, h = Half(d), walk = dc > reach }, score end
    end
    for r = 0, C.SEARCH_R, 48 do
        local steps = (r == 0) and 1 or math.max(8, math.floor(2 * math.pi * r / 64))
        for k = 0, steps - 1 do
            local a = 2 * math.pi * k / steps
            Try(tx + ux * 96 + r * math.cos(a), tz + uz * 96 + r * math.sin(a))
        end
    end
    for r = 32, reach, 48 do                                  -- and round the con itself (its build range; Try keeps only spots near the target)
        for k = 0, 11 do
            local a = 2 * math.pi * k / 12
            Try(cx + r * math.cos(a), cz + r * math.sin(a))
        end
    end
    return best
end

-- ── orders ────────────────────────────────────────────────────────────────────

-- Take an unstarted interrupt build out of its con's queue (the con goes on with what it was doing)
local function RemoveOrder(o)
    if not Alive(o.con) then return end
    local cmds = Spring.GetUnitCommands(o.con, 40) or {}
    for _, c in ipairs(cmds) do
        local p = c.params or {}
        if c.id == -o.defID and p[1] and math.abs(p[1] - o.x) < 8 and math.abs((p[3] or 0) - o.z) < 8 then
            Spring.GiveOrderToUnit(o.con, (CMD and CMD.REMOVE) or 2, { c.tag }, {})
            return
        end
    end
end

local function Order(conID, d, spot, info)
    local y = Spring.GetGroundHeight(spot.x, spot.z) or 0
    local CMDI = (CMD and CMD.INSERT) or 1
    Spring.GiveOrderToUnit(conID, CMDI, { 0, -d.id, 0, spot.x, y, spot.z, 0 }, { "alt" })
    BPR.SetHigh(conID, S.frame)
    local o = { con = conID, defID = d.id, x = spot.x, z = spot.z, f = S.frame, tid = info.tid, site = info.site, kind = info.kind,
                worth = (d.metalCost or 0) * S.C.STATIC_WORTH, why = info.why }
    S.orders[#S.orders + 1] = o
    S.stats.orders = S.stats.orders + 1
    Log("%s: %s by con %d at %d,%d%s for #%s (%s)", info.site, d.name, conID, spot.x, spot.z, spot.walk and " (walks)" or "", tostring(info.tid), info.why)
    return o
end

-- answer one need: `worth` metal-eq of `kind` ("gnd" | "aa") at target (tx, tz), threat at (fx, fz)
local function Answer(site, kind, worth, tx, tz, fx, fz, info, income, nearR)
    local cons = {}
    for _, c in ipairs(Cons(site)) do
        local x, _, z = Spring.GetUnitPosition(c)
        if x and Dist(x, z, tx, tz) <= S.C.CON_R then cons[#cons + 1] = c end
    end
    if #cons == 0 then return 0 end
    local onCon = {}
    for _, o in ipairs(S.orders) do if not o.done then onCon[o.con] = (onCon[o.con] or 0) + 1 end end
    table.sort(cons, function(a, b)
        local ax, _, az = Spring.GetUnitPosition(a)
        local bx, _, bz = Spring.GetUnitPosition(b)
        return Dist(ax or 1e9, az or 1e9, tx, tz) < Dist(bx or 1e9, bz or 1e9, tx, tz)
    end)
    local made, taken = 0, {}
    for _, o in ipairs(S.orders) do taken[#taken + 1] = { x = o.x, z = o.z, h = 32 } end
    local nanos = NanosNear(tx, tz, S.C.SEARCH_R + S.C.NANO_R)
    for _, conID in ipairs(cons) do
        if worth <= 0 then break end
        local d = DefFor(conID, kind, income)
        if d then
            local per = (d.metalCost or 0) * S.C.STATIC_WORTH
            local guard = 0
            while worth > 0 and guard < 12 and (onCon[conID] or 0) < S.C.MAX_PER_CON do
                guard = guard + 1
                onCon[conID] = (onCon[conID] or 0) + 1
                local spot = FindSpot(d, conID, tx, tz, fx, fz, taken, nanos)
                if not spot then break end
                taken[#taken + 1] = spot
                Order(conID, d, spot, info)
                worth, made = worth - per, made + 1
            end
        end
    end
    return made
end

-- ── the tick ──────────────────────────────────────────────────────────────────

-- the nano columns' standby cons: NC_CONS T1 air cons held while the block stands, parked at it
local function HoldCons(frame)
    local t = T()
    local CB = t and t.CB
    local nc = NC()
    local ncState = t and t.nc
    local n = 0
    for uid in pairs(S.held) do if Alive(uid) then n = n + 1 else S.held[uid] = nil end end
    if not (CB and nc and ncState and ncState.L) then return end
    local CBm = S.CBm
    if not CBm then
        local ok, r = pcall(VFS.Include, "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/con_broker.lua")
        CBm = ok and r or nil
        S.CBm = CBm
    end
    if not CBm then return end
    local L = ncState.L
    local cx, cz
    if L.World then cx, cz = L.World(0, L.width / 2) end       -- (not `L.World and L.World(...)`: `and` keeps only the first value)
    if n < S.C.NC_CONS and frame % 300 == 0 then
        local uid = CBm.Take(CB, "dint", { tier = 1, kind = "air", near = cx and { cx, cz } or nil })
        if uid then
            S.held[uid] = true
            if cx then Spring.GiveOrderToUnit(uid, CMD.MOVE, { cx, Spring.GetGroundHeight(cx, cz) or 0, cz }, {}) end
            Log("nc: con %d on standby at the nano columns", uid)
        end
    end
end

local function Income(res)
    if res and res.metalIncome then return res.metalIncome end
    local _, _, _, inc = Spring.GetTeamResources(S.teamID, "metal")
    return inc or 0
end

function M.Update(frame, res)
    if not S then return end
    S.frame = frame
    BPR.Tick(frame)
    if frame % S.C.EVERY ~= 0 then return end
    local C = S.C
    local mb = S.WG and S.WG.MetalBot
    local d = mb and mb.defence
    local fresh = d and d.frame and frame - d.frame <= 90
    -- CLEAR (user 2026-11-23: "clear an interrupt after it fires so the cons can go right back to building"): an order with no frame yet is taken
    -- out of its con's queue when it is stale (ORDER_TTL_S), or when its trigger no longer holds (its threat is no longer listed: S.live, last tick)
    local keep = {}
    for _, o in ipairs(S.orders) do
        local stale = not o.frameID and frame - o.f >= C.ORDER_TTL_S * 30
        local gone = not o.frameID and fresh and S.live and not S.live[o.tid] and frame - o.f >= 60      -- (the threat left the list: gone, dead, or turned away)
        if stale or gone then
            RemoveOrder(o)
            if stale then S.bad[o.x .. ":" .. o.z] = frame + 900 end
            Log("%s: %s order at %d,%d cleared (%s); con %d goes back to its work", o.site, UnitDefs[o.defID].name, o.x, o.z, stale and "no frame" or "no longer needed", o.con)
        else
            keep[#keep + 1] = o
        end
    end
    S.orders = keep
    HoldCons(frame)
    if not fresh then return end
    local income = Income(res)
    local live = {}

    -- ground threats
    for _, t in ipairs(d.list or {}) do
        local site = t.ex and SiteOf(t.area, t.ex, t.ez)
        if site then
            -- the con / nanos that would build it decide the build time and the proximity radius
            local cons = Cons(site)
            local bestCon, bd
            for _, c in ipairs(cons) do
                local x, _, z = Spring.GetUnitPosition(c)
                if x and (not bd or Dist(x, z, t.ex, t.ez) < bd) then bestCon, bd = c, Dist(x, z, t.ex, t.ez) end
            end
            if bestCon then
                local def = DefFor(bestCon, "gnd", income)
                if def then
                    local static = StaticCover(t.ex, t.ez, C.COVER_R, "gnd")
                    local nearR = (def.name == ROLES.Get("def_t2_popup")) and C.NEAR_T2 or C.NEAR_T1
                    local bp = (UnitDefs[Spring.GetUnitDefID(bestCon)].buildSpeed or 100)
                    for _, n in ipairs(NanosNear(t.ex, t.ez, C.NANO_R)) do bp = bp + (UnitDefs[Spring.GetUnitDefID(n)].buildSpeed or 0) end
                    local buildS = (def.buildTime or 1000) / math.max(bp, 1) + (bd or 0) / 60
                    local short = t.need - (t.built or 0) - static
                    local near = (t.dEco or 1e9) <= nearR
                    local why
                    if near then
                        -- proximity always fires, but sized by what the units do not cover (game 1: 10 Twin Guards for one raid our units held);
                        -- at least one building when none stands near
                        short = math.max(short, (static <= 0) and 1 or 0)
                        why = string.format("enemy %d from the eco (< %d), short %.0f", t.dEco, nearR, short)
                    elseif short > 0 and (t.t or 1e9) <= buildS + C.MARGIN_S then
                        why = string.format("short %.0f, arrives in %.0fs, builds in %.0fs", short, t.t, buildS)
                    end
                    if why and short > 0 then
                        live[t.id] = true
                        local n = Answer(site, "gnd", short, t.ex, t.ez, t.x, t.z, { tid = t.id, site = site, kind = "gnd", why = why }, income, nearR)
                        if n > 0 then S.done[t.id] = frame end
                    end
                end
            end
        end
    end

    -- air
    for _, a in ipairs(d.airs or {}) do
        local site = (a.area == "spine" and "spine") or (a.area == "nanocols" and "nc") or nil
        if site then
            -- the AA goes at the area's member nearest the air
            local tx, tz = a.cx, a.cz
            local SS, nc = Spine(), NC()
            local ids = (site == "spine" and SS and SS.MemberIDs and SS.MemberIDs()) or (nc and nc.Members and nc.Members()) or {}
            local bdd
            for _, uid in ipairs(ids) do
                local x, _, z = Spring.GetUnitPosition(uid)
                if x and (not bdd or Dist(x, z, a.x, a.z) < bdd) then tx, tz, bdd = x, z, Dist(x, z, a.x, a.z) end
            end
            local want = C.AA_PER_VALUE * a.value - StaticCover(tx, tz, C.AA_COVER_R, "aa")
            if want > 0 then
                live["air"] = true
                Answer(site, "aa", want, tx, tz, a.x, a.z, { tid = "air", site = site, kind = "aa",
                    why = string.format("air %.0f near the %s", a.value, a.area) }, income)
            end
        end
    end

    -- (what still needs its interrupt; orders for anything else are cleared next tick.  A threat still listed keeps its orders even when they
    -- cover it -- StaticCover counts our unframed orders, so clearing "covered" ones would cancel the cover itself; they go once it leaves)
    for _, o in ipairs(S.orders) do
        if not o.frameID then
            for _, t in ipairs(d.list or {}) do if t.id == o.tid then live[o.tid] = true end end
        end
    end
    if (d.airs or {})[1] then live["air"] = true end
    S.live = live

    -- FAR_AIR: air labs in the spine + Shurikens / Wasps for a raid the ground cannot reach
    local SSf = Spine()
    if d.farThreat and SSf and SSf.WantTemp then
        SSf.WantTemp("far_air", C.FAR_LAB, C.FAR_LABS, C.FAR_HOLD_S * 30)
        local LO = S.WG and S.WG.LabOrders
        if LO then
            -- (two requests: lab_orders takes a request's first pick any allowed lab can build, so one list would leave the T1 air labs idle
            -- whenever a T2 air lab stands)
            LO.Request("dint:far_shuri", { picks = { ROLES.Get("stunner") }, tier = "high", require = false, n = C.FAR_UNITS,
                where = function(lab) return SSf.TempLabs("far_air")[lab] == true end })
            LO.Request("dint:far_wasp", { picks = { ROLES.Get("raider") }, tier = "high", require = false, n = C.FAR_UNITS,
                where = function(lab)
                    local dd = UnitDefs[Spring.GetUnitDefID(lab) or -1]
                    return dd ~= nil and dd.name == ROLES.Get("lab_t2_air") and SSf.IsLab(lab)
                end })
        end
        if not S.farOn then Log("far raid on the nano columns (value %.0f): %d %s in the spine for Shurikens / Wasps", d.farThreat.value, C.FAR_LABS, C.FAR_LAB) end
        S.farOn = true
    elseif S.farOn and not d.farThreat then
        S.farOn = false
        Log("far raid over (the air labs stay %ds)", C.FAR_HOLD_S)
    end

    -- reclaim, only when the bank is empty and nothing threatens
    local m, ms, pull, inc = Spring.GetTeamResources(S.teamID, "metal")
    if m and ms and ms > 0 and m < C.RECLAIM_BANK * ms and (pull or 0) > (inc or 0) and frame - (S.reclaimF or -1e9) >= C.RECLAIM_EVERY_S * 30 then
        local oldest, of
        for uid, b in pairs(S.built) do
            if Alive(uid) and not M.Protected(uid) and frame - (b.reclaimF or -1e9) >= 900 and (not of or b.f < of) then oldest, of = uid, b.f end
        end
        if oldest then
            local x, _, z = Spring.GetUnitPosition(oldest)
            local safe = true
            for _, t in ipairs(d.list or {}) do if Dist(t.x, t.z, x, z) <= C.RECLAIM_SAFE_R then safe = false; break end end
            local nanos = safe and NanosNear(x, z, C.NANO_R) or {}
            local NANO = T() and T().BP and T().BP.NANO
            if #nanos > 0 and NANO then
                S.reclaimF = frame
                NANO.Reclaim(NANO.PRIO.CLEAR, nanos[1], oldest)
                local b = S.built[oldest]
                if not b.reclaimF then S.stats.reclaimed = S.stats.reclaimed + 1 end      -- (counted once; retried after 30 s if it still stands)
                b.reclaimF = frame
                Log("reclaim %s %d (bank %.0f of %.0f, nothing near)", UnitDefs[Spring.GetUnitDefID(oldest)].name, oldest, m, ms)
            end
        end
    end
    if frame - (S.logF or -1e9) >= C.LOG_EVERY and S.stats.orders > 0 then
        S.logF = frame
        local live = 0
        for uid in pairs(S.built) do if Alive(uid) then live = live + 1 end end
        Log("orders %d, built %d (standing %d), lost %d, reclaimed %d, nano helps %d", S.stats.orders, S.stats.built, live, S.stats.lost,
            S.stats.reclaimed, S.stats.nanoHelps)
    end
end

-- A building we put down is protected (never reclaimed, by us or by cap_mode / home_defence's reclaim) while a threat is near it
function M.Protected(uid)
    if not (S and S.built[uid]) then return false end
    local mb = S.WG and S.WG.MetalBot
    local d = mb and mb.defence
    local x, _, z = Spring.GetUnitPosition(uid)
    if not x then return false end
    for _, t in ipairs((d and d.list) or {}) do if Dist(t.x, t.z, x, z) <= S.C.RECLAIM_SAFE_R then return true end end
    return false
end

-- ── callins ───────────────────────────────────────────────────────────────────

function M.OnCreated(uid, defID, builderID)
    if not S or not builderID then return end
    for _, o in ipairs(S.orders) do
        if not o.frameID and o.con == builderID and o.defID == defID then
            local x, _, z = Spring.GetUnitPosition(uid)
            if x and math.abs(x - o.x) <= 48 and math.abs(z - o.z) <= 48 then
                o.frameID = uid
                -- every nano in reach repairs the frame at DEFEND (beats reclaims and every other claim) and HIGH priority
                local NANO = T() and T().BP and T().BP.NANO
                local nanos = NanosNear(x, z, S.C.NANO_R + Half(UnitDefs[defID]))
                local helped = {}
                if NANO then
                    for _, n in ipairs(nanos) do
                        if NANO.Assist(NANO.PRIO.DEFEND, n, uid) then helped[#helped + 1] = n; BPR.SetHigh(n, S.frame) end
                    end
                end
                S.frames[uid] = { order = o, nanos = helped }
                S.stats.nanoHelps = S.stats.nanoHelps + #helped
                Log("%s frame %d up: %d nanos help", UnitDefs[defID].name, uid, #helped)
                return
            end
        end
    end
end

local function EndFrame(uid, finished)
    local fr = S.frames[uid]
    if not fr then return end
    S.frames[uid] = nil
    local NANO = T() and T().BP and T().BP.NANO
    local SS = Spine()
    local spineNano = {}
    for _, n in ipairs((SS and SS.NanoIDs and SS.NanoIDs()) or {}) do spineNano[n] = true end
    for _, n in ipairs(fr.nanos) do
        if NANO then local a = NANO.Assignment(n); if a and a.prio == NANO.PRIO.DEFEND then NANO.Release(n) end end
        if spineNano[n] and Alive(n) then BPR.SetLow(n) end      -- (the spine's nanos are passive builders; the nano columns' keep theirs)
    end
    for i, o in ipairs(S.orders) do
        if o == fr.order then table.remove(S.orders, i); break end
    end
    if finished then
        S.built[uid] = { f = S.frame, site = fr.order.site, defID = fr.order.defID }
        S.stats.built = S.stats.built + 1
        Log("%s %d built in %.1fs (%s)", UnitDefs[fr.order.defID].name, uid, (S.frame - fr.order.f) / 30, fr.order.site)
    end
end

function M.OnFinished(uid)
    if S then EndFrame(uid, true) end
end

function M.OnDestroyed(uid, attackerID)
    if not S then return end
    EndFrame(uid, false)
    if S.built[uid] then
        if attackerID then S.stats.lost = S.stats.lost + 1 end
        S.built[uid] = nil
    end
    S.held[uid] = nil
end

return M
