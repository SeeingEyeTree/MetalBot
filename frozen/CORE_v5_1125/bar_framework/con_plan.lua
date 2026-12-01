-- bar_framework/con_plan.lua -- the right con to the right spot, for any lab (2026-11-26, phase 2 of the needs plan).
--
-- User 2026-11-26: "make sure the spine has a good way to get the cons it needs.  Getting the right con in the right spot has been a problem ...
-- Just give it a plan to get to a con to build any lab it needs ... it just takes a little pathfinding."  Before this the spine took a con only from
-- its own pool or its own labs (slot_spine HasConSource), so a lab no spine con / lab could place was dropped from the plan, and a T2 bot lab's
-- lane job ordered an AIR con (no air con places coralab).  This module answers, for a lab def and a site:
--   CP.Placers(defID)                  { ground = {defs}, air = {defs} }: who can place it (build_tree)
--   CP.Producers(defID, team)          our finished labs (any: spine, line, rez, nano columns) that make a GROUND placer, each
--                                      { labID, labDefID, conDefID, x, z }
--   CP.Best(defID, x, z, team, o)      the producer with the lowest ETA to (x, z): build time / (lab BP x ASSIST) + walk; o.skip(labID) leaves one out
--   CP.Reachable(defID, team, o)       can a con for it be had at all: a living placer, a lab of ours that makes one, an air placer (o.air = the host
--                                      can order air cons)
--   CP.Eta(conDefID, x0, z0, x1, z1, bp)
-- The host (slot_spine CON_PLAN) acts on the answer: a spine lab gets the order through its conWanted, any other lab through a lab_orders request;
-- a con far from the site is lifted (env.Lift).  It also measures: CP.Wait(key, frame) / CP.Arrived(key, frame) per lab job -> [CP] rows.

local BT = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/build_tree.lua")
local UQ = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/unit_query.lua")

local M = {}
M.CFG = {
    ASSIST    = 3,       -- a lab's build power counts this many times (its nanos assist it)
    LOG_EVERY = 1800,
}

function M.Placers(defID) return BT.Placers(defID) end

function M.Eta(conDefID, x0, z0, x1, z1, bp)
    local d = UnitDefs[conDefID]
    if not d then return 1e9 end
    local walk = math.sqrt((x1 - x0) ^ 2 + (z1 - z0) ^ 2) / math.max(20, d.speed or 40)
    local build = bp and (d.buildTime or 0) / math.max(1, bp) or 0
    return build + walk
end

function M.Producers(defID, team)
    local out = {}
    local p = BT.Placers(defID)
    if #p.ground == 0 then return out end
    local snap = UQ.snapshot(team)
    local seen = {}
    for _, cd in ipairs(p.ground) do                     -- (Placers lists DEFS)
        local cid = cd.id
        for _, L in ipairs(BT.LabsFor(cid)) do
            for _, lid in ipairs(snap.byDef[L.id] or {}) do
                if not seen[lid] then
                    local _, _, _, _, bp = Spring.GetUnitHealth(lid)
                    if (bp or 0) >= 1 then
                        seen[lid] = true
                        local x, _, z = Spring.GetUnitPosition(lid)
                        if x then out[#out + 1] = { labID = lid, labDefID = L.id, conDefID = cid, x = x, z = z } end
                    end
                end
            end
        end
    end
    return out
end

function M.Best(defID, x, z, team, o)
    local best
    for _, pr in ipairs(M.Producers(defID, team)) do
        if not (o and o.skip and o.skip(pr.labID)) then
            local L = UnitDefs[pr.labDefID]
            local eta = M.Eta(pr.conDefID, pr.x, pr.z, x, z, (L and L.buildSpeed or 100) * M.CFG.ASSIST)
            if not best or eta < best.eta or (eta == best.eta and pr.labID < best.labID) then
                pr.eta = eta
                best = pr
            end
        end
    end
    return best
end

function M.Reachable(defID, team, o)
    local p = BT.Placers(defID)
    for _, cd in ipairs(p.ground) do
        if (Spring.GetTeamUnitDefCount(team, cd.id) or 0) > 0 then return true end
    end
    if #p.air > 0 and o and o.air then return true end
    for _, cd in ipairs(p.air) do
        if (Spring.GetTeamUnitDefCount(team, cd.id) or 0) > 0 then return true end
    end
    return #M.Producers(defID, team) > 0
end

-- ── the wait measure ──────────────────────────────────────────────────────────
-- per lab job: from the frame it first had no builder to the first builder.  Summary [CP] row every LOG_EVERY.
local waits = {}          -- [key] = { t0, name, via, eta }
local stats = { n = 0, sum = 0, max = 0, open = 0 }
local logF = -1e9
local function Clock(f) return string.format("%d:%02d", math.floor(f / 1800), math.floor(f / 30) % 60) end

function M.Wait(key, frame, name, via, eta)
    local w = waits[key]
    if not w then
        waits[key] = { t0 = frame, name = name, via = via, eta = eta }
        Spring.Echo(string.format("[CP] %s %s: no con; via %s%s", Clock(frame), tostring(name), tostring(via), eta and string.format(" (ETA %ds)", eta) or ""))
    elseif via and w.via ~= via then
        w.via, w.eta = via, eta
        Spring.Echo(string.format("[CP] %s %s: now via %s%s", Clock(frame), tostring(name), tostring(via), eta and string.format(" (ETA %ds)", eta) or ""))
    end
end
function M.Arrived(key, frame)
    local w = waits[key]
    if not w then return end
    waits[key] = nil
    local s = (frame - w.t0) / 30
    stats.n, stats.sum, stats.max = stats.n + 1, stats.sum + s, math.max(stats.max, s)
    Spring.Echo(string.format("[CP] %s %s: con came after %ds (via %s, predicted %s)", Clock(frame), tostring(w.name), s, tostring(w.via),
        w.eta and string.format("%ds", w.eta) or "-"))
end
function M.Forget(key) waits[key] = nil end
function M.Tick(frame)
    if frame - logF < M.CFG.LOG_EVERY then return end
    logF = frame
    local open, oldest = 0, 0
    for _, w in pairs(waits) do open = open + 1; oldest = math.max(oldest, (frame - w.t0) / 30) end
    if stats.n > 0 or open > 0 then
        Spring.Echo(string.format("[CP] %s con waits: %d served (mean %.0fs, worst %.0fs), %d waiting (oldest %.0fs)", Clock(frame), stats.n,
            stats.n > 0 and stats.sum / stats.n or 0, stats.max, open, oldest))
    end
end
function M.Stats() return stats end

return M
