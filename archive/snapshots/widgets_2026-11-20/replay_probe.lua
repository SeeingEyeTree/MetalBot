
function widget:GetInfo()
    return { name = "Replay Probe", desc = "state hash every N frames", author = "MetalBot",
             layer = 0, enabled = true }
end
local EVERY, ENDF, SPEED, NOREQ = 1800, 10000000, 40, false
local done = false
local function Speed()
    Spring.SendCommands("setmaxspeed " .. SPEED, "setminspeed " .. SPEED)
end
local function Probe(f)
    local units = Spring.GetAllUnits() or {}
    local n, hsum, hpsum = 0, 0, 0
    local team = {}
    for i = 1, #units do
        local u = units[i]
        local x, _, z = Spring.GetUnitPosition(u)
        if x then
            local hp = Spring.GetUnitHealth(u) or 0
            local k = math.floor(x * 100 + 0.5) + math.floor(z * 100 + 0.5) * 131 + math.floor(hp) * 7
            hsum = (hsum + (u * 2654435 + k) % 2147483629) % 2147483629
            hpsum = hpsum + math.floor(hp)
            n = n + 1
            local t = Spring.GetUnitTeam(u) or -1
            team[t] = (team[t] or 0) + 1
        end
    end
    local ts = {}
    for t = 0, 3 do ts[#ts + 1] = "t" .. t .. "=" .. (team[t] or 0) end
    Spring.Echo(string.format("[RP] f=%d n=%d h=%d hp=%d %s", f, n, hsum, hpsum, table.concat(ts, " ")))
end
function widget:Initialize()
    local spec, full = Spring.GetSpectatingState()
    Spring.Echo(string.format("[RP] start spec=%s fullview=%s norequest=%s", tostring(spec), tostring(full), tostring(NOREQ)))
    if NOREQ then Spring.RequestPath = nil end
    Speed()
end
function widget:GameStart() Speed() end
function widget:GameFrame(f)
    if f % EVERY == 0 then Probe(f) end
    if f >= ENDF and not done then
        done = true
        Probe(f)
        Spring.Echo("[RP] end f=" .. f)
        Spring.SendCommands("quit")
    end
end
function widget:GameOver()
    Spring.Echo("[RP] gameover")
    if not done then done = true; Spring.SendCommands("quit") end
end
