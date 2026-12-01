-- bar_framework/needs/guard.lua -- the located needs with a deadline (2026-11-26, phase 3 of the needs plan).
--
-- User 2026-11-26: "If a grid in the spine is under threat then it should make heavy units and defense.  If ground units are threatening the grid then
-- it should make pounders to make it as hard to kill as possible ... for t2 bot it would be sumos (corcan), t2 vech does not have a great option so only
-- have this be for t2 bot labs and t1 vech.  The down side of slow units does not exist if they are trying to push directly into us."  And: "A threat to
-- eco that is far from any spine grid needs units moved by air trans or more shurikens made to meet the timing deadline."
--
-- Reads area_defence's threat list (mb.defence.list: per ground threat its value, the cover that reaches it in time `built`, what it needs `need`,
-- when it arrives `t`, the member it heads for `ex, ez`, the area) and sets needs on needs.lua:
--   guard:<id>     the threat heads for spine labs: ANCHORS (categories.lua `anchor`: Pounders from T1 vehicle plants, Sumos from T2 bot labs) from
--                  the anchor-capable labs nearest it, tier "urgent", deadline = its arrival.  The unit side (defence/anchor.lua) holds them on MOVE
--                  posts between the threat and those labs (GU.Guard(key)).
--   guard_air:<k>  enemy air-to-ground near spine labs (mb.defence.airs): ground AA from the labs there
--   eco:<id>       a ground threat on the eco (not the spine) the built cover does not meet: fast raiders from the labs that can deliver one
--                  before it arrives (build time / (lab BP x ASSIST) + walk); when none can, Shurikens (they fly 270)
-- The overdraw (user: "set the nanos or cons working on it to high prio when they are doing the job"): needs/urgent.lua.
local BT = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/build_tree.lua")
local UQ = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_query.lua")

local M = {}
M.CFG = {
    GUARD_R        = 700,      -- spine labs within this of the threat's target are the block under threat
    GUARD_FALL_R   = 1500,     -- ... else the anchor-capable spine labs within this
    GUARD_LABS     = 3,        -- at most this many labs make one guard's anchors
    POST_D         = 520,      -- the anchors' post: this far from the labs toward the threat (2026-11-27: at 260 they stood in the labs' doors --
                               -- the doors face the enemy, so does the post -- and CORE_NEEDS had 20-40 units stuck at their labs; the base had ~0)
    MAX_ANCHORS    = 12,       -- per guard
    MIN_SHORT      = 100,      -- a threat short of less cover than this (value) sets no need
    AIR_R          = 1200,     -- enemy air within this of spine labs: guard_air
    AIR_MAX        = 6,
    ECO            = true,
    ECO_PICK       = "corgator",
    ECO_ASSIST     = 3,
    ECO_MAX        = 12,
    SHURI          = "corbw",
    SHURI_PER_V    = 150,      -- one Shuriken per this much uncovered threat value
    SHURI_MAX      = 10,
    FRESH          = 300,      -- mb.defence older than this is ignored
    KEEP_S         = 60,       -- a guard is remembered this long after its threat is gone (the unit side releases its anchors then)
}

local guards = {}             -- [key] = { key, px, pz, bx, bz, tx, tz, labs = { [uid] = true }, picks = { [defID] = true }, seen = frame, deadline }
local anchorOf                -- [lab name] = anchor unit name

local function Cost(d) d = UnitDefs[d] or d; return d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0 end

local function AnchorTable(CAT)
    if anchorOf then return anchorOf end
    anchorOf = {}
    for _, u in ipairs(CAT.UNITS) do
        if u.cat == "anchor" and u.lab and UnitDefNames[u.n] and UnitDefNames[u.lab] then anchorOf[u.lab] = u.n end
    end
    return anchorOf
end

-- the anchor-capable labs of a lab list (nearest first), at most n
local function AnchorLabs(list, A, n)
    local out = {}
    for _, L in ipairs(list) do
        if L.name and A[L.name] then out[#out + 1] = L; if #out >= n then break end end
    end
    return out
end

-- frame, N = needs.lua, SS = slot_spine (strat.slotSpine), CAT = categories, mb = WG.MetalBot
function M.Step(frame, N, SS, CAT, mb)
    local C = M.CFG
    local d = mb and mb.defence
    if not (d and d.frame and frame - d.frame <= C.FRESH and SS and SS.LabsNear) then return end
    local A = AnchorTable(CAT)
    local anchors = mb.anchors or {}
    local live = {}
    for _, t in ipairs(d.list or {}) do
        local short = (t.need or 0) - (t.built or 0)
        local tx, tz = t.ex or t.x, t.ez or t.z
        if short >= C.MIN_SHORT and tx then
            local near = SS.LabsNear(tx, tz, C.GUARD_R)
            local labs = AnchorLabs(near, A, C.GUARD_LABS)
            if #labs == 0 and (t.area == "spine" or #near > 0) then labs = AnchorLabs(SS.LabsNear(tx, tz, C.GUARD_FALL_R), A, C.GUARD_LABS) end
            if #labs > 0 then
                -- ── guard: anchors from those labs ──
                local key = "guard:" .. tostring(t.id)
                local bx, bz, set, picks, pickNames, cost = 0, 0, {}, {}, {}, 0
                for _, L in ipairs(labs) do
                    bx, bz = bx + L.x / #labs, bz + L.z / #labs
                    set[L.uid] = true
                    local an = A[L.name]
                    local ad = UnitDefNames[an]
                    if not picks[ad.id] then picks[ad.id] = true; pickNames[#pickNames + 1] = an; cost = math.max(cost, Cost(ad.id)) end
                end
                local dx, dz = (t.x or tx) - bx, (t.z or tz) - bz
                local dl = math.max(1, math.sqrt(dx * dx + dz * dz))
                local g = guards[key] or { key = key }
                guards[key] = g
                g.px, g.pz = bx + dx / dl * C.POST_D, bz + dz / dl * C.POST_D
                g.bx, g.bz, g.tx, g.tz, g.labs, g.picks, g.seen = bx, bz, t.x, t.z, set, picks, frame
                g.deadline = frame + math.floor((t.t or 30) * 30)
                local want = math.min(C.MAX_ANCHORS, math.ceil(short / math.max(1, cost)))
                local have = anchors[key] or 0
                live[key] = true
                N.Set(key, { prio = 1, picks = pickNames, want = math.max(want, have), have = have, unit = "n", tier = "urgent",
                             deadline = g.deadline, ttl = 90, require = false,
                             labFilter = function(lab) return set[lab.id] == true end, labs = set, kind = "guard" })
            elseif C.ECO then
                -- ── eco: the labs that can deliver a raider in time, else Shurikens ──
                local key = "eco:" .. tostring(t.id)
                local pd = UnitDefNames[C.ECO_PICK]
                local px, pz = t.px or tx, t.pz or tz
                local inTime, nearest = {}, {}
                if pd then
                    local snap = UQ.snapshot(Spring.GetMyTeamID())
                    for _, L in ipairs(BT.LabsFor(pd.id)) do
                        for _, lid in ipairs(snap.byDef[L.id] or {}) do
                            local lx, _, lz = Spring.GetUnitPosition(lid)
                            if lx then
                                local eta = (pd.buildTime or 0) / math.max(1, (L.buildSpeed or 100) * C.ECO_ASSIST)
                                            + math.sqrt((lx - px) ^ 2 + (lz - pz) ^ 2) / math.max(30, pd.speed or 80)
                                if eta <= (t.t or 0) then inTime[lid] = true; nearest[#nearest + 1] = { uid = lid, eta = eta } end
                            end
                        end
                    end
                end
                live[key] = true
                if next(inTime) then
                    table.sort(nearest, function(a, b) return a.eta < b.eta end)
                    local set = {}
                    for k = 1, math.min(3, #nearest) do set[nearest[k].uid] = true end
                    N.Set(key, { prio = 2, picks = { C.ECO_PICK }, want = math.min(C.ECO_MAX, math.ceil(short / math.max(1, Cost(pd.id)))), have = 0,
                                 unit = "n", tier = "urgent", deadline = frame + math.floor((t.t or 30) * 30), ttl = 90, require = false,
                                 labFilter = function(lab) return set[lab.id] == true end, labs = set, kind = "eco", via = "build near" })
                else
                    N.Set(key, { prio = 2, picks = { C.SHURI }, want = math.min(C.SHURI_MAX, math.ceil(short / C.SHURI_PER_V)), have = 0, unit = "n",
                                 tier = "urgent", deadline = frame + math.floor((t.t or 30) * 30), ttl = 90, require = false, kind = "eco",
                                 via = "shurikens (no lab in time)" })
                end
            end
        end
    end
    -- ── guard_air: enemy air-to-ground near spine labs ──
    for k, a in ipairs(d.airs or {}) do
        if a.x and (a.value or 0) > 0 then
            local near = SS.LabsNear(a.x, a.z, C.AIR_R)
            if #near > 0 then
                local key = "guard_air:" .. k
                local set = {}
                for i = 1, math.min(3, #near) do set[near[i].uid] = true end
                live[key] = true
                N.Set(key, { prio = 1, cat = "aa", want = math.min(C.AIR_MAX, math.ceil((a.value or 0) / 300)), have = 0, unit = "n", tier = "urgent",
                             ttl = 90, require = false, labFilter = function(lab) return set[lab.id] == true end, labs = set, kind = "air" })
            end
        end
    end
    -- needs whose threat is gone are dropped (the guard record stays KEEP_S for the unit side)
    for key, n in pairs(N.List()) do
        if (n.kind == "guard" or n.kind == "eco" or n.kind == "air") and not live[key] then N.Drop(key) end
    end
    for key, g in pairs(guards) do
        if frame - g.seen > C.KEEP_S * 30 then guards[key] = nil end
    end
end

-- the unit side (defence/anchor.lua) through WG.Needs
function M.Guard(key) return guards[key] end
function M.Guards() return guards end
-- a unit of defID out of lab labID belongs to which live guard (nil: none)?
function M.GuardFor(labID, defID)
    for key, g in pairs(guards) do
        if g.labs and g.labs[labID] and g.picks and g.picks[defID] then return key end
    end
    return nil
end

return M
