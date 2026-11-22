-- bar_framework/goal_system.lua -- the goal system, STUB (2026-11-22, user: "goal system ... will largely replace the stances").
-- LOGS ONLY: it gives no orders and sets neither stance nor army share.  unit_runtime option GOALS (nil = off; true or a cfg table).
--
-- The plan (knowledge/bots/goal_system_2026-11-22.md):
--   ROIs     regions of interest on the enemy side: the commander (prio 1: kill it, win), eco (2: fewer units), labs / build power
--            (3: cannot keep up production), reclaim fields worth >= 10 s of our income (a field counts 2x: we get it, they don't).
--            Each ROI carries what defends it (enemy_intel ThreatAt, ground and air).
--   TOOLS    units + behaviours (tools/*.lua via tool_loader.lua): what can hit an ROI.  A tool's good_vs / bad_vs tags
--            (tools/tags.lua `when(F, me)`) say whether the enemy's current state suits it.
--   MISSIONS (ROI, tool) pairs, several at once.  Later: the goal system starts them (lab orders + army groups), tracks how they do,
--            holds and ecos when attacks keep failing, defends our own ROIs, and sets the eco / army share.
-- This stub does the first two and scores the pairs, so [GOAL] rows show what it WOULD do in a real game.
--
-- API
--   GS.Init{ EI, RC, TL, MM, teamID, cfg, ArmyValue = fn() -> our army value }
--   GS.Step(frame)          every cfg.PERIOD frames: ROIs -> missions -> [GOAL] rows + GS.Last() (unit_runtime publishes WG.MetalBot.goal)
--   GS.ROIs(frame, me)      { {kind, x, z, value, n, defG, defA, prio, soft}, ... } softest first
--   GS.Pick(rois, F, me)    { {roi, tool, score, good = {tags}, bad = {tags}}, ... } best first
--   GS.Decide(frame)        { missions, share = nil, posture = nil }  -- the interface the real system will fill
local M = {}

M.CFG = {
    PERIOD = 300,            -- frames between steps (10 s)
    PRIO = { commander = 1, eco = 2, labs = 3, reclaim = 4 },
    PRIO_W = { [1] = 3.0, [2] = 2.0, [3] = 1.5, [4] = 1.0 },   -- weight by priority in the softness score
    CLUSTER_R = { eco = 800, labs = 800, reclaim = 600 },
    RECLAIM_MIN_S = 10,      -- a reclaim field is an ROI only if its metal >= this many seconds of our metal income
    RECLAIM_X = 2.0,         -- ... and counts this many times its metal (we gain it, the enemy loses it)
    WRECK_MIN = 20,          -- wrecks under this much metal are ignored
    COMMANDER_VALUE = 25000, -- value_weights' commander worth
    COMMANDER_FRESH = 1800,  -- frames: an older commander sighting is not an ROI (we do not know where it is)
    TAG_W = 0.5,             -- each good_vs tag that fits now: x(1 + TAG_W); each bad_vs tag: x(1 - TAG_W)
    TOP_ROIS = 5,            -- ROIs logged per step
    MISSIONS = 3,            -- missions picked per step (different ROIs)
    LOG_EVERY = 900,         -- frames between [GOAL] rows (the step runs more often; WG.MetalBot.goal is always fresh)
}

local EI, RC, TL, MM, teamID, ArmyValue
local last, lastLog = nil, -1e9

function M.Init(o)
    EI, RC, TL, MM, teamID = o.EI, o.RC, o.TL, o.MM, o.teamID
    ArmyValue = o.ArmyValue or function() return 0 end
    for k, v in pairs(type(o.cfg) == "table" and o.cfg or {}) do M.CFG[k] = v end
end

local function Income()
    local _, _, _, inc = Spring.GetTeamResources(teamID, "metal")
    return inc or 0
end

-- Greedy clusters: the most valuable point seeds a cluster; every point within r joins it.  points = { {x, z, value} }
local function Cluster(points, r)
    table.sort(points, function(a, b) if a.value ~= b.value then return a.value > b.value end return a.x < b.x end)
    local out, used = {}, {}
    for i, p in ipairs(points) do
        if not used[i] then
            local c = { x = 0, z = 0, value = 0, n = 0 }
            for j = i, #points do
                local q = points[j]
                if not used[j] and (p.x - q.x) ^ 2 + (p.z - q.z) ^ 2 <= r * r then
                    used[j] = true
                    c.x, c.z, c.value, c.n = c.x + q.x * q.value, c.z + q.z * q.value, c.value + q.value, c.n + 1
                end
            end
            if c.value > 0 then c.x, c.z = c.x / c.value, c.z / c.value; out[#out + 1] = c end
        end
    end
    return out
end

function M.ROIs(frame, me)
    local C, out = M.CFG, {}
    local function Add(kind, c)
        c.kind, c.prio = kind, C.PRIO[kind] or 9
        c.defG = EI.ThreatAt(frame, c.x, c.z, "ground") or 0
        c.defA = EI.ThreatAt(frame, c.x, c.z, "air") or 0
        local def = math.min(c.defG, c.defA)          -- the softer way in (a tool picks ground or air later)
        c.soft = c.value * (C.PRIO_W[c.prio] or 1) / (1 + def / math.max(1, c.value))
        out[#out + 1] = c
    end
    local cx, cz, cf = EI.Commander()
    if cx and frame - (cf or -1e9) <= C.COMMANDER_FRESH then Add("commander", { x = cx, z = cz, value = C.COMMANDER_VALUE, n = 1 }) end
    local labs, eco = {}, {}
    for _, t in ipairs(EI.RaidTargets(frame)) do
        if not t.mobile and (t.factory or (t.bp or 0) > 0) then labs[#labs + 1] = { x = t.x, z = t.z, value = t.value }
        elseif not t.mobile and t.eco then eco[#eco + 1] = { x = t.x, z = t.z, value = t.value } end
    end
    for _, c in ipairs(Cluster(labs, C.CLUSTER_R.labs)) do Add("labs", c) end
    for _, c in ipairs(Cluster(eco, C.CLUSTER_R.eco)) do Add("eco", c) end
    if RC and RC.Wrecks then
        local w = {}
        for _, f in ipairs(RC.Wrecks(C.WRECK_MIN)) do w[#w + 1] = { x = f.x, z = f.z, value = f.metal } end
        local min = C.RECLAIM_MIN_S * math.max(1, me.income or 0)
        for _, c in ipairs(Cluster(w, C.CLUSTER_R.reclaim)) do
            if c.value >= min then
                c.metal = c.value
                c.value = c.value * C.RECLAIM_X
                Add("reclaim", c)
            end
        end
    end
    table.sort(out, function(a, b) if a.soft ~= b.soft then return a.soft > b.soft end return a.x < b.x end)
    return out
end

-- Enemy facts the tags read: enemy_intel Facts + army values.
local function Facts(frame)
    local F = EI.Facts(frame)
    F.airValue, F.groundValue = EI.AirValue(frame), EI.GroundValue(frame)
    F.airGround = EI.AirGroundNear(frame, 0, 0, 1e6, EI.MOBILE_MEMORY or 9000)
    return F
end

function M.Pick(rois, F, me)
    local C = M.CFG
    local tools = TL and TL.All() or {}
    local tags = TL and TL.Tags() or {}
    local fits = {}
    for name, t in pairs(tags) do
        local ok, v = pcall(t.when or function() return false end, F, me)
        fits[name] = ok and v and true or false
    end
    local cands = {}
    for _, roi in ipairs(rois) do
        for _, t in pairs(tools) do
            if t.targets[roi.kind] and t.budget.min <= math.max(me.army or 0, 1) then
                local good, bad, mult = {}, {}, 1
                for _, r in ipairs(t.good_vs) do if r.kind == "tag" and fits[r.name] then good[#good + 1] = r.name; mult = mult * (1 + C.TAG_W) end end
                for _, r in ipairs(t.bad_vs) do if r.kind == "tag" and fits[r.name] then bad[#bad + 1] = r.name; mult = mult * (1 - C.TAG_W) end end
                cands[#cands + 1] = { roi = roi, tool = t.name, score = roi.soft * mult, good = good, bad = bad }
            end
        end
    end
    table.sort(cands, function(a, b) if a.score ~= b.score then return a.score > b.score end return a.tool < b.tool end)
    -- several missions at once, one per ROI
    local out, usedRoi = {}, {}
    for _, c in ipairs(cands) do
        if #out >= C.MISSIONS then break end
        if not usedRoi[c.roi] then usedRoi[c.roi] = true; out[#out + 1] = c end
    end
    return out, fits
end

function M.Decide(frame)
    local me = { income = Income(), army = ArmyValue(), frame = frame }
    local rois = M.ROIs(frame, me)
    local F = Facts(frame)
    local missions, fits = M.Pick(rois, F, me)
    -- share / posture: nil = the stance machine still decides (the real goal system will set them)
    return { frame = frame, me = me, rois = rois, missions = missions, tags = fits, share = nil, posture = nil }
end

local function Clock(frame) return string.format("%d:%02d", math.floor(frame / 1800), math.floor(frame / 30) % 60) end

function M.Step(frame)
    if not EI or frame % M.CFG.PERIOD ~= 0 then return end
    last = M.Decide(frame)
    if frame - lastLog < M.CFG.LOG_EVERY then return end
    lastLog = frame
    local on = {}
    for name, v in pairs(last.tags) do if v then on[#on + 1] = name end end
    table.sort(on)
    Spring.Echo(string.format("[GOAL] %s inc=%.0f army=%.0f rois=%d tags=%s", Clock(frame), last.me.income, last.me.army,
        #last.rois, #on > 0 and table.concat(on, ",") or "-"))
    for i = 1, math.min(M.CFG.TOP_ROIS, #last.rois) do
        local r = last.rois[i]
        Spring.Echo(string.format("[GOAL] %s roi %d %s at (%d,%d) value=%.0f n=%d defG=%.0f defA=%.0f soft=%.0f", Clock(frame), i, r.kind,
            r.x, r.z, r.value, r.n or 1, r.defG, r.defA, r.soft))
    end
    for i, m in ipairs(last.missions) do
        Spring.Echo(string.format("[GOAL] %s mission %d %s -> %s at (%d,%d) score=%.0f good=%s bad=%s", Clock(frame), i, m.tool, m.roi.kind,
            m.roi.x, m.roi.z, m.score, #m.good > 0 and table.concat(m.good, ",") or "-", #m.bad > 0 and table.concat(m.bad, ",") or "-"))
    end
end

-- A plain-number summary for WG.MetalBot.goal (no unit tables).
function M.Last()
    if not last then return nil end
    local ms = {}
    for i, m in ipairs(last.missions) do
        ms[i] = { tool = m.tool, kind = m.roi.kind, x = m.roi.x, z = m.roi.z, score = m.score }
    end
    local top = last.rois[1]
    return { frame = last.frame, rois = #last.rois, missions = ms,
             top = top and { kind = top.kind, x = top.x, z = top.z, value = top.value, soft = top.soft } or nil }
end

return M
