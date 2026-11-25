
function widget:GetInfo()
    return { name = "Single GC", desc = "garbage collection per sim frame", layer = -1001, enabled = true }
end
local SOFT_KB, HARD_KB = 500000, 900000
local peak = 0
function widget:GameFrame(n)
    local kb = collectgarbage("count")
    if kb > peak then peak = kb end
    if kb > HARD_KB then
        collectgarbage("collect")
    elseif kb > SOFT_KB then
        collectgarbage("step", 2048)
    end
    if n % 1800 == 0 then
        Spring.Echo(string.format("[MEM] frame=%d peak_mb=%d now_mb=%d", n, peak / 1000, collectgarbage("count") / 1000))
        peak = 0
    end
end
