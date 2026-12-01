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

    -- ACT (2026-11-23, CORE_T1G, user: "when to try and bomb, when to just make pounders and not die, when to try and raid";
    -- knowledge/sessions/t1_goals_2026-11-23.md).  false = logs only (the stub, as before).  true: every step picks a POSTURE (published as
    -- WG.MetalBot.goal.posture -> fsm signal goal_posture; the stance machine maps it to a stance), a BOMB plan (bomb_run: target, wave size,
    -- hold / go) and a MASS plan (click_army: hold the stage, then one launch on one focused target).  Thresholds are in seconds of our income
    -- or relative to the enemy.
    ACT = false,
    HOLD_S = 45,             -- a posture is kept at least this long (fortify can always cut in)
    -- fortify: area_defence says the units we have cannot cover a ground threat (needUnits) for FORT_NEED_S with the worst margin under
    -- FORT_MARGIN; it ends once that has been false for FORT_OUT_S (the walls cover it, so the rest of the army can bomb / mass)
    FORT_NEED_S = 20, FORT_MARGIN = 0.8, FORT_OUT_S = 30,
    -- bomb: the air is open (enemy fighters worth under AIR_FREE_S s of our income, or ours >= AIR_RATIO x theirs) and a target the wave can
    -- reach under bomb_run's AA cap (AA_MAX x the wave's value).  The commander (seen within BOMB_FRESH) takes BOMB_NEED_CMD Whirlwinds + one per
    -- BOMB_AA_PER of AA near it (G5: 0 AA at akumar's commander all game; G4: 4-8 Samsons from 10:00); else an eco wave of BOMB_NEED_ECO.
    BOMB = true, BOMB_FRESH = 18000,   -- (game 1: 3 min was too short; a commander stays round its base, the wave brings its own eyes)
    BOMB_NEED_CMD = 14, BOMB_AA_PER = 150, BOMB_NEED_MAX = 40, BOMB_NEED_ECO = 10, BOMB_ECO = true, BOMB_ECO_MIN_S = 20,
    -- BOMB_CMD_READY (2026-11-24, user after the Blitz mirror: "only have bombers go for the commander if there are enough to one shot it. ~33 ...
    -- it lived with 12%.  If the bombers had just gone for the eco it might have been able to drag the game even"): the commander is the target only
    -- while we HAVE its need in bombers; until then the waves go for eco (the bombers that come back count toward the next commander wave).
    BOMB_CMD_READY = false,
    AIR_FREE_S = 1.5, AIR_RATIO = 1.5, AA_MAX = 0.6, BOMBER_V = 216, BOMB_FROM = 6 * 60 * 30,
    -- mass: one ground army, saved up at the stage and launched on the softest ground ROI when the stage is worth its need:
    --   need = max(MASS_X x (the ROI's ground defence + MASS_ENEMY x the enemy's whole ground army), MASS_MIN_S x income)
    -- and the need must be reachable (our ground army + MASS_BUILD_S of income x MASS_SHARE), else raid.  A mission's focus holds MISSION_S.
    -- (game 1, 2026-11-23: with the enemy's whole remembered ground army in the need, it grew to 268k and 100k of our army waited at the stage
    -- from 8:00 to the end.  Now the need is LOCAL: the ROI's defence + enemy armed ground seen within MASS_LOCAL_R of it in the last
    -- MASS_FRESH frames; and the hold is short: after MASS_WAIT_S the stage goes with >= MASS_GO_FRAC of the need, after MASS_MAX_HOLD_S the
    -- mass is dropped for MASS_COOLDOWN_S.)
    MASS = true, MASS_X = 1.5, MASS_MIN_S = 40, MASS_BUILD_S = 90, MASS_SHARE = 0.6, MASS_R = 1500, MISSION_S = 150,
    MASS_LOCAL_R = 3000, MASS_FRESH = 1800, MASS_WAIT_S = 60, MASS_GO_FRAC = 0.6, MASS_MAX_HOLD_S = 120,
    MASS_FROM = 8 * 60 * 30, MASS_COOLDOWN_S = 60,
}

local EI, RC, TL, MM, teamID, ArmyValue, GetCA, UQ, WGr   -- WGr: the widget's WG (Init o.WG; modules have no bare WG in single-client games)
local last, lastLog = nil, -1e9

function M.Init(o)
    EI, RC, TL, MM, teamID = o.EI, o.RC, o.TL, o.MM, o.teamID
    ArmyValue = o.ArmyValue or function() return 0 end
    GetCA, UQ, WGr = o.CA or function() return nil end, o.UQ, o.WG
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

-- ACT ---------------------------------------------------------------------------------------------------------------------------------------
local A = { posture = nil, since = -1e9, fortNeedF = nil, fortClearF = nil, mission = nil, lastMassEnd = -1e9, bomb = nil, massPlan = nil }
local function Value(defID)
    local d = defID and UnitDefs[defID]
    return d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
end

-- our forces: fighters, bombers, ground army (Pounders apart: they stand in the walls)
local function Own()
    local o = { fighters = 0, fighterV = 0, bombers = 0, bomberV = 0, ground = 0, pounders = 0 }
    for _, uid in ipairs(Spring.GetTeamUnits(teamID) or {}) do
        local defID = Spring.GetUnitDefID(uid)
        local d = defID and UnitDefs[defID]
        local _, _, _, _, bp = Spring.GetUnitHealth(uid)
        if d and (bp or 1) >= 1 and d.weapons and #d.weapons > 0 and not d.isBuilder and not d.isFactory and (d.speed or 0) > 0
           and not (d.customParams and d.customParams.iscommander) then
            local v = Value(defID)
            if UQ and UQ.is_bomber(defID) then o.bombers, o.bomberV = o.bombers + 1, o.bomberV + v
            elseif UQ and UQ.is_air(defID) and UQ.is_dedicated_aa(defID) then o.fighters, o.fighterV = o.fighters + 1, o.fighterV + v
            elseif not d.canFly then
                if d.name == "corlevlr" or d.name == "armham" then o.pounders = o.pounders + v else o.ground = o.ground + v end
            end
        end
    end
    return o
end

-- enemy fighters (air units that only hit air) seen within the mobile memory
local function EnemyFighters(frame)
    local v, n = 0, 0
    for _, rec in pairs(EI.Records()) do
        local c = rec.c
        if c.air and c.armed and c.aaOnly and frame - rec.frame <= (EI.MOBILE_MEMORY or 9000) then v, n = v + c.value, n + 1 end
    end
    return v, n
end

local function Bomb(frame, me, own, efV, rois)
    local C = M.CFG
    if not C.BOMB or frame < C.BOMB_FROM then return nil end
    local open = efV <= C.AIR_FREE_S * me.income or own.fighterV >= C.AIR_RATIO * efV
    local cx, cz, cf, cuid = EI.Commander()
    local b = { open = open, efV = efV, ourF = own.fighterV, bombers = own.bombers }
    if cx and frame - (cf or -1e9) <= C.BOMB_FRESH then
        local aa = EI.ThreatAt(frame, cx, cz, "air") or 0
        local need = math.min(C.BOMB_NEED_MAX, C.BOMB_NEED_CMD + math.ceil(aa / C.BOMB_AA_PER))
        local cap = C.AA_MAX * (need * C.BOMBER_V + own.fighterV)
        if not C.BOMB_CMD_READY or own.bombers >= need then
            b.target = { kind = "commander", x = cx, z = cz, uid = cuid, value = C.COMMANDER_VALUE }
            b.need, b.aa, b.reach = need, aa, aa <= cap
        else
            b.cmdNeed = need                                    -- (BOMB_CMD_READY: not enough for a one-shot yet -- eco below)
        end
    end
    if C.BOMB_ECO and not b.reach then
        -- eco: a known cluster worth >= BOMB_ECO_MIN_S of our income under the wave's AA cap (bomb_run then picks its points under its own cap)
        local need = C.BOMB_NEED_ECO
        local cap = C.AA_MAX * (need * C.BOMBER_V + own.fighterV)
        local best
        for _, r in ipairs(rois or {}) do
            if r.kind == "eco" and r.defA <= cap and r.value >= C.BOMB_ECO_MIN_S * me.income and (not best or r.value / (1 + r.defA) > best.value / (1 + best.defA)) then best = r end
        end
        if best then b.target, b.need, b.aa, b.reach, b.eco = nil, need, best.defA, true, best end
    end
    b.ok = open and b.reach and b.need ~= nil
    b.go = b.ok and own.bombers >= (b.need or 1e9)
    return b
end

local function Mass(frame, me, own, rois)
    local C = M.CFG
    if not C.MASS or frame < C.MASS_FROM then return nil end
    local best, bs
    for _, r in ipairs(rois) do
        if r.kind ~= "reclaim" then
            local s = r.value * (C.PRIO_W[r.prio] or 1) / (1 + r.defG / math.max(1, r.value))
            if not bs or s > bs then best, bs = r, s end
        end
    end
    if not best then return nil end
    local eg = EI.GroundValue(frame) or 0
    -- the enemy army near it: armed ground units seen within MASS_LOCAL_R in the last MASS_FRESH frames (ThreatAt counts only those in reach)
    local near, r2 = 0, C.MASS_LOCAL_R * C.MASS_LOCAL_R
    for _, rec in pairs(EI.Records()) do
        local c = rec.c
        if c.mobile and c.armed and not c.air and not c.scout and frame - rec.frame <= C.MASS_FRESH
           and (rec.x - best.x) ^ 2 + (rec.z - best.z) ^ 2 <= r2 then near = near + c.value end
    end
    local need = math.max(C.MASS_X * math.max(best.defG, near), C.MASS_MIN_S * me.income)
    local reach = own.ground + C.MASS_BUILD_S * me.income * C.MASS_SHARE
    return { roi = best, need = need, reach = reach, ok = need <= reach, eg = eg, near = near }
end

local function SetPosture(frame, p, why)
    if p == A.posture then return end
    Spring.Echo(string.format("[GOAL] %s POSTURE %s -> %s (%s)", Clock(frame), tostring(A.posture), p, why))
    A.posture, A.since, A.why = p, frame, why
end

function M.Act(frame, d)
    local C = M.CFG
    local mb = (WGr and WGr.MetalBot) or {}
    local me, CA = d.me, GetCA()
    me.income = math.max(20, me.income or 0)
    local own = Own()
    local efV = EnemyFighters(frame)
    -- fortify: the ground threat on our side is not covered
    local D = mb.defence
    local bad = D and D.needUnits and (D.margin or 99) < C.FORT_MARGIN
    if bad then A.fortNeedF = A.fortNeedF or frame; A.fortClearF = nil
    else A.fortNeedF = nil; A.fortClearF = A.fortClearF or frame end
    local fortify = A.fortNeedF and frame - A.fortNeedF >= C.FORT_NEED_S * 30
    local inFort = A.posture == "fortify" and not (A.fortClearF and frame - A.fortClearF >= C.FORT_OUT_S * 30)
    local b = Bomb(frame, me, own, efV, d.rois)
    local m = Mass(frame, me, own, d.rois)
    A.bomb, A.massPlan = b, m
    -- the posture (fortify cuts in at once; the others hold HOLD_S)
    local want, why
    if fortify or inFort then
        want, why = "fortify", string.format("defence margin %.2f, need units", (D and D.margin) or 0)
    elseif b and b.ok and not b.go then      -- (once the wave is ready the posture moves on: bomb_run flies it, the labs stop adding bombers)
        want, why = "bomb", string.format("%s: need %d bombers (have %d), aa %d, fighters %d vs enemy %d", b.target and b.target.kind or "eco",
            b.need, own.bombers, b.aa or 0, own.fighterV, efV)
    elseif m and m.ok and (A.mission or A.holdF or frame - A.lastMassEnd >= C.MASS_COOLDOWN_S * 30) then
        want, why = "mass", string.format("%s at (%d,%d): need %d, reach %d", m.roi.kind, m.roi.x, m.roi.z, m.need, m.reach)
    else
        want, why = "raid", "default"
    end
    if want == "fortify" or A.posture == nil or frame - A.since >= C.HOLD_S * 30 then SetPosture(frame, want, why) end

    -- MASS: hold the stage until it is worth the need, then one launch on one focused ROI
    if CA and CA.SetMassHold then
        if A.mission and frame - A.mission.f >= C.MISSION_S * 30 then
            local t = (CA.Totals and CA.Totals()) or {}
            Spring.Echo(string.format("[GOAL] %s mission end: mass on %s (%d,%d) after %ds | army %d (was %d) | click_army kills %d value (was %d), lost %d (was %d)",
                Clock(frame), A.mission.kind, A.mission.x, A.mission.z, (frame - A.mission.f) / 30, me.army or 0, A.mission.army or 0,
                t.killValue or 0, A.mission.kv or 0, t.lostValue or 0, A.mission.lv or 0))
            A.mission, A.lastMassEnd = nil, frame
            CA.SetFocus(nil)
        end
        if A.posture == "mass" and m and not A.mission then
            local stageAV = (CA.StageValues and CA.StageValues()) or 0
            A.holdF = A.holdF or frame
            local held = (frame - A.holdF) / 30
            if held >= C.MASS_MAX_HOLD_S and stageAV < C.MASS_GO_FRAC * m.need then
                -- the stage never got there: drop the mass (raid), try again after the cooldown
                Spring.Echo(string.format("[GOAL] %s mass dropped after %ds: stage %d of need %d", Clock(frame), held, stageAV, m.need))
                CA.SetMassHold(false, nil)
                A.holdF, A.lastMassEnd = nil, frame
                SetPosture(frame, "raid", "mass dropped")
            elseif stageAV >= m.need or (held >= C.MASS_WAIT_S and stageAV >= C.MASS_GO_FRAC * m.need) then
                local why2 = string.format("mass %s (%d,%d) stage %d >= need %d", m.roi.kind, m.roi.x, m.roi.z, stageAV, m.need)
                CA.SetFocus{ x = m.roi.x, z = m.roi.z, r = C.MASS_R, kind = m.roi.kind, why = why2 }
                CA.SetMassHold(false, why2)
                local t = (CA.Totals and CA.Totals()) or {}
                A.mission = { f = frame, kind = m.roi.kind, x = m.roi.x, z = m.roi.z, army = me.army, kv = t.killValue or 0, lv = t.lostValue or 0 }
                A.holdF = nil
                Spring.Echo(string.format("[GOAL] %s mission start: %s", Clock(frame), why2))
            else
                CA.SetMassHold(true, string.format("need %d for %s", m.need, m.roi.kind))
            end
        elseif not A.mission then
            A.holdF = nil
            if CA.MassHold and CA.MassHold() then CA.SetMassHold(false, nil) end
        end
    end
    if frame - (A.logF or -1e9) >= C.LOG_EVERY then
        A.logF = frame
        Spring.Echo(string.format("[GOAL] %s act posture=%s own: ground %d pounders %d fighters %d (%d) bombers %d | enemy fighters %d ground %d | bomb %s | mass %s",
            Clock(frame), tostring(A.posture), own.ground, own.pounders, own.fighters, own.fighterV, own.bombers, efV, (m and m.eg) or EI.GroundValue(frame) or 0,
            b and string.format("open=%s %s need=%s aa=%d go=%s", tostring(b.open), b.target and b.target.kind or "eco", tostring(b.need), b.aa or 0, tostring(b.go)) or "-",
            m and string.format("%s need=%d (def %d near %d) reach=%d ok=%s", m.roi.kind, m.need, m.roi.defG, m.near, m.reach, tostring(m.ok)) or "-"))
    end
end

-- the bomb plan for bomb_run (unit_runtime): nil = no goal plan
function M.BombPlan()
    local b = A.bomb
    if not (M.CFG.ACT and b) then return nil end
    return { bomb = true, target = b.ok and b.target or nil, need = b.need, hold = not b.go, why = A.posture }
end

function M.Step(frame)
    if not EI or frame % M.CFG.PERIOD ~= 0 then return end
    last = M.Decide(frame)
    if M.CFG.ACT then M.Act(frame, last) end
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
    local b, m = A.bomb, A.massPlan
    local act = M.CFG.ACT
    return { frame = last.frame, rois = #last.rois, missions = ms,
             top = top and { kind = top.kind, x = top.x, z = top.z, value = top.value, soft = top.soft } or nil,
             -- ACT (nil without it): the fsm signals goal_posture / goal_ready / goal_need read these
             posture = act and A.posture or nil,
             ready = act and ((A.posture == "bomb" and b and b.go) or (A.posture == "mass" and A.mission ~= nil)) or nil,
             need = act and ((A.posture == "bomb" and b and b.need) or (A.posture == "mass" and m and m.need)) or nil,
             -- the air picture (2026-11-26, strategy's bomber_ramp: fighters before bombers): open = enemy fighters (aa-only air) under
             -- AIR_FREE_S s of our income, or ours >= AIR_RATIO x theirs; enemyFighters / ourFighters in value
             airOpen = b and (b.open and true or false), enemyFighters = b and b.efV or nil, ourFighters = b and b.ourF or nil,
             -- (2026-11-26, needs.lua's bomber need) our bombers and the wave the plan wants: the commander one-shot (cmdNeed / need) or the eco wave
             bombers = b and b.bombers or nil, bombNeed = b and (b.need or b.cmdNeed) or nil,
             tags = (function() local t = {}; for name, v in pairs(last.tags or {}) do if v then t[name] = true end end; return t end)() }   -- (needs/portfolio.lua's bias)
end

return M
