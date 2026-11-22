-- Dumps the engine's own CTimeProfiler totals (the SCOPED_TIMER records) to the infolog.
-- Not a bot widget: used only by engine_profile.py through replay_check.py --with, never deployed to a game.
--   [PT] f=<frame> n=<timer name> t=<cumulative ms>
-- Timers are cumulative since engine start; the difference between two dumps is the time spent in that window.
function widget:GetInfo()
    return { name = "Engine Profile Dump", desc = "engine timer totals to the log", author = "MetalBot",
             layer = 1, enabled = true }
end

local EVERY = 900
local enabled = false

function widget:GameFrame(f)
    -- Only the "special" timers (Sim, Draw, Lua::Callins) record while the engine profiler is off.  The console
    -- command "debug" turns the profiler on, and then every SCOPED_TIMER (Sim::Unit::..., Sim::Path::..., ...) records.
    if not enabled and f >= 300 then
        enabled = true
        Spring.SendCommands("debug")
    end
    if f % EVERY ~= 0 then return end
    local names = Spring.GetProfilerRecordNames()
    if not names then return end
    local out = {}
    for i = 1, #names do
        -- the explicit false matters: the engine pushes its results BEFORE reading the optional 2nd argument,
        -- so leaving it out makes it read a result number as the boolean and error out
        local total = Spring.GetProfilerTimeRecord(names[i], false)
        if total and total > 0 then
            out[#out + 1] = string.format("[PT] f=%d n=%s t=%.2f", f, names[i], total)
        end
    end
    Spring.Echo(table.concat(out, "\n"))
end
