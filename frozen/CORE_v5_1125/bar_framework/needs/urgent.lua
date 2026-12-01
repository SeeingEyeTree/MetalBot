-- bar_framework/needs/urgent.lua -- the overdraw: HIGH builder priority while a deadline need is being built (2026-11-26).
--
-- User 2026-11-26: "I think the easiest way to do overdraw is just to set the nanos or cons working on it to high prio when they are doing the job."
-- Every tick: the labs of live deadline needs (needs with `deadline` and `labs`, still short), at most URGENT_LABS of them (earliest deadline first),
-- that are building something now, and the spine nanos within NANO_R of each, go to HIGH builder priority (build_priority.lua: BAR's stall rule then
-- feeds them first); a lab / nano that leaves the set goes back to LOW.  [NEED] rows count the switches.
local BPR = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/build_priority.lua")

local M = {}
M.CFG = { URGENT_LABS = 3, NANO_R = 450, HOLD_S = 10 }   -- HOLD_S: a unit stays HIGH this long after it was last wanted (game 2: ~3000 switches as labs went idle between units)

local high = {}           -- [uid] = the frame it was last wanted: what we set HIGH
local switches = 0

-- needs = needs.lua's List(); SS = slot_spine (NanoIDs)
function M.Step(frame, needs, SS)
    local C = M.CFG
    local cands = {}
    for _, n in pairs(needs) do
        if n.deadline and n.labs and (n.short or 0) > 0 then
            for lid in pairs(n.labs) do cands[#cands + 1] = { uid = lid, dl = n.deadline } end
        end
    end
    table.sort(cands, function(a, b) if a.dl ~= b.dl then return a.dl < b.dl end; return a.uid < b.uid end)
    local want, nl = {}, 0
    for _, c in ipairs(cands) do
        if nl >= C.URGENT_LABS then break end
        if not want[c.uid] and Spring.GetUnitDefID(c.uid) then
            local _, target = Spring.GetUnitWorkerTask and Spring.GetUnitWorkerTask(c.uid)
            local q = Spring.GetFactoryCommands and Spring.GetFactoryCommands(c.uid, 1)
            if target or (type(q) == "table" and #q > 0) then
                want[c.uid] = true
                nl = nl + 1
            end
        end
    end
    if nl > 0 and SS and SS.NanoIDs then
        local r2 = C.NANO_R * C.NANO_R
        local labs = {}
        for lid in pairs(want) do local x, _, z = Spring.GetUnitPosition(lid); if x then labs[#labs + 1] = { x, z } end end
        for _, nid in ipairs(SS.NanoIDs()) do
            local x, _, z = Spring.GetUnitPosition(nid)
            if x then
                for _, l in ipairs(labs) do
                    if (x - l[1]) ^ 2 + (z - l[2]) ^ 2 <= r2 then want[nid] = true; break end
                end
            end
        end
    end
    for uid in pairs(want) do
        if not high[uid] then BPR.SetHigh(uid, frame); switches = switches + 1 end
        high[uid] = frame
    end
    for uid, f in pairs(high) do
        if not want[uid] and (frame - f >= C.HOLD_S * 30 or not Spring.GetUnitDefID(uid)) then
            high[uid] = nil
            if Spring.GetUnitDefID(uid) then BPR.SetLow(uid) end
        end
    end
    BPR.Tick(frame)
    return nl
end

function M.Count() local c = 0; for _ in pairs(high) do c = c + 1 end; return c, switches end

return M
