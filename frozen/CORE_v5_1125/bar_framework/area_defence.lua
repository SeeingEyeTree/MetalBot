-- bar_framework/area_defence.lua  (one owner for defending what we have built: areas, a threat checklist, four squads)
-- User 2026-11-08: "Right now there is air raid response, the pounder tzar screen and the normal army groups that all defend but don't talk to each
-- other.  I need to unify it ... you declare groups of buildings to defend and a radius to protect and it tries to protect that ... The idea is to
-- defend cost effectively to free up units to go attack."
--
-- Each tick (where raid_response's Dispatch runs: 1 Hz, more while units are in the clock's HIGH / FAST tier):
--   1. AREAS (defence/areas.lua): the main base = labs, eco and static builders within R_MAX 4000 of the spawn; more areas with AD.Declare (proxy bases).
--   2. THREATS (defence/threats.lua, cover_defence's model): enemy ground groups on our side, radar dots included, each pointing at an area member.
--   3. RAID PRESSURE per area (support/t1stop.lua's measure on the area's threats) -> how many walls stand at full size; the CHECKLIST
--      (defence/checklist.lua): ground raids, heavy ground, air-to-ground, nukes, long range -- what is short and who answers it.
--   4. ALLOCATION, most urgent threat first (slack = its time to its member - our nearest free unit's time to its post), need = COVER_MULT x value,
--      filled CHEAPEST FIRST: the WALL (defence/wall.lua: Pounders + Tzars standing on the front, they are there anyway), the AIR squad
--      (defence/air.lua: Shurikens, Wasps), then BORROWED ARMY (defence/army.lua: free units not in a click_army group).  Above KEEP_MULT x need the
--      army goes back first (farthest first); a threat that is gone hands its army units back (forward ones raid from there: click_army Adopt).
--   5. ORDERS: each squad orders its own units (MOVE only for the ground ones).  The construction squad (defence/build.lua) is a stub.
--   6. PUBLISH: mb.cover (as cover_defence did: the launch gate, home_quiet_s, the raid record's fight groups) and mb.defence (areas, walls,
--      checklist, the "do we need more units" signals below).
-- User 2026-11-08 ("some signal for if more units need to be built to defend ... it could stop unit production for 20 sec to sneak out some eco"):
--   built cover per threat = what is on it + free units that reach its post before it does -- NO new production.  mb.defence.margin = the worst
--   threat's built / need (99 with none), needUnits = margin < 1 (or enemy bombers in our half while the checklist's air row is short), coverS = how
--   long margin >= BURST_MARGIN with needUnits false.  Signals def_margin / def_need_units / def_cover_s / def_threats / def_covered (signals.lua);
--   machines/v4_rows_raid.lua's def_burst node stops unit production for 20 s on them.
--
--   local AD = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/area_defence.lua").New{ cfg = K.AREA_DEFENCE, ARMY, UQ, TM, EI, MM, CA, HOST, LIFT, WG,
--       combatUnits, musterPool, responding, teamID, allyID, giveBack = fn(uid, defID), homeAA = fn() -> value, count, label }
--   AD.Declare{ id, R_MAX, members = fn() -> ids }   AD.Step(frame)   AD.Publish(frame, mb)   AD.Offer(uid, defID) -> bool   AD.OnDestroyed(uid)
--   AD.Owns(uid)   AD.Units() -> { [uid] = defID }   AD.FightGroups()   AD.HomeAAWant()
-- Log rows: [DEF].

local LOG_DEF = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/log.lua").On("DEF")   -- [DEF] rows are debug, off by default (2026-11-25; bar_framework/log.lua: METALBOT_LOG=DEF / bot_testing --log DEF turns them on)
local function LogDEF(s) if LOG_DEF then Spring.Echo(s) end end
local BC = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/bot_config.lua")
local ROLES = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")
local function Part(name) return VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/defence/" .. name .. ".lua") end
local AR, THm, DA, WLm, AIRm, CLm, BLm = Part("areas"), Part("threats"), Part("army"), Part("wall"), Part("air"), Part("checklist"), Part("build")

local M = {}

M.CFG = {
    R_MAX        = 4000,  -- the main area: buildings this close to the spawn
    PROXY_R      = 1200,  -- the proxy area (WG.ProxyBase): buildings this close to its spot (the spot itself counts from the moment it is chosen)
    PROXY_SIDE_R = 1800,  -- threats this close to the proxy count for it (not the main area's 3000: the enemy base is ~4000 away)
    PROXY_TZARS  = 2,     -- Tzars every proxy wall wants (the proxy's T2 lab makes them; they are never handed back)
    PROXY_AIR_FRAC = 0.33, -- this share of the air squad (at least PROXY_AIR_MIN) belongs to the proxy while it stands (user: "some of the shurikens should
    PROXY_AIR_MIN  = 4,    -- also get sent to the proxy base, since the main base can easily rebuild them")
    COVER_MULT   = 1.2,   -- defenders worth this x the threat
    KEEP_MULT    = 1.8,   -- above this x the need, defenders go back (army first, farthest first)
    WALL_WORTH   = 1.0,   -- the wall's value counts at this x its cost against a need
    WALLS_PER_THREAT = 2, -- a threat takes at most this many (3-Pounder) walls; the others keep covering their part of the front
    AIR_R        = 2000,  -- the air squad goes at the closest threat this close to the eco (user: "stun anything within 1-2k elmos of the base") ...
    AIR_SLACK    = 400,   -- ... and stays on it until it is AIR_R + this out
    -- AIR_SPLIT (2026-11-24, user after the Blitz mirror: "the shuriken need to be able to figure out how to handle more than one threat"; every
    -- one of them went at the single closest threat and all switched when another came closer): every threat within AIR_R (+ AIR_SLACK for the
    -- one a unit is on) gets a share of the area's air in proportion to its value, at least AIR_SPLIT_MIN, the closest to the eco first; a unit
    -- stays on its threat while that threat is not over its share.  false = the closest threat only (as before).
    AIR_SPLIT    = false,
    AIR_SPLIT_MIN = 2,
    -- raid pressure (support/t1stop.lua): a threat worth >= max(PRESS_FLOOR, PRESS_SHARE x income x PRESS_S) within PRESS_R of the area's eco
    -- is "on"; its exponential average over PRESS_TAU_S -> 1 / 2 / 3 walls at full size at PRESS_1 / 2 / 3, back down under PRESS_DOWN x those
    PRESS_SHARE  = 0.1, PRESS_S = 20, PRESS_FLOOR = 200, PRESS_TAU_S = 180, PRESS_1 = 0.15, PRESS_2 = 0.30, PRESS_3 = 0.45, PRESS_DOWN = 0.7,
    PRESS_R      = 1200,
    -- uncovered value that counts as a raid we cannot easily handle (pub.lastHardF -> signal home_quiet_s), as cover_defence
    HARD_SHARE   = 0.2, HARD_S = 20, HARD_FLOOR = 150,
    -- production in time counts for the launch gate only (cover_defence's PROD_* rule), never for the built-cover signals
    REINF_SPEED  = 90, PROD_FRAC = 0.8, PROD_R = 1500,
    BURST_MARGIN = 1.3,   -- def_cover_s counts while every threat's built cover is >= this x its need
    AIR_ALARM_S  = 30,    -- enemy bombers in our half this recently while the checklist's air row is short: needUnits
    TZAR_TIER    = "high",
    AA_TIER      = "normal",
    LOG_EVERY    = 150,
    -- the parts' own options (each part's CFG; a typo is logged)
    AREAS = nil, THREATS = nil, WALL = nil, AIR = nil, ARMY = nil, CHECKLIST = nil, BUILD = nil,
    -- user 2026-11-23 (the forward spine): the spine's blocks (slot_spine GRID) and the nano-column block are areas of their own (threats, walls, air),
    -- and the threats are published per threat for the macro side's defence interrupts (bar_framework/defence_interrupts.lua)
    SPINE_AREA   = false,     -- true: declare "spine" once slot_spine GRID has buildings (WG.Spine.MemberIDs)
    NC_AREA      = false,     -- true: declare "nanocols" (WG.NanoCols.Members): its own walls are the block's dedicated force
    FAR_AREA_R   = 2500,      -- their radius (round the members' centre)
    AIR_NEAR_R   = 1800,      -- enemy air-to-ground this close to an area's centre is published for its AA interrupts
    AIR_AGE_S    = 20,
    -- FAR_AIR: a threat on the nano columns that the ground cannot reach in time (no free unit / lab exit gets there before it, and the walls do not
    -- cover it) for FAR_HOLD_S -> mb.defence.farThreat (the spine swaps labs to air: slot_spine WantTemp) and FAR_AIR_FRAC of the air squad goes there
    FAR_AIR      = false,
    FAR_HOLD_S   = 15,
    FAR_AIR_FRAC = 0.5,
    FAR_WALL_POUNDERS = false,   -- true: the labs make the Pounders the spine's / nano columns' walls lack (lab_orders "defence:far_wall")
    -- WALL_FILL (2026-11-23, user: "with pounder walls you want to fill them in as far from the labs first"): "nearest" = a new Pounder joins the walls
    -- of the area nearest to it (as before); "far" = the short walls of the area FARTHEST from our labs fill first (each area takes at most its
    -- shortfall per tick, then the next farthest; every wall full -> nearest).  Pair with WALL = { LIFT_POUNDERS = true } so they are flown there.
    WALL_FILL    = "nearest",
    -- OFFSHOOTS (2026-11-25, CORE_v5; slot_spine GRID OFFSHOOTS): a threat whose post an offshoot's labs are closer to than any other ground lab
    -- (by RATIO, and by MIN_GAIN elmos) is that offshoot's: its labs get a lab_orders request for the cover it still lacks (need - built, in units of
    -- the first pick), and the units they make while it lasts go straight to its borrowed-army squad (not to the raids).  false = off.
    --   { PICKS = { names, best first } (nil: the raider_veh role), RATIO = 0.8, MIN_GAIN = 600, TIER = "normal" }
    OFFSHOOTS    = false,
    -- time to cover: a [DEF] cover row per threat (seconds from first seen until its defenders on it reach the need, or gone uncovered).  Logging only.
    COVER_LOG    = true,
}
M.OFFSHOOT_DEFAULTS = { PICKS = nil, RATIO = 0.8, MIN_GAIN = 600, TIER = "normal" }
M.NIL_OPTIONS = { "AREAS", "THREATS", "WALL", "AIR", "ARMY", "CHECKLIST", "BUILD" }

local function Dist(ax, az, bx, bz) local dx, dz = ax - bx, az - bz; return math.sqrt(dx * dx + dz * dz) end
local function Clock(f) return string.format("%d:%02d", math.floor(f / 1800), math.floor(f / 30) % 60) end

local function PartCfg(mod, name, given, label)
    local c = {}
    for k, v in pairs(mod.CFG) do c[k] = v end
    for k, v in pairs(given or {}) do
        if mod.CFG[k] == nil then Spring.Echo(string.format("[DEF] %s option '%s' is not a %s option (typo?)", label or "", tostring(k), name)) end
        c[k] = v
    end
    return c
end

function M.New(o)
    local C = {}
    for k, v in pairs(M.CFG) do C[k] = v end
    BC.Apply("area_defence", C, o.cfg, o.label, M.NIL_OPTIONS)
    local ARMY, UQ, TM, EI, MM, CA = o.ARMY, o.UQ, o.TM, o.EI, o.MM, o.CA
    local WG = o.WG
    local responding = o.responding
    local myTeamID = o.teamID
    local AD = {}

    local areas = {}
    local function Areas() return areas end
    function AD.Declare(spec)
        local a = AR.New{ id = spec.id, R_MAX = spec.R_MAX, members = spec.members, anchor = spec.anchor, MM = MM, teamID = myTeamID,
                          anchorPoint = spec.anchorPoint, axis = spec.axis, SIDE_R = spec.SIDE_R, wall = spec.wall, prefer = spec.prefer,
                          cfg = PartCfg(AR, "areas", C.AREAS, o.label) }
        areas[#areas + 1] = a
        LogDEF(string.format("[DEF] area %s declared (radius %d%s)", a.id, a.cfg.R_MAX, spec.members and ", own member list" or ", labs / eco / static builders"))
        return a
    end

    local TH = THm.New{ cfg = PartCfg(THm, "threats", C.THREATS, o.label), TM = TM, EI = EI, UQ = UQ, MM = MM, allyID = o.allyID, teamID = myTeamID, areas = Areas }
    TH.cfg.COVER_MULT = C.COVER_MULT
    local army = DA.New{ cfg = PartCfg(DA, "army", C.ARMY, o.label), ARMY = ARMY, UQ = UQ, MM = MM, CA = CA, combatUnits = o.combatUnits,
                         musterPool = o.musterPool, responding = responding, hist = TH.Hist }
    local LIFT = o.LIFT
    local wall = WLm.New{ cfg = PartCfg(WLm, "wall", C.WALL, o.label), ARMY = ARMY, UQ = UQ, MM = MM, LIFT = LIFT, HOST = o.HOST, WG = WG, teamID = myTeamID,
                          army = army, hist = TH.Hist, giveBack = o.giveBack }
    local air = AIRm.New{ cfg = PartCfg(AIRm, "air", C.AIR, o.label), ARMY = ARMY, UQ = UQ, EI = EI, allyID = o.allyID,
                          centre = function(id)
                              for _, a in ipairs(areas) do if id and a.id == id then return a.Centre() end end
                              local a = areas[1]; if a then return a.Centre() end; return MM.Base() end }
    local build = BLm.New{ cfg = PartCfg(BLm, "build", C.BUILD, o.label) }

    -- raid pressure per area
    local press = {}          -- [areaId] = { avg, f, groups }
    local function Pressure(id) local p = press[id]; if not p then return 0, 0 end; return p.avg, p.groups end
    local CL = CLm.New{ cfg = PartCfg(CLm, "checklist", C.CHECKLIST, o.label), EI = EI, UQ = UQ, teamID = myTeamID, areas = Areas, pressure = Pressure,
                        walls = wall.Summary, homeAA = o.homeAA, build = build }

    local st = { threats = {}, fight = {}, logF = -1e9, labs = {}, labF = -1e9, lastF = nil, coverSince = nil,
                 pub = { frame = 0, threats = 0, uncovered = 0, uncoveredValue = 0, covered = 0 }, def = nil, back = 0, raided = 0 }

    local function Value(defID)
        local d = UnitDefs[defID]
        return d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
    end

    local function UpdatePressure(frame, threats, dt)
        local _, _, _, inc = Spring.GetTeamResources(myTeamID, "metal")
        local min = math.max(C.PRESS_FLOOR, C.PRESS_SHARE * (inc or 0) * C.PRESS_S)
        for _, a in ipairs(areas) do
            local p = press[a.id] or { avg = 0, groups = 0 }
            press[a.id] = p
            local v = 0
            for _, t in ipairs(threats) do if t.area == a and t.dEco <= C.PRESS_R then v = v + t.v end end
            if dt > 0 then
                local k = math.min(1, dt / C.PRESS_TAU_S)
                p.avg = p.avg + k * (((v >= min) and 1 or 0) - p.avg)
            end
            local up = 0
            if p.avg >= C.PRESS_1 then up = 1 end
            if p.avg >= C.PRESS_2 then up = 2 end
            if p.avg >= C.PRESS_3 then up = 3 end
            local thr = { C.PRESS_1, C.PRESS_2, C.PRESS_3 }
            local g = p.groups
            if up > g then g = up
            else while g > 0 and p.avg < C.PRESS_DOWN * thr[g] do g = g - 1 end end
            if g ~= p.groups then
                LogDEF(string.format("[DEF] %s area %s raid pressure %.2f: %d wall(s) at full size (was %d)", Clock(frame), a.id, p.avg, g, p.groups))
                p.groups = g
            end
        end
    end

    local function RefreshLabs(frame)
        if frame - st.labF < 300 then return end
        st.labF = frame
        local out = {}
        for _, uid in ipairs(Spring.GetTeamUnits(myTeamID) or {}) do
            local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
            if d and d.isFactory then
                local x, _, z = Spring.GetUnitPosition(uid)
                if x then
                    -- gnd: it makes armed ground units (the offshoot test compares only those)
                    local gnd = false
                    for _, oid in ipairs(d.buildOptions or {}) do
                        local od = UnitDefs[oid]
                        if od and not od.canFly and (od.speed or 0) > 0 and od.weapons and #od.weapons > 0 and not (od.buildOptions or {})[1] then gnd = true; break end
                    end
                    out[#out + 1] = { x = x, z = z, uid = uid, gnd = gnd }
                end
            end
        end
        st.labs = out
    end
    local function ProdRate()
        local _, _, _, inc = Spring.GetTeamResources(myTeamID, "metal")
        local share = WG and WG.Strategy and WG.Strategy.Share and WG.Strategy:Share() or 0.5
        return (tonumber(inc) or 0) * (tonumber(share) or 0)
    end

    -- ── OFFSHOOTS (slot_spine GRID OFFSHOOTS, WG.Spine.Offshoots) ────────────────
    -- which threats an offshoot's labs answer first, and their lab_orders requests for the cover still missing
    local OC
    if C.OFFSHOOTS then
        OC = {}
        for k, v in pairs(M.OFFSHOOT_DEFAULTS) do OC[k] = v end
        if type(C.OFFSHOOTS) == "table" then for k, v in pairs(C.OFFSHOOTS) do OC[k] = v end end
        OC.PICKS = OC.PICKS or { ROLES.Get("raider_veh") }
        OC.pickSet = {}
        for _, n in ipairs(OC.PICKS) do OC.pickSet[n] = true end
    end
    function AD.OffshootStep(frame, threats)
        local SPm = WG and WG.Spine
        local offs = SPm and SPm.Offshoots and SPm.Offshoots() or {}
        st.offLab, st.offThreat = {}, {}
        if #offs == 0 then return end
        for _, o in ipairs(offs) do for _, uid in ipairs(o.labs) do st.offLab[uid] = o.id end end
        local short, ids = {}, {}
        for _, t in ipairs(threats) do
            t.off = nil
            local px, pz = t.px or t.x, t.pz or t.z
            local dOther = math.huge
            for _, l in ipairs(st.labs or {}) do
                if l.gnd and not st.offLab[l.uid] and Spring.GetUnitDefID(l.uid) then dOther = math.min(dOther, Dist(l.x, l.z, px, pz)) end
            end
            local best, bd
            for _, o in ipairs(offs) do
                for _, uid in ipairs(o.labs) do
                    local x, _, z = Spring.GetUnitPosition(uid)
                    if x then local d = Dist(x, z, px, pz); if not bd or d < bd then best, bd = o.id, d end end
                end
            end
            if best and bd < OC.RATIO * dOther and dOther - bd >= OC.MIN_GAIN then
                t.off = best
                local miss = math.max(0, t.need - (t.built or t.have or 0))
                short[best] = (short[best] or 0) + miss
                -- the offshoot's raid: the one most short (its new units go there)
                if not ids[best] or miss > ids[best].miss then ids[best] = { id = t.id, miss = miss } end
            end
        end
        local LO = WG and WG.LabOrders
        local d1 = UnitDefNames[OC.PICKS[1]]
        local unitV = d1 and ((d1.metalCost or 0) + (d1.energyCost or 0) / 70) or 150
        for _, o in ipairs(offs) do
            local k = o.id
            if ids[k] then st.offThreat[k] = ids[k].id end
            local n = math.ceil((short[k] or 0) / math.max(1, unitV))
            if LO and n > 0 and #o.labs > 0 then
                local set = {}
                for _, uid in ipairs(o.labs) do set[uid] = true end
                LO.Request("defence:off" .. k, { picks = OC.PICKS, n = n, tier = OC.TIER, require = false, where = function(lab) return set[lab.id] == true end })
                st.offLogF = st.offLogF or {}
                if frame - (st.offLogF[k] or -1e9) >= 450 then
                    st.offLogF[k] = frame
                    Spring.Echo(string.format("[OFF] %s offshoot %d answers raid #%s: %d more %s asked from its %d lab(s) (short %.0f)", Clock(frame), k,
                        tostring(ids[k] and ids[k].id), n, OC.PICKS[1], #o.labs, short[k] or 0))
                end
            end
        end
    end

    -- sub-step timing under unit_runtime's profiler (WG.MetalBotProf, only while METALBOT_LUAPROF / the luaprof flag is on): "ad/<part>" tags
    local profT, profM
    local function PMark(tag)
        local P = WG and WG.MetalBotProf
        if not P then return end
        if tag and profT then P.End(tag, profT, profM) end
        profT, profM = P.Begin()
    end

    -- ── the tick ───────────────────────────────────────────────────────────────
    function AD.Step(frame)
        if not (MM and MM.Ready and MM.Ready() and TM and ARMY) then return end
        PMark(nil)
        if #areas == 0 then AD.Declare{ id = "main", R_MAX = C.R_MAX } end
        -- PROXY (macro side proxy_base.lua, user 2026-11-08): the forward base is one more area while it stands (its lab, nanos and con's buildings
        -- within PROXY_R of its spot)
        -- (2026-11-08 later: the spot is defended from the moment it is chosen -- the anchor is a member -- with its front facing the enemy's build
        -- power from the spot, its own threat net, Tzars on every wall and nothing reclaimed)
        local PB = WG and WG.ProxyBase
        if PB and PB.x and not st.proxy then
            st.proxy = AD.Declare{ id = "proxy", R_MAX = C.PROXY_R, anchorPoint = true, SIDE_R = C.PROXY_SIDE_R, wall = { keep = true, tzars = C.PROXY_TZARS },
                anchor = function() local p = WG.ProxyBase; if p and p.x then return p.x, p.z end; return PB.x, PB.z end,
                axis = function()
                    local p, mb = WG.ProxyBase, WG.MetalBot
                    local bp = mb and mb.enemyBP
                    if not (p and p.x and bp and bp.x) then return nil end
                    local dx, dz = bp.x - p.x, bp.z - p.z
                    local d = math.sqrt(dx * dx + dz * dz)
                    if d < 1 then return nil end
                    return dx / d, dz / d
                end }
        elseif st.proxy and PB and PB.x and st.proxyKey ~= (PB.key or 0) then
            st.proxy.Refresh(frame, true)                                   -- a new spot (the proxy was placed again)
        elseif st.proxy and not (PB and PB.x) then
            for i = #areas, 1, -1 do if areas[i] == st.proxy then table.remove(areas, i) end end
            wall.DropArea(st.proxy.id)
            LogDEF(string.format("[DEF] %s area proxy dropped (the proxy base is gone)", Clock(frame)))
            st.proxy = nil
        end
        st.proxyKey = PB and PB.key or 0
        -- the forward spine and the nano columns (user 2026-11-23): their own areas, preferred in a tie with main
        local function Centroid(ids)
            local sx, sz, n = 0, 0, 0
            for _, uid in ipairs(ids or {}) do
                local x, _, z = Spring.GetUnitPosition(uid)
                if x then sx, sz, n = sx + x, sz + z, n + 1 end
            end
            if n == 0 then return nil end
            return sx / n, sz / n
        end
        local function FarArea(key, id, list, wallSpec)
            if st[key] or not list then return end
            local ids = list()
            if not ids or #ids == 0 then return end
            st[key] = AD.Declare{ id = id, R_MAX = C.FAR_AREA_R, members = list, prefer = true, wall = wallSpec,
                anchor = function() local x, z = Centroid(list()); if x then return x, z end; return MM.Home() end }
        end
        local SPm = WG and WG.Spine
        if C.SPINE_AREA and SPm and SPm.MemberIDs and SPm.GCfg and SPm.GCfg() then FarArea("spineArea", "spine", SPm.MemberIDs) end
        local NCm = WG and WG.NanoCols
        if C.NC_AREA and NCm and NCm.Members then FarArea("ncArea", "nanocols", NCm.Members, { keep = true }) end
        for _, a in ipairs(areas) do a.Refresh(frame) end
        PMark("ad/refresh")
        local dt = st.lastF and (frame - st.lastF) / 30 or 0
        st.lastF = frame
        local threats = TH.Step(frame)
        local byId = {}
        for _, t in ipairs(threats) do byId[t.id] = t end
        -- the approach map learns where the threats come from
        if dt > 0 then
            for _, a in ipairs(areas) do a.Decay(dt) end
            for _, t in ipairs(threats) do if t.area then t.area.Note(t.x, t.z, t.v, dt) end end
        end
        UpdatePressure(frame, threats, dt)
        CL.Update(frame)
        PMark("ad/threats")
        -- a new wall unit joins the walls of the area nearest to it (a Pounder from the proxy's lab stays at the proxy)
        local function NearestArea(x, z)
            local best, bd
            for _, a in ipairs(areas) do
                if a.N() > 0 then local d = a.Dist(x, z); if not bd or d < bd then best, bd = a.id, d end end
            end
            return best
        end
        local chooser = NearestArea
        if C.WALL_FILL == "far" then
            -- the labs' centre (our factories), else home
            local lx, lz, ln = 0, 0, 0
            for _, uid in ipairs(Spring.GetTeamUnits(myTeamID) or {}) do
                local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
                if d and d.isFactory then
                    local x, _, z = Spring.GetUnitPosition(uid)
                    if x then lx, lz, ln = lx + x, lz + z, ln + 1 end
                end
            end
            if ln > 0 then lx, lz = lx / ln, lz / ln else lx, lz = MM.Home() end
            local order = {}
            for _, a in ipairs(areas) do
                local short = a.N() > 0 and wall.Short(a.id) or 0
                if short > 0 then
                    local ax, az = a.Anchor()
                    order[#order + 1] = { id = a.id, left = short, d = ax and Dist(ax, az, lx, lz) or 0 }
                end
            end
            table.sort(order, function(p, q) if p.d ~= q.d then return p.d > q.d end return p.id < q.id end)
            local memo = {}
            chooser = function(x, z)
                local key = math.floor(x) * 65536 + math.floor(z)       -- (a number, not a string per call; map coordinates < 65536)
                if memo[key] then return memo[key] end
                local pick
                for _, e in ipairs(order) do if e.left > 0 then e.left = e.left - 1; pick = e.id; break end end
                pick = pick or NearestArea(x, z)
                memo[key] = pick
                return pick
            end
        end
        PMark("ad/chooser")
        for _, a in ipairs(areas) do
            local _, g = Pressure(a.id)
            wall.Sync(frame, a, g, CL.TzarsOn(), chooser)
        end
        PMark("ad/wall_sync")
        build.Step(frame)

        -- what stands on each threat now
        local airMine = air.Mine(byId)
        local armyMine, back, raided = army.Mine(byId, frame)
        PMark("ad/mine")
        st.back, st.raided = st.back + back, st.raided + raided
        if back > 0 then
            LogDEF(string.format("[DEF] %s handback: %d borrowed unit(s) back to the army (%d raid from where they stand)", Clock(frame), back, raided))
        end
        local wallsOn = {}
        for _, a in ipairs(areas) do
            for _, w in ipairs(wall.Walls(a.id)) do
                local t = w.threat and byId[w.threat]
                if t then wallsOn[t.id] = wallsOn[t.id] or {}; table.insert(wallsOn[t.id], w) else w.threat = nil end
            end
        end
        local function Have(t)
            local h, hw, ha, hm = 0, 0, 0, 0
            for _, w in ipairs(wallsOn[t.id] or {}) do hw = hw + C.WALL_WORTH * wall.Value(w) end
            for _, u in ipairs(airMine[t.id] or {}) do ha = ha + u.v end
            for _, u in ipairs(armyMine[t.id] or {}) do hm = hm + u.v end
            h = hw + hm                                  -- (air is not value: user 2026-11-08 "air does not add to value it just goes in and stuns")
            t.hWall, t.hAir, t.hArmy = hw, ha, hm
            return h
        end

        -- too much on one threat: the army goes back first (farthest first); a second wall last
        for _, t in ipairs(threats) do
            local have = Have(t)
            if have > C.KEEP_MULT * t.need then
                local function Shed(list, release)
                    table.sort(list, function(a, b) return Dist(a.x, a.z, t.x, t.z) > Dist(b.x, b.z, t.x, t.z) end)
                    while #list > 0 and have - list[1].v >= t.need do
                        have = have - list[1].v
                        release(list[1].uid)
                        table.remove(list, 1)
                    end
                end
                Shed(armyMine[t.id] or {}, army.Release)
                local ws = wallsOn[t.id] or {}
                while #ws > 1 and have - C.WALL_WORTH * wall.Value(ws[#ws]) >= t.need do
                    have = have - C.WALL_WORTH * wall.Value(ws[#ws])
                    wall.Assign(table.remove(ws), nil)
                end
            end
        end

        -- the free units: walls on no threat, the air squad's idle units, the army's free pool
        local pool = army.Pool(function(uid) return wall.Owns(uid) or air.Owns(uid) end)
        local airFree = air.Free()
        RefreshLabs(frame)
        local prodRate = ProdRate()
        for _, t in ipairs(threats) do
            t.have = Have(t)
            local best = math.huge
            for _, u in ipairs(pool) do best = math.min(best, Dist(u.x, u.z, t.px, t.pz) / u.sp) end
            for _, u in ipairs(airFree) do best = math.min(best, Dist(u.x, u.z, t.px, t.pz) / u.sp) end
            t.slack = (best < math.huge) and (t.tThreat - best) or -9999
            -- production in time (the launch gate only): cover_defence's rule
            local tLab = math.huge
            for _, l in ipairs(st.labs) do tLab = math.min(tLab, Dist(l.x, l.z, t.px, t.pz) / C.REINF_SPEED) end
            t.prodPot = (tLab * C.REINF_SPEED <= C.PROD_R and tLab < math.huge) and prodRate * C.PROD_FRAC * math.max(0, t.tThreat - tLab) or 0
        end
        PMark("ad/pool")
        table.sort(threats, function(a, b) return a.slack < b.slack end)
        local takenP, takenA, prodUsed = {}, {}, 0
        for _, t in ipairs(threats) do
            -- 1. walls (already assigned ones re-aim at the threat's path)
            for _, w in ipairs(wallsOn[t.id] or {}) do
                local bx, bz = wall.Reach(w, t)
                if bx then w.bx, w.bz = bx, bz end
            end
            if t.have < t.need and t.area and #(wallsOn[t.id] or {}) < C.WALLS_PER_THREAT then
                local cands = {}
                for _, w in ipairs(wall.Walls(t.area.id)) do
                    if not w.threat then
                        local bx, bz, eta, v = wall.Reach(w, t)
                        if bx and v > 0 then cands[#cands + 1] = { w = w, bx = bx, bz = bz, eta = eta, v = v } end
                    end
                end
                table.sort(cands, function(a, b) return a.eta < b.eta end)
                for _, c in ipairs(cands) do
                    if t.have >= t.need or #(wallsOn[t.id] or {}) >= C.WALLS_PER_THREAT then break end
                    wall.Assign(c.w, t, c.bx, c.bz)
                    wallsOn[t.id] = wallsOn[t.id] or {}
                    table.insert(wallsOn[t.id], c.w)
                    t.have = t.have + C.WALL_WORTH * c.v
                    t.hWall = (t.hWall or 0) + C.WALL_WORTH * c.v
                end
            end
            -- 2. borrowed army, by time to the post
            if t.have < t.need then
                local cands = {}
                for i, u in ipairs(pool) do if not takenP[i] then cands[#cands + 1] = { i = i, u = u, eta = Dist(u.x, u.z, t.px, t.pz) / u.sp } end end
                table.sort(cands, function(a, b) return a.eta < b.eta end)
                for _, c in ipairs(cands) do
                    if t.have >= t.need then break end
                    takenP[c.i] = true
                    army.Take(c.u.uid, t)
                    armyMine[t.id] = armyMine[t.id] or {}
                    table.insert(armyMine[t.id], c.u)
                    t.have, t.hArmy = t.have + c.u.v, (t.hArmy or 0) + c.u.v
                end
            end
        end

        PMark("ad/assign")
        -- 3. the AIR squad (user 2026-11-08, after game 7: "make it really simple.  Just have shurikens go to stun anything within 1-2k elmos of the base ...
        -- don't do value matching with them.  Air does not add to value it just goes in and stuns/kills everything.  The same amount of units go to
        -- defend, and air goes into stun"): every air unit goes to the threat closest to the eco that is within AIR_R of it (the one it is on keeps it
        -- until AIR_R + AIR_SLACK); none in range -> they orbit home.  No AA gate, no need, no gathering.
        -- (per area, 2026-11-08 later: the proxy keeps PROXY_AIR_FRAC of the air squad; each area's air goes at its own closest threat)
        local units = air.Units()
        if st.proxy and PB and PB.labID then              -- (once its lab stands: game 1, 2026-11-08, Shurikens orbiting an empty spot 4k from the enemy died one by one)
            local total, have, cands = 0, 0, {}
            for uid, ow in pairs(units) do
                total = total + 1
                if ow.area == "proxy" then have = have + 1 elseif not ow.threat then cands[#cands + 1] = uid end
            end
            local want = math.min(total, math.max(C.PROXY_AIR_MIN, math.floor(C.PROXY_AIR_FRAC * total + 0.5)))
            local px, pz = st.proxy.Centre()
            table.sort(cands, function(a, b)
                local ax, _, az = Spring.GetUnitPosition(a)
                local bx, _, bz = Spring.GetUnitPosition(b)
                return (ax and Dist(ax, az, px, pz) or 1e9) < (bx and Dist(bx, bz, px, pz) or 1e9) end)
            local moved = 0
            for _, uid in ipairs(cands) do
                if have >= want then break end
                air.SetArea(uid, "proxy"); have, moved = have + 1, moved + 1
            end
            if moved > 0 then LogDEF(string.format("[DEF] %s air: %d unit(s) to the proxy (%d of %d there)", Clock(frame), moved, have, total)) end
        elseif st.far and st.ncArea then
            -- FAR_AIR: a raid on the nano columns the ground cannot reach in time: FAR_AIR_FRAC of the air squad goes there
            local total, have, cands = 0, 0, {}
            for uid, ow in pairs(units) do
                total = total + 1
                if ow.area == "nanocols" then have = have + 1 elseif not ow.threat then cands[#cands + 1] = uid end
            end
            local want = math.floor(C.FAR_AIR_FRAC * total + 0.5)
            local moved = 0
            for _, uid in ipairs(cands) do
                if have >= want then break end
                air.SetArea(uid, "nanocols"); have, moved = have + 1, moved + 1
            end
            if moved > 0 then LogDEF(string.format("[DEF] %s air: %d unit(s) to the nano columns (far raid; %d of %d there)", Clock(frame), moved, have, total)) end
        else
            for uid, ow in pairs(units) do if ow.area then air.SetArea(uid, nil) end end
        end
        st.airTarget = st.airTarget or {}
        local targets = {}
        for _, a in ipairs(areas) do
            local target, td
            for _, t in ipairs(threats) do
                if (t.area or areas[1]) == a then
                    local r = C.AIR_R + ((t.id == st.airTarget[a.id]) and C.AIR_SLACK or 0)
                    if t.dEco <= r and (not td or t.dEco < td) then target, td = t, t.dEco end
                end
            end
            targets[a.id] = target
        end
        for _, t in ipairs(threats) do
            local tg = targets[(t.area or areas[1] or {}).id or "main"]
            t.airWhy = (t ~= tg) and (t.dEco > C.AIR_R and "far" or "closer raid") or nil
        end
        local nAir = {}
        if C.AIR_SPLIT then
            -- every threat in reach of each area's eco, a share of that area's air by value (min AIR_SPLIT_MIN), sticky
            local byArea = {}
            for uid, ow in pairs(units) do
                if ARMY.RoleOf(uid) ~= "RETREAT" then
                    local k = ow.area or (areas[1] and areas[1].id) or "main"
                    byArea[k] = byArea[k] or {}
                    table.insert(byArea[k], uid)
                end
            end
            for k, list in pairs(byArea) do
                table.sort(list)
                local inReach, total = {}, 0
                for _, t in ipairs(threats) do
                    local ta = (t.area or areas[1] or {}).id or "main"
                    if ta == k then
                        local held = false
                        for _, uid in ipairs(list) do if (units[uid].threat == t.id) then held = true; break end end
                        if t.dEco <= C.AIR_R + (held and C.AIR_SLACK or 0) then inReach[#inReach + 1] = t; total = total + math.max(1, t.v or 1) end
                    end
                end
                table.sort(inReach, function(a, b) return a.dEco < b.dEco end)
                local quota, n = {}, #list
                for _, t in ipairs(inReach) do quota[t.id] = math.max(C.AIR_SPLIT_MIN, math.floor(n * math.max(1, t.v or 1) / math.max(1, total) + 0.5)) end
                local keep, freeU = {}, {}
                for _, uid in ipairs(list) do
                    local tid = units[uid].threat
                    if tid and quota[tid] and (nAir[tid] or 0) < quota[tid] then keep[uid] = tid; nAir[tid] = (nAir[tid] or 0) + 1
                    else freeU[#freeU + 1] = uid end
                end
                for _, uid in ipairs(freeU) do
                    local x, _, z = Spring.GetUnitPosition(uid)
                    local best, bd
                    for _, t in ipairs(inReach) do                 -- the closest-to-eco threat still under its share, then the nearest
                        if (nAir[t.id] or 0) < quota[t.id] then
                            local d = x and Dist(x, z, t.x, t.z) or 0
                            if not best or t.dEco < best.dEco - 300 or (math.abs(t.dEco - best.dEco) <= 300 and d < bd) then best, bd = t, d end
                        end
                    end
                    if not best then best = inReach[1] end           -- every share full: the closest threat takes the rest
                    if best then keep[uid] = best.id; nAir[best.id] = (nAir[best.id] or 0) + 1 end
                end
                local byIdT = {}
                for _, t in ipairs(inReach) do byIdT[t.id] = t end
                for _, uid in ipairs(list) do
                    if keep[uid] then air.Take(uid, byIdT[keep[uid]]) else air.Release(uid) end
                end
                if #inReach > 1 and Clock and frame - (st.airSplitLogF or -99999) >= 900 then
                    st.airSplitLogF = frame
                    local parts = {}
                    for _, t in ipairs(inReach) do parts[#parts + 1] = string.format("#%d %d", t.id, nAir[t.id] or 0) end
                    LogDEF(string.format("[DEF] %s air (%s) split over %d threats: %s", Clock(frame), k, #inReach, table.concat(parts, ", ")))
                end
            end
        else
        for uid, ow in pairs(units) do
            if ARMY.RoleOf(uid) ~= "RETREAT" then
                local target = targets[ow.area or (areas[1] and areas[1].id) or "main"]
                if target then air.Take(uid, target); nAir[target.id] = (nAir[target.id] or 0) + 1 else air.Release(uid) end
            end
        end
        end
        for _, a in ipairs(areas) do
            local target = targets[a.id]
            if (target and target.id) ~= st.airTarget[a.id] then
                if target then LogDEF(string.format("[DEF] %s air (%s): %d units to #%d at %d,%d (%.0f from the eco)", Clock(frame), a.id, nAir[target.id] or 0, target.id, target.x, target.z, target.dEco))
                elseif st.airTarget[a.id] then LogDEF(string.format("[DEF] %s air (%s): no raid within %d of the eco, home", Clock(frame), a.id, C.AIR_R)) end
                st.airTarget[a.id] = target and target.id or nil
            end
            if target then target.nAir = nAir[target.id] or 0 end
        end
        for _, t in ipairs(threats) do                         -- production in time, for the launch gate only (slack order)
            t.prodCover = math.max(0, math.min(t.prodPot - prodUsed, t.need - t.have))
            prodUsed = prodUsed + t.prodCover
        end

        -- built cover (no production): what is on it + free units that still reach its post in time
        -- (the main area's threats only: the proxy's are in def.proxy, so a fight at the proxy does not hold the main base's launches or eco bursts)
        local margin, pMargin, pThreats, pValue = 99, 99, 0, 0
        for _, t in ipairs(threats) do
            local spare = 0
            for i, u in ipairs(pool) do if not takenP[i] and Dist(u.x, u.z, t.px, t.pz) / u.sp <= t.tThreat then spare = spare + u.v end end
            t.built = t.have + spare
            if st.proxy and t.area == st.proxy then
                pMargin, pThreats, pValue = math.min(pMargin, t.built / math.max(1, t.need)), pThreats + 1, pValue + t.v
            else
                margin = math.min(margin, t.built / math.max(1, t.need))
            end
        end

        -- modes (from every ground defender on the threat) and orders
        local acfg = army.cfg
        for _, t in ipairs(threats) do
            local defs = {}
            for _, w in ipairs(wallsOn[t.id] or {}) do for _, u in ipairs(wall.Defenders(w)) do defs[#defs + 1] = u end end
            for _, u in ipairs(armyMine[t.id] or {}) do defs[#defs + 1] = u end
            DA.Mode(t, defs, acfg)
            DA.Push(t, t.have, frame, acfg)
        end
        wall.Orders(frame, byId)
        air.Orders(frame, byId)
        for _, t in ipairs(threats) do army.Orders(frame, t, armyMine[t.id] or {}) end

        -- the published state
        local unc, uncV, cov, fight, allV = 0, 0, 0, {}, 0
        for _, t in ipairs(threats) do
            allV = allV + t.v
            t.covered = t.have + (t.prodCover or 0) >= t.need
            if t.covered then cov = cov + 1 elseif not (st.proxy and t.area == st.proxy) then unc, uncV = unc + 1, uncV + t.v end
            if t.mode == "fight" then
                fight[#fight + 1] = { x = t.x, z = t.z, n = t.n, cost = t.v, threat = t.v, gnd = t.v, air = 0, channel = "ground",
                                      speed = t.speed, vx = t.vx, vz = t.vz, stillS = t.stillS }
            end
        end
        st.threats, st.fight = threats, fight
        if #threats > 0 then st.lastThreatF = frame end
        local _, _, _, inc = Spring.GetTeamResources(myTeamID, "metal")
        if uncV >= math.max(C.HARD_FLOOR, C.HARD_SHARE * (inc or 0) * C.HARD_S) then st.lastHardF = frame end
        st.pub = { frame = frame, value = allV, threats = #threats, uncovered = unc, uncoveredValue = uncV, covered = cov,
                   lastThreatF = st.lastThreatF, lastHardF = st.lastHardF }
        -- do we need more units?
        local mb = WG and WG.MetalBot
        local ar = mb and mb.airRaid
        local airRow = CL.Get("air_ground")
        local bombers = ar and ar.frame and frame - ar.frame <= C.AIR_ALARM_S * 30 and (ar.n or 0) > 0
        local needUnits = margin < 1 or (airRow ~= nil and airRow.short and bombers == true)
        local covered = margin >= C.BURST_MARGIN and not needUnits
        if covered then st.coverSince = st.coverSince or frame else st.coverSince = nil end
        local borrowed = 0
        for _, r in pairs(responding) do if r.def then borrowed = borrowed + 1 end end
        if C.OFFSHOOTS then AD.OffshootStep(frame, threats) end
        if C.COVER_LOG then
            st.coverT = st.coverT or {}
            local live = {}
            for _, t in ipairs(threats) do
                live[t.id] = true
                local c = st.coverT[t.id]
                if not c then c = { f0 = frame, v = t.v, off = t.off }; st.coverT[t.id] = c end
                c.v, c.off = math.max(c.v, t.v), c.off or t.off
                if not c.done and t.have >= t.need then
                    c.done = true
                    Spring.Echo(string.format("[COV] %s cover #%d after %ds (value %.0f, %s%s)", Clock(frame), t.id, math.floor((frame - c.f0) / 30), c.v,
                        t.area and t.area.id or "-", c.off and (", offshoot " .. c.off) or ""))
                end
            end
            for id, c in pairs(st.coverT) do
                if not live[id] then
                    if not c.done then
                        Spring.Echo(string.format("[COV] %s cover #%d never: gone after %ds (value %.0f%s)", Clock(frame), id, math.floor((frame - c.f0) / 30), c.v,
                            c.off and (", offshoot " .. c.off) or ""))
                    end
                    st.coverT[id] = nil
                end
            end
        end
        -- per threat (defence_interrupts on the macro side): where it goes, when it arrives, what it needs and what reaches it in time
        local list = {}
        for _, t in ipairs(threats) do
            list[#list + 1] = { id = t.id, x = t.x, z = t.z, v = t.v, n = t.n, need = t.need, built = t.built or t.have or 0, t = t.tThreat,
                                ex = t.ex, ez = t.ez, dEco = t.dEco, area = t.area and t.area.id or nil, heavy = t.heavy, vx = t.vx, vz = t.vz,
                                px = t.px, pz = t.pz, off = t.off }
        end
        -- enemy air that can hit the ground near each area (its AA interrupts)
        local airs = {}
        if EI and EI.AirGroundNear then
            for _, a in ipairs(areas) do
                if a.N() > 0 then
                    local cx, cz = a.Centre()
                    local r = (a.Radius() or 0) + C.AIR_NEAR_R
                    local v = EI.AirGroundNear(frame, cx, cz, r, C.AIR_AGE_S * 30) or 0
                    if v > 0 then
                        local nx, nz = cx, cz
                        if EI.AirGroundNearest then local ax, az = EI.AirGroundNearest(frame, cx, cz, r, C.AIR_AGE_S * 30); if ax then nx, nz = ax, az end end
                        airs[#airs + 1] = { area = a.id, x = nx, z = nz, cx = cx, cz = cz, value = v }
                    end
                end
            end
        end
        -- FAR_AIR: a threat on the nano columns the ground cannot reach in time
        local far = nil
        if C.FAR_AIR and st.ncArea then
            for _, t in ipairs(threats) do
                if t.area == st.ncArea and (t.built or 0) < t.need then
                    local tLab = math.huge
                    for _, l in ipairs(st.labs) do tLab = math.min(tLab, Dist(l.x, l.z, t.ex, t.ez) / C.REINF_SPEED) end
                    if t.slack < 0 and tLab > t.tThreat and (not far or t.v > far.value) then far = { x = t.ex, z = t.ez, value = t.v, id = t.id } end
                end
            end
        end
        if far then st.farSince = st.farSince or frame else st.farSince = nil end
        st.far = (far and frame - st.farSince >= C.FAR_HOLD_S * 30) and far or nil
        if st.far and not st.farLogged then
            LogDEF(string.format("[DEF] %s FAR raid on the nano columns: #%d value %.0f at %d,%d -- the ground is late; air answers", Clock(frame), st.far.id, st.far.value, st.far.x, st.far.z))
        end
        st.farLogged = st.far ~= nil
        st.def = { frame = frame, margin = margin, needUnits = needUnits, covered = covered, coverS = st.coverSince and (frame - st.coverSince) / 30 or 0,
                   list = list, airs = airs, farThreat = st.far,
                   -- the main area's approach map (slot_spine OFFSHOOTS: the side the raids come from grows its offshoot faster)
                   approach = (function() local a = areas[1]; if not (a and a.Bins and a.N() > 0) then return nil end
                       local cx, cz = a.Centre(); return { cx = cx, cz = cz, bins = a.Bins() } end)(),
                   threats = #threats, borrowed = borrowed, handedBack = st.back, raided = st.raided, walls = wall.Summary(), air = air.Count(),
                   checklist = CL.Rows(), homeAAWant = CL.HomeAAWant(),
                   proxy = st.proxy and { margin = pMargin, threats = pThreats, value = pValue, wallShort = (function()
                       local short = 0                              -- Pounders the proxy's walls still want (its T1 lab makes cons once this is 0)
                       for _, w in ipairs(wall.Walls(st.proxy.id)) do short = short + math.max(0, (w.want or 0) - #w.units) end
                       return short end)() } or nil }

        -- the labs: the walls' Tzars, the base AA the checklist asks for
        local LO = WG and WG.LabOrders
        if LO then
            -- the far areas' walls (spine, nano columns: user 2026-11-23, game 4 -- the nano columns' 4 walls had 0 Pounders, every one went to main,
            -- and a raid of 14 killed the commander hiding there): the labs make the Pounders those walls still lack
            if C.FAR_WALL_POUNDERS then
                local function Short(a)
                    local n = 0
                    if a then for _, w in ipairs(wall.Walls(a.id)) do n = n + math.max(0, (w.want or 0) - #(w.units or {})) end end
                    return n
                end
                local short = Short(st.ncArea) + Short(st.spineArea)
                if short > 0 then
                    LO.Request("defence:far_wall", { picks = { ROLES.Get("pounder") }, tier = "normal", require = false,
                        n = function() return Short(st.ncArea) + Short(st.spineArea) end })
                end
            end
            local room = wall.TzarRoom()
            if room > 0 then
                LO.Request("defence:wall_tzar", { picks = { ROLES.Get("heavy_t2_veh") }, tier = C.TZAR_TIER, n = function() return wall.TzarRoom() end })
            end
            local extra = CL.HomeAAWant()
            if extra > 0 and o.homeAA then
                local _, n, base = o.homeAA()
                local want = (base or 0) + extra
                if (n or 0) < want then
                    LO.Request("defence:aa", { picks = { ROLES.Get("aa_flak_truck"), ROLES.Get("aa_t1_veh") }, tier = C.AA_TIER, require = false,   -- (no lab planned for it)
                        n = function() local _, n2 = o.homeAA(); return math.max(0, want - (n2 or 0)) end })
                end
            end
        end

        if LOG_DEF and frame - st.logF >= C.LOG_EVERY and #threats > 0 then     -- (rows formatted only while [DEF] is on)
            st.logF = frame
            for _, t in ipairs(threats) do
                local g = {}
                for name, k in pairs(t.guess) do g[#g + 1] = k .. "x " .. name end
                LogDEF(string.format("[DEF] %s #%d at %d,%d value %.0f (%d units%s%s) -> %s %d,%d %.0f away, %.0fs | wall %.0f + air %.0f (not counted) + army %.0f = %.0f / need %.0f"
                    .. " (built %.0f%s) %s | slack %.0fs | %s",
                    Clock(frame), t.id, t.x, t.z, t.v, t.n, t.dots > 0 and (", " .. t.dots .. " radar dots as " .. table.concat(g, " ")) or "",
                    ((t.aa or 0) > 0 and string.format(", AA %.0f", t.aa) or "") .. (t.airWhy and (", no air: " .. t.airWhy) or ""),
                    t.area and t.area.id or "-", t.ex, t.ez, t.dEco, t.tThreat, t.hWall or 0, t.hAir or 0, t.hArmy or 0, t.have, t.need, t.built or 0,
                    (t.prodCover or 0) > 0 and string.format(", production %.0f", t.prodCover) or "", t.covered and "covered" or "UNCOVERED",
                    t.slack, t.mode or "-"))
            end
            LogDEF(string.format("[DEF] %s margin %.2f%s%s, %d borrowed, air %d", Clock(frame), math.min(margin, 99), needUnits and ", NEED UNITS" or "",
                covered and string.format(", covered %ds", math.floor(st.def.coverS)) or "", borrowed, air.Count()))
        end
        if LOG_DEF and frame - (st.scoreF or -1e9) >= 1800 then
            st.scoreF = frame
            local sc = AD.Score()
            LogDEF(string.format("[DEF] %s score: wall killed %.0f lost %.0f | air killed %.0f lost %.0f | army killed %.0f lost %.0f | %d borrowed now, %d handed back (%d to raid)",
                Clock(frame), sc.wall.k, sc.wall.l, sc.air.k, sc.air.l, sc.army.k, sc.army.l, borrowed, st.back, st.raided))
        end
        st.def.score = AD.Score()
        PMark("ad/air_rest")
    end

    function AD.Publish(frame, mb)
        mb.cover = st.pub
        mb.defence = st.def
    end
    function AD.FightGroups() return st.fight end
    -- units made by the proxy's labs belong to the proxy's walls (UnitCreated has the builder; UnitFinished, where Offer runs, does not)
    local proxyBorn = {}
    local offBorn = {}       -- OFFSHOOTS: [uid] = offshoot id, a unit an offshoot lab started while that offshoot had a raid to answer
    function AD.NoteCreated(uid, defID, builderID)
        local PB = WG and WG.ProxyBase
        if PB and builderID and PB.labs and PB.labs[builderID] then proxyBorn[uid] = true end
        local k = builderID and st.offLab and st.offLab[builderID]
        if k and st.offThreat and st.offThreat[k] then offBorn[uid] = k end
    end
    function AD.Offer(uid, defID)
        -- OFFSHOOTS: a unit its offshoot made for a raid goes to that raid's borrowed squad; the chain goes on (it becomes an army unit the raids
        -- leave alone while it is borrowed: click_army skips responding units), handed back as any borrowed unit once the raid is covered / gone
        local k = offBorn[uid]
        if k then
            offBorn[uid] = nil
            local tid = st.offThreat and st.offThreat[k]
            local t
            for _, x in ipairs(st.threats or {}) do if x.id == tid then t = x; break end end
            local d = UnitDefs[defID]
            -- (only the picks: a Pounder / Lasher never becomes an army unit -- slow_front / the wall own those)
            if t and d and OC and OC.pickSet[d.name] then
                army.Take(uid, t)
                st.offMade = st.offMade or {}
                st.offMade[k] = (st.offMade[k] or 0) + 1
                Spring.Echo(string.format("[OFF] %s offshoot %d: %s goes to raid #%d", Clock(Spring.GetGameFrame()), k, d.name, t.id))
                return false
            end
        end
        local home = proxyBorn[uid] and st.proxy and "proxy" or nil
        proxyBorn[uid] = nil
        return wall.Offer(uid, defID, home) or air.Offer(uid, defID)
    end
    -- what each squad killed and lost (metal-eq), for the [DEF] score row and mb.defence.score
    local score = { wall = { k = 0, l = 0 }, air = { k = 0, l = 0 }, army = { k = 0, l = 0 } }
    local function Squad(uid)
        if wall.Owns(uid) and not wall.Reclaiming(uid) then return "wall" end
        if air.Owns(uid) then return "air" end
        local r = responding[uid]
        if r and r.def then return "army" end
        return nil
    end
    function AD.NoteKill(attackerID, defID)
        local sq = Squad(attackerID)
        if sq then score[sq].k = score[sq].k + Value(defID) end
    end
    function AD.OnDestroyed(uid, defID)
        local sq = Squad(uid)
        if sq and defID then score[sq].l = score[sq].l + Value(defID) end
        wall.OnDestroyed(uid); air.OnDestroyed(uid)
    end
    function AD.Score() return score end
    function AD.Owns(uid)
        if wall.Owns(uid) or air.Owns(uid) then return true end
        local r = responding[uid]
        return r ~= nil and r.def == true
    end
    function AD.Engaged(uid)          -- unit_clock FAST tier: a defender on a threat
        local r = responding[uid]
        if r and r.def then return true end
        local ow = wall.Units()[uid]
        if ow and ow.w and ow.w.threat then return true end
        local oa = air.Units()[uid]
        return oa ~= nil and oa.threat ~= nil
    end
    -- the squads' own units (not the borrowed army: those stay in combatUnits), for the army value
    function AD.Units()
        local out = {}
        for uid, ow in pairs(wall.Units()) do out[uid] = ow.defID end
        for uid, ow in pairs(air.Units()) do out[uid] = ow.defID end
        return out
    end
    function AD.HomeAAWant() return CL.HomeAAWant() end
    AD.wall, AD.air, AD.army, AD.checklist, AD.build = wall, air, army, CL, build
    return AD
end

return M
