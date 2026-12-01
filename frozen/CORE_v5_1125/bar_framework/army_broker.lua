-- bar_framework/army_broker.lua
-- Single owner of every order given to a mobile combat unit.
--
-- WHY THIS EXISTS
-- ---------------
-- Same problem nano_broker.lua solved for build power, now for the army.  Once
-- scouting, base defence, raid response and the contact line all want to move the
-- same units, "last writer wins" produces a unit that is recalled and re-sent every
-- tick and never arrives anywhere.  Planners therefore do not issue orders: they
-- state what they want via Claim(), and this module decides who wins and whether an
-- order actually needs to go out.
--
-- It also replaces the old gate on issuing orders.  The previous controller only
-- ordered a unit when Spring.GetUnitCommands() said it was idle, which meant a
-- moving unit ignored everything -- new threats, a shifted front, its own death --
-- until it arrived.  Reading command queues back is also the known host/client
-- desync trap in this engine (asymmetric lag, the bug that forced ORDER_GRACE_FRAMES
-- from 30 to 90), so this module never reads them.  Instead it remembers what it
-- last told each unit and re-issues only on a real change.
--
-- USAGE
--   local ARMY = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/army_broker.lua")
--   ARMY.Sweep(frame)                              -- once per tick, first
--   ARMY.Claim(ARMY.PRIO.LINE, unitID, {           -- then plan
--       role = "LINE", cmd = ARMY.CMD_FIGHT, x = nx, z = nz, slot = nodeIdx,
--   }, frame)

local M = {}

M.CMD_MOVE   = 10
M.CMD_PATROL = 15
M.CMD_FIGHT  = 16
M.CMD_ATTACK = 20
M.CMD_GUARD  = 25

-- Lower number wins.  The order is doctrine:
--   RETREAT     a unit below its HP floor is worth more alive; nothing may steal it.
--   RAID        raid units are committed by design and must never be recalled
--               (game_mechanics 7.2) -- a retreating raider is a wasted raider.
--   RESPOND     something is being destroyed right now.
--   HOME_GUARD  standing cover for the base.
--   SCOUT       information is cheap but not free.
--   MUSTER      new units waiting to mass rather than trickling forward alone.
--   LINE        the default for everything not otherwise claimed.
M.PRIO = {
    RETREAT    = 1,
    RAID       = 2,
    RESPOND    = 3,
    HOME_GUARD = 4,
    SCOUT      = 5,
    MUSTER     = 6,
    LINE       = 7,
}

-- Orders are network packets and the engine applies them with latency, so issuing
-- one per unit per tick is both wasteful and counterproductive.
M.ORDER_MIN_INTERVAL    = 90   -- floor between orders to the same unit
M.ORDER_URGENT_INTERVAL = 30   -- RETREAT/RESPOND may preempt this fast
M.ORDER_FAST_INTERVAL   = 10   -- a unit in the clock's FAST tier (raiders / raid defenders with an enemy near, SetFastFn)
M.ORDER_HEARTBEAT       = 300  -- re-state a standing order this often
M.ORDER_MOVE_EPS        = 250  -- target must move this far to be worth re-issuing
M.STUCK_FRAMES          = 150  -- no progress for this long ...
M.STUCK_DIST            = 40   -- ... measured as less than this much movement

M.ORDER_LOW_INTERVAL = 150  -- floor between orders to a LOW-tier unit (unit_clock.lua)

local CLK = nil      -- bar_framework/unit_clock.lua (ARMY.SetClock); nil = every order goes out the moment it is claimed
local router = nil   -- SAFE_ROUTE (2026-11-09, ARMY.SetRouter): fn(unitID, spec, frame) -> x, z for a far MOVE / FIGHT; nil = straight
local pending = {}   -- [unitID] = frame its held order was claimed: sent by Flush on the unit's own frame
local htSeen = {}    -- [unitID] = the HUMAN_TAKEOVER hand-over number this broker has acted on (Claim)

function M.SetClock(clock) CLK = clock end
-- A far MOVE / FIGHT position order goes to the router's waypoint instead (bar_framework/safe_route.lua via unit_runtime); spec.route = false opts out.
function M.SetRouter(fn) router = fn end
function M.Clock() return CLK end

local reserved = {}   -- [unitID] = role: only claims with that role may order it (M.Reserve; kidnap.lua's strike pulls every fighter / Shuriken)
local duty = {}   -- [unitID] = {role, prio, cmd, tx, tz, targetID, slot, since,
                  --             expires, prevRole, lastOrderFrame, lastCmd,
                  --             lastX, lastZ, lastMoveFrame}

local function Alive(unitID)
    return unitID ~= nil and Spring.GetUnitDefID(unitID) ~= nil
end

local function Dist2(ax, az, bx, bz)
    local dx, dz = ax - bx, az - bz
    return dx * dx + dz * dz
end

-- Has this unit stopped making progress?  Measured from our own cached position,
-- never from the engine's command queue.
local function Stuck(d, unitID, frame)
    local x, _, z = Spring.GetUnitPosition(unitID)
    if not x then return false end
    if not d.lastX then
        d.lastX, d.lastZ, d.lastMoveFrame = x, z, frame
        return false
    end
    if Dist2(x, z, d.lastX, d.lastZ) > M.STUCK_DIST * M.STUCK_DIST then
        d.lastX, d.lastZ, d.lastMoveFrame = x, z, frame
        return false
    end
    return (frame - (d.lastMoveFrame or frame)) > M.STUCK_FRAMES
end

-- Does this claim require an order to actually be sent?
local function NeedsOrder(d, spec, unitID, frame)
    if not d.lastOrderFrame then return true end
    if d.lastCmd ~= spec.cmd then return true end
    if d.targetID ~= spec.targetID then return true end
    if (spec.qkey or false) ~= (d.issuedQKey or false) then return true end   -- the queued tail (spec.queue) changed
    -- Compare against what the unit was actually TOLD, not what we last wanted.
    -- Comparing against the desired target lost every repositioning that arrived
    -- while the rate limit was active: the desired target updated, so the next tick
    -- saw no difference and the order was never sent at all.
    -- spec.eps (2026-11-01): a paced unit's goal moves a little every tick (click_army escort / army_groups support: fast units held to the slow
    -- units' speed by a goal that leads them); the default 250 turned that into stop-and-go
    local eps = spec.eps or M.ORDER_MOVE_EPS
    if spec.x and d.issuedX and Dist2(spec.x, spec.z, d.issuedX, d.issuedZ)
       > eps * eps then
        return true
    end
    -- spec.noHeartbeat (2026-11-26, bomb_run LAND): a parked unit (a bomber landed at the bank) is not re-told the same order -- a re-stated MOVE
    -- makes a landed aircraft take off
    if spec.noHeartbeat then return false end
    if frame - d.lastOrderFrame > M.ORDER_HEARTBEAT then return true end
    if Stuck(d, unitID, frame) then return true end
    return false
end

local ordersIssued = 0
function M.OrdersIssued() return ordersIssued end

local function Issue(unitID, spec, frame)
    ordersIssued = ordersIssued + 1
    if spec.targetID then
        Spring.GiveOrderToUnit(unitID, spec.cmd, { spec.targetID }, spec.opts or {})
    else
        local y = spec.y or Spring.GetGroundHeight(spec.x, spec.z) or 0
        Spring.GiveOrderToUnit(unitID, spec.cmd, { spec.x, y, spec.z }, spec.opts or {})
    end
    -- spec.queue = { { cmd, targetID } | { cmd, x, z }, ... }: orders queued (shift) behind the first, so the unit never waits for
    -- the next pass between two jobs (rez_broker: two wrecks deep).  spec.qkey names the tail; a new tail is a new order.
    for _, q in ipairs(spec.queue or {}) do
        if q.targetID then
            Spring.GiveOrderToUnit(unitID, q.cmd, { q.targetID }, { "shift" })
        elseif q.x then
            Spring.GiveOrderToUnit(unitID, q.cmd, { q.x, Spring.GetGroundHeight(q.x, q.z) or 0, q.z }, { "shift" })
        end
    end
    local d = duty[unitID]
    d.lastOrderFrame     = frame
    d.lastCmd            = spec.cmd
    d.issuedX, d.issuedZ = spec.x, spec.z
    d.issuedQKey         = spec.qkey
end

-- Request a unit for a duty.  Returns true if this planner owns the unit after the
-- call -- whether or not an order was actually sent, because owning a unit that is
-- already doing the right thing is success, not failure.
--
-- Call it every tick.  Repeating an unchanged claim is free.
function M.Claim(prio, unitID, spec, frame)
    if not Alive(unitID) or not spec then return false end
    -- HUMAN TAKEOVER (bar_framework/human_takeover.lua): a unit the person has ordered is never claimed again
    local HT = HUMAN_TAKEOVER                                   -- (a global only in the takeover's include env; nil otherwise)
    if HT then
        -- a unit that changed hands (taken or handed back) forgets its duty: a unit handed back is ordered afresh, not "already doing the right thing"
        local g = HT.gen and HT.gen[unitID]
        if g and g ~= htSeen[unitID] then htSeen[unitID] = g; duty[unitID], pending[unitID] = nil, nil end
        if HT.owned[unitID] then return false end
    end
    -- An order needs a target unit or a position; one with neither used to crash Issue and
    -- take the whole unit controller down.
    if not spec.targetID and not (spec.x and spec.z) then return false end
    if router and spec.route ~= false and not spec.targetID and (spec.cmd == M.CMD_MOVE or spec.cmd == M.CMD_FIGHT) then
        local wx, wz = router(unitID, spec, frame)
        if wx and (wx ~= spec.x or wz ~= spec.z) then
            local r = {}
            for k, v in pairs(spec) do r[k] = v end
            r.x, r.z, r.y, r.goalX, r.goalZ = wx, wz, nil, spec.x, spec.z
            spec = r
        end
    end
    if reserved[unitID] and spec.role ~= reserved[unitID] then return false end
    local d = duty[unitID]

    if d then
        -- A less important job cannot take a unit that is already busy.
        if prio > d.prio then return false end

        -- Same planner, same priority: re-slotting is allowed, but not immediately.
        -- Without this the line reassigns every unit to a different node whenever
        -- anything is built or dies, and the army walks sideways forever.
        if prio == d.prio and d.role == spec.role then
            local moved = spec.x and d.tx
                and Dist2(spec.x, spec.z, d.tx, d.tz) > M.ORDER_MOVE_EPS * M.ORDER_MOVE_EPS
            if moved then
                if spec.minHold and (frame - d.since) < spec.minHold then
                    return true   -- ours, but keep the current target
                end
                -- Restart the hold on every accepted re-slot.  `since` otherwise only
                -- resets on a role change, so any unit older than minHold could be
                -- moved every single tick -- the hold only protected new units.
                d.since = frame
            end
        else
            -- Genuine role change: remember where to fall back to.
            d.prevRole = d.role
            d.since    = frame
        end
    else
        duty[unitID] = {
            since = frame, lastX = nil, lastZ = nil, lastMoveFrame = frame,
        }
        d = duty[unitID]
    end

    local interval = (prio <= M.PRIO.RESPOND or spec.urgent)
        and M.ORDER_URGENT_INTERVAL or M.ORDER_MIN_INTERVAL
    if CLK then
        local t = CLK.Tier(unitID)
        if t == CLK.FAST then interval = M.ORDER_FAST_INTERVAL
        elseif t == CLK.HIGH then interval = M.ORDER_URGENT_INTERVAL
        elseif t == CLK.LOW and prio > M.PRIO.RESPOND and not spec.urgent then interval = M.ORDER_LOW_INTERVAL end
    end
    local needs = NeedsOrder(d, spec, unitID, frame)
    local rateOK = (not d.lastOrderFrame) or (frame - d.lastOrderFrame) >= interval

    d.role     = spec.role
    d.prio     = prio
    d.cmd      = spec.cmd
    d.tx, d.tz = spec.x, spec.z
    d.targetID = spec.targetID
    d.slot     = spec.slot
    d.expires  = spec.expires

    local heldSince = pending[unitID]      -- a re-claim keeps the wait running (a 0.5 Hz unit is re-claimed twice a period)
    d.pendingSpec = nil
    pending[unitID] = nil
    if needs and rateOK then
        -- Unit clock: only the urgent duties (retreat, raid, respond) go out at once; the rest wait for the unit's own
        -- frame, which spreads the orders over the second instead of one frame.
        if CLK and prio > M.PRIO.RESPOND and not spec.urgent and not CLK.Due(unitID, frame) then
            d.pendingSpec, pending[unitID] = spec, heldSince or frame
        else
            Issue(unitID, spec, frame)
        end
    end
    return true
end

-- Is an order of this unit held for its frame (the broker keeps that claim's spec table until then)?  click_army reuses its spec tables otherwise.
function M.IsPending(unitID) return pending[unitID] ~= nil end

-- Send the held orders whose unit's frame has come.  Call every frame (it walks only the held orders).
function M.Flush(frame)
    if not CLK then return end
    for unitID in pairs(pending) do
        local d = duty[unitID]
        if not d or not d.pendingSpec or not Alive(unitID) then
            pending[unitID] = nil
        elseif frame - pending[unitID] >= CLK.Wait(unitID, pending[unitID]) then
            -- the unit's first frame at or after the claim has come (or been skipped by a coarse caller)
            local t = CLK.Tier(unitID)
            local interval = (t == CLK.FAST) and M.ORDER_FAST_INTERVAL
                             or (d.prio <= M.PRIO.RESPOND or t == CLK.HIGH) and M.ORDER_URGENT_INTERVAL
                             or (t == CLK.LOW and M.ORDER_LOW_INTERVAL or M.ORDER_MIN_INTERVAL)
            if (not d.lastOrderFrame) or frame - d.lastOrderFrame >= interval then
                local spec = d.pendingSpec
                d.pendingSpec, pending[unitID] = nil, nil
                Issue(unitID, spec, frame)
            end
        end
    end
end

-- Re-tier every unit that holds a duty (call about once a second, with the threat map's contacts): raiding / urgent duties
-- or an enemy within the clock's ENEMY_R -> HIGH (2 Hz); scouts and quiet standing duties with no enemy near -> LOW (0.5 Hz);
-- the rest NORMAL (1 Hz).  Does nothing without a clock.
local fastFn
-- SetFastFn(fn(unitID, duty) -> bool): the units that go FAST (3 Hz orders, a 10-frame gap) while an enemy is near them (unit_runtime FAST_RAIDERS: group raiders, the raid squad, raid responders)
function M.SetFastFn(fn) fastFn = fn end
local RAIDING = { RAID = true, STRIKE = true, PUSH = true, FOCUS = true, BOMBRUN = true, BLOB = true }
local SCOUTING = { SCOUT = true, SCOUT_CALL = true, RADAR = true }
local QUIET = { HOME_GUARD = true, MUSTER = true, AA_SCREEN = true, REZ = true, BOMBER_WAIT = true }
function M.UpdateClock(frame, contacts)
    if not CLK then return end
    CLK.BuildEnemyIndex(contacts, frame)
    for unitID, d in pairs(duty) do
        local x, _, z = Spring.GetUnitPosition(unitID)
        local near = x ~= nil and CLK.EnemyNear(x, z)
        CLK.Classify(unitID, {
            raiding = RAIDING[d.role] or d.prio <= M.PRIO.RAID,
            urgent = d.prio <= M.PRIO.RESPOND,
            enemyNear = near,
            fast = near and fastFn ~= nil and fastFn(unitID, d) or false,
            scout = SCOUTING[d.role],
            quiet = QUIET[d.role],
        }, frame)
    end
end

-- Visit every unit that holds a duty: fn(unitID, duty).
function M.EachDuty(fn)
    for unitID, d in pairs(duty) do fn(unitID, d) end
end

-- Give the unit up so a lower-priority planner can have it.
function M.Release(unitID)
    duty[unitID], pending[unitID] = nil, nil
end

-- RESERVE (2026-11-23, KIDNAP_BOT): while a unit is reserved for `role`, every claim with another role is refused, whatever its priority (a
-- one-off operation that pulls units from their usual owners: kidnap.lua's strike takes every fighter and Shuriken, then gives them back).
function M.Reserve(unitID, role) reserved[unitID] = role end
function M.Unreserve(unitID) reserved[unitID] = nil end
function M.Reserved(unitID) return reserved[unitID] end

function M.Duty(unitID)   return duty[unitID] end
function M.Slot(unitID)   local d = duty[unitID]; return d and d.slot end
function M.RoleOf(unitID) local d = duty[unitID]; return d and d.role end

-- Units currently holding a role.
function M.Roster(role)
    local out = {}
    for unitID, d in pairs(duty) do
        if d.role == role then out[#out + 1] = unitID end
    end
    return out
end

function M.Count(role)
    local n = 0
    for _, d in pairs(duty) do
        if d.role == role then n = n + 1 end
    end
    return n
end

-- Drop dead units and expired duties.  Call once per tick BEFORE planning, so a
-- unit freed this frame can be re-tasked in the same pass.
function M.Sweep(frame)
    for unitID, d in pairs(duty) do
        if not Alive(unitID) then
            duty[unitID], pending[unitID] = nil, nil
            if CLK then CLK.Forget(unitID) end
        elseif d.expires and frame >= d.expires then
            -- Fall back rather than going idle: an expired duty means the job is
            -- over, not that the unit should stand still.
            d.role, d.prio = d.prevRole or "LINE", M.PRIO.LINE
            d.expires, d.prevRole = nil, nil
            d.since = frame
        end
    end
end

function M.Stats()
    local n, byRole = 0, {}
    for _, d in pairs(duty) do
        n = n + 1
        byRole[d.role] = (byRole[d.role] or 0) + 1
    end
    return n, byRole
end

return M
