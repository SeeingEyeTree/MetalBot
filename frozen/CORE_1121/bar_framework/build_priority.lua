-- bar_framework/build_priority.lua -- HIGH builder priority, one shared copy (2026-11-23).
-- BAR's builder priority: a builder set HIGH gets resources before passive (LOW) ones when the bank runs dry.  BAR's stock Builder Priority
-- widget sets NEW builders low, so the order is sent again ~1 s later (line_crew.lua's LINE_CONS_HIGH found this).  Each VFS.Include of this file
-- is its own instance (its own pending list): call BPR.Tick(frame) from the owner's update.
--   BPR.SetHigh(uid, frame)    BPR.SetLow(uid)    BPR.Tick(frame)
local BPR = {}
local pending = {}

local function CmdPriority()
    local gc = Game and Game.CustomCommands and Game.CustomCommands.GameCMD
    return (gc and gc.PRIORITY) or 34571
end

function BPR.SetHigh(uid, frame)
    if not uid then return end
    Spring.GiveOrderToUnit(uid, CmdPriority(), { 1 }, {})
    if frame then pending[uid] = frame + 30 end
end

function BPR.SetLow(uid)
    if not uid then return end
    pending[uid] = nil
    Spring.GiveOrderToUnit(uid, CmdPriority(), { 0 }, {})
end

function BPR.Tick(frame)
    for uid, f in pairs(pending) do
        if frame >= f then
            pending[uid] = nil
            if Spring.GetUnitDefID(uid) then Spring.GiveOrderToUnit(uid, CmdPriority(), { 1 }, {}) end
        end
    end
end

return BPR
