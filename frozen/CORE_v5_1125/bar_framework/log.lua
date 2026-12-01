-- bar_framework/log.lua -- log channels: which [TAG] rows a bot writes (2026-11-25, user: "turn off some of the logging ... more and more logs
-- got written over time without ever turning them off once they were no longer needed").
--
--   local LOG = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/log.lua")
--   if LOG.On("DEF") then Spring.Echo(string.format("[DEF] ...", ...)) end     -- check BEFORE formatting: a row that is off costs nothing
--
-- A channel is on unless it is in DEFAULT_OFF.  The rows that tooling reads stay on ([TRK] [SNAP] [LED] [DTH] [LT] [CK] [GOAL] [FSM] [CFG]
-- [LUAERR] [SW] [HG] [INTERCEPT] [COV] [BR] [LN] [LabCtrl] [LB] [CB] [OFF] [IDLE] [HT] [UC/...] [SLOT] [DTHL]); error rows are always written.
-- Turn channels back on (comma / space separated names, or ALL):
--   * eco_sim:  METALBOT_LOG=TML,DEF python eco_sim.py run ...
--   * BAR:      a file LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/metalbot_log.flag holding the names (bot_testing.py --log TML,DEF writes it)
-- Turn one off with a leading minus (METALBOT_LOG=-CK).  Each VFS.Include gets its own copy; every copy reads the same env / flag at load.
local M = {}

-- debug rows nothing reads any more (volume in a 19-minute real game: TML 5.3 MB of an 8.6 MB team log, DEF 385 KB, NC 251 KB, ...)
M.DEFAULT_OFF = {
    TML   = true,   -- threat_log.lua: per-hit / per-loss / every-5-s snapshots for threat_map_viz.py (bot_testing.py --log TML to view)
    DEF   = true,   -- area_defence + defence/: per-threat lines, wall bookkeeping, checklist, score
    NC    = true,   -- nano-column block: fronts, crews, ferry, plan / forecast, the map dump
    AW    = true,   -- air_wing decisions
    LIFT  = true,   -- air_lift jobs
    SINK  = true,   -- metal_sink / sink_lift progress
    LO    = true,   -- lab_orders status
    PUSH  = true,   -- heavy_push squads
    FS    = true,   -- fighter_screen posts (2026-11-26)
    AV    = true,   -- army value rates (unit_runtime)
    SPY   = true,   -- spy_bomb / crush
    BEH   = true,   -- named no-op behaviours (gator_raid / brute_raid) head counts
    RKITE = true,   -- range_kite steps
}

local on = {}
for k in pairs(M.DEFAULT_OFF) do on[k] = false end

local function apply(spec)
    if type(spec) ~= "string" then return end
    for name in spec:gmatch("[^,%s]+") do
        local neg = name:sub(1, 1) == "-"
        if neg then name = name:sub(2) end
        if name:upper() == "ALL" then
            for k in pairs(M.DEFAULT_OFF) do on[k] = not neg end
        else
            on[name] = not neg
        end
    end
end

local envSpec = os and os.getenv and os.getenv("METALBOT_LOG") or nil
apply(envSpec)
if VFS and VFS.FileExists and VFS.LoadFile then
    local flag = "LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/metalbot_log.flag"
    local okE, exists = pcall(VFS.FileExists, flag)
    if okE and exists then
        local okL, text = pcall(VFS.LoadFile, flag)
        if okL then apply(text) end
    end
end

-- is this channel written?  (unknown channels are on)
function M.On(channel)
    return on[channel] ~= false
end

-- for tests / a runtime switch
function M.Set(channel, value)
    on[channel] = value and true or false
end

-- Echo a row on a channel: LOG.Echo("DEF", "[DEF] %s ...", ...) -- formats only when the channel is on
function M.Echo(channel, fmt, ...)
    if on[channel] == false then return end
    if select("#", ...) > 0 then Spring.Echo(string.format(fmt, ...)) else Spring.Echo(fmt) end
end

return M
