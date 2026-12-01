-- bar_framework/line_transition/lane_air_lab.lua
-- LANE AIR LABS (user 2026-11-23, KIDNAP_BOT): "there is a lot of bp from the 3 con bots that build the starting lines.  You can have them make
-- air labs and nanos when they are done instead of helping build other lines ... just add them to the spine so they get the same management for
-- army and eco spend."  When a line con finishes its lane (line_crew's onLaneDone -> LT.OnLaneDone), that con builds a T1 air lab
-- (ROLES lab_t1_air) LANE_AIR_LAB_K columns past the lane's end, then LANE_AIR_LAB_NANOS nanos next to it (scout_lab.lua's geometry, X.LabSite).
-- The finished lab is handed to the spine (slot_spine.AdoptLab, keep = true: never cleared as surplus), so its queue, the army budget and the
-- stance's comp are the spine's like any spine lab; its nanos join the spine's nanos (slot_spine.AdoptNano: parked / released with the share).
-- Until the spine has started, the lab and nanos wait and the nanos guard the lab.  At most LANE_AIR_LAB_MAX labs; a lane where the job failed
-- three times is given up.  The con goes back to its lane duty (HELP_LANES) when its jobs are done.  [LAL] rows.
-- LANE_AIR_LAB_LABS (nil = all T1 air labs): the lab of the n-th offer, { role = <roles.lua lab role>, income = m/s gate }: KIDNAP_BOT's second one
-- is the T2 bot lab for its spy bots (a line con is a T1 bot con, the one con that places it; the spine had none and its coralab never came, game 1).
-- LANE_CON_TO_SPINE (n, 0 = off; user 2026-11-23: "you can just have the spine make the t2 bot lab"): when a spine job waits for a con that none
-- of the spine's cons can be (conWanted: the T2 bot lab needs a T1 bot con and the spine has no T1 bot lab), a line con that finished its lane and
-- has no lane-lab job joins the spine's cons (spine2.lua's hand-over), up to n of them.
-- Options read (LT.CFG): LANE_CON_TO_SPINE LANE_AIR_LAB LANE_AIR_LAB_MAX LANE_AIR_LAB_NANOS LANE_AIR_LAB_K LANE_AIR_LAB_K_SCOUT LANE_AIR_LAB_INCOME LANE_AIR_LAB_FRAME
-- LANE_AIR_LAB_LABS

local M = {}
local ROLES = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")

local LAB_TAG, NANO_TAG = "lalab", "lalnano"
local GUARD_EVERY = 300

function M.Install(X)
    local Clock = X.Clock
    local G = X.LabSite

    local function Echo(frame, fmt, ...) Spring.Echo("[LAL] " .. Clock(frame or 0) .. " " .. string.format(fmt, ...)) end
    local function Alive(id) return id ~= nil and Spring.GetUnitDefID(id) ~= nil end

    local function State(T)
        if not T.lal then T.lal = { offers = {}, labs = {}, byLane = {}, nLabs = 0, adoptLab = {}, adoptNano = {}, done = {}, given = 0 } end
        return T.lal
    end

    -- a line con finished its lane: it may build an air lab past that lane's end
    local function LaneDone(T, laneID, conID)
        if not ((T.CFG.LANE_AIR_LAB or (T.CFG.LANE_CON_TO_SPINE or 0) > 0) and T.L) then return end
        local S = State(T)
        S.done[conID] = laneID
        if not T.CFG.LANE_AIR_LAB then return end
        if S.byLane[laneID] then return end
        local bd = conID and Spring.GetUnitDefID(conID)
        local d = bd and UnitDefs[bd]
        if not d or (d.customParams and d.customParams.iscommander) then return end
        S.offers[#S.offers + 1] = { laneID = laneID, conID = conID, frame = T.frame or 0 }
        Echo(T.frame, "lane %d done: con %d offered for an air lab", laneID, conID)
    end

    local function Entry(C, i) return (C.LANE_AIR_LAB_LABS and C.LANE_AIR_LAB_LABS[i]) or { role = "lab_t1_air" } end

    local function QueueLab(T, S, o, frame)
        local C = T.CFG
        local def = UnitDefNames[ROLES.Get(Entry(C, S.nLabs + 1).role or "lab_t1_air")]
        if not def then return "off" end
        if not Alive(o.conID) or not T.BP.CanBuild(Spring.GetUnitDefID(o.conID), def.id) then return "no con" end
        local e = G.LaneEnd(T, {}, { o.laneID })
        if not e then return "no lane end" end
        local k = C.LANE_AIR_LAB_K
        -- the scout labs stand (or will stand) past this lane's end: go further out
        local scoutLane = (T.scl and T.scl.laneID) or (C.SCOUT_LAB and C.SCOUT_LAB_LANES and C.SCOUT_LAB_LANES[1])
        if scoutLane == o.laneID then k = C.LANE_AIR_LAB_K_SCOUT end
        local site = G.Site(e, k, C.LANE_AIR_LAB_NANOS)
        local x, z, f = G.Spot(T, site.wx, site.wz, def.id)
        if not x then return "no legal spot" end
        local L = { laneID = o.laneID, conID = o.conID, frame = frame, pending = 1, nanoIDs = {}, tries = o.tries or 0 }
        local entry = Entry(C, S.nLabs + 1)
        -- entry.nanosFirst: the nanos go up before the lab and help build its frame (a T2 lab alone on one line con took 335 s in eco_sim)
        local labJob = { name = def.name, x = x, z = z, f = f, tag = LAB_TAG, urgent = true, lal = L }
        if not entry.nanosFirst then T.LC.QueueJob(T.crew, o.conID, labJob) end
        local nanoName = ROLES.Get("nano")
        local nd = UnitDefNames[nanoName]
        local n = 0
        for _, s in ipairs(site.nanos) do
            local nx, nz = nil, nil
            if nd then nx, nz = G.Spot(T, s.wx, s.wz, nd.id) end
            if nx then
                T.LC.QueueJob(T.crew, o.conID, { name = nanoName, x = nx, z = nz, f = 0, tag = NANO_TAG, lal = L, urgent = entry.nanosFirst and n == 0 or nil })
                n = n + 1
            end
        end
        if entry.nanosFirst then T.LC.QueueJob(T.crew, o.conID, labJob) end
        if entry.high then G.SetHigh(T, o.conID, true); L.high = true end
        L.pending = 1 + n
        S.byLane[o.laneID] = L
        S.labs[#S.labs + 1] = L
        S.nLabs = S.nLabs + 1
        -- (no HIGH builder priority, unlike the scout labs: eco_sim 2026-11-23, two labs at once on HIGH cut income at 10:00 by ~20%)
        Echo(frame, "QUEUED: %s at (%d, %d) + %d nanos past lane %d (%d columns out) by con %d", def.name, x, z, n, o.laneID, k, o.conID)
        return nil
    end

    -- LINE_DONE = "pool" (2026-11-29, package B): the line crew hands over a con whose lane is done (line_crew onLineFree).  It leaves the crew
    -- and becomes a FREE ground con of the broker: the nano-column jobs (NC_GROUND, kind "any") and the spine (GiveCons below, no cap) take it.
    -- S.pool[id] = { since = frame it went idle in the pool (nil while someone holds it), idleS = seconds idle so far, laneID, taken }
    function X.LineConFree(T, id)
        if T.CFG.LINE_DONE ~= "pool" or not Spring.GetUnitDefID(id) then return false end
        local S = State(T)
        S.pool = S.pool or {}
        if S.pool[id] then return false end
        local laneID = S.done[id]
        T.LC.Release(T.crew, id)
        X.CB.Add(T.CB, id)
        X.CB.Release(T.CB, id, true)
        S.done[id] = nil
        S.pool[id] = { since = T.frame or 0, idleS = 0, laneID = laneID, taken = 0 }
        Echo(T.frame, "con %d (lane %s done) joins the free ground cons", id, tostring(laneID))
        return true
    end

    -- the pool's idle seconds (measure: line-con idle after its lane is done; a [LAL] pool row each minute)
    local function PoolTick(T, S, frame)
        if not S.pool or frame % 30 ~= 0 then return end
        local n, idle, held = 0, 0, {}
        for id, p in pairs(S.pool) do
            if not Spring.GetUnitDefID(id) then S.pool[id] = nil
            else
                n = n + 1
                local owner = X.CB.Owner(T.CB, id)
                if owner == nil then
                    if not p.since then p.since = frame end
                    idle = idle + 1
                else
                    if p.since then p.idleS = p.idleS + (frame - p.since) / 30; p.since = nil; p.taken = p.taken + 1 end
                    held[owner] = (held[owner] or 0) + 1
                end
            end
        end
        if frame % 1800 == 0 and n > 0 then
            local tot = 0
            for _, p in pairs(S.pool) do tot = tot + p.idleS + (p.since and (frame - p.since) / 30 or 0) end
            local parts = {}
            for k, v in pairs(held) do parts[#parts + 1] = k .. " " .. v end
            table.sort(parts)
            Echo(frame, "pool: %d line cons, %d idle now, %.0f idle s in all; held by %s", n, idle, tot, #parts > 0 and table.concat(parts, ", ") or "-")
        end
    end

    -- LANE_CON_TO_SPINE: a done line con with nothing of ours queued joins the spine when a spine job waits for a con it can be
    -- (LINE_DONE "pool": a free con of the pool, no cap)
    local function GiveCons(T, S, frame)
        local C = T.CFG
        local SP = T.spineOn and T.spineMod
        if C.LINE_DONE == "pool" then
            if not (SP and SP.ConWanted and SP.AdoptCon and S.pool) then return end
            local wanted = SP.ConWanted()
            if not next(wanted) and SP.WantsBuilders and SP.WantsBuilders() then
                wanted = {}
                for _, n in ipairs({ ROLES.Get("lab_t1_veh"), ROLES.Get("nano") }) do local d = UnitDefNames[n]; if d then wanted[d.id] = true end end
            end
            if not next(wanted) then return end
            local ids = {}
            for id in pairs(S.pool) do if X.CB.Owner(T.CB, id) == nil then ids[#ids + 1] = id end end
            table.sort(ids)
            for _, id in ipairs(ids) do
                local bd = Spring.GetUnitDefID(id)
                local can
                for wd in pairs(wanted) do if bd and T.BP.CanBuild(bd, wd) then can = wd; break end end
                if can then
                    X.CB.Claim(T.CB, id, "spine")
                    SP.AdoptCon(id)
                    S.given = S.given + 1                 -- (the spine keeps it: owner "spine"; the pool row counts it as held)
                    Echo(frame, "con %d (pool) joins the spine: it can place the %s a spine job waits for (%d given)", id, (UnitDefs[can] or {}).name or "?", S.given)
                    return
                end
            end
            return
        end
        if not (SP and SP.ConWanted and SP.AdoptCon) or S.given >= (C.LANE_CON_TO_SPINE or 0) then return end
        local wanted = SP.ConWanted()
        -- (the forward spine, slot_spine GRID: also when it just wants builders -- floating metal, a job with none: any done line con that can
        -- place its vehicle plant / nanos)
        if not next(wanted) and SP.WantsBuilders and SP.WantsBuilders() then
            wanted = {}
            for _, n in ipairs({ ROLES.Get("lab_t1_veh"), ROLES.Get("nano") }) do local d = UnitDefNames[n]; if d then wanted[d.id] = true end end
        end
        if not next(wanted) then return end
        local busy = {}
        for _, L in ipairs(S.labs) do if (L.pending or 0) > 0 then busy[L.conID] = true end end
        for _, o in ipairs(S.offers) do busy[o.conID] = true end
        for id, laneID in pairs(S.done) do
            local bd = Spring.GetUnitDefID(id)
            if not bd or not T.LC.IsBuilder(T.crew, id) or T.crew.cmdr == id then S.done[id] = nil
            elseif not busy[id] then
                local can
                for wd in pairs(wanted) do if T.BP.CanBuild(bd, wd) then can = wd; break end end
                if can then
                    T.LC.Release(T.crew, id)
                    X.CB.Release(T.CB, id, true)
                    X.CB.Claim(T.CB, id, "spine")
                    SP.AdoptCon(id)
                    S.done[id], S.given = nil, S.given + 1
                    Echo(frame, "con %d (lane %d done) joins the spine: it can place the %s a spine job waits for (%d of %d)", id, laneID,
                        (UnitDefs[can] or {}).name or "?", S.given, C.LANE_CON_TO_SPINE)
                    return
                end
            end
        end
    end

    local function Update(T, frame, res)
        local C = T.CFG
        if not T.lal then return end
        local S = T.lal
        PoolTick(T, S, frame)
        GiveCons(T, S, frame)
        if not C.LANE_AIR_LAB then return end
        local income = (res and (res.metalIncomeS or res.metalIncome)) or 0
        local building = false             -- one lab at a time: the next is queued once the last one stands
        for _, L in ipairs(S.labs) do if not L.labID then building = true end end
        local gate = math.max(C.LANE_AIR_LAB_INCOME, Entry(C, S.nLabs + 1).income or 0)
        if #S.offers > 0 and not building and S.nLabs < C.LANE_AIR_LAB_MAX and frame >= C.LANE_AIR_LAB_FRAME and income >= gate then
            local o = table.remove(S.offers, 1)
            local why = QueueLab(T, S, o, frame)
            if why then Echo(frame, "lane %d: no air lab (%s)", o.laneID, why) end
        end
        -- hand what stands to the spine once it runs; until then the nanos guard their lab
        local SP = T.spineOn and T.spineMod
        for uid, defID in pairs(S.adoptLab) do
            if not Alive(uid) then S.adoptLab[uid] = nil
            elseif SP and SP.AdoptLab and SP.AdoptLab(uid, defID, 0, nil, { keep = true }) then
                S.adoptLab[uid] = nil
                Echo(frame, "air lab %d handed to the spine", uid)
            end
        end
        for uid in pairs(S.adoptNano) do
            if not Alive(uid) then S.adoptNano[uid] = nil
            elseif SP and SP.AdoptNano and SP.AdoptNano(uid) then S.adoptNano[uid] = nil end
        end
        local NANO = T.BP.NANO
        if NANO and frame - (S.guardF or -1e9) >= GUARD_EVERY then
            S.guardF = frame
            for _, L in ipairs(S.labs) do
                if L.labID and Alive(L.labID) then
                    for nid in pairs(L.nanoIDs) do
                        if S.adoptNano[nid] then NANO.Guard(NANO.PRIO.SPINE, nid, L.labID) end
                    end
                end
            end
        end
    end

    local function JobStarted(T, j)
        local NANO = T.BP.NANO
        if not (NANO and j.unitID and j.tag == LAB_TAG) then return end
        local x, _, z = Spring.GetUnitPosition(j.unitID)
        if not x then return end
        local n = 0
        for _, nid in ipairs(T.BP.NanosInRange(x, z) or {}) do
            if NANO.Assist(NANO.PRIO.HANDOFF, nid, j.unitID) then n = n + 1 end
        end
        Echo(T.frame, "lab frame up: %d nano(s) assisting", n)
    end

    local function JobDone(T, j, state)
        local S, L = T.lal, j.lal
        if not (S and L) then return end
        L.pending = L.pending - 1
        if L.pending <= 0 and L.high then G.SetHigh(T, L.conID, false) end
        if j.tag == NANO_TAG then
            if state == "done" and j.unitID then
                L.nanoIDs[j.unitID] = true
                S.adoptNano[j.unitID] = true
            end
            return
        end
        if state ~= "done" then
            L.tries = L.tries + 1
            S.byLane[L.laneID], S.nLabs = nil, S.nLabs - 1
            for i, x in ipairs(S.labs) do if x == L then table.remove(S.labs, i); break end end
            if L.tries < 3 then
                table.insert(S.offers, { laneID = L.laneID, conID = L.conID, tries = L.tries })
                Echo(T.frame, "lane %d air lab job %s (try %d)", L.laneID, state, L.tries)
            else
                S.byLane[L.laneID] = "given up"
                Echo(T.frame, "lane %d air lab given up after 3 tries", L.laneID)
            end
            return
        end
        L.labID = j.unitID
        S.adoptLab[j.unitID] = Spring.GetUnitDefID(j.unitID)
        Echo(T.frame, "%s FINISHED (%d) past lane %d, %.0fs after it was queued", (UnitDefs[Spring.GetUnitDefID(j.unitID) or -1] or {}).name or "lab", j.unitID, L.laneID, (T.frame - L.frame) / 30)
    end

    local function IsTag(tag) return tag == LAB_TAG or tag == NANO_TAG end

    X.LaneAirLabDone, X.UpdateLaneAirLabs, X.LaneAirLabJobStarted, X.LaneAirLabJobDone, X.IsLaneAirLabTag =
        LaneDone, Update, JobStarted, JobDone, IsTag
end

return M
