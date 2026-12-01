-- blueprint_placer.lua
-- Modular system for directing a constructor to build a blueprint.
-- VFS.Include this file in any widget.
--
-- Usage:
--   local BP_PLACER = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/shared/blueprint_placer.lua")
--   local bp        = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/blueprints/general/mex_grid_aa_corner.lua")
--
--   local state = BP_PLACER.New(bp, builderID, anchorX, anchorZ, rotation)
--   -- each frame:
--   BP_PLACER.Update(state, frame, resources)   -- resources={metal,metalStorage,energy,energyStorage}
--   -- on UnitFinished:
--   BP_PLACER.OnUnitFinished(state, unitID, unitDefID, x, z)
--   -- when enemies cleared:
--   BP_PLACER.HandleEnemyClear(state)
--
-- Distributed mode (several builders share one ordered queue):
--   local state = BP_PLACER.NewDistributed(bp, anchorX, anchorZ, rotation)
--   BP_PLACER.AddBuilder(state, unitID)
--   -- each frame: BP_PLACER.Update(state, frame, resources)   (same call)
--   -- on UnitCreated:   BP_PLACER.OnUnitCreated(state, unitID, unitDefID, builderID)
--   -- on UnitDestroyed: BP_PLACER.OnUnitDestroyed(state, unitID)

local NANO = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/nano_broker.lua")
local EG   = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/escape_guard.lua")
local BT   = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/build_tree.lua")

local M = {}

local DEBUG = false  -- set true to enable verbose logging

-- ── Constants (public so callers can reference them) ──────────────────────────

M.ENEMY_ALERT_RADIUS = 800    -- build LLT when enemy within this radius
M.ENEMY_CLEAR_RADIUS = 1020   -- nanos reclaim LLTs when all enemies outside this
M.GRID_SPACING       = 480    -- anchor-to-anchor between adjacent blueprints

-- Registry of every building successfully placed by any placer state.
-- Each entry: {n=unitName, wx=worldX, wz=worldZ}
M.registry = {}

local GRID_SPACING       = M.GRID_SPACING
local ENEMY_ALERT_RADIUS = M.ENEMY_ALERT_RADIUS
local ENEMY_CLEAR_RADIUS = M.ENEMY_CLEAR_RADIUS
local METAL_LOW_FRAC     = 0.17   -- metal interrupt threshold (share of storage)...
local METAL_LOW_ABS      = 150    -- ...capped at this much metal in the bank
local ENERGY_LOW_FRAC    = 0.17   -- energy interrupt threshold
local CORRL_UNIT         = "corrl"
local LLT_NAMES          = {"corhllt", "corlt", "armhllt", "armlt"}  -- LLT candidates
local LLT_SEARCH_RADIUS  = 200    -- world-unit radius to try placing LLT around anchor
local CMD_STOP           = 0
local CMD_RECLAIM        = 90
local CMD_REPAIR         = 40
local CMD_MOVE           = 10
local TASK_MATCH_RADIUS2 = 32 * 32  -- sq-distance for UnitFinished → task matching

-- ── Distributed-mode tuning ───────────────────────────────────────────────────
local HANDOFF_PROGRESS   = 0.85  -- leave a frame at this progress if a finished nano can
                                 -- finish it.  0.30 was tried, on the theory that nanos
                                 -- hold most of the build power so a mobile builder is
                                 -- worth more placing the next frame: measurably worse
                                 -- in game.  See lessons_learned.md.
local HANDOFF_MIN_NANOS  = 3     -- until this many nanos stand, a builder finishes what
                                 -- it starts: its own build power is still a large share
                                 -- of the total, so walking away from a frame wastes it
local RECLAIM_STEP_OUT   = 112   -- elmos a builder backs off after reclaiming, so it is
                                 -- not left standing where the building used to be
local RECLAIM_STEP_HOLD  = 90    -- frames it is left alone to actually walk clear
local OPENING_ITEMS      = 20    -- The opening is executed literally: the first N items
                                 -- are built in blueprint order, one at a time, to
                                 -- completion.  No nearest-first reordering (builders
                                 -- end up boxing each other in) and no 85% handoff (the
                                 -- bot is metal-starved here, and a frame nobody can
                                 -- pour metal into decays and dies).
local CLAIM_LOOKAHEAD    = 5     -- items considered when the builder must travel;
                                 -- the nearest of them wins
local REACH_LOOKAHEAD    = 15    -- ...but look this much further ahead for something
                                 -- already inside build range, which costs no walk at all
local STALL_FRAMES       = 300   -- frames of zero progress before an item is up for grabs
-- Measured on a real headless client-vs-host match: the PLAYER-side (non-host) process
-- can take several seconds for Spring.GetUnitCommands() to reflect an order it just
-- issued -- 30 frames (1s) was tuned against host-side behaviour, where it lands almost
-- immediately, and was far too tight for the client side.  A too-short grace period
-- doesn't mean a slower game; it means the order genuinely landed but was judged
-- "dropped" before the query caught up, so the builder got re-tasked onto a DIFFERENT
-- item mid-build, abandoning a real, in-progress structure.  90 frames (3s) per check.
local ORDER_GRACE_FRAMES = 90    -- unsynced orders can land several seconds late on the
                                 -- client side; don't judge before this
local ORDER_MAX_FRAMES   = 900   -- builder wedged on pathing
local MAX_RETRIES        = 3     -- dropped orders / impossible positions before skipping
local BLOCKED_DEFER      = 150   -- frames to wait out a blocked position
local LOW_RES_FRAC       = 0.15  -- below this share of storage, treat the bot as stalling:
                                 -- no 85% handoff (an unworked frame decays) and no stall
                                 -- rescue (nothing is progressing anywhere)
local PROGRESS_EPS       = 1e-3

-- ── Escape guard (opt-in: M.EnableEscapeGuard) ────────────────────────────────
-- Ground builders can be walled in by the very buildings they place.  See
-- bar_framework/escape_guard.lua for the method; these are its pacing knobs.
local ESCAPE_EVERY      = 60     -- frames between checks; ONE builder is checked per tick
local ESCAPE_HOLD       = 240    -- frames a freed builder is left alone to reclaim + walk
local SEAL_MAX_DEFERS   = 2      -- times a placement that would seal a builder in is put off
local SEAL_DEFER        = 240    -- frames per deferral (the builder usually walks on)
local SEAL_RANGE        = 500    -- only builders this close to a site can be sealed by it

-- ── Classification ────────────────────────────────────────────────────────────

-- Returns "nano","metal","energy","factory","defense","corrl","other".
-- Add new branches here to extend classification.
local function ClassifyUnit(name)
    if name == CORRL_UNIT then return "corrl" end
    local ud = UnitDefNames and UnitDefNames[name]
    if not ud then return "other" end

    if ud.extractsMetal and ud.extractsMetal > 0 then return "metal" end

    -- Before the builder test: a factory is a builder too.
    if ud.isFactory then return "factory" end

    if ud.isBuilder and not ud.isFactory then return "nano" end

    local eMake  = (ud.energyMake and ud.energyMake > 0)
                or (ud.windGenerator and (
                        (type(ud.windGenerator) == "number"  and ud.windGenerator > 0) or
                        (type(ud.windGenerator) == "boolean" and ud.windGenerator)
                   ))
    local eStore = ud.energyStorage and ud.energyStorage > 0
    if eMake or eStore then return "energy" end

    -- NOTE: defense classification (buildings with weapons but not corrl) is a
    -- future extension.  They currently fall through to "other".
    -- To enable: uncomment below and add them to queue after "other".
    -- if ud.weapons and #ud.weapons > 0 then return "defense" end

    return "other"
end

-- ── Rotation ──────────────────────────────────────────────────────────────────

-- Rotate blueprint-space offset (x,z) by r = 0..3 (CW steps in Spring coords).
-- Spring: X=east, Z=south, facing 0=south.
-- R=1 (90° CW): x'=-z, z'=x
local function RotateOffset(x, z, r)
    if     r == 0 then return  x,  z
    elseif r == 1 then return -z,  x
    elseif r == 2 then return -x, -z
    elseif r == 3 then return  z, -x
    end
    return x, z
end

-- The facing that goes with RotateOffset.  Facing 0=south(+z) 1=east(+x) 2=north 3=west,
-- and RotateOffset turns clockwise on screen (east -> south), so a facing turns the
-- other way round the numbering: (f - r).  This used to be (f + r), which is the same
-- for r = 0 and 2 but sent a factory's exit the opposite way at r = 1 and 3.
local function RotateFacing(f, r)
    return ((f or 0) - (r or 0)) % 4
end
M.RotateFacing = RotateFacing

-- ── Blueprint helpers ─────────────────────────────────────────────────────────

-- Find the corrl entry in a blueprint layout.  Returns corrX, corrZ (offsets).
local function FindCorrl(layout)
    for _, u in ipairs(layout) do
        if u.n == CORRL_UNIT then return u.x, u.z end
    end
    return nil, nil
end

-- Resolve the def-ID for an LLT that actually exists in this game.
local lltDefIDCache = nil
local function GetLLTDefID()
    if lltDefIDCache then return lltDefIDCache end
    for _, name in ipairs(LLT_NAMES) do
        local ud = UnitDefNames and UnitDefNames[name]
        if ud then lltDefIDCache = ud.id; return lltDefIDCache end
    end
    return nil
end

-- Snap a position to a legal build position for that unit.  Build alignment
-- depends on footprint parity: an even footprint (mex, 4x4) centres on a multiple
-- of 16, an odd one (wind, 3x3) centres on a multiple of 16 plus 8.  Getting this
-- wrong by 8 elmos puts a building half a cell out, which overlaps its neighbour
-- and leaves a hole in the grid where the placer gives up on a blocked spot.
-- Spring.Pos2BuildPos is the engine's own answer, so prefer it.
-- facing (optional): a non-square building at facing 1/3 has its footprint turned, which
-- swaps which axis needs the +8 offset.  Without it the snap is for facing 0.
local function SnapToBuildGrid(defID, wx, wz, facing)
    if not defID then return wx, wz end
    local wy = Spring.GetGroundHeight(wx, wz) or 0
    if Spring.Pos2BuildPos then
        local sx, _, sz = Spring.Pos2BuildPos(defID, wx, wy, wz, facing or 0)
        if sx then return sx, sz end
    end
    local ud = UnitDefs and UnitDefs[defID]
    local xs, zs = (ud and ud.xsize or 0), (ud and (ud.zsize or ud.ysize) or 0)
    if facing == 1 or facing == 3 then xs, zs = zs, xs end
    local xo = (xs % 4 == 2) and 8 or 0     -- xsize 6 => 3 cells
    local zo = (zs % 4 == 2) and 8 or 0
    return math.floor((wx - xo) / 16 + 0.5) * 16 + xo,
           math.floor((wz - zo) / 16 + 0.5) * 16 + zo
end
M.SnapToBuildGrid = SnapToBuildGrid

-- Build a flat queue from the blueprint layout (rotated to world space).
-- Preserves blueprint layout order. cls is set for interrupt lookups only.
local function BuildQueue(blueprint, anchorX, anchorZ, rotation)
    local queue = {}
    for _, u in ipairs(blueprint.layout) do
        local rx, rz = RotateOffset(u.x, u.z, rotation)
        local rf = RotateFacing(u.f, rotation)
        local ud = UnitDefNames and UnitDefNames[u.n]
        local defID = ud and ud.id
        local wx, wz = SnapToBuildGrid(defID, anchorX + rx, anchorZ + rz, rf)
        queue[#queue+1] = {
            n       = u.n,
            defID   = defID,
            wx      = wx,
            wz      = wz,
            f       = rf,
            cls     = ClassifyUnit(u.n),
            act     = u.a or "build",   -- "build" | "reclaim"
            idx     = #queue + 1,
            status  = "pending",        -- distributed mode only; single-builder ignores it
            built   = false,
            retries = 0,
        }
    end
    return queue
end

-- ── Interrupt table ───────────────────────────────────────────────────────────
-- Each entry: {name, priority, check(state,res,frame), buildType, isExternal?}
-- Higher priority overrides lower.  Add new entries to extend the interrupt system.

local M_DEFAULT_ENERGY_INTERRUPT, M_DEFAULT_METAL_INTERRUPT

M.DEFAULT_INTERRUPTS = {
    -- TODO: re-enable enemy interrupt once placement & reclaim logic is stable
    -- {
    --     name       = "enemy",
    --     priority   = 3,
    --     buildType  = "defense",
    --     isExternal = true,
    --     check      = function(state, res, frame)
    --         local myAlly = Spring.GetMyAllyTeamID and Spring.GetMyAllyTeamID()
    --         local units  = Spring.GetUnitsInCylinder(state.anchorX, state.anchorZ, ENEMY_ALERT_RADIUS)
    --         if not units then return false end
    --         for i = 1, #units do
    --             local ally = Spring.GetUnitAllyTeam and Spring.GetUnitAllyTeam(units[i])
    --             if ally and ally ~= myAlly then return true end
    --         end
    --         return false
    --     end,
    -- },
    {
        name      = "energy",
        priority  = 2,
        buildType = "energy",
        check     = function(state, res, frame)
            if not res.energyStorage or res.energyStorage <= 0 then return false end
            return (res.energy / res.energyStorage) < ENERGY_LOW_FRAC
        end,
    },
    {
        name      = "metal",
        priority  = 1,
        buildType = "metal",
        -- Low means a real stall: under METAL_LOW_ABS metal (or METAL_LOW_FRAC of a small
        -- early storage, whichever is lower).  A pure 17%-of-storage test meant ~1000
        -- metal once storage reaches 6k, so it fired whenever the bot was spending well.
        check     = function(state, res, frame)
            if not res.metalStorage or res.metalStorage <= 0 then return false end
            return res.metal < math.min(METAL_LOW_ABS, res.metalStorage * METAL_LOW_FRAC)
        end,
    },
}
M_DEFAULT_ENERGY_INTERRUPT = M.DEFAULT_INTERRUPTS[1]
M_DEFAULT_METAL_INTERRUPT  = M.DEFAULT_INTERRUPTS[2]

-- Interrupts for mex-grid blueprints, where the layout order does not matter much:
-- build what the economy is short of.  Nanos and mexes come from the blueprint order;
-- these only redirect when a resource actually runs dry.  There is deliberately no
-- "metal is piling up, start the factory" interrupt: it fired at the wrong moments
-- and started a T2 lab when the real problem was elsewhere.  The grid's factory is
-- held to last by deferFactories instead.
M.GRID_INTERRUPTS = {
    M_DEFAULT_ENERGY_INTERRUPT,
    M_DEFAULT_METAL_INTERRUPT,
}

-- ── Resource balance (opt-in) ─────────────────────────────────────────────────
-- When nothing is stalling, build the class of the resource that is under the most pressure,
-- judged by flow and stock rather than storage fractions: how much of the next H seconds'
-- supply (income plus the stock spread over H) the current pull would eat.
--     U = pull / (income + stock / H)
-- 200/1000 metal and 900/1000 energy -> mex; 3k metal vs 4k energy with a big income gap
-- follows the flows, not the 30k storage.  U > 1 means it would run dry inside H.
-- Build power is the third resource.  If NEITHER metal nor energy is under pressure
-- (both U below BALANCE_BP_U) the money is going unspent, so spend capacity is the limit: the
-- next item is a nano.  Measured (eco_bench, 8 mirror matches, metal used at 7:30): choosing only
-- between mex and wind, so nanos waited for the end of every tile, cost 15% (24.9k -> 21.2k) with
-- ~2k metal banked unspent at 5:00.
-- Callers add M.BalanceInterrupts() to their interrupt list; all are lowest priority, below
-- every stall interrupt, and never preempt.  `res` may carry smoothed values
-- (metalIncomeS / metalPullS / energyIncomeS / energyPullS); the raw ones are the fallback.
M.SINGLE_ORDER_GRACE = 0 -- frames a single-builder session waits after an order before judging the builder idle (0 = off)
M.BALANCE_HORIZON = 30   -- seconds
M.BALANCE_BP_U    = 0.8  -- both resources under this utilization -> build nano (BP)

function M.Utilization(res)
    local H = M.BALANCE_HORIZON
    local function u(stock, income, pull)
        local supply = (income or 0) + math.max(stock or 0, 0) / H
        return (pull or 0) / math.max(supply, 1e-3)
    end
    return u(res.metal,  res.metalIncomeS  or res.metalIncome,  res.metalPullS  or res.metalPull),
           u(res.energy, res.energyIncomeS or res.energyIncome, res.energyPullS or res.energyPull)
end

-- opts.bp (default true): include the build-power (nano) rule.
function M.BalanceInterrupts(opts)
    local withBP = not (opts and opts.bp == false)
    local list = {
        { name = "balance_metal", priority = 0.5, buildType = "metal", noPreempt = true,
          check = function(state, res, frame)
              local um, ue = M.Utilization(res)
              return um >= ue
          end },
        { name = "balance_energy", priority = 0.4, buildType = "energy", noPreempt = true,
          check = function(state, res, frame)
              local um, ue = M.Utilization(res)
              return ue > um
          end },
    }
    if withBP then
        list[#list + 1] = { name = "balance_bp", priority = 0.6, buildType = "nano", noPreempt = true,
          check = function(state, res, frame)
              local um, ue = M.Utilization(res)
              return um < M.BALANCE_BP_U and ue < M.BALANCE_BP_U
          end }
    end
    return list
end

-- Stall rule (LT GRID_STALL_RULE): metal stalling -> build a mex; energy stalling -> build a wind; neither stalling ->
-- build a nano.  A resource is stalling when its bank is low (the default interrupts' test) and the smoothed pull is at
-- or over the smoothed income.  Both stalling: energy first (a mex adds energy upkeep).  Nothing here preempts.
function M.StallRuleInterrupts()
    local function stalls(res)
        local ms, es = res.metalStorage or 0, res.energyStorage or 0
        local mi, mp = res.metalIncomeS or res.metalIncome or 0, res.metalPullS or res.metalPull or 0
        local ei, ep = res.energyIncomeS or res.energyIncome or 0, res.energyPullS or res.energyPull or 0
        local m = ms > 0 and res.metal < math.min(METAL_LOW_ABS, ms * METAL_LOW_FRAC) and mp >= mi * 0.95
        local e = es > 0 and (res.energy / es) < ENERGY_LOW_FRAC and ep >= ei * 0.95
        return m, e
    end
    return {
        { name = "stall_energy", priority = 0.7, buildType = "energy", noPreempt = true,
          check = function(state, res, frame) local _, e = stalls(res); return e end },
        { name = "stall_metal", priority = 0.6, buildType = "metal", noPreempt = true,
          check = function(state, res, frame) local m, e = stalls(res); return m and not e end },
        { name = "stall_none_nano", priority = 0.5, buildType = "nano", noPreempt = true,
          check = function(state, res, frame) local m, e = stalls(res); return not m and not e end },
    }
end

-- ── Internal helpers ──────────────────────────────────────────────────────────

local function EvalInterrupts(state, res, frame)
    local best = nil
    for _, intr in ipairs(state.interrupts) do
        local ok, fires = pcall(intr.check, state, res, frame)
        if ok and fires then
            if not best or intr.priority > best.priority then
                best = intr
            end
        end
    end
    return best
end

-- Find the first unbuilt task of a given class.
local function FindNextOfClass(queue, cls)
    for _, item in ipairs(queue) do
        if item.cls == cls and not item.built and not item.released then
            return item
        end
    end
    return nil
end

-- Can this item be placed at all?  TestBuildOrder: 0 = impossible, 1 = a mobile unit
-- is in the way (it will move), 2 = free.  Only 0 counts against the item.
local function SpotIsBlocked(item)
    if not item.defID then return false end
    local wy  = Spring.GetGroundHeight(item.wx, item.wz) or 0
    local res = Spring.TestBuildOrder(item.defID, item.wx, wy, item.wz, item.f)
    return res == 0
end

-- Issue a build order for a task item.  shift=true appends behind whatever the
-- builder is already doing, instead of replacing its current order.
local function IssueBuildTask(builderID, item, shift)
    if not item.defID then return false end
    local wy = Spring.GetGroundHeight(item.wx, item.wz) or 0
    Spring.GiveOrderToUnit(builderID, -item.defID, {item.wx, wy, item.wz, item.f},
        shift and {"shift"} or {})
    return true
end

-- Find a valid world position to place an LLT near the blueprint anchor.
local function FindLLTSpot(anchorX, anchorZ)
    local defID = GetLLTDefID()
    if not defID then return nil end
    local candidates = {
        {anchorX + LLT_SEARCH_RADIUS, anchorZ},
        {anchorX - LLT_SEARCH_RADIUS, anchorZ},
        {anchorX, anchorZ + LLT_SEARCH_RADIUS},
        {anchorX, anchorZ - LLT_SEARCH_RADIUS},
        {anchorX + LLT_SEARCH_RADIUS, anchorZ + LLT_SEARCH_RADIUS},
        {anchorX - LLT_SEARCH_RADIUS, anchorZ + LLT_SEARCH_RADIUS},
        {anchorX + LLT_SEARCH_RADIUS, anchorZ - LLT_SEARCH_RADIUS},
        {anchorX - LLT_SEARCH_RADIUS, anchorZ - LLT_SEARCH_RADIUS},
    }
    for _, pos in ipairs(candidates) do
        local wy = Spring.GetGroundHeight(pos[1], pos[2]) or 0
        local ok = Spring.TestBuildOrder(defID, pos[1], wy, pos[2], 0)
        if ok and ok ~= 0 then
            return {wx=pos[1], wy=wy, wz=pos[2], f=0, defID=defID}
        end
    end
    return nil
end

-- Check if a world position (x, z) is close enough to a task to count as a match.
local function PosMatchesTask(item, x, z)
    if not x or not z then return false end
    local dx = item.wx - x
    local dz = item.wz - z
    return (dx*dx + dz*dz) <= TASK_MATCH_RADIUS2
end

-- Check if unit definition matches the LLT.
local function IsLLT(defID)
    local lltID = GetLLTDefID()
    return lltID and defID == lltID
end

-- A nano TURRET: an immobile builder.  The speed test matters — without it this
-- also matches the commander and every con bot, which would make CountNanosInRange
-- count the builder standing on its own nanoframe.
local function IsNano(defID)
    local ud = defID and UnitDefs and UnitDefs[defID]
    if not ud then return false end
    if not (ud.isBuilder and not ud.isFactory and not ud.canFly) then return false end
    return ud.speed == nil or ud.speed == 0
end

-- Finished friendly nano turrets (from any grid, not just this one) that can
-- physically reach world position (wx, wz).  Searches within 500 units so
-- nanos from adjacent completed grids are included.  Returns a list of unitIDs.
local NANO_RANGE_FALLBACK = 380   -- only if a unitdef has no buildDistance

local function NanosInRange(wx, wz, excludeUnitID)
    local out    = {}
    local myAlly = Spring.GetMyAllyTeamID and Spring.GetMyAllyTeamID()
    if not myAlly then return out end
    -- Wide enough that no nano whose own build range reaches (wx,wz) is missed.
    local units = Spring.GetUnitsInCylinder(wx, wz, 700)
    if not units then return out end
    for _, uid in ipairs(units) do
        if uid ~= excludeUnitID and Spring.GetUnitAllyTeam(uid) == myAlly then
            local defID = Spring.GetUnitDefID(uid)
            -- A half-built nano has the same defID as a finished one but no build power.
            if IsNano(defID) and not Spring.GetUnitIsBeingBuilt(uid) then
                local ud = UnitDefs[defID]
                -- buildDistance IS the in-game build range (cornanotc: 400).
                local reach = (ud and ud.buildDistance) or NANO_RANGE_FALLBACK
                local ux, _, uz = Spring.GetUnitPosition(uid)
                if ux then
                    local dx, dz = ux - wx, uz - wz
                    if dx*dx + dz*dz <= reach * reach then
                        out[#out + 1] = uid
                    end
                end
            end
        end
    end
    return out
end
M.NanosInRange = NanosInRange

local function CountNanosInRange(wx, wz, excludeUnitID)
    return #NanosInRange(wx, wz, excludeUnitID)
end
M.CountNanosInRange = CountNanosInRange

-- Pick and issue the builder's next order (interrupt-aware). Shared by the
-- polled Update() and by OnUnitFinished() so a completed building is
-- followed up immediately instead of waiting for the next ~10-frame poll.
-- Half-extent of a unit's footprint in elmos.  UnitDef.xsize counts 8-elmo
-- half-cells, so a 3x3 building (48 elmos) has xsize 6.
local function HalfExtents(defID)
    local ud = defID and UnitDefs and UnitDefs[defID]
    if not ud then return 0, 0 end
    return ((ud.xsize or 0) * 8) / 2, ((ud.zsize or ud.ysize or 0) * 8) / 2
end

-- Build progress of a nanoframe.  Returns nil when the unit no longer exists.
local function GetProgress(unitID)
    if not unitID or not Spring.GetUnitDefID(unitID) then return nil end
    if Spring.GetUnitIsBeingBuilt then
        local beingBuilt, prog = Spring.GetUnitIsBeingBuilt(unitID)
        if beingBuilt ~= nil then
            return prog or (beingBuilt and 0 or 1)
        end
    end
    local _, _, _, _, prog = Spring.GetUnitHealth(unitID)
    return prog
end

-- The nanoframe standing at an item's position, if any.  The single-builder path
-- has no UnitCreated hook, so it finds its own frame by looking at the spot.
local function FindFrameAt(item)
    -- item.strictFrame (dense layouts: the nano-column block, items 48 apart): only a frame still being built, at this very spot, is
    -- the item's -- the 48-elmo search took the NEIGHBOUR's frame for an item never placed, handed it off, and the session then
    -- repaired that finished neighbour for ever
    if item.frameID and GetProgress(item.frameID) then
        if not item.strictFrame or Spring.GetUnitIsBeingBuilt(item.frameID) then return item.frameID end
        item.frameID = nil
    end
    local units = Spring.GetUnitsInCylinder(item.wx, item.wz, item.strictFrame and 12 or 48)
    if not units then return nil end
    for _, uid in ipairs(units) do
        if Spring.GetUnitDefID(uid) == item.defID and Spring.GetUnitIsBeingBuilt(uid) then
            item.frameID = uid
            return uid
        end
    end
    return nil
end

-- A blueprint laid over an existing one (a T2 retrofit) has to clear the way
-- first: the fusions overlap the corner mex and winds, and a T2 mex sits exactly
-- where the T1 one stands.  Returns a friendly STRUCTURE blocking this item --
-- never a builder, nano or factory, which are never ours to demolish.
-- Is the thing we want to build ALREADY standing here?  Without this check the
-- placer can treat its own finished building as an obstacle, reclaim it, rebuild
-- it, and loop forever.
local function ExistingBuildAt(item)
    local units = Spring.GetUnitsInCylinder(item.wx, item.wz, 24)
    if not units then return nil end
    local myAlly = Spring.GetMyAllyTeamID and Spring.GetMyAllyTeamID()
    for _, uid in ipairs(units) do
        if Spring.GetUnitDefID(uid) == item.defID
           and Spring.GetUnitAllyTeam(uid) == myAlly
           and not Spring.GetUnitIsBeingBuilt(uid) then
            return uid
        end
    end
    return nil
end

local function FriendlyBlocker(state, item)
    local ihx, ihz = HalfExtents(item.defID)
    local half = math.max(ihx, ihz)
    local units = Spring.GetUnitsInCylinder(item.wx, item.wz, half + 64)
    if not units then return nil end
    local myAlly = Spring.GetMyAllyTeamID and Spring.GetMyAllyTeamID()
    for _, uid in ipairs(units) do
        local blockerDefID = Spring.GetUnitDefID(uid)
        -- Never eat the building we are trying to place, and only ever eat types
        -- the caller explicitly allows.  A retrofit clears mex and wind; a wind
        -- consolidation clears wind and nothing else.
        local allowed = blockerDefID ~= item.defID
            and (not state.clearOnlyDefIDs or state.clearOnlyDefIDs[blockerDefID])
        if allowed and Spring.GetUnitAllyTeam(uid) == myAlly then
            local ud = UnitDefs[blockerDefID or -1]
            if ud and not ud.isBuilder and not ud.isFactory
               and (ud.speed == nil or ud.speed == 0) then
                local uhx, uhz = HalfExtents(ud.id)
                local ux, _, uz = Spring.GetUnitPosition(uid)
                if ux and math.abs(ux - item.wx) < ihx + uhx
                      and math.abs(uz - item.wz) < ihz + uhz then
                    return uid
                end
            end
        end
    end
    return nil
end

-- An item is "settled" when it will never need building again -- finished OR
-- deliberately skipped.  Both must count toward the completion thresholds: a grid
-- that skips its 36 winds (because the unit cap is tight) would otherwise never
-- reach 70% and never become retrofit-eligible, which is exactly what happened.
local function NoteItemSettled(state)
    state.builtCount = state.builtCount + 1
    if not state.mostlyDone and state.onMostlyDone then
        if state.builtCount >= math.floor(#state.queue * 0.7) then
            state.mostlyDone = true
            pcall(state.onMostlyDone, state)
        end
    end
end

local function AdvanceQueue(state, res, frame)
    -- Builder died and the owner is finding a replacement (M.Reassign): keep the session.
    if state.orphaned then return end
    local builderID = state.builderID
    if not Spring.GetUnitDefID(builderID) then
        state.done = true
        return
    end

    state.paused = false
    local intr = EvalInterrupts(state, res, frame)

    if intr then
        state.activeInterrupt = intr.name

        if intr.isExternal then
            if #state.lltUnitIDs > 0 then
                state.paused = true
            elseif not state.lltPending then
                local spot = FindLLTSpot(state.anchorX, state.anchorZ)
                if spot then
                    Spring.GiveOrderToUnit(builderID, -spot.defID, {spot.wx, spot.wy, spot.wz, spot.f}, {})
                    state.lltPending = true
                else
                    state.paused = true
                end
            else
                state.paused = true
            end
            return
        end

        local task = FindNextOfClass(state.queue, intr.buildType)
        -- A spot that cannot be built (TestBuildOrder 0) must not be retried for ever: the normal order skips such an
        -- item after 3 looks, the interrupt path did not -- harmless while the metal interrupt hardly fired, but with
        -- the balance interrupts (always on) an air con sat on one impossible mex (LINE_CLICK_v14: no grid item placed
        -- 9:00-10:00 with 4k metal banked).  Count the look; a still-blocked item goes back to the normal order.
        while task and SpotIsBlocked(task) and not (state.clearBlockers and (ExistingBuildAt(task) or FriendlyBlocker(state, task))) do
            task.testFails = (task.testFails or 0) + 1
            if task.testFails >= 3 then
                task.built, task.status = true, "skipped"
                NoteItemSettled(state)
                task = FindNextOfClass(state.queue, intr.buildType)
            else
                task = nil
            end
        end
        if task and CountNanosInRange(task.wx, task.wz) >= (state.interruptMinNanos or 2) then
            IssueBuildTask(builderID, task)
            state.currentTask = task
            if intr.onIssue then pcall(intr.onIssue, state, task, frame) end
            return
        end
    end

    state.activeInterrupt = nil
    -- Normal order.  With deferFactories the grid's factory is skipped until it is
    -- all that is left (the "float" interrupt above is what starts it early).
    local deferred, released = nil, nil
    for _, item in ipairs(state.queue) do
        if not item.built and item.act ~= "reclaim" then
            if state.skipDefIDs and state.skipDefIDs[item.defID] then
                -- This type is no longer wanted (wind, once unit cap is the
                -- binding constraint).  Retire the entry so the queue can still
                -- reach `done` instead of stalling on something we refuse to build.
                item.built  = true
                item.status = "skipped"
                NoteItemSettled(state)
            elseif item.released then
                -- Handed to the nanos at handoffProgress.  If the frame is gone
                -- (decayed or killed) it is ours again; otherwise remember it in
                -- case we run out of new work.
                if FindFrameAt(item) then
                    released = released or item
                elseif item.strictFrame and ExistingBuildAt(item) then
                    -- finished while we were away (strict items only; the old path rebuilt it)
                    item.built, item.status, item.released = true, "built", false
                    item.frameID = ExistingBuildAt(item)
                    NoteItemSettled(state)
                else
                    item.released = false
                    item.frameID  = nil
                    IssueBuildTask(builderID, item)
                    state.currentTask = item
                    return
                end
            elseif state.deferFactories and item.cls == "factory" then
                deferred = deferred or item
            elseif SpotIsBlocked(item) then
                -- Already standing?  Then it is done, not blocked.  Without this the
                -- placer can mistake its own finished building for an obstacle,
                -- reclaim it, rebuild it, and loop forever.
                local standing = state.clearBlockers and ExistingBuildAt(item) or nil
                local blocker  = (not standing) and state.clearBlockers
                                 and FriendlyBlocker(state, item) or nil
                if standing then
                    item.built   = true
                    item.status  = "built"
                    item.frameID = standing
                elseif blocker then
                    Spring.GiveOrderToUnit(builderID, CMD_RECLAIM, {blocker}, {})
                    local nanos = NanosInRange(item.wx, item.wz, builderID)
                    for i = 1, #nanos do
                        NANO.Reclaim(NANO.PRIO.CLEAR, nanos[i], blocker)
                    end
                    state.currentTask = item   -- build it once the ground is clear
                    if DEBUG then
                        local bd = UnitDefs[Spring.GetUnitDefID(blocker) or -1]
                        Spring.Echo(string.format("[BP] clearing %s to place %s",
                            tostring(bd and bd.name), tostring(item.n)))
                    end
                    return
                else
                    -- Permanently occupied by something we may not touch.  Give up
                    -- after a few looks rather than flying back forever.
                    item.testFails = (item.testFails or 0) + 1
                    if item.testFails >= 3 then
                        item.built = true
                        item.status = "skipped"
                        NoteItemSettled(state)
                        if DEBUG then
                            Spring.Echo(string.format("[BP] grid skip %s at (%.0f, %.0f) - blocked",
                                tostring(item.n), item.wx, item.wz))
                        end
                    end
                end
            else
                IssueBuildTask(builderID, item)
                state.currentTask = item
                return
            end
        end
    end
    if deferred then
        IssueBuildTask(builderID, deferred)
        state.currentTask = deferred
        return
    end
    -- Nothing new to place: help finish what was handed over.
    if released then
        Spring.GiveOrderToUnit(builderID, CMD_REPAIR, {released.frameID}, {})
        state.currentTask = released
        return
    end

    state.done = true
    if state.onComplete then
        pcall(state.onComplete, state)
    end
end

-- Mark a queue item complete.  Shared by both modes.  Returns true when the
-- item was the single-builder currentTask, which is the caller's cue to issue
-- the builder's next order immediately.
local function MarkItemBuilt(state, item, unitID)
    if item.status == "built" then return false end
    item.built  = true
    item.status = "built"
    if unitID then item.frameID = unitID end
    if state.claimOf and item.claimedBy then
        state.claimOf[item.claimedBy] = nil
        item.claimedBy = nil
    end
    M.registry[#M.registry + 1] = {n = item.n, wx = item.wx, wz = item.wz}
    local wasCurrent = false
    if state.currentTask == item then
        state.currentTask = nil
        wasCurrent = true
    end
    NoteItemSettled(state)
    return wasCurrent
end

-- ── Public API ────────────────────────────────────────────────────────────────

-- Create a new placer session.
-- interrupts: optional list of interrupt definitions; defaults to M.DEFAULT_INTERRUPTS.
--
-- Options the caller may set on the returned state:
--   handoffProgress  0..1, off by default.  Leave a frame at this build progress
--                    and move to the next site, provided a finished nano turret is
--                    in range to complete it and the bot is not resource-starved.
--   deferFactories   true: build factory entries last, unless an interrupt asks
--                    for one earlier.
--   skipDefIDs       set of defIDs this state must not build; entries are retired
--                    as "skipped" so the queue still completes.
--   clearBlockers    true: when a friendly STRUCTURE stands where an item must go,
--                    reclaim it (with any nanos in range) and then build.  This is
--                    what makes a retrofit blueprint work on top of a finished grid.
--   clearOnlyDefIDs  set of defIDs clearBlockers may reclaim.  Without it any
--                    friendly structure in the footprint is fair game, which is
--                    rarely what you want.
--   interruptMinNanos  finished nanos that must reach an interrupt's target before
--                    the interrupt may redirect the builder (default 2).  0 for a
--                    builder that works alone, e.g. TILE_BOT's con-bot tiles.
-- An interrupt entry may set noPreempt = true: it then only picks the builder's next
-- job and never pulls it off one it is already building.
function M.New(blueprint, builderID, anchorX, anchorZ, rotation, interrupts)
    rotation = rotation or 0
    local queue = BuildQueue(blueprint, anchorX, anchorZ, rotation)
    local totalNanos = 0
    for _, u in ipairs(blueprint.layout) do
        if ClassifyUnit(u.n) == "nano" then totalNanos = totalNanos + 1 end
    end
    return {
        blueprint          = blueprint,
        builderID          = builderID,
        anchorX            = anchorX,
        anchorZ            = anchorZ,
        rotation           = rotation,
        queue              = queue,
        currentTask        = nil,
        interrupts         = interrupts or M.DEFAULT_INTERRUPTS,
        activeInterrupt    = nil,
        nanoUnitIDs        = {},
        lltUnitIDs         = {},
        lltPending         = false,
        done               = false,
        paused             = false,
        onComplete         = nil,
        totalNanos         = totalNanos,
        nanoThresholdFired = false,
        onNanoThreshold    = nil,   -- fires when ≥7/12 of nanos are built
        builtCount         = 0,     -- running count of queue items marked built
        mostlyDone         = false, -- true once builtCount/total >= 0.7
        onMostlyDone       = nil,   -- fires once when mostlyDone flips
        -- Cached from the last Update() poll so OnUnitFinished can issue the
        -- next order immediately without waiting for the next poll tick.
        lastResources      = {metal=0, metalStorage=0, energy=0, energyStorage=0},
        lastFrame          = 0,
    }
end

-- Call from widget:UnitFinished.  Marks the matching task as built and tracks
-- nanos / LLTs built in this square (for the defense-reclaim system).
function M.OnUnitFinished(state, unitID, unitDefID, x, z)
    if state.done then return end

    local finishedCurrentTask = false

    -- Distributed fast path: the nanoframe's unitID already identifies the item.
    local known = state.itemByFrame and state.itemByFrame[unitID]
    if known then
        MarkItemBuilt(state, known, unitID)
        state.itemByFrame[unitID] = nil
    else
        -- Check if this unit matches the task the air con was working on.
        -- Also scan all unbuilt items in case UnitFinished arrives slightly late.
        for _, item in ipairs(state.queue) do
            if not item.built and item.defID == unitDefID and item.act ~= "reclaim" then
                if PosMatchesTask(item, x, z) then
                    finishedCurrentTask = MarkItemBuilt(state, item, unitID)
                    break
                end
            end
        end
    end

    -- Track nanos built inside the blueprint footprint (for future reclaim orders)
    if IsNano(unitDefID) then
        local dx = (x or 0) - state.anchorX
        local dz = (z or 0) - state.anchorZ
        if math.abs(dx) <= 240 and math.abs(dz) <= 240 then
            state.nanoUnitIDs[#state.nanoUnitIDs+1] = unitID
            if not state.nanoThresholdFired and state.onNanoThreshold and state.totalNanos > 0 then
                local thresh = math.ceil(state.totalNanos * 7 / 12)
                if #state.nanoUnitIDs >= thresh then
                    state.nanoThresholdFired = true
                    pcall(state.onNanoThreshold, state)
                end
            end
        end
    end

    -- Track LLTs built near this blueprint (spawned by enemy interrupt)
    if IsLLT(unitDefID) then
        local dx = (x or 0) - state.anchorX
        local dz = (z or 0) - state.anchorZ
        if math.abs(dx) <= 300 and math.abs(dz) <= 300 then
            state.lltUnitIDs[#state.lltUnitIDs+1] = unitID
        end
    end

    -- Builder just went idle — issue its next order now rather than waiting
    -- for the next ~10-frame Update() poll (that gap was a visible stall).
    if finishedCurrentTask and not state.distributed then
        AdvanceQueue(state, state.lastResources, state.lastFrame)
    end
end

-- Call every ~10 frames.
-- resources = {metal, metalStorage, energy, energyStorage}
function M.Update(state, frame, resources)
    if state.done then return end
    if state.distributed then return M.UpdateDistributed(state, frame, resources) end
    if state.orphaned then return end   -- see M.Reassign

    local builderID = state.builderID
    if not Spring.GetUnitDefID(builderID) then
        state.done = true
        return
    end

    state.lastResources = resources
    state.lastFrame      = frame

    local cmds   = Spring.GetUnitCommands(builderID, 1)
    local isBusy = cmds and #cmds > 0

    -- SINGLE_ORDER_GRACE (2026-10-08, 0 = off): an order takes ~20+ frames to show in the builder's queue, and this
    -- runs every 10, so a builder that was JUST ordered read as idle and got a second, different order (the user saw
    -- an air con ordered to a mex and then redirected).  Do not judge a builder idle this soon after ordering it.
    if not isBusy and M.SINGLE_ORDER_GRACE > 0 and state.issueFrame
       and frame - state.issueFrame < M.SINGLE_ORDER_GRACE then
        return
    end

    if isBusy then
        local intr = EvalInterrupts(state, resources, frame)
        if not intr then
            -- Episode over; a later one is allowed to preempt again.
            state.activeInterrupt = nil
        elseif intr.isExternal and state.activeInterrupt ~= intr.name then
            Spring.GiveOrderToUnit(builderID, CMD_STOP, {}, {})
            state.activeInterrupt = intr.name
            -- currentTask was cancelled; it will be retried when idle
            return
        elseif state.allowPreempt and state.activeInterrupt ~= intr.name and not intr.noPreempt then
            -- Preemption: a resource interrupt fired while the builder is mid-job, so it
            -- abandons the frame and goes to the interrupt's item.  OFF unless a caller
            -- sets state.allowPreempt.  The metal/energy interrupts fire almost all the
            -- time and flip between each other, and every flip counted as a new episode:
            -- builders placed a frame, left it at 20%, placed another, left that, and the
            -- base filled with half-built frames.  Interrupts now only choose the NEXT job.
            -- (noPreempt interrupts never abandon a job even when this is on.)
            local task = FindNextOfClass(state.queue, intr.buildType)
            local cur  = state.currentTask
            local leave = task and task ~= cur
                          and CountNanosInRange(task.wx, task.wz) >= (state.interruptMinNanos or 2)
            if leave and cur and not cur.built and not cur.released then
                -- Leave a part-built frame only if a nano actually takes it over.
                local frameID = FindFrameAt(cur)
                if frameID then
                    local nanos = NanosInRange(cur.wx, cur.wz, builderID)
                    local took = 0
                    for i = 1, #nanos do
                        if NANO.Assist(NANO.PRIO.HANDOFF, nanos[i], frameID) then took = took + 1 end
                    end
                    if took > 0 then cur.released = true else leave = false end
                end
            end
            if leave then
                IssueBuildTask(builderID, task)
                state.currentTask     = task
                state.activeInterrupt = intr.name
                if DEBUG then
                    Spring.Echo(string.format("[BP] interrupt '%s' preempts builder %d -> %s",
                        intr.name, builderID, tostring(task.n)))
                end
                return
            end
        end

        -- Hand-over: with one builder per grid, the walk between sites is the
        -- bottleneck, so leave a frame once it is far enough along for the nanos
        -- to finish and go place the next one.  Opt-in per state via
        -- state.handoffProgress; nothing happens unless it is set.
        local task = state.currentTask
        if state.handoffProgress and task and not task.built and not task.released
           and #state.nanoUnitIDs >= HANDOFF_MIN_NANOS then
            local starved =
                   (resources.metalStorage  and resources.metalStorage  > 0
                    and (resources.metal  / resources.metalStorage)  < LOW_RES_FRAC)
                or (resources.energyStorage and resources.energyStorage > 0
                    and (resources.energy / resources.energyStorage) < LOW_RES_FRAC)
            local frameID = (not starved) and FindFrameAt(task) or nil
            local prog    = frameID and GetProgress(frameID)
            if prog and prog >= state.handoffProgress then
                -- Leave only if a nano actually TOOK it.  Nanos in range that are busy
                -- with equal or better work refuse, and a frame "handed" to nobody just
                -- stands there unfinished while the builder opens another one.
                local nanos = NanosInRange(task.wx, task.wz, builderID)
                local took = 0
                for i = 1, #nanos do
                    if NANO.Assist(NANO.PRIO.HANDOFF, nanos[i], frameID) then took = took + 1 end
                end
                if took > 0 then
                    task.released     = true
                    state.currentTask = nil
                    AdvanceQueue(state, resources, frame)   -- straight to the next site
                    state.issueFrame = frame
                end
            end
        end
        return
    end

    -- ── Air con is now idle ───────────────────────────────────────────────────

    -- If we had a task in flight and the unit didn't appear, the build command
    -- was silently dropped.  Clear currentTask so it gets retried this frame.
    if state.currentTask and not state.currentTask.built then
        local t = state.currentTask
        t.retries = t.retries + 1
        if DEBUG and t.retries >= 1 then
            Spring.Echo(string.format("[BP] STUCK builder=%d %s at (%.0f, %.0f) retry#%d",
                builderID, t.n or "?", t.wx, t.wz, t.retries))
            local nearby = {}
            local r2 = 320 * 320
            for _, b in ipairs(M.registry) do
                local dx = b.wx - t.wx
                local dz = b.wz - t.wz
                local d2 = dx * dx + dz * dz
                if d2 <= r2 then
                    nearby[#nearby + 1] = {n = b.n, wx = b.wx, wz = b.wz, d = math.floor(math.sqrt(d2) + 0.5)}
                end
            end
            table.sort(nearby, function(a, b) return a.d < b.d end)
            if #nearby > 0 then
                Spring.Echo("[BP]   nearby registry (within 320):")
                for _, b in ipairs(nearby) do
                    Spring.Echo(string.format("[BP]     %s at (%.0f, %.0f)  dist=%d", b.n, b.wx, b.wz, b.d))
                end
            else
                Spring.Echo("[BP]   no registry entries within 320 units")
            end
        end
        state.currentTask = nil
    elseif state.currentTask then
        state.currentTask = nil  -- built successfully; just tidy up
    end

    -- If an LLT order was outstanding but no LLT was actually built, retry.
    if state.lltPending and #state.lltUnitIDs == 0 then
        state.lltPending = false
    end

    AdvanceQueue(state, resources, frame)
    state.issueFrame = frame
end

-- Call when no enemies are within ENEMY_CLEAR_RADIUS.
-- Orders all known nanos in this blueprint square to reclaim any LLTs that were built.
function M.HandleEnemyClear(state)
    if #state.lltUnitIDs == 0 then return end
    for _, nanoID in ipairs(state.nanoUnitIDs) do
        if Spring.GetUnitDefID(nanoID) then  -- still alive
            for _, lltID in ipairs(state.lltUnitIDs) do
                if Spring.GetUnitDefID(lltID) then
                    NANO.Reclaim(NANO.PRIO.CLEAR, nanoID, lltID)
                end
            end
        end
    end
    -- Reset so a new enemy event can trigger a fresh LLT build.
    state.lltUnitIDs = {}
    state.lltPending = false
end

-- ── Placement finder ──────────────────────────────────────────────────────────

-- Find a valid anchor+rotation for a new blueprint adjacent to existing grids.
-- existingGrids: list of {anchorX, anchorZ}
-- Returns {anchorX, anchorZ, rotation} or nil.
function M.FindValidPlacement(blueprint, existingGrids)
    local corrX, corrZ = FindCorrl(blueprint.layout)
    if not corrX then return nil end

    -- Cardinal directions (new blueprint relative to existing)
    local DIRS = {
        { GRID_SPACING, 0},  -- new is east of existing
        {-GRID_SPACING, 0},  -- new is west
        {0,  GRID_SPACING},  -- new is south
        {0, -GRID_SPACING},  -- new is north
    }

    for _, grid in ipairs(existingGrids) do
        local gx, gz = grid.anchorX, grid.anchorZ
        for _, dir in ipairs(DIRS) do
            local newX = gx + dir[1]
            local newZ = gz + dir[2]

            for r = 0, 3 do
                local rcx, rcz = RotateOffset(corrX, corrZ, r)

                -- The corrl must be on the side of the new blueprint that faces the
                -- existing grid (opposite of the direction we stepped in).
                local ok = false
                if dir[1] > 0 and rcx < 0 then ok = true end  -- new is east, corrl faces west
                if dir[1] < 0 and rcx > 0 then ok = true end  -- new is west, corrl faces east
                if dir[2] > 0 and rcz < 0 then ok = true end  -- new is south, corrl faces north
                if dir[2] < 0 and rcz > 0 then ok = true end  -- new is north, corrl faces south

                if ok then
                    -- Validate: test the corrl build position.
                    local corrWorldX = newX + rcx
                    local corrWorldZ = newZ + rcz
                    local corrY      = Spring.GetGroundHeight(corrWorldX, corrWorldZ) or 0
                    local corrUD     = UnitDefNames and UnitDefNames[CORRL_UNIT]
                    local corrDefID  = corrUD and corrUD.id
                    local valid      = true
                    if corrDefID then
                        local res = Spring.TestBuildOrder(corrDefID, corrWorldX, corrY, corrWorldZ, (0 + r) % 4)
                        valid = res and res ~= 0
                    end
                    if valid then
                        return {anchorX = newX, anchorZ = newZ, rotation = r}
                    end
                end
            end
        end
    end
    return nil
end

-- Find ALL valid anchors+rotations adjacent to existing grids.
-- Returns a list of {anchorX, anchorZ, rotation}; deduplicates by position.
-- The first nano in build order: the one whose speed of completion decides how fast
-- a new grid gets its own build power.
local function FirstNanoOffset(layout)
    for _, u in ipairs(layout) do
        if u.a ~= "reclaim" and ClassifyUnit(u.n) == "nano" then return u.x, u.z end
    end
    return nil, nil
end

-- Which rotation puts that first nano where nanos we already own can reach it?  That
-- is what the old corrl marker was really for: start each grid on the side facing the
-- base, so its first nano goes up fast instead of being built by one con alone.
local function BestRotation(blueprint, anchorX, anchorZ, fromX, fromZ)
    local nx, nz = FirstNanoOffset(blueprint.layout)
    if not nx then return 0 end
    local bestR, bestScore = 0, -math.huge
    for r = 0, 3 do
        local rx, rz = RotateOffset(nx, nz, r)
        local wx, wz = anchorX + rx, anchorZ + rz
        -- Reachable existing nanos first; ties go to whichever sits nearest the
        -- grid we grew out of.
        local dx, dz = wx - fromX, wz - fromZ
        local score = #NanosInRange(wx, wz) * 1e6 - math.sqrt(dx * dx + dz * dz)
        if score > bestScore then bestScore, bestR = score, r end
    end
    return bestR
end

M.BestRotation = function(blueprint, anchorX, anchorZ, fromX, fromZ)
    return BestRotation(blueprint, anchorX, anchorZ, fromX, fromZ)
end

-- Probe a candidate anchor by test-building the blueprint's first real entry there.
local function ProbeAnchor(blueprint, anchorX, anchorZ, rotation)
    for _, u in ipairs(blueprint.layout) do
        if u.a ~= "reclaim" then
            local ud = UnitDefNames and UnitDefNames[u.n]
            if ud then
                local rx, rz = RotateOffset(u.x, u.z, rotation or 0)
                local wx, wz = anchorX + rx, anchorZ + rz
                local wy  = Spring.GetGroundHeight(wx, wz) or 0
                local res = Spring.TestBuildOrder(ud.id, wx, wy, wz,
                                                  RotateFacing(u.f, rotation))
                return res and res ~= 0
            end
        end
    end
    return true
end

function M.FindAllValidPlacements(blueprint, existingGrids)
    local corrX, corrZ = FindCorrl(blueprint.layout)

    -- No corrl marker: the blueprint has no side that must face the existing base,
    -- so every free neighbouring cell is a candidate at rotation 0.
    if not corrX then
        local DIRS = {
            { GRID_SPACING, 0}, {-GRID_SPACING, 0},
            {0,  GRID_SPACING}, {0, -GRID_SPACING},
        }
        local results, seen = {}, {}
        for _, grid in ipairs(existingGrids) do
            for _, dir in ipairs(DIRS) do
                local nx, nz = grid.anchorX + dir[1], grid.anchorZ + dir[2]
                local key = tostring(nx) .. "," .. tostring(nz)
                if not seen[key] then
                    seen[key] = true
                    local rot = BestRotation(blueprint, nx, nz, grid.anchorX, grid.anchorZ)
                    if ProbeAnchor(blueprint, nx, nz, rot) then
                        results[#results + 1] = {anchorX = nx, anchorZ = nz, rotation = rot}
                    end
                end
            end
        end
        return results
    end

    local DIRS = {
        { GRID_SPACING, 0},
        {-GRID_SPACING, 0},
        {0,  GRID_SPACING},
        {0, -GRID_SPACING},
    }

    local results = {}
    local seen    = {}

    for _, grid in ipairs(existingGrids) do
        local gx, gz = grid.anchorX, grid.anchorZ
        for _, dir in ipairs(DIRS) do
            local newX = gx + dir[1]
            local newZ = gz + dir[2]
            local key  = tostring(newX) .. "," .. tostring(newZ)
            if not seen[key] then
                for r = 0, 3 do
                    local rcx, rcz = RotateOffset(corrX, corrZ, r)
                    local ok = false
                    if dir[1] > 0 and rcx < 0 then ok = true end
                    if dir[1] < 0 and rcx > 0 then ok = true end
                    if dir[2] > 0 and rcz < 0 then ok = true end
                    if dir[2] < 0 and rcz > 0 then ok = true end
                    if ok then
                        local corrWorldX = newX + rcx
                        local corrWorldZ = newZ + rcz
                        local corrY      = Spring.GetGroundHeight(corrWorldX, corrWorldZ) or 0
                        local corrUD     = UnitDefNames and UnitDefNames[CORRL_UNIT]
                        local corrDefID  = corrUD and corrUD.id
                        local valid      = true
                        if corrDefID then
                            local res = Spring.TestBuildOrder(corrDefID, corrWorldX, corrY, corrWorldZ, (0 + r) % 4)
                            valid = res and res ~= 0
                        end
                        if valid then
                            seen[key] = true
                            results[#results + 1] = {anchorX = newX, anchorZ = newZ, rotation = r}
                            break  -- correct rotation found for this position; move on
                        end
                    end
                end
            end
        end
    end
    return results
end

-- ══ Distributed mode ══════════════════════════════════════════════════════════
--
-- Several builders share one ordered queue.  Every idle builder claims the
-- LOWEST-INDEX item it is itself able to build, so the commander (which cannot
-- build nano turrets) runs ahead to n+1/n+2 while a con bot picks the skipped
-- nano up afterwards — it is then the lowest claimable index.  A builder leaves
-- a frame at HANDOFF_PROGRESS as soon as a finished nano turret can complete it,
-- and immediately places the next one, so there is always a fresh nanoframe
-- standing for the nanos to pour build power into.

-- Which defIDs a builder def can actually place: the build tree's answer (bar_framework/build_tree.lua, one cache for everyone).
local function CanBuild(builderDefID, defID)
    if not builderDefID or not defID then return false end
    return BT.CanBuild(builderDefID, defID)
end
M.CanBuild = CanBuild

-- Can this builder place that item from exactly where it stands?  Range is measured
-- to the building's edge, so a bigger footprint reaches further: a commander
-- (buildDistance 128) covers a wind centred ~152 elmos away.
local function InBuildRange(builderDefID, bx, bz, item)
    local ud = builderDefID and UnitDefs and UnitDefs[builderDefID]
    local reach = ((ud and ud.buildDistance) or 128)
                + math.max(HalfExtents(item.defID))
    local dx, dz = item.wx - bx, item.wz - bz
    return (dx * dx + dz * dz) <= reach * reach
end

-- The live unit another entry already put at this position: used by "reclaim"
-- entries, and by a build entry resuming a frame left standing at that spot.
local function FindReclaimTarget(state, item)
    for i = 1, #state.queue do
        local other = state.queue[i]
        if other ~= item and other.defID == item.defID and other.frameID then
            local dx, dz = other.wx - item.wx, other.wz - item.wz
            if dx*dx + dz*dz <= TASK_MATCH_RADIUS2 and Spring.GetUnitDefID(other.frameID) then
                return other.frameID
            end
        end
    end
    return nil
end

local function DropClaim(state, item, newStatus)
    if item.claimedBy then
        state.claimOf[item.claimedBy] = nil
        item.claimedBy = nil
    end
    if newStatus then item.status = newStatus end
end

-- An unclaimed frame that has not progressed in a long while.  A global resource
-- stall is NOT a stuck frame — during one, nothing in the base progresses.
local function ItemIsStalled(state, item, frame, res)
    if item.claimedBy then return false end
    if item.status ~= "started" and item.status ~= "released" then return false end
    if not item.lastProgressFrame then return false end
    if (frame - item.lastProgressFrame) < STALL_FRAMES then return false end
    if res then
        if res.metalStorage and res.metalStorage > 0
           and (res.metal / res.metalStorage) < LOW_RES_FRAC then return false end
        if res.energyStorage and res.energyStorage > 0
           and (res.energy / res.energyStorage) < LOW_RES_FRAC then return false end
    end
    return true
end

-- The build order is a time sequence, not a route: consecutive items can sit on
-- opposite sides of the base, and the walk between them is dead time.  Priority:
--   1. anything already inside build range — placed without the builder moving;
--   2. otherwise the nearest of the next CLAIM_LOOKAHEAD items.
local function FindClaimable(state, builderID, frame, res)
    local bDefID = Spring.GetUnitDefID(builderID)
    if not bDefID then return nil end
    local bx, _, bz = Spring.GetUnitPosition(builderID)

    local best, bestD2, seen = nil, nil, 0
    for i = 1, #state.queue do
        local item = state.queue[i]
        local blocked = item.waitsFor ~= nil and item.waitsFor.status ~= "built"
        -- reservedBy: shift-queued as some builder's NEXT job already (see
        -- FindNextOpeningItem); it is not up for grabs until that builder frees it.
        if not blocked and not item.claimedBy and not item.reservedBy
           and item.status ~= "built" and item.status ~= "skipped" then
            local ready = (item.status == "pending"
                           and (not item.deferUntil or frame >= item.deferUntil))
                          or ItemIsStalled(state, item, frame, res)
            -- Reclaims need no buildOptions entry; assisting/reclaiming is not gated by it.
            if ready and (item.act == "reclaim" or CanBuild(bDefID, item.defID)) then
                if not bx then return item end   -- no position: keep strict order
                -- The opening runs in blueprint order, full stop.  Reordering it by
                -- distance puts builders on each other's sites and boxes them in.
                if (item.idx or 0) <= OPENING_ITEMS then return item end
                if InBuildRange(bDefID, bx, bz, item) then return item end
                if seen < CLAIM_LOOKAHEAD then
                    local dx, dz = item.wx - bx, item.wz - bz
                    local d2 = dx * dx + dz * dz
                    if not best or d2 < bestD2 then best, bestD2 = item, d2 end
                end
                seen = seen + 1
                if seen >= REACH_LOOKAHEAD then break end
            end
        end
    end
    return best
end

-- A standing second order for this builder: what it would be given next if it were
-- free RIGHT NOW, at its CURRENT position.  Mirrors FindClaimable's own selection
-- (strict blueprint order inside the opening, nearest-in-range after it) so the
-- guess is the same choice the normal path would make -- it is a genuine reservation,
-- not a separate weaker mechanism.  A builder does not move while actively building,
-- so "current position" is a good stand-in for "position once free".
--
-- Two things FindClaimable itself allows are deliberately excluded here:
--   - Stalled reassignment (needs `res`, and reserving a stalled item out from under
--     whoever abandoned it is a job for the real free-and-searching pass, not a guess).
--   - Reclaim steps: their target is resolved at issue time (FindReclaimTarget), which
--     may not be ready while the item ahead of them is still being built.
-- Both fall back to being claimed the normal way once the builder is genuinely free.
local function FindShiftCandidate(state, builderID, bDefID)
    local bx, _, bz = Spring.GetUnitPosition(builderID)
    local best, bestD2, seen = nil, nil, 0
    for i = 1, #state.queue do
        local item = state.queue[i]
        local blocked = item.waitsFor ~= nil and item.waitsFor.status ~= "built"
        if not blocked and not item.claimedBy and not item.reservedBy
           and item.status == "pending" and item.act ~= "reclaim"
           and CanBuild(bDefID, item.defID) then
            if not bx then return item end
            if (item.idx or 0) <= OPENING_ITEMS then return item end
            if InBuildRange(bDefID, bx, bz, item) then return item end
            if seen < CLAIM_LOOKAHEAD then
                local dx, dz = item.wx - bx, item.wz - bz
                local d2 = dx * dx + dz * dz
                if not best or d2 < bestD2 then best, bestD2 = item, d2 end
            end
            seen = seen + 1
            if seen >= REACH_LOOKAHEAD then break end
        end
    end
    return best
end

-- Keep a second order standing behind whatever this builder is currently doing.  A
-- slow order-landed check then never mistakes a build that is genuinely in progress
-- for a dropped one: even if this widget's own poll of the FIRST order is late, the
-- builder already has real work queued and has not been re-tasked onto something
-- else mid-build.  Called both when an order is first issued AND right after a
-- shift-queued job is promoted, so the "next" slot is refilled every time the
-- active order changes, not just once -- otherwise a builder runs its two queued
-- orders back to back and then sits idle again waiting for a fresh poll, which is
-- the same latency this exists to avoid, just delayed by one item.
local function MaintainShiftQueue(state, builderID, frame)
    if state.shiftNext[builderID] then return end   -- already has one queued
    local bDefID = Spring.GetUnitDefID(builderID)
    if not bDefID then return end
    local candidate = FindShiftCandidate(state, builderID, bDefID)
    if not candidate then return end
    IssueBuildTask(builderID, candidate, true)   -- shift: append, don't replace
    candidate.reservedBy       = builderID
    state.shiftNext[builderID] = candidate
    if DEBUG then
        Spring.Echo(string.format("[BP] shift-queued item#%d %s behind builder %d",
            candidate.idx or 0, tostring(candidate.n), builderID))
    end
end

local function SkipItem(state, item)
    -- A standing nanoframe is metal already spent; abandoning it to decay is
    -- strictly worse than letting the nanos (or stall rescue) finish it.
    if item.frameID and Spring.GetUnitDefID(item.frameID) then
        DropClaim(state, item, "released")
        return
    end
    DropClaim(state, item, "skipped")
    state.skippedCount = (state.skippedCount or 0) + 1
    if DEBUG then
        Spring.Echo(string.format("[BP] SKIP %s #%d at (%.0f, %.0f)",
            tostring(item.n), item.idx or 0, item.wx, item.wz))
    end
end

-- Buildings other builders have been told to place but that are not standing yet.
local function ClaimedPlanned(state, exceptItem)
    local list = {}
    for i = 1, #state.queue do
        local it = state.queue[i]
        if it ~= exceptItem and it.act ~= "reclaim" and it.defID and not it.frameID
           and (it.status == "claimed") then
            list[#list + 1] = { defID = it.defID, wx = it.wx, wz = it.wz }
        end
    end
    return list
end

-- Would placing this item trap a nearby ground builder?
local function SealsABuilder(state, item)
    local d = UnitDefs[item.defID]
    if not d or d.canMove then return false end
    local planned = nil
    for i = 1, #state.builders do
        local bid = state.builders[i]
        local bx, _, bz = Spring.GetUnitPosition(bid)
        if bx and EG.IsGroundBuilder(Spring.GetUnitDefID(bid))
           and (bx - item.wx) ^ 2 + (bz - item.wz) ^ 2 <= SEAL_RANGE * SEAL_RANGE then
            planned = planned or ClaimedPlanned(state, item)
            local sealed, cells = EG.WouldSeal(bid, item.defID, item.wx, item.wz, planned)
            if sealed then return true, bid, cells end
        end
    end
    return false
end

local function IssueDistTask(state, builderID, item, frame)
    item.claimedBy           = builderID
    state.claimOf[builderID] = item
    item.orderFrame          = frame

    -- Reclaim step: put the builder AND every nano in range on it, so the refund
    -- lands at roughly the build power the sim assumed.
    if item.act == "reclaim" then
        local target = FindReclaimTarget(state, item)
        if not target then
            MarkItemBuilt(state, item)   -- nothing standing there; nothing to do
            return
        end
        item.targetID = target
        Spring.GiveOrderToUnit(builderID, CMD_RECLAIM, {target}, {})
        -- Then walk clear.  Whatever is reclaimed leaves a hole that later items
        -- build over, and a builder standing in it ends up walled in.  Step outward,
        -- away from the middle of the blueprint, where there is more open ground.
        local dx, dz = item.wx - state.anchorX, item.wz - state.anchorZ
        local len = math.sqrt(dx * dx + dz * dz)
        if len < 1 then dx, dz, len = 1, 0, 1 end
        local ox = item.wx + (dx / len) * RECLAIM_STEP_OUT
        local oz = item.wz + (dz / len) * RECLAIM_STEP_OUT
        Spring.GiveOrderToUnit(builderID, CMD_MOVE,
            {ox, Spring.GetGroundHeight(ox, oz) or 0, oz}, {"shift"})
        local nanos = NanosInRange(item.wx, item.wz, builderID)
        for i = 1, #nanos do
            NANO.Reclaim(NANO.PRIO.CLEAR, nanos[i], target)
        end
        item.status = "started"
        MaintainShiftQueue(state, builderID, frame)
        return
    end

    -- Resume an existing frame rather than re-placing it: our own after a stall
    -- rescue, or an orphan left standing at this position.
    if not item.frameID then
        local existing = FindReclaimTarget(state, item)
        if existing and Spring.GetUnitIsBeingBuilt(existing) then
            item.frameID = existing
            item.lastProgress      = 0
            item.lastProgressFrame = frame
        end
    end
    if item.frameID and Spring.GetUnitDefID(item.frameID) then
        state.itemByFrame[item.frameID] = item
        Spring.GiveOrderToUnit(builderID, CMD_REPAIR, {item.frameID}, {})
        item.status = "started"
        MaintainShiftQueue(state, builderID, frame)
        return
    end

    -- TestBuildOrder: 0 = impossible, 1 = a mobile unit is in the way (it will
    -- move; issuing the order is what makes it move), 2 = free.
    local wy = Spring.GetGroundHeight(item.wx, item.wz) or 0
    local ok = Spring.TestBuildOrder(item.defID, item.wx, wy, item.wz, item.f)
    if ok == 0 then
        item.testFails = (item.testFails or 0) + 1
        if item.testFails >= MAX_RETRIES then
            SkipItem(state, item)
        else
            DropClaim(state, item, "pending")
            item.deferUntil = frame + BLOCKED_DEFER
        end
        return
    end

    -- Would this close the last gap behind a con?  Put it off: the builder usually
    -- walks on and the same item is fine a few seconds later.  After a few tries place
    -- it anyway rather than gut the build order; EscapeTick will free anyone caught.
    if state.escapeGuard and (item.sealDefers or 0) < SEAL_MAX_DEFERS then
        local seals, sealedID, pocket = SealsABuilder(state, item)
        if seals then
            item.sealDefers = (item.sealDefers or 0) + 1
            DropClaim(state, item, "pending")
            item.deferUntil = frame + SEAL_DEFER
            local sd = UnitDefs[Spring.GetUnitDefID(sealedID) or -1]
            Spring.Echo(string.format(
                "[BP] deferred %s #%d at (%.0f, %.0f): would seal %s %d in a %d-cell pocket (%d/%d)",
                tostring(item.n), item.idx or 0, item.wx, item.wz,
                tostring(sd and sd.name), sealedID, pocket or 0, item.sealDefers, SEAL_MAX_DEFERS))
            return
        end
    end

    IssueBuildTask(builderID, item)
    item.status = "claimed"
    if DEBUG then
        local bx, _, bz = Spring.GetUnitPosition(builderID)
        if bx then
            Spring.Echo(string.format("[BP] claim item#%d %s dist=%d",
                item.idx or 0, tostring(item.n),
                math.floor(math.sqrt((item.wx-bx)^2 + (item.wz-bz)^2))))
        end
    end

    MaintainShiftQueue(state, builderID, frame)
end

-- Returns true while the builder is still usefully occupied with its claim.
local function ServiceBuilder(state, builderID, frame, res)
    local item = state.claimOf[builderID]
    if not item then return false end

    if item.act == "reclaim" then
        if not item.targetID or not Spring.GetUnitDefID(item.targetID) then
            -- Walk clear BEFORE taking the next job.  The move queued behind the
            -- reclaim order never actually ran: finishing the reclaim freed the
            -- builder, and the next build order replaced the queued move -- leaving
            -- it standing in the hole, to be walled in by whatever gets built there.
            local dx, dz = item.wx - state.anchorX, item.wz - state.anchorZ
            local len = math.sqrt(dx * dx + dz * dz)
            if len < 1 then dx, dz, len = 1, 0, 1 end
            local ox = item.wx + (dx / len) * RECLAIM_STEP_OUT
            local oz = item.wz + (dz / len) * RECLAIM_STEP_OUT
            Spring.GiveOrderToUnit(builderID, CMD_MOVE,
                {ox, Spring.GetGroundHeight(ox, oz) or 0, oz}, {})
            state.holdUntil[builderID] = frame + RECLAIM_STEP_HOLD
            MarkItemBuilt(state, item)   -- target gone: the reclaim is done
            return true                  -- busy while stepping clear
        end
        return true
    end

    if item.status == "claimed" then
        -- No nanoframe yet: the builder is either still walking there, or the
        -- order was silently dropped.  Unsynced orders land a frame late, so
        -- nothing is judged before ORDER_GRACE_FRAMES.
        if (frame - (item.orderFrame or frame)) >= ORDER_GRACE_FRAMES then
            -- The engine pushes a MOVE command in front of the build order while
            -- the builder walks to the site, so the build order is not always
            -- cmds[1]; checking only the first command reads as "order dropped".
            local cmds   = Spring.GetUnitCommands(builderID, 4)
            local onTask = false
            if cmds then
                for ci = 1, #cmds do
                    if cmds[ci].id == -item.defID then onTask = true; break end
                end
            end
            if (frame - (item.orderFrame or frame)) > ORDER_MAX_FRAMES then
                -- Never arrived: most likely walled in by its own buildings.  The
                -- item is fine, so release it for another builder rather than
                -- burning one of its retries.
                if DEBUG then
                    Spring.Echo(string.format("[BP] builder %d cannot reach item#%d %s",
                        builderID, item.idx or 0, tostring(item.n)))
                end
                DropClaim(state, item, "pending")
                return false
            end
            if not onTask then
                -- The nanoframe is already standing: the order clearly landed.
                if item.frameID and Spring.GetUnitDefID(item.frameID) then
                    item.status               = "started"
                    item.lastProgress         = 0
                    item.lastProgressFrame    = frame
                    state.itemByFrame[item.frameID] = item
                    return true
                end
                if DEBUG then
                    Spring.Echo(string.format(
                        "[BP] retry item#%d %s builder=%d cmd=%s want=%d age=%d frameID=%s",
                        item.idx or 0, tostring(item.n), builderID,
                        tostring(cmds and cmds[1] and cmds[1].id or "none"), -item.defID,
                        frame - (item.orderFrame or frame), tostring(item.frameID)))
                end
                item.retries = (item.retries or 0) + 1
                if item.retries >= MAX_RETRIES then
                    SkipItem(state, item)
                else
                    DropClaim(state, item, "pending")
                end
                return false
            end
        end
        return true
    end

    if item.status == "started" then
        local prog = GetProgress(item.frameID)
        if prog == nil then
            item.frameID = nil                  -- frame died under construction
            DropClaim(state, item, "pending")
            return false
        end
        -- Handing a frame over only works if someone can actually finish it.
        -- While stalling, no build power is applied to ANY frame, assigned nanos
        -- included, and an unworked frame decays away.
        local starved = res ~= nil
            and ((res.metalStorage  and res.metalStorage  > 0
                  and (res.metal  / res.metalStorage)  < LOW_RES_FRAC)
              or (res.energyStorage and res.energyStorage > 0
                  and (res.energy / res.energyStorage) < LOW_RES_FRAC))
        if prog >= (state.handoffProgress or HANDOFF_PROGRESS)
           and (item.idx or 0) > OPENING_ITEMS
           and #state.nanoUnitIDs >= HANDOFF_MIN_NANOS
           and not starved then
            -- Only if a nano actually took it (see the single-builder handoff).
            local nanos = NanosInRange(item.wx, item.wz, builderID)
            local took = 0
            for i = 1, #nanos do
                if NANO.Assist(NANO.PRIO.HANDOFF, nanos[i], item.frameID) then took = took + 1 end
            end
            if took > 0 then
                DropClaim(state, item, "released")
                return false   -- free to place the next item on this same tick
            end
        end
        return true
    end

    return true
end

local function ProgressSweep(state, frame)
    for i = 1, #state.queue do
        local item = state.queue[i]
        if item.frameID and (item.status == "started" or item.status == "released") then
            local prog = GetProgress(item.frameID)
            if prog == nil then
                item.frameID = nil
                DropClaim(state, item, "pending")
            elseif prog > (item.lastProgress or 0) + PROGRESS_EPS then
                item.lastProgress      = prog
                item.lastProgressFrame = frame
            end
        end
    end
end

-- The queue entry that placed this standing building, if any.
local function ItemForUnit(state, unitID, defID, x, z)
    local it = state.itemByFrame[unitID]
    if it then return it end
    for i = 1, #state.queue do
        local q = state.queue[i]
        if q.defID == defID and q.act ~= "reclaim"
           and math.abs(q.wx - x) < 32 and math.abs(q.wz - z) < 32 then
            return q
        end
    end
    return nil
end

-- One ground builder per tick: is it walled in?  If so reclaim the cheapest structure
-- that lets it out, and make sure the queue never rebuilds it.
local function EscapeTick(state, frame)
    if frame < (state.escapeNext or 0) then return end
    state.escapeNext = frame + ESCAPE_EVERY
    local n = #state.builders
    if n == 0 then return end
    state.escapeIdx = ((state.escapeIdx or 0) % n) + 1
    local bid = state.builders[state.escapeIdx]
    if (state.escapeUntil[bid] or 0) > frame then return end

    -- The opening (first OPENING_ITEMS) is executed literally and built one at a time;
    -- a frame in progress there is scarce early metal, not a wall to eat through.  Never
    -- offer one as a reclaim candidate, however cheap or however walled-in the builder is.
    local protected = nil
    for i = 1, #state.queue do
        local it = state.queue[i]
        if (it.idx or 0) <= OPENING_ITEMS and it.frameID and it.status ~= "built" then
            protected = protected or {}
            protected[it.frameID] = true
        end
    end

    local res = EG.Check(bid, protected)
    if not res then return end
    state.escapeUntil[bid] = frame + ESCAPE_HOLD

    local bx, _, bz = Spring.GetUnitPosition(bid)
    if not res.unitID then
        Spring.Echo(string.format(
            "[BP] builder %d TRAPPED at (%.0f, %.0f) and nothing removable touches its pocket",
            bid, bx or 0, bz or 0))
        return
    end

    -- The builder's own claim goes back to the pool first, so it cannot overwrite the
    -- status we set on the reclaimed item below.
    local claim = state.claimOf[bid]
    if claim then DropClaim(state, claim, "pending") end

    local item = ItemForUnit(state, res.unitID, res.defID, res.x, res.z)
    if item then
        if item.status == "built" then
            -- Finished: leave it counted as built (phase logic counts nanos etc.), but
            -- never rebuild it.
            item.sacrificed = true
        else
            item.frameID = nil
            DropClaim(state, item, "skipped")
            state.skippedCount = (state.skippedCount or 0) + 1
        end
    end

    Spring.GiveOrderToUnit(bid, CMD_RECLAIM, { res.unitID }, {})
    local nanos = NanosInRange(res.x, res.z, bid)
    for i = 1, #nanos do NANO.Reclaim(NANO.PRIO.CLEAR, nanos[i], res.unitID) end
    state.holdUntil[bid] = frame + ESCAPE_HOLD
    state.escapes = (state.escapes or 0) + 1
    Spring.Echo(string.format(
        "[BP] ESCAPE frame=%d builder %d walled in at (%.0f, %.0f): reclaiming %s at (%.0f, %.0f), "
        .. "~%d metal, opens=%s (#%d)",
        frame, bid, bx or 0, bz or 0, tostring(UnitDefs[res.defID] and UnitDefs[res.defID].name),
        res.x, res.z, res.cost or 0, tostring(res.opens), state.escapes))
end

-- blueprint_gen reuses the ground a reclaimed building stood on (nano #3 sits
-- where the bot lab was).  Those items are unbuildable until the reclaim step
-- that frees the ground has run, and TestBuildOrder cannot tell "blocked
-- forever" from "blocked until we reclaim it" — so without this, a builder
-- burns its retries on them and the placer skips them permanently.
--
local function FootprintsOverlap(a, b)
    local ahx, ahz = HalfExtents(a.defID)
    local bhx, bhz = HalfExtents(b.defID)
    return math.abs(a.wx - b.wx) < (ahx + bhx)
       and math.abs(a.wz - b.wz) < (ahz + bhz)
end

-- For every item, the reclaim step (if any) that must finish before its ground
-- is free.  Stored as item.waitsFor.
local function ComputeBlockers(queue)
    for i = 2, #queue do
        local b = queue[i]
        if b.act ~= "reclaim" and b.defID then
            for j = 1, i - 1 do
                local a = queue[j]
                local samePlace = a.defID == b.defID and a.wx == b.wx and a.wz == b.wz
                if a.act ~= "reclaim" and a.defID and not samePlace
                   and FootprintsOverlap(a, b) then
                    for k = j + 1, i - 1 do
                        local r = queue[k]
                        if r.act == "reclaim" and r.defID == a.defID
                           and r.wx == a.wx and r.wz == a.wz then
                            b.waitsFor = r
                        end
                    end
                    if DEBUG and not b.waitsFor then
                        Spring.Echo(string.format(
                            "[BP] blueprint overlap with no reclaim: item %d (%s) over item %d (%s)",
                            i, tostring(b.n), j, tostring(a.n)))
                    end
                end
            end
        end
    end
end

-- \u2500\u2500 Distributed public API \u2500\u2500──────────────────────────────────────────────────

function M.NewDistributed(blueprint, anchorX, anchorZ, rotation, interrupts)
    local state = M.New(blueprint, nil, anchorX, anchorZ, rotation, interrupts)
    state.distributed  = true
    state.builders     = {}
    state.claimOf      = {}   -- builderID -> item
    state.itemByFrame  = {}   -- nanoframe unitID -> item
    state.skippedCount = 0
    state.lastFrame    = 0
    state.holdUntil    = {}   -- builderID -> frame until which it is left alone
    state.escapeUntil  = {}   -- builderID -> frame before which it is not re-checked
    state.shiftNext    = {}   -- builderID -> the opening item shift-queued as its next
                              -- job, so it always has two orders queued and a slow
                              -- order-landed check never mistakes a real build for a
                              -- dropped one (see FindNextOpeningItem)
    ComputeBlockers(state.queue)
    return state
end

-- A single-builder session (M.New) whose builder died.  By default Update marks such a
-- session done, abandoning the grid half-built and never firing onComplete.  An owner that
-- wants to keep it calls M.Orphan(state) when the builder dies, then M.Reassign(state, uid)
-- once a replacement exists; the session is idle in between.
function M.Orphan(state)
    if state.distributed or state.done then return false end
    state.orphaned    = true
    state.currentTask = nil
    state.activeInterrupt = nil
    return true
end

function M.Reassign(state, builderID)
    if state.distributed or state.done or not builderID then return false end
    if not Spring.GetUnitDefID(builderID) then return false end
    state.builderID   = builderID
    state.orphaned    = nil
    state.currentTask = nil
    Spring.GiveOrderToUnit(builderID, CMD_STOP, {}, {})
    return true
end

function M.AddBuilder(state, unitID)
    if not state.distributed or not unitID then return false end
    if not Spring.GetUnitDefID(unitID) then return false end
    for i = 1, #state.builders do
        if state.builders[i] == unitID then return false end
    end
    state.builders[#state.builders + 1] = unitID
    -- A leftover command (factory guard, CMD_GUARD, an old build) would make the
    -- builder look busy forever, so it never gets a claim.
    Spring.GiveOrderToUnit(unitID, CMD_STOP, {}, {})
    return true
end

function M.RemoveBuilder(state, unitID)
    if not state.distributed or not unitID then return false end
    local item = state.claimOf[unitID]
    if item then
        state.claimOf[unitID] = nil
        item.claimedBy = nil
        if item.status == "claimed" then item.status = "pending" end
    end
    local pending = state.shiftNext and state.shiftNext[unitID]
    if pending then
        if pending.reservedBy == unitID then pending.reservedBy = nil end
        state.shiftNext[unitID] = nil
    end
    for i = 1, #state.builders do
        if state.builders[i] == unitID then
            table.remove(state.builders, i)
            return true
        end
    end
    return false
end

-- Call from widget:UnitCreated.  Turns a claim into a live nanoframe.
function M.OnUnitCreated(state, unitID, unitDefID, builderID)
    if not state.distributed or state.done or not builderID then return end
    local item = state.claimOf[builderID]
    if not item or item.defID ~= unitDefID then
        -- The claim may have been dropped between the order and the frame
        -- appearing; fall back to matching the frame's position to an item.
        local x, _, z = Spring.GetUnitPosition(unitID)
        item = nil
        if x then
            for i = 1, #state.queue do
                local it = state.queue[i]
                if it.defID == unitDefID and it.act ~= "reclaim"
                   and not it.frameID and it.status ~= "built" then
                    local dx, dz = it.wx - x, it.wz - z
                    if dx*dx + dz*dz <= 64 * 64 then item = it; break end
                end
            end
        end
        if not item then return end
    end

    item.status            = "started"
    item.frameID           = unitID
    item.lastProgress      = 0
    item.lastProgressFrame = state.lastFrame
    state.itemByFrame[unitID] = item

    -- Adopt the engine's snapped position so range and finish matching are exact.
    local x, _, z = Spring.GetUnitPosition(unitID)
    if x then item.wx, item.wz = x, z end
end

-- Call from widget:UnitDestroyed.  Handles both a dead builder and a dead frame.
function M.OnUnitDestroyed(state, unitID)
    if not state.distributed or not unitID then return end

    local item = state.itemByFrame[unitID]
    if item then
        state.itemByFrame[unitID] = nil
        if item.status ~= "built" then
            item.frameID = nil
            DropClaim(state, item, "pending")
        end
    end

    if state.claimOf[unitID] then M.RemoveBuilder(state, unitID) end
    for i = 1, #state.builders do
        if state.builders[i] == unitID then
            table.remove(state.builders, i)
            break
        end
    end
end

function M.UpdateDistributed(state, frame, resources)
    state.lastFrame = frame

    -- UnitDestroyed does not fire for a unit that was taken/given away.
    local i = 1
    while i <= #state.builders do
        if not Spring.GetUnitDefID(state.builders[i]) then
            M.RemoveBuilder(state, state.builders[i])
        else
            i = i + 1
        end
    end

    ProgressSweep(state, frame)
    if state.escapeGuard then EscapeTick(state, frame) end

    for bi = 1, #state.builders do
        local bid = state.builders[bi]
        if (state.holdUntil[bid] or 0) > frame then
            -- stepping clear of a reclaim; leave it alone
        elseif not ServiceBuilder(state, bid, frame, resources) then
            -- Free: if a shift-queued next job is waiting, it is ALREADY sitting in
            -- this builder's command queue (issued when its previous job was), so
            -- promote it straight to "claimed" instead of re-searching and
            -- re-issuing -- no new order needed, just start tracking its progress.
            local nextItem = state.shiftNext[bid]
            if nextItem and nextItem.reservedBy == bid and nextItem.status == "pending" then
                state.shiftNext[bid]   = nil
                nextItem.reservedBy    = nil
                nextItem.claimedBy     = bid
                nextItem.orderFrame    = frame
                nextItem.status        = "claimed"
                state.claimOf[bid]     = nextItem
                if DEBUG then
                    Spring.Echo(string.format("[BP] promoted shift-queued item#%d %s for builder %d",
                        nextItem.idx or 0, tostring(nextItem.n), bid))
                end
                -- Refill now, not once nextItem ALSO finishes: otherwise the builder
                -- runs its two queued orders back to back and then sits idle again,
                -- which is the same latency this exists to avoid, just delayed by one
                -- item instead of prevented.
                MaintainShiftQueue(state, bid, frame)
            else
                if nextItem and nextItem.reservedBy == bid then nextItem.reservedBy = nil end
                state.shiftNext[bid] = nil
                local item = FindClaimable(state, bid, frame, resources)
                if item then IssueDistTask(state, bid, item, frame) end
            end
        end
    end

    -- Done only when nothing is outstanding; "skipped" counts, "released" does not.
    for qi = 1, #state.queue do
        local st = state.queue[qi].status
        if st ~= "built" and st ~= "skipped" then return end
    end
    state.done = true
    if state.onComplete then pcall(state.onComplete, state) end
end

-- ── Distributed queries (for phase logic in the macro controller) ────────────

-- Put a one-off building at the front of a distributed queue, so the next builder
-- to come free takes it.  Used for the hand-off air lab, which is not part of the
-- generated build order but needs to go up as soon as metal starts banking.
function M.InsertPriorityItem(state, unitName, wx, wz, facing)
    if not state.distributed then return nil end
    local ud = UnitDefNames and UnitDefNames[unitName]
    if not ud then return nil end
    local sx, sz = SnapToBuildGrid(ud.id, wx, wz, facing)
    local item = {
        n       = unitName,
        defID   = ud.id,
        wx      = sx,
        wz      = sz,
        f       = facing or 0,
        cls     = ClassifyUnit(unitName),
        act     = "build",
        idx     = 1,          -- treated as opening work: strict order, no 85% handoff
        status  = "pending",
        built   = false,
        retries = 0,
    }
    table.insert(state.queue, 1, item)
    -- The queue may already have run dry; wake it so a builder picks this up.
    state.done = false
    return item
end

-- Turn on trapped-builder handling for a distributed queue.  Only ground builders are
-- ever considered; air builders are ignored.
function M.EnableEscapeGuard(state)
    if state and state.distributed then state.escapeGuard = true end
end

-- Can a ground con get near this spot, counting the buildings still to come?  Use it
-- to vet where to put something a ground con must build (the air lab).  Answers true
-- when there is nothing to judge with (no ground builder), so it never blocks a bot
-- that has none.
function M.SpotReachable(state, defID, wx, wz)
    if not state or not state.distributed then return true end
    local half, reach = nil, nil
    for i = 1, #state.builders do
        local bd = Spring.GetUnitDefID(state.builders[i])
        if EG.IsGroundBuilder(bd) then
            local ud = UnitDefs[bd]
            local r = (ud.buildDistance or 128)
            half  = math.max(half or 0, EG.MoverHalf(bd))
            reach = math.min(reach or r, r)
        end
    end
    if not half then return true end
    local planned = {}
    for i = 1, #state.queue do
        local it = state.queue[i]
        if it.act ~= "reclaim" and it.defID and not it.frameID
           and it.status ~= "built" and it.status ~= "skipped" then
            planned[#planned + 1] = { defID = it.defID, wx = it.wx, wz = it.wz }
        end
    end
    local hx, hz = HalfExtents(defID)
    return EG.OutsideReach(wx, wz, reach + math.max(hx, hz), half, planned)
end

function M.GetItem(state, index)
    return state.queue[index]
end

function M.IsBuilt(state, index)
    local item = state.queue[index]
    return item ~= nil and (item.status == "built" or item.status == "skipped")
end

function M.GetClaim(state, builderID)
    return state.claimOf and state.claimOf[builderID] or nil
end

-- How many items of a class are finished (e.g. "nano") — drives phase changes.
function M.CountBuilt(state, cls)
    local n = 0
    for i = 1, #state.queue do
        local item = state.queue[i]
        if item.cls == cls and item.status == "built" then n = n + 1 end
    end
    return n
end

-- True when this builder has something it could start right now.
function M.HasClaimable(state, builderID, frame, resources)
    return FindClaimable(state, builderID, frame or state.lastFrame, resources) ~= nil
end


M.NANO = NANO

return M
