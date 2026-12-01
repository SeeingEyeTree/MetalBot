-- bar_framework/line_transition/spine_cons.lua
-- The spine's constructors: what the spine (spine.lua / slot_spine.lua) borrows from the air-con pool and gives back.
-- The spine is a section of the con broker like the grids: the cons it holds are owned by "spine", registered here as a job that
-- wants none (it asks with Take, per cell, when it needs a builder) so they show up under their section in CB.Status / CB.Sections.
-- Part of line_transition (bar_framework/line_transition.lua installs it).

local M = {}

function M.Install(X)
    local CB = X.CB
    local AssignCons = X.AssignCons     -- con_orders

    -- a T1 (t1Only) or any air con that can build defID, taken from the free pool for the spine
    local function SpineTakeCon(T, defID, t1Only)
        return CB.Take(T.CB, "spine", { tier = t1Only and 1 or nil,
            canTake = function(cid) return not defID or T.BP.CanBuild(Spring.GetUnitDefID(cid), defID) end })
    end

    -- the spine is done with a con: back to the pool, and hand it to whichever job wants it
    local function SpineReturnCon(T, uid)
        if not Spring.GetUnitDefID(uid) then return end
        CB.Add(T.CB, uid)                          -- (already known: no-op)
        CB.Release(T.CB, uid, true)
        AssignCons(T, T.frame)
    end

    -- GRID's held T3 con (user 2026-11-23: "pull a t2 air con from the nano cols, and hold it so t3 labs can be placed"): an air con that can build
    -- defID, taken from a job that may lose it (preempt) when none is free
    local function SpineTakeConHard(T, defID)
        return CB.Take(T.CB, "spine", { preempt = true, prio = 150,
            canTake = function(cid) return T.BP.CanBuild(Spring.GetUnitDefID(cid), defID) end })
    end

    X.SpineTakeCon, X.SpineReturnCon, X.SpineTakeConHard = SpineTakeCon, SpineReturnCon, SpineTakeConHard

    X.jobs = X.jobs or {}
    -- slot_spine HOLD_T3_CON: a broker job that wants one air con able to place the gantry while the plan wants a gantry.  Its priority (150) is
    -- above the nano columns' jobs, so the next T2 air con one of them frees comes here (they are not preemptable: a hard take seldom found one)
    X.jobs.spinet3 = function(T, cb)
        local gd = UnitDefNames[(VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/roles.lua")).Get("lab_t3")]
        if not gd then return end
        CB.AddJob(cb, { name = "spinet3", section = "spine", prio = 150, tier = "any", useReserve = true,
            want = function() return (T.spineOn and T.spineMod.T3ConWant) and T.spineMod.T3ConWant() or 0 end,
            canTake = function(cid) return T.BP.CanBuild(Spring.GetUnitDefID(cid), gd.id) end,
            start = function(id) return T.spineOn and T.spineMod.OfferT3Con and T.spineMod.OfferT3Con(id) or false end,
            onLost = function(id) if T.spineMod and T.spineMod.LostT3Con then T.spineMod.LostT3Con(id) end end })
    end
    X.jobs.spine = function(T, cb)
        CB.AddJob(cb, { name = "spine", section = "spine", prio = 100, tier = "any",
            -- the spine takes its ground cons itself (SpineTakeCon); an AIR lab (the T2 air plant, slot_spine AIR_LABS) waits for an air con, which the
            -- broker offers here as it comes out of the air lab (OfferCon places it on that lab's session)
            want = function() return (T.spineOn and T.spineMod.AirConWant) and T.spineMod.AirConWant() or 0 end,
            start = function(id) return T.spineOn and T.spineMod.OfferCon and T.spineMod.OfferCon(id) or false end })
    end
end

return M
