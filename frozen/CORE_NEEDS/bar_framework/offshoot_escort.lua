-- bar_framework/offshoot_escort.lua -- a little of the army gets an offshoot grid up, then goes back (2026-11-27; unit_runtime OFFSHOOT_ESCORT).
--
-- User 2026-11-27: "I think you can pull a little bit of the army to get the offshoot up.  It keeps dying and that part of the map keeps getting attacked
-- but if it was [up] it could defend much better.  You can pull a little bit of the army to get an offshoot spine grid up, but it needs to be released
-- once it is going."
-- ONLY FOR A REAL THREAT (user 2026-11-27: "You would only pull an escort if there is a threat or units pathing towards where the spine wants to set
-- up ... Every bit of metal that gets spent needs to solve a real problem ... You can't just take 15% of the army always"; the first version pulled
-- 15% of the army -- ~2k at 8:00 -- whatever happened):
-- An offshoot (slot_spine GRID OFFSHOOTS, WG.Spine.Offshoots()) with a block opened but no lab standing, AND an enemy ground group in area_defence's
-- threat list heading for it (its target / post within THREAT_R of the offshoot) that the cover reaching it in time does not meet (need - built > 0):
-- click_army's proxy request (CA.Retask / ProxyMore; with CLICK_ARMY.PROXY_FROM_NEW a share of the NEW fast units, never a raid group that is out)
-- holds a line in front of it, worth that shortfall (at most MAX_AV).  Released the moment no such threat is listed for CLEAR_S, or once its lab has
-- stood GOING_S (CA.ReleaseProxy: it raids from there).  One offshoot at a time (the proxy request is one).  Not while the proxy base runs.  [DEF] rows.
local M = {}
M.CFG = { EVERY = 60, MAX_AV = 4000, THREAT_R = 1500, CLEAR_S = 10, GOING_S = 60, AHEAD = 250, REFRESH_S = 30, COOLDOWN_S = 30 }

local CA, WGt, C
local cur                 -- { id, x, z, f, labF, refreshF }
local lastRelease = {}    -- [offshoot id] = frame

local function Clock(f) return string.format("%d:%02d", math.floor(f / 1800), math.floor(f / 30) % 60) end

function M.Init(o)
    CA, WGt = o.CA, o.WG
    C = {}
    for k, v in pairs(M.CFG) do C[k] = v end
    for k, v in pairs(type(o.cfg) == "table" and o.cfg or {}) do C[k] = v end
end

-- the uncovered threat value heading for offshoot o: sum of (need - built) over area_defence's ground threats whose target / post is within THREAT_R
local function Shortfall(o)
    local mb = WGt and WGt.MetalBot
    local d = mb and mb.defence
    local short = 0
    for _, t in ipairs(d and d.list or {}) do
        local tx, tz = t.ex or t.px or t.x, t.ez or t.pz or t.z
        local s = (t.need or 0) - (t.built or 0)
        if s > 0 and tx and ((tx - o.x) ^ 2 + (tz - o.z) ^ 2 <= C.THREAT_R * C.THREAT_R
                             or (t.px and (t.px - o.x) ^ 2 + (t.pz - o.z) ^ 2 <= C.THREAT_R * C.THREAT_R)) then short = short + s end
    end
    return math.min(C.MAX_AV, short)
end

local function Release(frame, why)
    if CA and CA.ReleaseProxy then CA.ReleaseProxy(frame, why) end
    Spring.Echo(string.format("[DEF] %s offshoot escort: offshoot %d released (%s)", Clock(frame), cur and cur.id or -1, why))
    if cur then lastRelease[cur.id] = frame end
    cur = nil
end

function M.Step(frame)
    if not (CA and CA.Retask and CA.ReleaseProxy) or frame - (M.lastF or -1e9) < C.EVERY then return end
    M.lastF = frame
    local SP = WGt and WGt.Spine
    if not (SP and SP.Offshoots) then return end
    if WGt.ProxyBase and WGt.ProxyBase.active then return end
    local offs = SP.Offshoots()
    if cur then
        local o
        for _, x in ipairs(offs) do if x.id == cur.id then o = x end end
        if not o then Release(frame, "offshoot gone"); return end
        if #o.labs > 0 then
            cur.labF = cur.labF or frame
            if frame - cur.labF >= C.GOING_S * 30 then Release(frame, string.format("its lab has stood %ds: it is going", C.GOING_S)); return end
        else
            cur.labF = nil
        end
        local short = Shortfall(o)
        if short > 0 then cur.threatF = frame
        elseif frame - (cur.threatF or cur.f) >= C.CLEAR_S * 30 then Release(frame, "no threat heading for it"); return end
        if short > 0 and frame - (cur.refreshF or -1e9) >= C.REFRESH_S * 30 then   -- (sized to the shortfall now; keeps the request fresh)
            cur.refreshF = frame
            CA.ProxyMore(frame, 1, short, "offshoot " .. cur.id)
        end
        return
    end
    -- the establishing offshoot on the most raided side
    local best, bestShort
    for _, o in ipairs(offs) do
        if #o.labs == 0 and (o.blocks or 0) >= 1 and frame - (lastRelease[o.id] or -1e9) >= C.COOLDOWN_S * 30 then
            local short = Shortfall(o)
            if short > 0 and (not bestShort or short > bestShort) then best, bestShort = o, short end
        end
    end
    if not best then return end
    local x, z = best.x + (best.dx or 0) * C.AHEAD, best.z + (best.dz or 0) * C.AHEAD
    cur = { id = best.id, x = x, z = z, f = frame, refreshF = frame, threatF = frame }
    CA.Retask(frame, 1, x, z, best.dx or 1, best.dz or 0, "offshoot " .. best.id)
    CA.ProxyMore(frame, 1, bestShort, "offshoot " .. best.id)
    Spring.Echo(string.format("[DEF] %s offshoot escort: offshoot %d has no lab and %.0f of uncovered threat heads for it -- a group worth that holds (%d, %d)",
        Clock(frame), best.id, bestShort, x, z))
end

function M.Active() return cur end

return M
